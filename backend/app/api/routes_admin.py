"""Admin-only telemetry, observed user directory, audit logs, and runtime config routes (`/api/v1/admin/*`)."""

from __future__ import annotations

import time
from typing import Any, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from pydantic import BaseModel, Field

from app.admin_store import AdminTelemetryStore
from app.api.dependencies import get_pipeline
from app.config import Settings, get_settings
from app.firebase_auth import require_admin_if_required
from app.pipeline import WakilRAGPipeline

router = APIRouter(prefix="/api/v1/admin", tags=["Admin Console"])


class AdminUserUpdateRequest(BaseModel):
    """Moderation patch for an observed Firebase user."""

    suspended: Optional[bool] = None
    note: Optional[str] = Field(default=None, max_length=500)


class AdminConfigUpdateRequest(BaseModel):
    """Runtime guardrail and maintenance configuration patch."""

    strict_grounding: Optional[bool] = None
    maintenance_mode: Optional[bool] = None
    default_temperature: Optional[float] = Field(default=None, ge=0.0, le=1.0)
    default_max_tokens: Optional[int] = Field(default=None, ge=128, le=8192)
    retention_days: Optional[int] = Field(default=None, ge=1, le=365)
    system_prompt_override: Optional[str] = Field(default=None, max_length=4000)


def _get_store(request: Request) -> AdminTelemetryStore:
    store = getattr(request.app.state, "admin_store", None)
    if store is None:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Admin telemetry store is not initialized.",
        )
    return store


def _get_settings(request: Request) -> Settings:
    return getattr(request.app.state, "settings", None) or get_settings()


def _actor_email(claims: Optional[dict[str, Any]]) -> str:
    if not claims:
        return "local-dev"
    return str(claims.get("email") or claims.get("sub") or "admin").strip().lower()


@router.get("/telemetry")
async def get_admin_telemetry(
    request: Request,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Return live subsystem health, real SQLite request/user metrics, config, and recent audit events."""
    store = _get_store(request)
    settings = _get_settings(request)
    t0 = time.perf_counter()
    health = await pipeline.health()
    health_ms = max(0, int(round((time.perf_counter() - t0) * 1000)))
    metrics = store.get_metrics(admin_emails=settings.admin_email_set())
    config = store.get_config()
    logs = store.list_audit_events(limit=30)

    health_dict = health.model_dump(mode="json")
    health_dict["health_latency_ms"] = health_ms
    health_dict["gemini_key_pool_size"] = len(settings.gemini_api_key_pool())
    health_dict["searxng_configured"] = bool((settings.searxng_base_url or "").strip())

    return {
        "health": health_dict,
        "metrics": metrics,
        "config": config,
        "recent_events": logs,
        "firebase_admin_sdk_configured": False,
    }


@router.get("/users")
async def list_admin_users(
    request: Request,
    q: str = Query(default=""),
    status_filter: str = Query(default="all", alias="status"),
) -> dict[str, Any]:
    """List real Firebase users observed by this backend plus allowlisted admins."""
    store = _get_store(request)
    settings = _get_settings(request)
    users = store.list_users(
        admin_emails=settings.admin_email_set(),
        query=q,
        status_filter=status_filter,
    )
    return {
        "total": len(users),
        "firebase_admin_sdk_configured": False,
        "users": users,
    }


@router.patch("/users/{uid}")
async def update_admin_user(
    uid: str,
    body: AdminUserUpdateRequest,
    request: Request,
    claims: Optional[dict[str, Any]] = Depends(require_admin_if_required),
) -> dict[str, Any]:
    """Suspend/reactivate an observed user or update their moderation note."""
    store = _get_store(request)
    settings = _get_settings(request)
    try:
        updated = store.update_user_moderation(
            uid=uid,
            admin_emails=settings.admin_email_set(),
            actor_email=_actor_email(claims),
            suspended=body.suspended,
            note=body.note,
        )
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
    if updated is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=f"User '{uid}' not found.")
    return updated


@router.get("/config")
async def get_admin_config(request: Request) -> dict[str, Any]:
    """Return active runtime guardrail & maintenance configuration."""
    return _get_store(request).get_config()


@router.patch("/config")
async def patch_admin_config(
    body: AdminConfigUpdateRequest,
    request: Request,
    claims: Optional[dict[str, Any]] = Depends(require_admin_if_required),
) -> dict[str, Any]:
    """Update active runtime guardrail & maintenance configuration."""
    patch = body.model_dump(exclude_unset=True)
    return _get_store(request).update_config(patch, actor_email=_actor_email(claims))


@router.get("/logs")
async def get_admin_logs(
    request: Request,
    limit: int = Query(default=50, ge=1, le=200),
) -> dict[str, Any]:
    """Return recent persisted audit, ingestion, config, and error events."""
    events = _get_store(request).list_audit_events(limit=limit)
    return {"total": len(events), "events": events}


@router.post("/logs/prune")
async def prune_admin_logs(
    request: Request,
    claims: Optional[dict[str, Any]] = Depends(require_admin_if_required),
) -> dict[str, int]:
    """Purge telemetry and audit records older than `retention_days`."""
    return _get_store(request).prune_old_events(actor_email=_actor_email(claims))
