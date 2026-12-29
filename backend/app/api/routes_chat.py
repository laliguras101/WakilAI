"""Grounded Nepalese legal Q&A and SSE streaming chat endpoints (`/api/v1/chat`, `/api/v1/chat/stream`)."""

from __future__ import annotations

import asyncio
import json
import re
import time
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Request, Response, status
from pydantic import BaseModel, Field
from sse_starlette.sse import EventSourceResponse

from app.api.dependencies import get_pipeline, raise_for_llm_error
from app.llm.providers import LLMConfigurationError, LLMProviderError
from app.pipeline import WakilRAGPipeline
from app.schemas import ChatMessageItem, ChatRequest, ChatResponse, LLMOverride

router = APIRouter(prefix="/api/v1", tags=["Legal Chat"])

_DEVANAGARI_RE = re.compile(r"[\u0900-\u097F]")
# Keep strong references to background reply tasks when a client closes the app mid-stream.
_DETACHED_REPLY_TASKS: set[asyncio.Task] = set()


class ChatFeedbackRequest(BaseModel):
    """Explicit user thumbs-up/down or safety/accuracy flag submitted from the client."""

    rating: str = Field(..., pattern="^(up|down|flag)$")
    chat_id: str = Field(default="", max_length=128)
    message_id: str = Field(default="", max_length=128)
    reason: str = Field(default="", max_length=400)
    model_used: str = Field(default="", max_length=80)
    query_excerpt: str = Field(default="", max_length=600)
    response_excerpt: str = Field(default="", max_length=1200)
    citations: list[str] = Field(default_factory=list, max_length=10)


def _detect_query_lang(text: str, header_lang: str = "") -> str:
    if _DEVANAGARI_RE.search(text or ""):
        return "NP"
    hdr = (header_lang or "").strip().upper()
    if hdr in ("EN", "NP", "NEPGLISH"):
        return hdr
    return "EN"


def _apply_admin_config(request: Request, body: ChatRequest) -> ChatRequest:
    store = getattr(request.app.state, "admin_store", None)
    if store is None:
        return body
    cfg = store.get_config()
    updates: dict = {}
    strict = bool(cfg.get("strict_grounding"))
    if strict:
        updates["use_rag"] = True
    llm = body.llm or LLMOverride()
    llm_updates: dict = {}
    if llm.temperature is None:
        temp = float(cfg.get("default_temperature", 0.2))
        llm_updates["temperature"] = min(temp, 0.2) if strict else temp
    elif strict and llm.temperature > 0.2:
        llm_updates["temperature"] = 0.2
    if llm.max_tokens is None:
        llm_updates["max_tokens"] = int(cfg.get("default_max_tokens", 2048))
    if llm_updates:
        updates["llm"] = llm.model_copy(update=llm_updates)
    sys_override = str(cfg.get("system_prompt_override") or "").strip()
    if sys_override:
        updates["history"] = [
            ChatMessageItem(role="system", content=sys_override),
            *body.history,
        ]
    return body.model_copy(update=updates) if updates else body


@router.post("/chat", response_model=ChatResponse)
async def legal_chat(
    body: ChatRequest,
    request: Request,
    response: Response,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> ChatResponse:
    """Answer a Nepalese legal query using Hybrid RAG, optional live web search, and any configured LLM."""
    try:
        effective = _apply_admin_config(request, body)
        resp = await pipeline.chat(effective)
        response.headers["X-Wakil-Cache"] = "HIT" if resp.cache_hit else "MISS"
        usage = resp.usage or {}
        request.state.chat_telemetry = {
            "language": _detect_query_lang(body.query, request.headers.get("x-wakil-language", "")),
            "model_used": resp.model,
            "prompt_tokens": int(usage.get("prompt_tokens") or 0),
            "completion_tokens": int(usage.get("completion_tokens") or 0),
            "total_tokens": int(usage.get("total_tokens") or 0),
            "used_rag": bool(resp.used_rag),
            "used_nkp": bool(resp.used_nkp),
            "used_web": bool(resp.used_web_search),
        }
        return resp
    except (LLMConfigurationError, LLMProviderError) as exc:
        raise_for_llm_error(exc)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc


@router.post("/chat/stream")
async def legal_chat_stream(
    body: ChatRequest,
    request: Request,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> EventSourceResponse:
    """Stream grounded legal answers as SSE events: `meta`, `token`, and `done`."""
    t0 = time.perf_counter()
    lang = _detect_query_lang(body.query, request.headers.get("x-wakil-language", ""))
    try:
        effective = _apply_admin_config(request, body)
        generator = pipeline.chat_stream(effective)
        # Prime the generator through the initial `meta` event so credential/validation failures
        # return clean HTTP 400/502 JSON responses instead of failing mid-SSE handshake.
        first_event = await anext(generator)
    except StopAsyncIteration as exc:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Chat stream produced no events.",
        ) from exc
    except (LLMConfigurationError, LLMProviderError) as exc:
        raise_for_llm_error(exc)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc

    request.state.skip_auto_telemetry = True
    store = getattr(request.app.state, "admin_store", None)
    claims = getattr(request.state, "firebase_claims", None) or {}
    app_ver = request.headers.get("x-wakil-app-version", "")
    plat = request.headers.get("x-wakil-platform", "")

    meta_state: dict = {
        "model_used": "",
        "prompt_tokens": 0,
        "completion_tokens": 0,
        "total_tokens": 0,
        "used_rag": False,
        "used_nkp": False,
        "used_web": False,
        "status_code": 200,
        "error_code": "",
        "reply_text": "",
        "citations": [],
        "has_canvas_doc": False,
        "canvas_doc_id": "",
        "completed": False,
    }

    def _capture_event(ev: object) -> None:
        if not isinstance(ev, dict):
            return
        kind = ev.get("event")
        raw = ev.get("data")
        if kind not in ("meta", "done", "error") or not isinstance(raw, str):
            return
        try:
            payload = json.loads(raw)
        except Exception:
            return
        if kind == "error":
            meta_state["status_code"] = 502
            meta_state["error_code"] = str(payload.get("code") or "STREAM_ERROR")[:40]
            return
        if kind == "done":
            meta_state["completed"] = True
            if payload.get("answer"):
                meta_state["reply_text"] = str(payload["answer"])
            cits = payload.get("citations")
            if isinstance(cits, list):
                meta_state["citations"] = [str(c) for c in cits[:10]]
            docs = payload.get("canvas_docs")
            if isinstance(docs, list) and docs and isinstance(docs[0], dict):
                meta_state["has_canvas_doc"] = True
                meta_state["canvas_doc_id"] = str(docs[0].get("doc_id") or "")
        if payload.get("model"):
            meta_state["model_used"] = str(payload["model"])
        for k in ("used_rag", "used_nkp"):
            if k in payload:
                meta_state[k] = bool(payload[k])
        if "used_web_search" in payload:
            meta_state["used_web"] = bool(payload["used_web_search"])
        elif "used_web" in payload:
            meta_state["used_web"] = bool(payload["used_web"])
        usage = payload.get("usage")
        if isinstance(usage, dict):
            meta_state["prompt_tokens"] = int(usage.get("prompt_tokens") or 0)
            meta_state["completion_tokens"] = int(usage.get("completion_tokens") or 0)
            meta_state["total_tokens"] = int(usage.get("total_tokens") or 0)

    queue: asyncio.Queue[object] = asyncio.Queue()
    sentinel = object()
    client_gone = False
    bg_hdr = request.headers.get("x-wakil-app-background", "").lower() == "true"
    uid = str(claims.get("sub") or body.user_id or "").strip()
    chat_id = (body.chat_id or "default").strip()
    state_sync = getattr(request.app.state, "state_sync", None)

    async def _detached_producer() -> None:
        nonlocal client_gone
        try:
            _capture_event(first_event)
            if not client_gone:
                await queue.put(first_event)
            async for event in generator:
                _capture_event(event)
                if not client_gone:
                    await queue.put(event)
        except Exception as exc:
            meta_state["status_code"] = 500
            meta_state["error_code"] = "STREAM_ABORTED"
            if not client_gone:
                await queue.put(exc)
        finally:
            if not client_gone:
                await queue.put(sentinel)
            if (
                meta_state["completed"]
                and meta_state["reply_text"]
                and uid
                and (client_gone or bg_hdr)
                and state_sync is not None
                and getattr(state_sync, "enabled", False)
            ):
                if client_gone:
                    state_sync.save_detached_chat_reply(
                        uid,
                        chat_id=chat_id,
                        reply_text=str(meta_state["reply_text"]),
                        citations=list(meta_state["citations"]),
                        has_canvas_doc=bool(meta_state["has_canvas_doc"]),
                        canvas_doc_id=str(meta_state["canvas_doc_id"]),
                    )
                state_sync.send_chat_reply_push(
                    uid,
                    chat_id=chat_id,
                    reply_text=str(meta_state["reply_text"]),
                )
            if store is not None:
                try:
                    store.record_api_event(
                        method="POST",
                        path="/api/v1/chat/stream",
                        status_code=int(meta_state["status_code"]),
                        latency_ms=max(0, int(round((time.perf_counter() - t0) * 1000))),
                        user_uid=str(claims.get("sub") or ""),
                        user_email=str(claims.get("email") or ""),
                        app_version=app_ver,
                        platform=plat,
                        language=lang,
                        model_used=str(meta_state["model_used"]),
                        prompt_tokens=int(meta_state["prompt_tokens"]),
                        completion_tokens=int(meta_state["completion_tokens"]),
                        total_tokens=int(meta_state["total_tokens"]),
                        used_rag=bool(meta_state["used_rag"]),
                        used_nkp=bool(meta_state["used_nkp"]),
                        used_web=bool(meta_state["used_web"]),
                        error_code=str(meta_state["error_code"]),
                    )
                except Exception:
                    pass

    producer_task = asyncio.create_task(_detached_producer())
    _DETACHED_REPLY_TASKS.add(producer_task)
    producer_task.add_done_callback(_DETACHED_REPLY_TASKS.discard)

    async def _event_stream():
        nonlocal client_gone
        try:
            while True:
                item = await queue.get()
                if item is sentinel:
                    break
                if isinstance(item, Exception):
                    raise item
                yield item
        except (asyncio.CancelledError, GeneratorExit):
            # App closed/disconnected mid-stream: keep producer running to finish, save & notify!
            client_gone = True
            raise
        finally:
            try:
                if await request.is_disconnected():
                    client_gone = True
            except Exception:
                pass

    return EventSourceResponse(
        _event_stream(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@router.post("/chat/feedback")
async def submit_chat_feedback(
    body: ChatFeedbackRequest,
    request: Request,
) -> dict:
    """Record explicit user feedback (thumbs up/down or flagged report) for quality review."""
    store = getattr(request.app.state, "admin_store", None)
    if store is None:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Telemetry store is not initialized.",
        )
    claims = getattr(request.state, "firebase_claims", None) or {}
    return store.record_feedback(
        rating=body.rating,
        user_uid=str(claims.get("sub") or ""),
        user_email=str(claims.get("email") or ""),
        chat_id=body.chat_id,
        message_id=body.message_id,
        reason=body.reason,
        model_used=body.model_used,
        query_excerpt=body.query_excerpt,
        response_excerpt=body.response_excerpt,
        citations=body.citations,
    )
