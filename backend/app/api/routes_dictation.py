"""Speech-to-text voice dictation normalization & Gemini Transcribe endpoints (`US-18`).

Endpoints:
- `POST /api/v1/dictation/normalize`: clean/normalize transcript text (backward-compatible).
- `POST /api/v1/dictation/transcribe`: batch/clip audio STT rotating across
  `gemini-transcribe-1` -> `gemini-3.5-transcribe` using the independent
  per-`(model, key)` pool (`stt_pool`) with Nepal legal custom vocabulary.
- `WS /api/v1/dictation/live`: streaming 16 kHz PCM16 STT rotating across
  `gemini-transcribe-live-1` -> `gemini-3.5-transcribe-live` with live interim
  and final normalized transcripts; signals `{"type": "fallback"}` cleanly so
  mobile clients fall back automatically to Android `SpeechRecognizer`.
"""

from __future__ import annotations

import asyncio
import base64
import contextlib
import json
import logging
import os
import re
import tempfile
import time
import unicodedata
from typing import Any, Optional

from fastapi import APIRouter, File, Form, HTTPException, Request, UploadFile, WebSocket, WebSocketDisconnect, status

from app.config import get_settings
from app.firebase_auth import verify_firebase_id_token
from app.rag.tokenizer import (
    expand_query_tokens,
    extract_section_numbers,
    normalize_nepali_digits,
)
from app.schemas import DictationNormalizeRequest, DictationNormalizeResponse
from app.stt_pool import NEPAL_LEGAL_CUSTOM_VOCABULARY, stt_pool

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/v1/dictation", tags=["Legal Chat"])
ws_router = APIRouter(prefix="/api/v1/dictation", tags=["Legal Chat"])

_DEVANAGARI_RE = re.compile(r"[\u0900-\u097F]")
_ZERO_WIDTH_RE = re.compile(r"[\u200b\u200c\u200d\ufeff]")
_WHITESPACE_RE = re.compile(r"\s+")
_WAKIL_PHONETIC_EN_RE = re.compile(
    r"\b(?:vakil|bakil|vakeel|bakeel|wakeel|wakell|waqil|vaquil|baqil|"
    r"wakhil|vakhil|bakhil|wekil|vekil|bekil|vakheel|bakheel|wakheel|wacil|vacil)\b",
    flags=re.IGNORECASE,
)
_WAKIL_PHONETIC_NE_RE = re.compile(r"(?:वकील|वाकिल|वाकील|बकिल|भकिल|बाकिल|भाकिल)")
_MAX_AUDIO_BYTES = 20 * 1024 * 1024  # 20 MB short dictation cap


def normalize_wakil_name(text: str) -> str:
    """Normalize common STT mishearings (Vakil/Bakil/Vakeel/etc.) to Wakil."""
    return _WAKIL_PHONETIC_NE_RE.sub("वकिल", _WAKIL_PHONETIC_EN_RE.sub("Wakil", text))


def normalize_dictation_transcript(
    transcript: str,
    locale: str = "auto",
) -> DictationNormalizeResponse:
    """Normalize raw STT output while preserving punctuation, bilingual script, and sections."""
    cleaned = unicodedata.normalize("NFC", transcript)
    cleaned = _ZERO_WIDTH_RE.sub("", cleaned)
    cleaned = normalize_nepali_digits(cleaned)
    cleaned = normalize_wakil_name(cleaned)
    cleaned = _WHITESPACE_RE.sub(" ", cleaned).strip()
    if not cleaned:
        raise ValueError("Transcript cannot be empty after normalization.")

    has_devanagari = bool(_DEVANAGARI_RE.search(cleaned))
    if has_devanagari or locale == "ne-NP":
        detected_language = "NP"
    else:
        detected_language = "EN"

    return DictationNormalizeResponse(
        normalized_text=cleaned,
        detected_language=detected_language,
        sender="VOICE",
        section_numbers=extract_section_numbers(cleaned),
        expanded_tokens=expand_query_tokens(cleaned),
    )


@router.post("/normalize", response_model=DictationNormalizeResponse)
async def normalize_dictated_query(
    body: DictationNormalizeRequest,
) -> DictationNormalizeResponse:
    """Clean and enrich a voice-dictated Nepali, English, or Nepglish legal transcript."""
    try:
        return normalize_dictation_transcript(body.transcript, locale=body.locale)
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=str(exc),
        ) from exc


def _transcribe_file_sync(
    *,
    model: str,
    api_key: str,
    audio_path: str,
    mime_type: str,
    locale: str,
    mode: str,
) -> str:
    """Call Gemini Transcribe REST/Interactions API (`v1beta`) and clean up uploaded file."""
    from google import genai

    client = genai.Client(api_key=api_key, http_options={"api_version": "v1beta"})
    uploaded = None
    try:
        uploaded = client.files.upload(file=audio_path, config={"mime_type": mime_type})
        t_cfg: dict[str, Any] = {
            "mode": "smart" if mode == "smart" else "verbatim",
            "custom_vocabulary": list(NEPAL_LEGAL_CUSTOM_VOCABULARY),
        }
        if locale in ("en-US", "ne-NP"):
            t_cfg["language_codes"] = [locale]
        interaction = client.interactions.create(
            model=model,
            input=[
                {
                    "type": "audio",
                    "uri": uploaded.uri,
                    "mime_type": getattr(uploaded, "mime_type", None) or mime_type,
                }
            ],
            generation_config={"transcription_config": t_cfg},
        )
        return str(getattr(interaction, "output_text", "") or "").strip()
    finally:
        if uploaded is not None:
            name = getattr(uploaded, "name", None)
            if name:
                with contextlib.suppress(Exception):
                    client.files.delete(name=name)


@router.post("/transcribe")
async def transcribe_dictated_audio(
    request: Request,
    audio: UploadFile = File(...),
    locale: str = Form(default="auto"),
    mode: str = Form(default="smart"),
) -> dict[str, Any]:
    """Transcribe uploaded dictation audio rotating across independent `(model, key)` STT pool."""
    settings = getattr(request.app.state, "settings", None) or get_settings()
    store = getattr(request.app.state, "admin_store", None)
    claims = getattr(request.state, "firebase_claims", None) or {}
    uid = str(claims.get("sub") or "")

    raw_bytes = await audio.read()
    if not raw_bytes:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Audio file is empty.")
    if len(raw_bytes) > _MAX_AUDIO_BYTES:
        raise HTTPException(
            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
            detail="Audio clip exceeds 20 MB limit.",
        )

    mime_type = (audio.content_type or "audio/wav").strip().lower()
    if mime_type == "application/octet-stream":
        mime_type = "audio/wav"
    suffix = os.path.splitext(audio.filename or "clip.wav")[1] or ".wav"
    clean_mode = "smart" if (mode or "").strip().lower() == "smart" else "verbatim"
    candidates = stt_pool.iter_candidates(settings, settings.gemini_stt_batch_model_list())
    if not candidates:
        if store is not None:
            with contextlib.suppress(Exception):
                store.record_stt_event(
                    user_uid=uid,
                    model_used="android_fallback",
                    mode=clean_mode,
                    locale=locale,
                    latency_ms=0,
                    used_fallback=True,
                    ok=False,
                )
        return {
            "transcript": "",
            "normalized_text": "",
            "model_used": "",
            "detected_language": "NP" if locale == "ne-NP" else "EN",
            "section_numbers": [],
            "fallback_recommended": True,
            "reason": "no_healthy_stt_keys",
        }

    t0 = time.perf_counter()
    tmp_path = ""
    last_err = ""
    try:
        with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tf:
            tf.write(raw_bytes)
            tmp_path = tf.name

        for model, api_key in candidates:
            try:
                raw_text = await asyncio.to_thread(
                    _transcribe_file_sync,
                    model=model,
                    api_key=api_key,
                    audio_path=tmp_path,
                    mime_type=mime_type,
                    locale=locale,
                    mode=clean_mode,
                )
                latency_ms = max(0, int(round((time.perf_counter() - t0) * 1000)))
                if not raw_text:
                    norm_text = ""
                    det_lang = "NP" if locale == "ne-NP" else "EN"
                    sections: list[str] = []
                else:
                    norm = normalize_dictation_transcript(raw_text, locale=locale)
                    norm_text = norm.normalized_text
                    det_lang = norm.detected_language
                    sections = norm.section_numbers
                if store is not None:
                    with contextlib.suppress(Exception):
                        store.record_stt_event(
                            user_uid=uid,
                            model_used=model,
                            mode=clean_mode,
                            locale=locale,
                            latency_ms=latency_ms,
                            used_fallback=False,
                            ok=True,
                        )
                return {
                    "transcript": raw_text,
                    "normalized_text": norm_text,
                    "model_used": model,
                    "detected_language": det_lang,
                    "section_numbers": sections,
                    "latency_ms": latency_ms,
                    "fallback_recommended": False,
                }
            except Exception as exc:
                last_err = f"{model}: {type(exc).__name__}"
                stt_pool.mark_cooldown(model, api_key, exc)
                logger.warning("Gemini STT failed for %s (%s); rotating pool.", model, type(exc).__name__)
    finally:
        if tmp_path and os.path.exists(tmp_path):
            with contextlib.suppress(OSError):
                os.unlink(tmp_path)

    latency_ms = max(0, int(round((time.perf_counter() - t0) * 1000)))
    if store is not None:
        with contextlib.suppress(Exception):
            store.record_stt_event(
                user_uid=uid,
                model_used="android_fallback",
                mode=clean_mode,
                locale=locale,
                latency_ms=latency_ms,
                used_fallback=True,
                ok=False,
            )
    raise HTTPException(
        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
        detail={
            "message": f"All Gemini Transcribe models/keys unavailable ({last_err}).",
            "fallback_recommended": True,
        },
    )


async def _authenticate_ws(websocket: WebSocket, settings: Any) -> Optional[dict[str, Any]]:
    if not getattr(settings, "firebase_auth_required", False):
        return None
    auth_hdr = websocket.headers.get("authorization", "")
    token = auth_hdr[7:].strip() if auth_hdr.lower().startswith("bearer ") else ""
    if not token:
        token = (websocket.query_params.get("token") or "").strip()
    if not token:
        return None
    try:
        return await asyncio.to_thread(
            verify_firebase_id_token,
            token,
            settings.firebase_project_id or "",
        )
    except Exception:
        return None


@ws_router.websocket("/live")
async def live_dictation_websocket(websocket: WebSocket) -> None:
    """Stream 16 kHz PCM16 dictation audio to `gemini-transcribe-live-1` -> `gemini-3.5-transcribe-live`.

    Protocol (client -> server JSON):
    - `{"type": "audio", "data": "<base64 pcm16 16kHz>"}`
    - `{"type": "end"}`
    - `{"type": "cancel"}`

    Protocol (server -> client JSON):
    - `{"type": "ready", "model": "..."}`
    - `{"type": "interim", "text": "..."}`
    - `{"type": "final", "text": "...", "normalized_text": "...", "detected_language": "...", "model": "..."}`
    - `{"type": "fallback", "reason": "..."}`
    """
    settings = getattr(websocket.app.state, "settings", None) or get_settings()
    store = getattr(websocket.app.state, "admin_store", None)
    await websocket.accept()

    claims: Optional[dict[str, Any]] = None
    if settings.firebase_auth_required:
        claims = await _authenticate_ws(websocket, settings)
        if claims is None:
            await websocket.send_json({"type": "error", "code": "unauthorized", "message": "Authentication required."})
            await websocket.close(code=4401)
            return

    uid = str((claims or {}).get("sub") or "")
    locale = (websocket.query_params.get("locale") or "auto").strip()
    mode = "VERBATIM" if (websocket.query_params.get("mode") or "smart").strip().lower() == "verbatim" else "SMART"
    candidates = stt_pool.iter_candidates(settings, settings.gemini_stt_live_model_list())
    if not candidates:
        if store is not None:
            with contextlib.suppress(Exception):
                store.record_stt_event(
                    user_uid=uid,
                    model_used="android_fallback",
                    mode=mode.lower(),
                    locale=locale,
                    used_fallback=True,
                    ok=False,
                )
        await websocket.send_json({"type": "fallback", "reason": "no_healthy_stt_keys"})
        await websocket.close(code=1000)
        return

    from google import genai
    from google.genai import types

    t0 = time.perf_counter()
    used_model = ""
    transcript_buf = ""
    connected_ok = False
    last_reason = "stt_unavailable"

    for model, api_key in candidates:
        try:
            client = genai.Client(api_key=api_key, http_options={"api_version": "v1beta"})
            config = types.LiveConnectConfig(
                response_modalities=[types.Modality.TEXT],
                input_audio_transcription=types.AudioTranscriptionConfig(
                    mode=mode,
                    custom_vocabulary=list(NEPAL_LEGAL_CUSTOM_VOCABULARY),
                ),
            )
            async with client.aio.live.connect(model=model, config=config) as session:
                connected_ok = True
                used_model = model
                await websocket.send_json({"type": "ready", "model": model})
                stop_event = asyncio.Event()

                async def _pump_upstream() -> None:
                    nonlocal transcript_buf
                    try:
                        while not stop_event.is_set():
                            async for msg in session.receive():
                                sc = getattr(msg, "server_content", None)
                                if not sc:
                                    continue
                                interim = getattr(sc, "interim_input_transcription", None)
                                if interim and getattr(interim, "text", None):
                                    await websocket.send_json(
                                        {"type": "interim", "text": str(interim.text)}
                                    )
                                final_t = getattr(sc, "input_transcription", None)
                                if final_t is not None:
                                    transcript_buf = str(getattr(final_t, "text", None) or "")
                                    norm_out = transcript_buf
                                    det_lang = "NP" if locale == "ne-NP" else "EN"
                                    if transcript_buf.strip():
                                        try:
                                            n = normalize_dictation_transcript(transcript_buf, locale=locale)
                                            norm_out = n.normalized_text
                                            det_lang = n.detected_language
                                        except ValueError:
                                            pass
                                    await websocket.send_json(
                                        {
                                            "type": "final",
                                            "text": transcript_buf,
                                            "normalized_text": norm_out,
                                            "detected_language": det_lang,
                                            "model": model,
                                        }
                                    )
                                if getattr(sc, "generation_complete", False) or getattr(sc, "turn_complete", False):
                                    if stop_event.is_set():
                                        return
                            if stop_event.is_set():
                                return
                    except (WebSocketDisconnect, asyncio.CancelledError):
                        return
                    except Exception as exc:
                        logger.warning("Gemini live STT recv error (%s): %s", model, type(exc).__name__)

                recv_task = asyncio.create_task(_pump_upstream())
                try:
                    while True:
                        raw = await websocket.receive_text()
                        try:
                            payload = json.loads(raw)
                        except json.JSONDecodeError:
                            continue
                        kind = str(payload.get("type") or "").lower()
                        if kind == "audio":
                            b64 = payload.get("data") or ""
                            if not b64:
                                continue
                            pcm = base64.b64decode(b64)
                            await session.send_realtime_input(
                                audio=types.Blob(data=pcm, mime_type="audio/pcm;rate=16000")
                            )
                        elif kind == "end":
                            stop_event.set()
                            with contextlib.suppress(Exception):
                                await session.send_realtime_input(audio_stream_end=True)
                            with contextlib.suppress(asyncio.TimeoutError):
                                await asyncio.wait_for(recv_task, timeout=6.0)
                            break
                        elif kind == "cancel":
                            stop_event.set()
                            break
                except WebSocketDisconnect:
                    stop_event.set()
                finally:
                    recv_task.cancel()
                    with contextlib.suppress(asyncio.CancelledError, Exception):
                        await recv_task
            break
        except Exception as exc:
            last_reason = f"{model}:{type(exc).__name__}"
            stt_pool.mark_cooldown(model, api_key, exc)
            logger.warning("Gemini live STT failed for %s (%s); rotating.", model, type(exc).__name__)

    latency_ms = max(0, int(round((time.perf_counter() - t0) * 1000)))
    if not connected_ok:
        if store is not None:
            with contextlib.suppress(Exception):
                store.record_stt_event(
                    user_uid=uid,
                    model_used="android_fallback",
                    mode=mode.lower(),
                    locale=locale,
                    latency_ms=latency_ms,
                    used_fallback=True,
                    ok=False,
                )
        with contextlib.suppress(Exception):
            await websocket.send_json({"type": "fallback", "reason": last_reason})
            await websocket.close(code=1000)
        return

    if store is not None:
        with contextlib.suppress(Exception):
            store.record_stt_event(
                user_uid=uid,
                model_used=used_model,
                mode=mode.lower(),
                locale=locale,
                latency_ms=latency_ms,
                used_fallback=False,
                ok=True,
            )
    with contextlib.suppress(Exception):
        await websocket.close(code=1000)
