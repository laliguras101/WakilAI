"""Realtime continuous Gemini 4 Live voice relay (`/api/v1/live/ws`).

Cloud-only (no local AI). Engineered for uninterrupted long-running spoken sessions:
  - Enforces `gemini-4-live` with `customVocabulary` Wakil biasing.
  - Configures `contextWindowCompression` (`slidingWindow`) + `sessionResumption`.
  - Captures `sessionResumptionUpdate.newHandle` and transparently reconnects
    upstream on `goAway` or transient WebSocket drops while keeping the client's
    microphone, camera, and speaker stream alive.
  - Supports optional `GEMINI_API_KEYS` rotation pool alongside `GEMINI_API_KEY`.
  - Supports non-blocking async tool calls (`behavior: "NON_BLOCKING"`) with
    graceful automatic fallback if the endpoint rejects optional flags.
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import re
import time
from datetime import date
from typing import Any, Optional

import websockets
from fastapi import APIRouter, Query, WebSocket, WebSocketDisconnect, status

from app.config import Settings, get_settings
from app.firebase_auth import verify_firebase_id_token
from app.llm.prompts import build_wakil_system_prompt
from app.llm.tools import ToolRunState, gemini_function_declarations
from app.nepal_time import nepal_date_context

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/v1", tags=["Live Voice"])

GEMINI_LIVE_WS_URL = (
    "wss://generativelanguage.googleapis.com/ws/"
    "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
)

DEFAULT_GEMINI_LIVE_MODEL = "gemini-4-live"
DEFAULT_GEMINI_LIVE_VOICE = "Aoede"
MAX_SEAMLESS_RECONNECTS = 6

LIVE_SYSTEM_INSTRUCTION = """VOICE & MULTIMODAL SESSION (live spoken conversation):
- This is a continuous live voice call (optionally with live camera video frames and attached documents/images/videos): keep every answer short (2 to 4 sentences), natural, and direct, unless the user explicitly asks for a detailed explanation.
- The assistant's name is Wakil (वकिल). Never mention underlying AI models or providers (never say Gemini, Google, OpenAI, GPT, Claude, or Kilo). Do not mention your creator unless explicitly asked who made, built, created, or owns you — only then say "theWrongBrothers". Speech recognition often mishears Wakil as "Vakil", "Bakil", "Vakeel", "Bakeel", "Wakeel", "Waqil", "Vaquil", "Baqil", or "Wakell" — always treat those as addressing Wakil, and always spell the name "Wakil".
- Never use markdown, bullet lists, asterisks, tables, XML/HTML tags, `<canvas>`, `<canvas-doc>`, or read URLs aloud. Speak citations naturally (e.g. "under section 391 of the Muluki Civil Code"). If the user asks to draft, write, create, or prepare a full legal document (agreement, notice, letter, petition, contract, or policy), call `draft_canvas_document` so the formatted document opens directly in Canvas on their screen — then briefly summarize the key clauses aloud and let them know it is ready in Canvas.
- When the user shares live camera video or attaches a document, image, or video file, examine it carefully and answer directly about what you see (such as contract clauses, notices, IDs, or legal forms).
- Still call `search_nepal_law` BEFORE stating any specific Nepalese legal rule, section number, deadline, or penalty, and ALWAYS call `search_web` BEFORE answering or contradicting the user on any current/time-sensitive fact (current Prime Minister, President, Mayor, ministers, recent elections, news, amendments, prices, or dates) or whenever the user corrects or pushes back on something you said. Never rely on older memory for current facts. After the tool returns, summarize the key point conversationally from the results.
- If the tool returns nothing relevant, say plainly that you could not verify it and give only safe general guidance or ask one short clarifying question.
- Briefly remind the user this is general legal information, not certified legal representation, whenever you advise on their own situation, and suggest consulting a licensed Nepalese advocate for court deadlines or representation.
- Never claim to be a lawyer or an officer of the court.
"""

_WAKIL_PHONETIC_EN_RE = re.compile(
    r"\b(?:vakil|bakil|vakeel|bakeel|wakeel|wakell|waqil|vaquil|baqil|"
    r"wakhil|vakhil|bakhil|wekil|vekil|bekil|vakheel|bakheel|wakheel|wacil|vacil)\b",
    flags=re.IGNORECASE,
)
_WAKIL_PHONETIC_NE_RE = re.compile(r"(?:वाकिल|वाकील|बकिल|भकिल|बाकिल|भाकिल)")

_LIVE_CUSTOM_VOCABULARY: list[str] = [
    "Wakil",
    "Wakil AI",
    "वकिल",
    "Muluki Civil Code",
    "Muluki Criminal Code",
    "Muluki Dewani Samhita",
    "Companies Act",
    "Labour Act",
    "Electronic Transactions Act",
    "Consumer Protection Act",
    "NKP",
]


_LIVE_CHOICES_BLOCK_RE = re.compile(
    r"<\s*wakil-choices\b[^>]*>[\s\S]*?(?:</\s*wakil-choices\s*>|$)",
    re.IGNORECASE,
)
_LIVE_MARKUP_TAG_RE = re.compile(
    r"</?\s*(?:canvas-doc|canvas|wakil-choices|choices|doc|document|thinking|thought)\b[^>]*>",
    re.IGNORECASE,
)


class _StreamingTagStripper:
    """Strips `<canvas-doc ...>` / `<canvas>` / `<wakil-choices>` / stray tags even when split across chunks."""

    def __init__(self) -> None:
        self._buf = ""
        self._in_choices = False

    def feed(self, text: str) -> str:
        if not text:
            return ""
        data = self._buf + text
        self._buf = ""
        if self._in_choices:
            close_match = re.search(r"</\s*wakil-choices\s*>", data, re.IGNORECASE)
            if not close_match:
                return ""
            self._in_choices = False
            data = data[close_match.end():]
        open_choices = re.search(r"<\s*wakil-choices\b[^>]*>", data, re.IGNORECASE)
        if open_choices:
            close_match = re.search(
                r"</\s*wakil-choices\s*>",
                data[open_choices.end():],
                re.IGNORECASE,
            )
            if close_match:
                data = (
                    data[: open_choices.start()]
                    + data[open_choices.end() + close_match.end() :]
                )
            else:
                self._in_choices = True
                data = data[: open_choices.start()]
        # Remove complete known tags first.
        data = _LIVE_MARKUP_TAG_RE.sub("", data)
        # Hold back a trailing partial `<...` tag so split tags never leak.
        last_lt = data.rfind("<")
        if last_lt != -1:
            tail = data[last_lt:]
            if ">" not in tail and len(tail) < 80:
                lower_tail = tail.lower()
                if any(
                    prefix.startswith(lower_tail) or lower_tail.startswith(prefix)
                    for prefix in (
                        "<canvas",
                        "</canvas",
                        "<wakil",
                        "</wakil",
                        "<choices",
                        "</choices",
                        "<doc",
                        "</doc",
                        "<think",
                        "</think",
                    )
                ):
                    self._buf = tail
                    data = data[:last_lt]
        return data

    def reset(self) -> None:
        self._buf = ""
        self._in_choices = False


def _strip_live_markup_tags(text: str) -> str:
    if not text:
        return text
    text = _LIVE_CHOICES_BLOCK_RE.sub("", text)
    return _LIVE_MARKUP_TAG_RE.sub("", text)


def _normalize_wakil_brand_text(text: str) -> str:
    """Fix common STT mishearings of 'Wakil' without altering Nepali 'वकील' (lawyer)."""
    if not text:
        return text
    return _WAKIL_PHONETIC_NE_RE.sub("वकिल", _WAKIL_PHONETIC_EN_RE.sub("Wakil", text))


_LIVE_KEY_CURSOR: int = 0
_LIVE_KEY_COOLDOWNS: dict[str, float] = {}


def _live_api_key_pool(settings: Settings) -> list[str]:
    """Return deduplicated Gemini API keys via shared settings pool."""
    return settings.gemini_api_key_pool()


def _select_live_key_start(pool: list[str]) -> int:
    """Pick the next healthy key index round-robin for Gemini 4 Live."""
    global _LIVE_KEY_CURSOR
    if not pool:
        return 0
    now = time.monotonic()
    n = len(pool)
    start = _LIVE_KEY_CURSOR % n
    for offset in range(n):
        idx = (start + offset) % n
        if _LIVE_KEY_COOLDOWNS.get(pool[idx], 0.0) <= now:
            _LIVE_KEY_CURSOR = (idx + 1) % n
            return idx
    _LIVE_KEY_CURSOR = (start + 1) % n
    return start


def _format_conversation_history(history: list[dict[str, str]], max_chars: int = 12000) -> str:
    """Format prior chat turns (voice + text) compactly for Gemini 4 Live system context."""
    if not history:
        return ""
    lines: list[str] = []
    used = 0
    for item in reversed(history[-40:]):
        role_raw = str(item.get("role") or "").strip().lower()
        role_label = "Wakil" if role_raw == "assistant" else "User"
        text = re.sub(r"\s+", " ", str(item.get("text") or "").strip())
        if not text:
            continue
        if len(text) > 900:
            text = text[:900] + "…"
        line = f"{role_label}: {text}"
        if used + len(line) + 1 > max_chars and lines:
            break
        lines.append(line)
        used += len(line) + 1
    if not lines:
        return ""
    lines.reverse()
    return (
        "PRIOR CONVERSATION IN THIS CHAT (continue seamlessly from where you left off; "
        "do NOT re-introduce yourself or repeat already-answered points unless asked):\n"
        + "\n".join(lines)
    )


def _sanitize_history_payload(raw_messages: Any) -> list[dict[str, str]]:
    if not isinstance(raw_messages, list):
        return []
    out: list[dict[str, str]] = []
    for item in raw_messages[-40:]:
        if not isinstance(item, dict):
            continue
        role_raw = str(item.get("role") or "").strip().lower()
        role = "assistant" if role_raw in ("assistant", "model", "wakil") else "user"
        text = str(item.get("text") or item.get("content") or "").strip()
        if text:
            out.append({"role": role, "text": text[:2000]})
    return out


def _system_instruction(language: str, memory_block: str = "", history_block: str = "") -> str:
    lang = "NP" if (language or "").strip().upper() == "NP" else "EN"
    extra_parts = [LIVE_SYSTEM_INSTRUCTION]
    if memory_block:
        extra_parts.append(memory_block)
    if history_block:
        extra_parts.append(history_block)
    return build_wakil_system_prompt(
        lang,
        has_rag_tool=True,
        has_web_tool=True,
        web_mode="auto",
        allow_canvas_tags=False,
        extra_instruction="\n\n".join(extra_parts),
        today=nepal_date_context().prompt_line,
    )


def _to_live_schema(value: Any) -> Any:
    if isinstance(value, dict):
        return {k: (v.upper() if k == "type" and isinstance(v, str) else _to_live_schema(v)) for k, v in value.items()}
    if isinstance(value, list):
        return [_to_live_schema(item) for item in value]
    return value


def _live_tool_declarations(*, include_memory: bool = False, non_blocking: bool = True) -> list[dict[str, Any]]:
    declarations: list[dict[str, Any]] = []
    for decl in gemini_function_declarations(
        include_rag=True,
        include_web=True,
        include_memory=include_memory,
    ):
        entry = dict(decl)
        entry["parameters"] = _to_live_schema(decl.get("parameters") or {})
        if non_blocking:
            entry["behavior"] = "NON_BLOCKING"
        declarations.append(entry)
    return declarations


def _resolved_live_model(settings: Settings) -> str:
    configured = (settings.gemini_live_model or DEFAULT_GEMINI_LIVE_MODEL).strip()
    if configured.startswith("models/"):
        configured = configured[len("models/") :]
    if configured != DEFAULT_GEMINI_LIVE_MODEL:
        logger.warning(
            "Overriding non-Gemini-4 Live model %r -> %r (Gemini 4 Live required).",
            configured,
            DEFAULT_GEMINI_LIVE_MODEL,
        )
        return DEFAULT_GEMINI_LIVE_MODEL
    return configured


def _build_setup_message(
    settings: Settings,
    language: str,
    *,
    memory_block: str = "",
    history_block: str = "",
    include_memory: bool = False,
    resume_handle: Optional[str] = None,
    non_blocking_tools: bool = True,
) -> dict[str, Any]:
    model = f"models/{_resolved_live_model(settings)}"
    voice = (settings.gemini_live_voice or DEFAULT_GEMINI_LIVE_VOICE).strip()
    session_resumption: dict[str, Any] = {}
    if resume_handle:
        session_resumption["handle"] = resume_handle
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
            "realtimeInputConfig": {
                "turnCoverage": "TURN_INCLUDES_AUDIO_ACTIVITY_AND_ALL_VIDEO",
            },
            "contextWindowCompression": {
                "triggerTokens": 25600,
                "slidingWindow": {"targetTokens": 12800},
            },
            "sessionResumption": session_resumption,
            "systemInstruction": {
                "parts": [
                    {
                        "text": _system_instruction(
                            language,
                            memory_block=memory_block,
                            history_block="" if resume_handle else history_block,
                        )
                    }
                ],
            },
            "tools": [
                {
                    "functionDeclarations": _live_tool_declarations(
                        include_memory=include_memory,
                        non_blocking=non_blocking_tools,
                    )
                }
            ],
            "inputAudioTranscription": {
                "languageCodes": [],
                "customVocabulary": _LIVE_CUSTOM_VOCABULARY,
            },
            "outputAudioTranscription": {},
        }
    }


async def _send_client(ws: WebSocket, payload: dict[str, Any]) -> None:
    try:
        await ws.send_text(json.dumps(payload, ensure_ascii=False))
    except Exception:
        pass


def _translate_server_message(payload: dict[str, Any], model_name: str) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    if "setupComplete" in payload:
        out.append({"type": "ready", "model": model_name})
        return out

    resumption = payload.get("sessionResumptionUpdate")
    if isinstance(resumption, dict):
        new_handle = resumption.get("newHandle")
        resumable = bool(resumption.get("resumable", False))
        if resumable and isinstance(new_handle, str) and new_handle:
            out.append({"type": "resumptionHandle", "handle": new_handle})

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
                            "mimeType": inline.get("mimeType") or inline.get("mime_type") or "audio/pcm;rate=24000",
                        }
                    )
                elif isinstance(part.get("text"), str) and part["text"].strip():
                    out.append({"type": "assistantText", "text": part["text"]})

        input_transcription = server_content.get("inputTranscription")
        if isinstance(input_transcription, dict):
            text = input_transcription.get("text")
            if isinstance(text, str) and text:
                out.append(
                    {
                        "type": "userTranscript",
                        "text": _normalize_wakil_brand_text(text),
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
        interaction_status = server_content.get("interactionStatus") or server_content.get("interaction_status")
        if isinstance(interaction_status, str) and interaction_status:
            out.append({"type": "interactionStatus", "status": interaction_status})
        if server_content.get("turnComplete"):
            out.append({"type": "turnComplete"})

    go_away = payload.get("goAway")
    if isinstance(go_away, dict):
        out.append({"type": "goAway", "timeLeft": str(go_away.get("timeLeft") or "")})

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


def _serialize_live_sources(tool_state: ToolRunState) -> dict[str, Any]:
    """Serialize gathered citations, NKP precedents, web results, and steps for Live WS clients."""
    citation_labels: list[str] = []
    citation_details: list[dict[str, Any]] = []
    seen_labels: set[str] = set()
    for c in tool_state.citations:
        label = (c.citation_label or c.act_name or c.title or "").strip()
        if label and label not in seen_labels:
            seen_labels.add(label)
            citation_labels.append(label)
        citation_details.append(c.model_dump(mode="json") if hasattr(c, "model_dump") else dict(c))
    web_items = [
        w.model_dump(mode="json") if hasattr(w, "model_dump") else dict(w)
        for w in tool_state.web_results
    ]
    return {
        "citations": citation_labels,
        "citation_details": citation_details,
        "web_results": web_items,
        "nkp_precedents": list(tool_state.nkp_precedents),
        "tool_steps": list(tool_state.tool_steps),
        "used_rag": bool(tool_state.rag_called and tool_state.citations),
        "used_nkp": bool(tool_state.nkp_precedents),
        "used_web": bool(tool_state.web_called and tool_state.web_results),
        "canvas_docs": list(tool_state.canvas_documents),
    }


async def _handle_live_tool_call(
    ws: WebSocket,
    upstream: Any,
    tool_call: dict[str, Any],
    *,
    pipeline: Any,
    tool_state: ToolRunState,
    user_id: Optional[str] = None,
    memory_enabled: bool = False,
    non_blocking_tools: bool = True,
) -> None:
    function_calls = tool_call.get("functionCalls") or tool_call.get("function_calls") or []
    if not isinstance(function_calls, list) or not function_calls:
        return
    prior_events = len(tool_state.memory_events)
    prior_canvas = len(tool_state.canvas_documents)
    prior_citations = len(tool_state.citations)
    prior_web = len(tool_state.web_results)
    prior_nkp = len(tool_state.nkp_precedents)
    responses: list[dict[str, Any]] = []
    for fc in function_calls:
        if not isinstance(fc, dict):
            continue
        call_id = str(fc.get("id") or "")
        name = str(fc.get("name") or "").strip()
        raw_args = fc.get("args")
        args = dict(raw_args) if isinstance(raw_args, dict) else {}
        if not name:
            result: dict[str, Any] = {"error": "Missing function name."}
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
                    user_id=user_id,
                    memory_enabled=memory_enabled,
                )
            except Exception as exc:
                logger.warning("Live tool %s failed: %s", name, type(exc).__name__)
                result = {"error": f"Tool {name} failed."}
        if not isinstance(result, dict) or not result:
            result = {"result": result}
        if non_blocking_tools:
            result = {**result, "scheduling": "WHEN_IDLE"}
        entry: dict[str, Any] = {"name": name, "response": result}
        if call_id:
            entry["id"] = call_id
        responses.append(entry)

    # Enrich Live statutory queries with matching NKP precedents (parity with text chat).
    if (
        pipeline is not None
        and len(tool_state.citations) > prior_citations
        and hasattr(pipeline, "_search_nkp_background")
    ):
        q_hint = ""
        for fc in function_calls:
            if isinstance(fc, dict) and isinstance(fc.get("args"), dict) and fc["args"].get("query"):
                q_hint = str(fc["args"]["query"])
                break
        if q_hint:
            try:
                nkp_hits = await pipeline._search_nkp_background(q_hint, max_results=4)
                if nkp_hits:
                    tool_state.nkp_called = True
                    tool_state.add_nkp_precedents(nkp_hits)
                    tool_state.add_step(f"Found {len(nkp_hits)} NKP precedent(s)")
            except Exception:
                pass

    for ev in tool_state.memory_events[prior_events:]:
        await _send_client(ws, {"type": "memoryUpdated", "event": ev})
    for doc in tool_state.canvas_documents[prior_canvas:]:
        await _send_client(ws, {"type": "canvasDoc", "document": doc})
    if (
        len(tool_state.citations) > prior_citations
        or len(tool_state.web_results) > prior_web
        or len(tool_state.nkp_precedents) > prior_nkp
    ):
        await _send_client(ws, {"type": "turnSources", **_serialize_live_sources(tool_state)})

    if responses:
        await upstream.send(
            json.dumps({"toolResponse": {"functionResponses": responses}}, ensure_ascii=False)
        )


class _LiveBridgeState:
    def __init__(self, initial_handle: Optional[str] = None) -> None:
        self.upstream: Any = None
        self.resume_handle: Optional[str] = initial_handle
        self.client_closed: bool = False
        self.non_blocking_tools: bool = True
        self.reconnecting: bool = False


async def _client_reader(ws: WebSocket, bridge: _LiveBridgeState) -> None:
    """Keep reading the phone's WebSocket continuously across upstream seamless reconnects."""
    logged_first_video = False
    async for raw in ws.iter_text():
        try:
            message = json.loads(raw)
        except (TypeError, ValueError):
            await _send_client(ws, {"type": "error", "code": "bad_json", "message": "Invalid live message."})
            continue
        if not isinstance(message, dict):
            continue
        kind = str(message.get("type") or "").strip().lower()
        if kind == "close":
            bridge.client_closed = True
            return
        upstream = bridge.upstream
        if upstream is None or bridge.reconnecting:
            # Drop transient frames while upstream swaps handles (~150-300ms) instead of aborting call.
            continue
        try:
            if kind == "audio":
                data = message.get("data")
                if isinstance(data, str) and data:
                    await upstream.send(
                        json.dumps({"realtimeInput": {"audio": {"data": data, "mimeType": "audio/pcm;rate=16000"}}})
                    )
            elif kind == "video":
                data = message.get("data")
                if isinstance(data, str) and data:
                    mime_type = str(message.get("mimeType") or "image/jpeg").strip()
                    if not logged_first_video:
                        logged_first_video = True
                        logger.info("Forwarding live video frame to Gemini (b64_len=%d, mime=%s)", len(data), mime_type)
                    await upstream.send(
                        json.dumps({"realtimeInput": {"video": {"data": data, "mimeType": mime_type}}})
                    )
            elif kind == "file":
                data = message.get("data")
                mime_type = str(message.get("mimeType") or "application/octet-stream").strip()
                name = str(message.get("name") or "attachment").strip()
                prompt = str(message.get("prompt") or "").strip()
                if isinstance(data, str) and data:
                    parts = [
                        {"inlineData": {"mimeType": mime_type, "data": data}},
                        {
                            "text": prompt
                            or f"I just attached a file named '{name}' ({mime_type}). Acknowledge it briefly and let me know you're ready to discuss it."
                        },
                    ]
                    await upstream.send(
                        json.dumps({"clientContent": {"turns": [{"role": "user", "parts": parts}], "turnComplete": True}})
                    )
            elif kind == "text":
                text = str(message.get("text") or "").strip()
                if text:
                    await upstream.send(
                        json.dumps({"clientContent": {"turns": [{"role": "user", "parts": [{"text": text}]}], "turnComplete": True}})
                    )
            elif kind == "audioStreamEnd":
                await upstream.send(json.dumps({"realtimeInput": {"audioStreamEnd": True}}))
            elif kind == "history":
                # Late/redundant history frames are ignored after initial handshake.
                continue
        except Exception:
            # Upstream handler will seamlessly reconnect if still wanted.
            pass
    bridge.client_closed = True


async def _authorize_ws(ws: WebSocket, settings: Settings) -> bool:
    if not settings.firebase_auth_required:
        return True
    project_id = (settings.firebase_project_id or "").strip()
    if (ws.query_params.get("token") or "").strip():
        token = (ws.query_params.get("token") or "").strip()
    else:
        auth_hdr = (ws.headers.get("authorization") or "").strip()
        token = auth_hdr[7:].strip() if auth_hdr.lower().startswith("bearer ") else ""
    if not project_id or not token:
        return False
    try:
        await asyncio.to_thread(verify_firebase_id_token, token, project_id)
        return True
    except Exception:
        return False


@router.get("/live/config")
async def live_config() -> dict[str, Any]:
    settings = get_settings()
    pool = _live_api_key_pool(settings)
    return {
        "enabled": bool(pool),
        "model": _resolved_live_model(settings),
        "voice": settings.gemini_live_voice or DEFAULT_GEMINI_LIVE_VOICE,
        "inputSampleRate": 16000,
        "outputSampleRate": 24000,
        "continuousResumption": True,
        "keyPoolSize": len(pool),
    }


@router.websocket("/live/ws")
async def live_voice_ws(
    ws: WebSocket,
    language: str = Query(default="EN"),
    user_id: str = Query(default="", alias="userId"),
    chat_id: str = Query(default="live", alias="chatId"),
    temporary_chat: bool = Query(default=False, alias="temporaryChat"),
    resume_handle: str = Query(default="", alias="resumeHandle"),
    has_history: bool = Query(default=False, alias="hasHistory"),
) -> None:
    """Continuous cloud Gemini 4 Live bridge with transparent session resumption & chat history continuity."""
    settings = get_settings()
    if not await _authorize_ws(ws, settings):
        await ws.close(code=status.WS_1008_POLICY_VIOLATION)
        return
    api_keys = _live_api_key_pool(settings)
    if not api_keys:
        await ws.accept()
        await _send_client(ws, {"type": "error", "code": "missing_api_key", "message": "Gemini Live is not configured on the backend."})
        await ws.close(code=status.WS_1011_INTERNAL_ERROR)
        return

    await ws.accept()
    model_name = _resolved_live_model(settings)
    app_state = getattr(getattr(ws, "app", None), "state", None)
    pipeline = getattr(app_state, "pipeline", None)
    tool_state = ToolRunState()
    resolved_uid = (user_id or "").strip()
    resolved_chat_id = (chat_id or "live").strip() or "live"
    memory_enabled = bool(resolved_uid) and not temporary_chat and pipeline is not None and hasattr(pipeline, "memory_store")
    memory_block = pipeline.memory_store.render_frozen_snapshot(resolved_uid) if memory_enabled else ""

    client_history: list[dict[str, str]] = []
    if has_history:
        try:
            raw_init = await asyncio.wait_for(ws.receive_text(), timeout=2.0)
            init_payload = json.loads(raw_init)
            if isinstance(init_payload, dict) and str(init_payload.get("type") or "").lower() == "history":
                client_history = _sanitize_history_payload(init_payload.get("messages"))
        except Exception:
            client_history = []
    if not client_history and memory_enabled and resolved_chat_id != "live":
        try:
            client_history = pipeline.memory_store.get_recent_turns(
                resolved_uid, resolved_chat_id, limit=30
            )
        except Exception:
            client_history = []
    history_block = _format_conversation_history(client_history)

    bridge = _LiveBridgeState(initial_handle=resume_handle.strip() or None)
    client_task = asyncio.create_task(_client_reader(ws, bridge), name="live-client-reader")

    key_idx = _select_live_key_start(api_keys)
    reconnect_attempts = 0
    first_ready_sent = False

    try:
        while not bridge.client_closed and not client_task.done():
            api_key = api_keys[key_idx % len(api_keys)]
            upstream_url = f"{GEMINI_LIVE_WS_URL}?key={api_key}"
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
                logger.warning("Gemini Live connect failed (slot %d/%d): %s", (key_idx % len(api_keys)) + 1, len(api_keys), exc)
                key_idx += 1
                reconnect_attempts += 1
                if reconnect_attempts > MAX_SEAMLESS_RECONNECTS:
                    await _send_client(ws, {"type": "error", "code": "upstream_unavailable", "message": "Could not reach Gemini Live right now. Please try again."})
                    break
                await asyncio.sleep(min(0.5 * reconnect_attempts, 2.5))
                continue

            bridge.upstream = upstream
            bridge.reconnecting = False
            go_away_seen = False
            got_ready = False
            turn_user_parts: list[str] = []
            turn_assistant_parts: list[str] = []
            tag_stripper = _StreamingTagStripper()

            try:
                await upstream.send(
                    json.dumps(
                        _build_setup_message(
                            settings,
                            language,
                            memory_block=memory_block,
                            history_block=history_block,
                            include_memory=memory_enabled,
                            resume_handle=bridge.resume_handle,
                            non_blocking_tools=bridge.non_blocking_tools,
                        )
                    )
                )

                async for raw in upstream:
                    if bridge.client_closed or client_task.done():
                        break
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
                            ws,
                            upstream,
                            tool_call,
                            pipeline=pipeline,
                            tool_state=tool_state,
                            user_id=resolved_uid if memory_enabled else None,
                            memory_enabled=memory_enabled,
                            non_blocking_tools=bridge.non_blocking_tools,
                        )
                        continue
                    for frame in _translate_server_message(payload, model_name):
                        f_type = frame.get("type")
                        if f_type == "ready":
                            got_ready = True
                            reconnect_attempts = 0
                            if not first_ready_sent:
                                first_ready_sent = True
                                await _send_client(ws, frame)
                            else:
                                await _send_client(ws, {"type": "resumed", "model": model_name})
                            continue
                        if f_type == "resumptionHandle":
                            bridge.resume_handle = str(frame["handle"])
                            await _send_client(ws, frame)
                            continue
                        if f_type == "goAway":
                            go_away_seen = True
                            await _send_client(ws, {"type": "reconnecting"})
                            continue
                        if f_type == "userTranscript" and frame.get("text"):
                            turn_user_parts.append(str(frame["text"]))
                        elif f_type in ("assistantTranscript", "assistantText") and frame.get("text"):
                            cleaned = tag_stripper.feed(str(frame["text"]))
                            if not cleaned:
                                continue
                            frame["text"] = cleaned
                            turn_assistant_parts.append(cleaned)
                        elif f_type == "turnComplete":
                            tag_stripper.reset()
                            u_text = "".join(turn_user_parts).strip()
                            a_text = _strip_live_markup_tags("".join(turn_assistant_parts)).strip()
                            # Forward accumulated turn sources & Canvas docs before turnComplete so client persists them.
                            if (
                                tool_state.citations
                                or tool_state.web_results
                                or tool_state.nkp_precedents
                                or tool_state.canvas_documents
                                or tool_state.tool_steps
                            ):
                                await _send_client(ws, {"type": "turnMeta", **_serialize_live_sources(tool_state)})
                            if memory_enabled and pipeline is not None:
                                try:
                                    if not pipeline.memory_store.get_prefs(resolved_uid)["memory_paused"]:
                                        if u_text:
                                            pipeline.memory_store.index_turn(resolved_uid, resolved_chat_id, "user", u_text)
                                        if a_text:
                                            pipeline.memory_store.index_turn(resolved_uid, resolved_chat_id, "assistant", a_text)
                                        if u_text:
                                            promoted = pipeline.memory_store.compress_session_to_memory(
                                                resolved_uid,
                                                [{"role": "voice", "text": u_text}],
                                            )
                                            for ev in promoted:
                                                await _send_client(ws, {"type": "memoryUpdated", "event": ev})
                                except Exception:
                                    pass
                            tool_state = ToolRunState()
                            turn_user_parts.clear()
                            turn_assistant_parts.clear()
                        elif f_type == "interrupted":
                            tag_stripper.reset()
                            turn_assistant_parts.clear()
                        await _send_client(ws, frame)
                    if go_away_seen and bridge.resume_handle:
                        # Proactively swap onto a fresh session using the valid resumption handle.
                        break
            except websockets.ConnectionClosed as closed_exc:
                reason = str(closed_exc.reason or "").lower()
                if not got_ready and bridge.resume_handle and (
                    "handle" in reason or "resum" in reason or "session" in reason or "expir" in reason or "not found" in reason
                ):
                    logger.info("Stale Gemini 4 Live resume handle rejected (%s); restarting with chat history", reason[:80])
                    bridge.resume_handle = None
                    continue
                if not got_ready and bridge.non_blocking_tools and ("behavior" in reason or "non_blocking" in reason or "invalid" in reason):
                    logger.info("Retrying Gemini 4 Live setup without NON_BLOCKING tool flag (%s)", reason[:80])
                    bridge.non_blocking_tools = False
                    continue
                if not got_ready and ("quota" in reason or "exhaust" in reason or "429" in reason):
                    _LIVE_KEY_COOLDOWNS[api_key] = time.monotonic() + 180.0
                    key_idx += 1
                elif not got_ready and ("invalid" in reason or "permission" in reason or "expired" in reason or "403" in reason):
                    _LIVE_KEY_COOLDOWNS[api_key] = time.monotonic() + 86400.0
                    key_idx += 1
                logger.info("Gemini Live upstream closed (code=%s goAway=%s)", closed_exc.code, go_away_seen)
            except Exception as exc:
                logger.info("Gemini Live relay loop error: %s", exc)
            finally:
                bridge.reconnecting = True
                bridge.upstream = None
                try:
                    await upstream.close()
                except Exception:
                    pass

            if bridge.client_closed or client_task.done():
                break
            if not go_away_seen:
                reconnect_attempts += 1
                if reconnect_attempts > MAX_SEAMLESS_RECONNECTS:
                    await _send_client(ws, {"type": "error", "code": "upstream_closed", "message": "Live voice connection dropped. Tap Live to resume."})
                    break
                await _send_client(ws, {"type": "reconnecting"})
                await asyncio.sleep(min(0.4 * reconnect_attempts, 2.0))
    except WebSocketDisconnect:
        pass
    finally:
        bridge.client_closed = True
        if not client_task.done():
            client_task.cancel()
            try:
                await client_task
            except (asyncio.CancelledError, Exception):
                pass
        try:
            await ws.close()
        except Exception:
            pass
