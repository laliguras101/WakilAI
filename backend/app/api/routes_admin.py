"""Admin-only telemetry, observed user directory, audit logs, and runtime config routes (`/api/v1/admin/*`)."""

from __future__ import annotations

import time
from typing import Any, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from pydantic import BaseModel, Field

from app.admin_store import AdminTelemetryStore
from app.api.dependencies import get_pipeline
from app.cache import cache_manager
from app.config import Settings, get_settings
from app.firebase_auth import require_admin_if_required
from app.observability import observability
from app.pipeline import WakilRAGPipeline
from app.stt_pool import stt_pool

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


class AdminFeedbackResolveRequest(BaseModel):
    """Resolution update for a user-flagged or disliked response."""

    resolved: bool = True
    resolution_note: str = Field(default="", max_length=400)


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

    fb_dir = getattr(request.app.state, "firebase_admin_dir", None)
    fb_configured = bool(fb_dir and fb_dir.is_configured)
    fb_note = fb_dir.status_note if fb_dir is not None else "Not initialized"
    state_sync = getattr(request.app.state, "state_sync", None)
    sync_enabled = bool(state_sync and state_sync.enabled)
    sync_note = state_sync.status_note if state_sync is not None else "Not initialized"

    return {
        "health": health_dict,
        "metrics": metrics,
        "config": config,
        "recent_events": logs,
        "stt_pool": stt_pool.status(settings),
        "node_id": health_dict.get("node_id", ""),
        "corpus_version": health_dict.get("corpus_version", ""),
        "firebase_admin_sdk_configured": fb_configured,
        "firebase_admin_status_note": fb_note,
        "firebase_state_sync_enabled": sync_enabled,
        "firebase_state_sync_note": sync_note,
    }


@router.get("/users")
async def list_admin_users(
    request: Request,
    q: str = Query(default=""),
    status_filter: str = Query(default="all", alias="status"),
) -> dict[str, Any]:
    """List real Firebase users observed by this backend plus optional Firebase Admin SDK directory."""
    store = _get_store(request)
    settings = _get_settings(request)
    admin_emails = settings.admin_email_set()
    users = store.list_users(
        admin_emails=admin_emails,
        query=q,
        status_filter=status_filter,
    )
    fb_dir = getattr(request.app.state, "firebase_admin_dir", None)
    fb_configured = bool(fb_dir and fb_dir.is_configured)
    if fb_configured and fb_dir is not None:
        by_uid = {u["uid"]: u for u in users}
        for auth_u in fb_dir.list_auth_users(max_users=500):
            uid = auth_u["uid"]
            email = auth_u["email"]
            if uid in by_uid:
                by_uid[uid]["providers"] = auth_u.get("providers", [])
                by_uid[uid]["firebase_disabled"] = auth_u.get("disabled", False)
                by_uid[uid]["creation_ms"] = auth_u.get("creation_ms")
                by_uid[uid]["last_sign_in_ms"] = auth_u.get("last_sign_in_ms")
            else:
                is_admin = email in admin_emails
                disabled = bool(auth_u.get("disabled"))
                role_status = "ADMIN" if is_admin else ("SUSPENDED" if disabled else "ACTIVE")
                if status_filter.lower() in ("admin", "suspended", "active") and role_status.lower() != status_filter.lower():
                    continue
                hay = f"{uid} {email} {auth_u.get('display_name','')}".lower()
                if q.strip() and q.strip().lower() not in hay:
                    continue
                users.append(
                    {
                        "uid": uid,
                        "email": email,
                        "display_name": auth_u.get("display_name") or email or uid,
                        "email_verified": bool(auth_u.get("email_verified")),
                        "account_status": role_status,
                        "is_admin": is_admin,
                        "suspended": disabled,
                        "firebase_disabled": disabled,
                        "providers": auth_u.get("providers", []),
                        "creation_ms": auth_u.get("creation_ms"),
                        "last_sign_in_ms": auth_u.get("last_sign_in_ms"),
                        "request_count": 0,
                        "chat_count": 0,
                        "total_tokens": 0,
                        "est_cost_usd": 0.0,
                        "last_platform": "",
                        "last_app_version": "",
                        "last_language": "",
                        "feedback_up": 0,
                        "feedback_down": 0,
                        "feedback_flags": 0,
                        "note": "Synced from Firebase Auth (no API calls observed yet).",
                        "first_seen_at": "",
                        "last_seen_at": "",
                    }
                )
    return {
        "total": len(users),
        "firebase_admin_sdk_configured": fb_configured,
        "users": users,
    }


@router.post("/users/{uid}/revoke")
async def revoke_admin_user_sessions(
    uid: str,
    request: Request,
    claims: Optional[dict[str, Any]] = Depends(require_admin_if_required),
) -> dict[str, Any]:
    """Revoke refresh tokens for a user via Firebase Admin SDK when configured."""
    fb_dir = getattr(request.app.state, "firebase_admin_dir", None)
    if fb_dir is None or not fb_dir.is_configured:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Firebase Admin SDK is not configured on this server.",
        )
    ok = fb_dir.revoke_refresh_tokens(uid)
    if not ok:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=f"Could not revoke tokens for '{uid}'.")
    _get_store(request).record_audit_event(
        code="MOD",
        title=f"Revoked Firebase sessions for {uid}",
        actor_email=_actor_email(claims),
        is_alert=True,
    )
    return {"uid": uid, "revoked": True}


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
    if body.suspended is not None:
        fb_dir = getattr(request.app.state, "firebase_admin_dir", None)
        if fb_dir is not None and fb_dir.is_configured:
            updated["firebase_disabled_synced"] = fb_dir.set_user_disabled(uid, body.suspended)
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
    updated = _get_store(request).update_config(patch, actor_email=_actor_email(claims))
    cache_manager.invalidate_config()
    return updated


@router.get("/observability")
async def get_admin_observability(
    request: Request,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Return live stage latencies, routing breakdown, cache efficiency, key pools, and recent traces."""
    settings = _get_settings(request)
    state_sync = getattr(request.app.state, "state_sync", None)
    return observability.snapshot(
        cache_stats=cache_manager.stats(),
        extra={
            "llm_pool": pipeline.llm_router.key_pool_status(),
            "stt_pool": stt_pool.status(settings),
            "node_id": getattr(state_sync, "node_id", "") if state_sync else "",
            "firebase_state_sync_enabled": bool(state_sync and state_sync.enabled),
            "firebase_state_sync_note": state_sync.status_note if state_sync else "Not initialized",
        },
    )


@router.get("/nodes")
async def list_cluster_nodes(
    request: Request,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Return cluster node heartbeats from Firestore and corpus parity status."""
    health = await pipeline.health()
    state_sync = getattr(request.app.state, "state_sync", None)
    sync_enabled = bool(state_sync and state_sync.enabled)
    nodes = state_sync.list_nodes() if (sync_enabled and state_sync is not None) else []
    versions = {
        str(n.get("corpus_version") or "").strip()
        for n in nodes
        if str(n.get("corpus_version") or "").strip()
    }
    if health.corpus_version:
        versions.add(health.corpus_version)
    return {
        "node_id": health.node_id,
        "local_corpus_version": health.corpus_version,
        "firebase_state_sync_enabled": sync_enabled,
        "firebase_state_sync_note": state_sync.status_note if state_sync else "Not initialized",
        "corpus_drift": len(versions) > 1,
        "distinct_corpus_versions": sorted(versions),
        "nodes": nodes,
    }


@router.post("/nodes/sync-registry")
async def sync_public_node_registry(
    request: Request,
    claims: Optional[dict[str, Any]] = Depends(require_admin_if_required),
) -> dict[str, Any]:
    """Publish active HTTPS node URLs from `/server_state/nodes` into `/app_config/backend_nodes`."""
    state_sync = getattr(request.app.state, "state_sync", None)
    if state_sync is None or not state_sync.enabled:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Cluster Firestore sync is not enabled (mount FIREBASE_SERVICE_ACCOUNT_PATH).",
        )
    result = state_sync.sync_public_registry()
    if result.get("synced"):
        _get_store(request).record_audit_event(
            code="SYNC",
            title=f"Published {len(result.get('urls', []))} active backend nodes to /app_config/backend_nodes",
            actor_email=_actor_email(claims),
            is_alert=False,
        )
    return result


@router.post("/cache/clear")
async def clear_admin_caches(
    request: Request,
    claims: Optional[dict[str, Any]] = Depends(require_admin_if_required),
) -> dict[str, Any]:
    """Clear all in-memory embedding, RAG, NKP, routing, and stateless chat caches."""
    cleared = cache_manager.clear_all()
    _get_store(request).record_audit_event(
        code="SYNC",
        title=f"Cleared runtime caches ({cleared})",
        actor_email=_actor_email(claims),
        is_alert=False,
    )
    return {"cleared": cleared, "cache": cache_manager.stats()}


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


@router.get("/feedback")
async def list_admin_feedback(
    request: Request,
    only_open: bool = Query(default=False),
    limit: int = Query(default=50, ge=1, le=200),
) -> dict[str, Any]:
    """List explicitly user-flagged or disliked responses for quality review."""
    items = _get_store(request).list_feedback(only_open=only_open, limit=limit)
    return {"total": len(items), "items": items}


@router.patch("/feedback/{feedback_id}")
async def resolve_admin_feedback(
    feedback_id: int,
    body: AdminFeedbackResolveRequest,
    request: Request,
    claims: Optional[dict[str, Any]] = Depends(require_admin_if_required),
) -> dict[str, Any]:
    """Resolve or reopen an explicitly flagged/disliked response."""
    updated = _get_store(request).resolve_feedback(
        feedback_id,
        resolved=body.resolved,
        resolution_note=body.resolution_note,
        actor_email=_actor_email(claims),
    )
    if updated is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Feedback item '{feedback_id}' not found.",
        )
    return updated
