"""Grounded Nepalese legal Q&A and SSE streaming chat endpoints (`/api/v1/chat`, `/api/v1/chat/stream`)."""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Request, status
from sse_starlette.sse import EventSourceResponse

from app.api.dependencies import get_pipeline, raise_for_llm_error
from app.llm.providers import LLMConfigurationError, LLMProviderError
from app.pipeline import WakilRAGPipeline
from app.schemas import ChatMessageItem, ChatRequest, ChatResponse, LLMOverride

router = APIRouter(prefix="/api/v1", tags=["Legal Chat"])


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
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> ChatResponse:
    """Answer a Nepalese legal query using Hybrid RAG, optional live web search, and any configured LLM."""
    try:
        effective = _apply_admin_config(request, body)
        return await pipeline.chat(effective)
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

    async def _event_stream():
        yield first_event
        async for event in generator:
            yield event

    return EventSourceResponse(
        _event_stream(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )
