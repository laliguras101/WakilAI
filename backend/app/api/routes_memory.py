"""REST endpoints for Hermes-style user memory, personalization prefs, and removable suggested topics."""

from __future__ import annotations

from typing import Any, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from pydantic import BaseModel, Field

from app.api.dependencies import get_pipeline
from app.pipeline import WakilRAGPipeline

router = APIRouter(prefix="/api/v1/memory", tags=["Memory & Personalization"])


def _resolve_user_id(request: Request, explicit_user_id: Optional[str] = None) -> str:
    """Prefer verified Firebase Auth `sub` when present, else caller-supplied user_id."""
    claims = getattr(request.state, "firebase_claims", None)
    if isinstance(claims, dict) and claims.get("sub"):
        return str(claims["sub"])
    return (explicit_user_id or "anonymous").strip() or "anonymous"


class MemoryEntryCreate(BaseModel):
    user_id: Optional[str] = None
    bucket: Literal["user", "memory"] = "memory"
    content: str = Field(..., min_length=1, max_length=600)
    pinned: bool = False


class MemoryEntryPatch(BaseModel):
    user_id: Optional[str] = None
    bucket: Optional[Literal["user", "memory"]] = None
    content: Optional[str] = Field(default=None, min_length=1, max_length=600)
    pinned: Optional[bool] = None


class PersonalizationPrefsPatch(BaseModel):
    user_id: Optional[str] = None
    memory_paused: Optional[bool] = None
    hide_suggested_topics: Optional[bool] = None
    dismissed_topic_keys: Optional[list[str]] = None
    preferred_script: Optional[Literal["auto", "EN", "NP", "NEPGLISH"]] = None
    response_style: Optional[Literal["concise", "balanced", "detailed"]] = None


@router.get("")
async def get_memory_snapshot(
    request: Request,
    user_id: Optional[str] = Query(default=None),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, user_id)
    return pipeline.memory_store.get_snapshot_payload(uid)


@router.post("/entries")
async def create_memory_entry(
    request: Request,
    body: MemoryEntryCreate,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, body.user_id)
    result = pipeline.memory_store.add_entry(
        uid,
        body.bucket,
        body.content,
        pinned=body.pinned,
        source="manual",
    )
    if not result.get("ok"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=result.get("error", "Could not save memory entry."),
        )
    return result


@router.patch("/entries/{entry_id}")
async def patch_memory_entry(
    request: Request,
    entry_id: str,
    body: MemoryEntryPatch,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, body.user_id)
    result = pipeline.memory_store.update_entry(
        uid,
        entry_id,
        content=body.content,
        pinned=body.pinned,
        bucket=body.bucket,
    )
    if not result.get("ok"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=result.get("error", "Could not update memory entry."),
        )
    return result


@router.delete("/entries/{entry_id}")
async def delete_memory_entry(
    request: Request,
    entry_id: str,
    user_id: Optional[str] = Query(default=None),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, user_id)
    result = pipeline.memory_store.remove_entry(uid, entry_id)
    if not result.get("ok"):
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=result.get("error", "Memory entry not found."),
        )
    return result


@router.post("/undo/{event_id}")
async def undo_memory_change(
    request: Request,
    event_id: str,
    user_id: Optional[str] = Query(default=None),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, user_id)
    result = pipeline.memory_store.undo_event(uid, event_id)
    if not result.get("ok"):
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=result.get("error", "Undo event not found."),
        )
    return result


@router.delete("")
async def clear_all_memory(
    request: Request,
    user_id: Optional[str] = Query(default=None),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, user_id)
    removed = pipeline.memory_store.clear_all(uid)
    return {"ok": True, "removed": removed}


@router.patch("/prefs")
async def update_personalization_prefs(
    request: Request,
    body: PersonalizationPrefsPatch,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, body.user_id)
    prefs = pipeline.memory_store.update_prefs(
        uid,
        memory_paused=body.memory_paused,
        hide_suggested_topics=body.hide_suggested_topics,
        dismissed_topic_keys=body.dismissed_topic_keys,
        preferred_script=body.preferred_script,
        response_style=body.response_style,
    )
    return {"ok": True, "prefs": prefs}


@router.get("/suggestions")
async def get_personalized_suggestions(
    request: Request,
    user_id: Optional[str] = Query(default=None),
    language: str = Query(default="EN"),
    limit: int = Query(default=3, ge=0, le=6),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    uid = _resolve_user_id(request, user_id)
    suggestions = pipeline.memory_store.generate_suggested_topics(
        uid,
        language=language,
        limit=limit,
    )
    prefs = pipeline.memory_store.get_prefs(uid)
    return {
        "suggestions": suggestions,
        "hidden": prefs["hide_suggested_topics"],
        "dismissed_count": len(prefs["dismissed_topic_keys"]),
    }
