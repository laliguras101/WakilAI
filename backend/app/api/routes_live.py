"""Realtime Gemini Live voice relay (`/api/v1/live/ws`).

Bridges the Wakil Flutter app to Google's Gemini Live ``BidiGenerateContent``
WebSocket so the Gemini API key never leaves the backend.

Wire protocol (JSON text frames):

Client -> server
    {"type": "audio", "data": "<base64 PCM16 16 kHz mono>"}
    {"type": "text", "text": "..."}       # typed conversational turn
    {"type": "audioStreamEnd"}            # end of current mic utterance
    {"type": "close"}

Server -> client
    {"type": "ready", "model": "gemini-4-live"}
    {"type": "audio", "data": "<base64 PCM16 24 kHz mono>", "mimeType": "..."}
    {"type": "userTranscript", "text": "...", "finished": false}
    {"type": "assistantTranscript", "text": "...", "finished": false}
    {"type": "turnComplete"}
    {"type": "interrupted"}
    {"type": "error", "code": "...", "message": "..."}
"""

from __future__ import annotations

import asyncio
import json
import logging
from typing import Any, Optional

import websockets
from fastapi import APIRouter, Query, WebSocket, WebSocketDisconnect, status

from app.config import Settings, get_settings
from app.firebase_auth import verify_firebase_id_token
from app.llm.prompts import build_wakil_system_prompt
from app.llm.tools import ToolRunState, gemini_function_declarations

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/v1", tags=["Live Voice"])

GEMINI_LIVE_WS_URL = (
    "wss://generativelanguage.googleapis.com/ws/"
    "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
)

DEFAULT_GEMINI_LIVE_MODEL = "gemini-4-live"
DEFAULT_GEMINI_LIVE_VOICE = "Aoede"

# Appended to Wakil's identity system prompt for live spoken sessions.
LIVE_SYSTEM_INSTRUCTION = """VOICE SESSION (live spoken conversation):
- This is a live voice call: keep every answer short (2 to 4 sentences), natural, and direct, unless the user explicitly asks for a detailed explanation.
- Never use markdown, bullet lists, asterisks, tables, or read URLs aloud. Speak citations naturally (e.g. "under section 391 of the Muluki Civil Code").
- Still call `search_nepal_law` BEFORE stating any specific Nepalese legal rule, section number, deadline, or penalty, and call `search_web` for current events, recent amendments, or general web questions. After the tool returns, summarize the key point conversationally from the results.
- If the tool returns nothing relevant, say plainly that you could not verify it and give only safe general guidance or ask one short clarifying question.
- Briefly remind the user this is general legal information, not certified legal representation, whenever you advise on their own situation, and suggest consulting a licensed Nepalese advocate for court deadlines or representation.
- Never claim to be a lawyer or an officer of the court.
"""


def _system_instruction(language: str) -> str:
    lang = "NP" if (language or "").strip().upper() == "NP" else "EN"
    return build_wakil_system_prompt(
        lang,
        has_rag_tool=True,
        has_web_tool=True,
        web_mode="auto",
        extra_instruction=LIVE_SYSTEM_INSTRUCTION,
    )


def _to_live_schema(value: Any) -> Any:
    """Convert JSON Schema (lowercase types) to Gemini Live `Schema` proto JSON (UPPERCASE types)."""
    if isinstance(value, dict):
        converted: dict[str, Any] = {}
        for key, item in value.items():
            if key == "type" and isinstance(item, str):
                converted[key] = item.upper()
            else:
                converted[key] = _to_live_schema(item)
        return converted
    if isinstance(value, list):
        return [_to_live_schema(item) for item in value]
    return value


def _live_tool_declarations() -> list[dict[str, Any]]:
    declarations: list[dict[str, Any]] = []
    for decl in gemini_function_declarations(include_rag=True, include_web=True):
        entry = dict(decl)
        entry["parameters"] = _to_live_schema(decl.get("parameters") or {})
        declarations.append(entry)
    return declarations


def _build_setup_message(settings: Settings, language: str) -> dict[str, Any]:
    model = (settings.gemini_live_model or DEFAULT_GEMINI_LIVE_MODEL).strip()
    if not model.startswith("models/"):
        model = f"models/{model}"
    voice = (settings.gemini_live_voice or DEFAULT_GEMINI_LIVE_VOICE).strip()
    return {
        "setup": {
            "model": model,
            "generationConfig": {
                "responseModalities": ["AUDIO"],
                "speechConfig": {
                    "voiceConfig": {
                        "prebuiltVoiceConfig": {"voiceName": voice},
                    }
                },
            },
            "systemInstruction": {
                "parts": [{"text": _system_instruction(language)}],
            },
            "tools": [{"functionDeclarations": _live_tool_declarations()}],
            "inputAudioTranscription": {},
            "outputAudioTranscription": {},
        }
    }


async def _send_client(ws: WebSocket, payload: dict[str, Any]) -> None:
    try:
        await ws.send_text(json.dumps(payload, ensure_ascii=False))
    except Exception:  # pragma: no cover - client already gone
        pass


async def _relay_client_to_gemini(ws: WebSocket, upstream: Any) -> None:
    async for raw in ws.iter_text():
        try:
            message = json.loads(raw)
        except (TypeError, ValueError):
            await _send_client(
                ws, {"type": "error", "code": "bad_json", "message": "Invalid live message."}
            )
            continue
        if not isinstance(message, dict):
            continue
        kind = str(message.get("type") or "").strip().lower()
        if kind == "audio":
            data = message.get("data")
            if isinstance(data, str) and data:
                await upstream.send(
                    json.dumps(
                        {
                            "realtimeInput": {
                                "audio": {
                                    "data": data,
                                    "mimeType": "audio/pcm;rate=16000",
                                }
                            }
                        }
                    )
                )
        elif kind == "text":
            text = str(message.get("text") or "").strip()
            if text:
                await upstream.send(
                    json.dumps(
                        {
                            "clientContent": {
                                "turns": [{"role": "user", "parts": [{"text": text}]}],
                                "turnComplete": True,
                            }
                        }
                    )
                )
        elif kind == "audioStreamEnd":
            await upstream.send(json.dumps({"realtimeInput": {"audioStreamEnd": True}}))
        elif kind == "close":
            return


def _translate_server_message(payload: dict[str, Any], model_name: str) -> list[dict[str, Any]]:
    """Convert a Gemini Live server frame into zero or more client frames."""
    out: list[dict[str, Any]] = []
    if "setupComplete" in payload:
        out.append({"type": "ready", "model": model_name})
        return out

    server_content = payload.get("serverContent")
    if isinstance(server_content, dict):
        model_turn = server_content.get("modelTurn")
        if isinstance(model_turn, dict):
            for part in model_turn.get("parts") or []:
                if not isinstance(part, dict):
                    continue
                inline = part.get("inlineData") or part.get("inline_data")
                if isinstance(inline, dict) and inline.get("data"):
                    out.append(
                        {
                            "type": "audio",
                            "data": inline.get("data"),
                            "mimeType": inline.get("mimeType")
                            or inline.get("mime_type")
                            or "audio/pcm;rate=24000",
                        }
                    )
                elif isinstance(part.get("text"), str) and part["text"].strip():
                    out.append(
                        {
                            "type": "assistantText",
                            "text": part["text"],
                        }
                    )

        input_transcription = server_content.get("inputTranscription")
        if isinstance(input_transcription, dict):
            text = input_transcription.get("text")
            if isinstance(text, str) and text:
                out.append(
                    {
                        "type": "userTranscript",
                        "text": text,
                        "finished": bool(input_transcription.get("finished", False)),
                    }
                )

        output_transcription = server_content.get("outputTranscription")
        if isinstance(output_transcription, dict):
            text = output_transcription.get("text")
            if isinstance(text, str) and text:
                out.append(
                    {
                        "type": "assistantTranscript",
                        "text": text,
                        "finished": bool(output_transcription.get("finished", False)),
                    }
                )

        if server_content.get("interrupted"):
            out.append({"type": "interrupted"})
        if server_content.get("turnComplete"):
            out.append({"type": "turnComplete"})

    go_away = payload.get("goAway")
    if isinstance(go_away, dict):
        out.append({"type": "goAway"})

    if "error" in payload and isinstance(payload["error"], dict):
        err = payload["error"]
        out.append(
            {
                "type": "error",
                "code": str(err.get("status") or "gemini_live_error"),
                "message": str(err.get("message") or "Gemini Live error."),
            }
        )
    return out


async def _handle_live_tool_call(
    upstream: Any,
    tool_call: dict[str, Any],
    *,
    pipeline: Any,
    tool_state: ToolRunState,
) -> None:
    """Execute Gemini Live `toolCall` function calls via the pipeline and return `toolResponse`."""
    function_calls = tool_call.get("functionCalls") or tool_call.get("function_calls") or []
    if not isinstance(function_calls, list) or not function_calls:
        return

    responses: list[dict[str, Any]] = []
    for fc in function_calls:
        if not isinstance(fc, dict):
            continue
        call_id = str(fc.get("id") or "")
        name = str(fc.get("name") or "").strip()
        raw_args = fc.get("args")
        args = dict(raw_args) if isinstance(raw_args, dict) else {}
        result: dict[str, Any]
        if not name:
            result = {"error": "Missing function name."}
        elif pipeline is None:
            result = {"error": "Tools are unavailable right now."}
        else:
            try:
                result = await pipeline.run_agent_tool(
                    name,
                    args,
                    tool_state,
                    top_k=6,
                    web_max_results=4,
                    nepal_legal_web_only=False,
                    rag_enabled=True,
                    web_enabled=True,
                )
            except Exception as exc:  # pragma: no cover - defensive
                logger.warning("Live tool %s failed: %s", name, type(exc).__name__)
                result = {"error": f"Tool {name} failed."}
        if not isinstance(result, dict) or not result:
            result = {"result": result}
        entry: dict[str, Any] = {"name": name, "response": result}
        if call_id:
            entry["id"] = call_id
        responses.append(entry)

    if responses:
        await upstream.send(
            json.dumps({"toolResponse": {"functionResponses": responses}}, ensure_ascii=False)
        )


async def _relay_gemini_to_client(
    ws: WebSocket,
    upstream: Any,
    model_name: str,
    *,
    pipeline: Any = None,
    tool_state: Optional[ToolRunState] = None,
) -> None:
    state = tool_state or ToolRunState()
    async for raw in upstream:
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", "replace")
        try:
            payload = json.loads(raw)
        except (TypeError, ValueError):
            continue
        if not isinstance(payload, dict):
            continue
        tool_call = payload.get("toolCall")
        if isinstance(tool_call, dict):
            await _handle_live_tool_call(
                upstream,
                tool_call,
                pipeline=pipeline,
                tool_state=state,
            )
            continue
        for frame in _translate_server_message(payload, model_name):
            await _send_client(ws, frame)


async def _authorize_ws(ws: WebSocket, settings: Settings) -> bool:
    """Verify Firebase ID token only when `FIREBASE_AUTH_REQUIRED=true`."""
    if not settings.firebase_auth_required:
        return True
    project_id = (settings.firebase_project_id or "").strip()
    token = (ws.query_params.get("token") or "").strip()
    if not project_id or not token:
        return False
    try:
        await asyncio.to_thread(verify_firebase_id_token, token, project_id)
        return True
    except Exception:
        return False


@router.get("/live/config")
async def live_config() -> dict[str, Any]:
    """Report whether the Gemini Live voice relay is configured."""
    settings = get_settings()
    return {
        "enabled": bool(settings.gemini_api_key),
        "model": settings.gemini_live_model or DEFAULT_GEMINI_LIVE_MODEL,
        "voice": settings.gemini_live_voice or DEFAULT_GEMINI_LIVE_VOICE,
        "inputSampleRate": 16000,
        "outputSampleRate": 24000,
    }


@router.websocket("/live/ws")
async def live_voice_ws(
    ws: WebSocket,
    language: str = Query(default="EN"),
) -> None:
    """Bridge a client audio session to Gemini Live BidiGenerateContent."""
    settings = get_settings()
    if not await _authorize_ws(ws, settings):
        await ws.close(code=status.WS_1008_POLICY_VIOLATION)
        return
    if not settings.gemini_api_key:
        await ws.accept()
        await _send_client(
            ws,
            {
                "type": "error",
                "code": "missing_api_key",
                "message": "Gemini Live is not configured on the backend.",
            },
        )
        await ws.close(code=status.WS_1011_INTERNAL_ERROR)
        return

    await ws.accept()
    model_name = (settings.gemini_live_model or DEFAULT_GEMINI_LIVE_MODEL).strip()
    upstream_url = f"{GEMINI_LIVE_WS_URL}?key={settings.gemini_api_key}"

    try:
        upstream = await websockets.connect(
            upstream_url,
            open_timeout=15,
            close_timeout=3,
            ping_interval=20,
            ping_timeout=20,
            max_size=None,
        )
    except Exception as exc:
        logger.warning("Gemini Live connect failed: %s", exc)
        await _send_client(
            ws,
            {
                "type": "error",
                "code": "upstream_unavailable",
                "message": "Could not reach Gemini Live right now. Please try again.",
            },
        )
        await ws.close(code=status.WS_1011_INTERNAL_ERROR)
        return

    app_state = getattr(getattr(ws, "app", None), "state", None)
    pipeline = getattr(app_state, "pipeline", None)
    tool_state = ToolRunState()

    try:
        await upstream.send(json.dumps(_build_setup_message(settings, language)))
        client_task = asyncio.create_task(
            _relay_client_to_gemini(ws, upstream), name="live-client-relay"
        )
        gemini_task = asyncio.create_task(
            _relay_gemini_to_client(
                ws,
                upstream,
                model_name,
                pipeline=pipeline,
                tool_state=tool_state,
            ),
            name="live-gemini-relay",
        )
        done, pending = await asyncio.wait(
            {client_task, gemini_task}, return_when=asyncio.FIRST_COMPLETED
        )
        for task in pending:
            task.cancel()
        for task in pending:
            try:
                await task
            except (asyncio.CancelledError, Exception):
                pass
        for task in done:
            exc = task.exception()
            if exc and not isinstance(exc, (WebSocketDisconnect, websockets.ConnectionClosed)):
                logger.info("Gemini Live relay ended: %s", exc)
    except WebSocketDisconnect:
        pass
    except Exception as exc:  # pragma: no cover - defensive
        logger.warning("Gemini Live session error: %s", exc)
    finally:
        try:
            await upstream.close()
        except Exception:
            pass
        try:
            await ws.close()
        except Exception:
            pass
