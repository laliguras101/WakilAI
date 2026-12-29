"""Admin-only telemetry, observed user directory, audit logs, and runtime config routes (`/api/v1/admin/*`)."""

from __future__ import annotations

import asyncio
import logging
import math
import re
import time
from datetime import date, datetime
from typing import Any, Mapping, Optional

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

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/api/v1/admin", tags=["Admin Console"])

_SENSITIVE_META_KEYS: frozenset[str] = frozenset(
    {
        "api_key",
        "apikey",
        "x_api_key",
        "access_token",
        "refresh_token",
        "id_token",
        "bearer_token",
        "authorization",
        "service_account",
        "service_account_json",
        "private_key",
        "client_secret",
        "password",
        "password_hash",
        "password_salt",
        "secret",
    }
)
_STANDARD_MESSAGE_KEYS: frozenset[str] = frozenset(
    {
        "id",
        "userId",
        "chatId",
        "sender",
        "content",
        "createdAt",
        "citations",
        "citationDetails",
        "nkpPrecedents",
        "toolSteps",
        "takeaways",
        "thinking",
        "usedRag",
        "usedNkp",
        "hasCanvasDoc",
        "canvasDocId",
        "feedback",
        "flagged",
    }
)
_PRIVATE_KEY_RE = re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")


def _normalize_meta_key(key: str) -> str:
    return re.sub(r"[^a-z0-9]+", "_", key.strip().lower()).strip("_")


def _json_safe(
    value: Any,
    *,
    _depth: int = 0,
    _redact_secrets: bool = False,
) -> Any:
    """Recursively convert Firestore/Python objects into JSON-safe values."""
    if _depth > 12:
        return str(value)[:500]
    if value is None or isinstance(value, (bool, int)):
        return value
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    if isinstance(value, str):
        if _redact_secrets and _PRIVATE_KEY_RE.search(value):
            return "[REDACTED]"
        return value
    if isinstance(value, (datetime, date)):
        return value.isoformat()
    if hasattr(value, "to_datetime") and callable(value.to_datetime):
        try:
            return _json_safe(value.to_datetime(), _depth=_depth + 1, _redact_secrets=_redact_secrets)
        except Exception:
            pass
    if isinstance(value, (bytes, bytearray, memoryview)):
        return f"<bytes:{len(value)}>"
    if hasattr(value, "path") and callable(getattr(value, "get", None)):
        return str(value.path)
    if hasattr(value, "latitude") and hasattr(value, "longitude"):
        try:
            return {"latitude": float(value.latitude), "longitude": float(value.longitude)}
        except Exception:
            return str(value)
    if isinstance(value, Mapping):
        out: dict[str, Any] = {}
        for raw_k, raw_v in value.items():
            k = str(raw_k)
            if _redact_secrets and _normalize_meta_key(k) in _SENSITIVE_META_KEYS:
                out[k] = "[REDACTED]"
            else:
                out[k] = _json_safe(raw_v, _depth=_depth + 1, _redact_secrets=_redact_secrets)
        return out
    if isinstance(value, (list, tuple, set)):
        return [_json_safe(item, _depth=_depth + 1, _redact_secrets=_redact_secrets) for item in value]
    if hasattr(value, "isoformat") and callable(value.isoformat):
        try:
            return str(value.isoformat())
        except Exception:
            pass
    return str(value)


def _iso_or_str(value: Any) -> str:
    if value is None:
        return ""
    safe = _json_safe(value)
    return "" if safe is None else str(safe)


def _serialize_message(doc_id: str, data: Mapping[str, Any]) -> dict[str, Any]:
    raw_meta = {k: v for k, v in data.items() if k not in _STANDARD_MESSAGE_KEYS}
    return {
        "id": str(doc_id),
        "sender": str(data.get("sender") or "").upper(),
        "content": str(data.get("content") or ""),
        "createdAt": _iso_or_str(data.get("createdAt")),
        "citations": _json_safe(data.get("citations") if isinstance(data.get("citations"), list) else []),
        "citationDetails": _json_safe(
            data.get("citationDetails") if isinstance(data.get("citationDetails"), list) else []
        ),
        "nkpPrecedents": _json_safe(
            data.get("nkpPrecedents") if isinstance(data.get("nkpPrecedents"), list) else []
        ),
        "toolSteps": _json_safe(data.get("toolSteps") if isinstance(data.get("toolSteps"), list) else []),
        "takeaways": _json_safe(data.get("takeaways") if isinstance(data.get("takeaways"), list) else []),
        "thinking": str(data.get("thinking") or ""),
        "usedRag": bool(data.get("usedRag", False)),
        "usedNkp": bool(data.get("usedNkp", False)),
        "hasCanvasDoc": bool(data.get("hasCanvasDoc", False)),
        "canvasDocId": str(data.get("canvasDocId") or ""),
        "feedback": _json_safe(data.get("feedback")),
        "flagged": bool(data.get("flagged", False)),
        "raw_meta": _json_safe(raw_meta, _redact_secrets=True),
    }


def _fetch_firestore_chat_messages(chat_ref: Any, *, limit: int) -> tuple[list[dict[str, Any]], int]:
    msg_col = chat_ref.collection("messages")
    try:
        docs = list(msg_col.order_by("createdAt").limit(limit).stream())
    except Exception:
        docs = list(msg_col.limit(limit).stream())
    messages = [
        _serialize_message(str(getattr(doc, "id", "") or ""), doc.to_dict() or {})
        for doc in docs
    ]
    messages.sort(key=lambda m: str(m.get("createdAt") or ""))
    total_count = len(messages)
    if len(messages) >= limit:
        try:
            agg = msg_col.count().get()
            if agg and agg[0]:
                val = getattr(agg[0][0], "value", None)
                if isinstance(val, int) and val > total_count:
                    total_count = val
        except Exception:
            pass
    return messages, total_count


def _fetch_user_chats_and_canvas(
    fb_dir: Any,
    uid: str,
    *,
    chat_limit: int = 50,
    msg_limit: int = 100,
    canvas_limit: int = 50,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], bool]:
    if fb_dir is None:
        return [], [], False
    client = fb_dir.get_firestore_client()
    if client is None:
        return [], [], False

    user_ref = client.collection("users").document(uid)
    chats: list[dict[str, Any]] = []
    canvas_docs: list[dict[str, Any]] = []

    try:
        chats_col = user_ref.collection("chats")
        try:
            chat_docs = list(chats_col.order_by("updatedAt", direction="DESCENDING").limit(chat_limit).stream())
        except Exception:
            chat_docs = list(chats_col.limit(chat_limit).stream())
        for doc in chat_docs:
            data = doc.to_dict() or {}
            chat_id = str(getattr(doc, "id", "") or data.get("id") or "")
            if not chat_id:
                continue
            chat_ref = getattr(doc, "reference", None) or chats_col.document(chat_id)
            try:
                messages, message_count = _fetch_firestore_chat_messages(chat_ref, limit=msg_limit)
            except Exception as exc:
                logger.warning("Failed to fetch messages for %s/%s: %s", uid, chat_id, exc)
                messages, message_count = [], 0
            chats.append(
                {
                    "id": chat_id,
                    "title": str(data.get("title") or ""),
                    "lastMessage": str(data.get("lastMessage") or ""),
                    "pinned": bool(data.get("pinned", False)),
                    "language": str(data.get("language") or "EN"),
                    "createdAt": _iso_or_str(data.get("createdAt")),
                    "updatedAt": _iso_or_str(data.get("updatedAt")),
                    "message_count": message_count,
                    "messages": messages,
                }
            )
        chats.sort(key=lambda c: str(c.get("updatedAt") or ""), reverse=True)
    except Exception as exc:
        logger.warning("Failed to fetch Firestore chats for %s: %s", uid, exc)

    try:
        by_doc_id: dict[str, dict[str, Any]] = {}

        def _append_canvas_doc(doc_id: str, data: dict[str, Any]) -> None:
            if not doc_id:
                return
            content_md = str(data.get("contentMarkdown") or data.get("content_markdown") or "")
            if not content_md and data.get("landlordName"):
                # Legacy rental agreement schema stored in users/{uid}/documents.
                content_md = (
                    f"# {data.get('title') or 'Rental Agreement'}\n\n"
                    f"**Landlord:** {data.get('landlordName', '')}\n"
                    f"**Tenant:** {data.get('tenantName', '')}\n"
                    f"**Property:** {data.get('propertyAddress', '')}\n"
                    f"**Monthly Rent (NPR):** {data.get('monthlyRentNpr', '')}\n"
                    f"**Deposit (NPR):** {data.get('securityDepositNpr', '')}\n"
                    f"**Duration:** {data.get('durationText', '')}\n"
                    f"**Utilities:** {data.get('utilitiesText', '')}\n"
                    f"**Disputes:** {data.get('disputeText', '')}"
                )
            raw_wc = data.get("wordCount") if data.get("wordCount") is not None else data.get("word_count")
            word_count = (
                int(raw_wc)
                if isinstance(raw_wc, (int, float))
                else (len(content_md.split()) if content_md.strip() else 0)
            )
            raw_cits = data.get("citations")
            cits = _json_safe(raw_cits if isinstance(raw_cits, list) else [])
            if not cits and data.get("statuteBadge"):
                cits = [str(data["statuteBadge"])]
            entry = {
                "id": doc_id,
                "title": str(data.get("title") or data.get("nepaliTitle") or "Untitled Document"),
                "docType": str(data.get("docType") or data.get("doc_type") or "document"),
                "language": str(data.get("language") or "EN"),
                "wordCount": max(0, word_count),
                "summary": str(data.get("summary") or data.get("nepaliTitle") or ""),
                "citations": cits,
                "chatId": str(data.get("chatId") or data.get("chat_id") or ""),
                "updatedAt": _iso_or_str(data.get("updatedAt") or data.get("updated_at")),
                "contentMarkdown": content_md,
            }
            existing = by_doc_id.get(doc_id)
            if existing is None or str(entry["updatedAt"]) >= str(existing.get("updatedAt") or ""):
                by_doc_id[doc_id] = entry

        # 1) Primary Admin SDK mirror: /server_state/canvas_docs/{uid}/{doc_id}
        try:
            srv_col = firestore_client.collection("server_state").document("canvas_docs").collection(uid)
            for doc in srv_col.limit(canvas_limit).stream():
                data = doc.to_dict() or {}
                _append_canvas_doc(str(getattr(doc, "id", "") or data.get("id") or ""), data)
        except Exception as exc:
            logger.debug("No server_state canvas_docs for %s: %s", uid, exc)

        # 2) Direct user subcollection: users/{uid}/canvas_docs
        try:
            canvas_col = user_ref.collection("canvas_docs")
            try:
                c_docs = list(canvas_col.order_by("updatedAt", direction="DESCENDING").limit(canvas_limit).stream())
            except Exception:
                c_docs = list(canvas_col.limit(canvas_limit).stream())
            for doc in c_docs:
                data = doc.to_dict() or {}
                _append_canvas_doc(str(getattr(doc, "id", "") or data.get("id") or ""), data)
        except Exception as exc:
            logger.debug("No users/canvas_docs for %s: %s", uid, exc)

        # 3) Legacy legal documents: users/{uid}/documents
        try:
            legacy_col = user_ref.collection("documents")
            for doc in legacy_col.limit(canvas_limit).stream():
                data = doc.to_dict() or {}
                _append_canvas_doc(str(getattr(doc, "id", "") or data.get("id") or ""), data)
        except Exception as exc:
            logger.debug("No legacy users/documents for %s: %s", uid, exc)

        canvas_docs.extend(by_doc_id.values())
        canvas_docs.sort(key=lambda d: str(d.get("updatedAt") or ""), reverse=True)
    except Exception as exc:
        logger.warning("Failed to fetch Firestore canvas_docs for %s: %s", uid, exc)

    return chats, canvas_docs, True


def _sanitize_memory_uid(raw: str) -> str:
    value = (raw or "").strip()
    if not value:
        return "anonymous"
    return re.sub(r"[^a-zA-Z0-9_\-]", "_", value)[:128] or "anonymous"


def _fetch_memory_payload(pipeline: WakilRAGPipeline, uid: str, *, turn_limit: int = 80) -> dict[str, Any]:
    mem_store = getattr(pipeline, "memory_store", None)
    if mem_store is None:
        return {
            "user_id": _sanitize_memory_uid(uid),
            "prefs": {},
            "user_entries": [],
            "memory_entries": [],
            "budgets": {"user_used": 0, "user_max": 0, "memory_used": 0, "memory_max": 0},
            "recent_turns": [],
        }
    snapshot = dict(mem_store.get_snapshot_payload(uid))
    recent_turns: list[dict[str, Any]] = []
    mem_uid = _sanitize_memory_uid(uid)
    conn = getattr(mem_store, "_conn", None)
    lock = getattr(mem_store, "_lock", None)
    if conn is not None and lock is not None:
        try:
            with lock:
                rows = conn.execute(
                    """
                    SELECT
                        f.chat_id,
                        f.role,
                        f.content,
                        f.created_at,
                        COALESCE(s.priority_pct, 50) AS priority_pct,
                        COALESCE(s.event_date, '') AS event_date
                    FROM memory_sessions_fts f
                    LEFT JOIN memory_turn_scores s ON s.fts_rowid = f.rowid
                    WHERE f.user_id = ?
                    ORDER BY f.rowid DESC
                    LIMIT ?;
                    """,
                    (mem_uid, max(1, min(200, int(turn_limit)))),
                ).fetchall()
            recent_turns = [
                {
                    "chat_id": str(r["chat_id"] or ""),
                    "role": str(r["role"] or ""),
                    "content": str(r["content"] or ""),
                    "created_at": str(r["created_at"] or ""),
                    "priority_pct": int(r["priority_pct"] if r["priority_pct"] is not None else 50),
                    "event_date": str(r["event_date"] or ""),
                }
                for r in rows
            ]
        except Exception as exc:
            logger.warning("Failed to fetch memory recent_turns for %s: %s", uid, exc)
    snapshot["recent_turns"] = recent_turns
    return snapshot


def _fetch_user_cases(pipeline: WakilRAGPipeline, uid: str) -> list[dict[str, Any]]:
    case_store = getattr(pipeline, "case_store", None)
    if case_store is None:
        return []
    raw_cases = case_store.list_cases(uid, include_closed=True) or []
    enriched: list[dict[str, Any]] = []
    for item in raw_cases:
        cid = str(item.get("id") or "")
        detail = case_store.get_case(uid, cid) if cid else None
        if isinstance(detail, dict):
            enriched.append(detail)
        else:
            enriched.append({**dict(item), "events": []})
    return enriched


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


@router.get("/users/{uid}/detail")
async def get_admin_user_detail(
    uid: str,
    request: Request,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Return full 360° admin inspection snapshot for a single user."""
    clean_uid = (uid or "").strip()
    if not clean_uid:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid user uid.")
    store = _get_store(request)
    settings = _get_settings(request)
    admin_emails = settings.admin_email_set()
    fb_dir = getattr(request.app.state, "firebase_admin_dir", None)

    summary = store.get_user_summary(clean_uid, admin_emails)
    auth_record: Optional[dict[str, Any]] = None
    if fb_dir is not None and hasattr(fb_dir, "get_auth_user"):
        raw_auth = await asyncio.to_thread(fb_dir.get_auth_user, clean_uid)
        if isinstance(raw_auth, dict):
            auth_record = _json_safe(raw_auth, _redact_secrets=True)
            auth_record["custom_claims"] = _json_safe(
                raw_auth.get("custom_claims") if isinstance(raw_auth.get("custom_claims"), dict) else {},
                _redact_secrets=True,
            )

    auth_email = str((auth_record or {}).get("email") or "").strip().lower()
    merged_email = summary["email"] or auth_email
    is_admin = bool(summary["is_admin"] or (merged_email and merged_email in admin_emails))
    suspended = bool(summary["suspended"]) and not is_admin
    if auth_record and auth_record.get("disabled") is True and not is_admin:
        suspended = True
    account_status = "ADMIN" if is_admin else ("SUSPENDED" if suspended else "ACTIVE")

    profile = {
        "uid": clean_uid,
        "email": merged_email,
        "display_name": (
            summary["display_name"]
            if summary["display_name"] and summary["display_name"] != clean_uid
            else (str((auth_record or {}).get("display_name") or "").strip() or merged_email or clean_uid)
        ),
        "email_verified": bool(summary["email_verified"] or (auth_record or {}).get("email_verified")),
        "account_status": account_status,
        "is_admin": is_admin,
        "suspended": suspended,
        "request_count": summary["request_count"],
        "chat_count": summary["chat_count"],
        "total_tokens": summary["total_tokens"],
        "est_cost_usd": summary["est_cost_usd"],
        "last_platform": summary["last_platform"],
        "last_app_version": summary["last_app_version"],
        "last_language": summary["last_language"],
        "feedback_up": summary["feedback_up"],
        "feedback_down": summary["feedback_down"],
        "feedback_flags": summary["feedback_flags"],
        "last_node_id": summary["last_node_id"],
        "providers": list((auth_record or {}).get("providers") or []),
        "phone_number": str((auth_record or {}).get("phone_number") or ""),
        "photo_url": str((auth_record or {}).get("photo_url") or ""),
        "firebase_disabled": bool((auth_record or {}).get("disabled", False)),
        "creation_ms": (auth_record or {}).get("creation_ms"),
        "last_sign_in_ms": (auth_record or {}).get("last_sign_in_ms"),
        "last_refresh_ms": (auth_record or {}).get("last_refresh_ms"),
        "tokens_valid_after_ms": (auth_record or {}).get("tokens_valid_after_ms"),
        "note": summary["note"],
        "first_seen_at": summary["first_seen_at"],
        "last_seen_at": summary["last_seen_at"],
    }

    usage = {
        "total_requests": summary["total_requests"],
        "total_chats": summary["total_chats"],
        "prompt_tokens": summary["prompt_tokens"],
        "completion_tokens": summary["completion_tokens"],
        "total_tokens": summary["total_tokens"],
        "total_est_cost_usd": summary["total_est_cost_usd"],
        "error_count": summary["error_count"],
        "avg_latency_ms": summary["avg_latency_ms"],
        "p95_latency_ms": summary["p95_latency_ms"],
        "stt_total": summary["stt_total"],
        "stt_gemini_hits": summary["stt_gemini_hits"],
        "stt_fallback_hits": summary["stt_fallback_hits"],
        "model_breakdown": summary["model_breakdown"],
        "language_breakdown": summary["language_breakdown"],
        "platform_breakdown": summary["platform_breakdown"],
        "app_version_breakdown": summary["app_version_breakdown"],
        "error_code_breakdown": summary["error_code_breakdown"],
    }

    api_events = store.list_user_api_events(clean_uid, limit=100)
    stt_events = store.list_user_stt_events(clean_uid, limit=50)
    feedback = store.list_user_feedback(clean_uid, limit=100)
    memory = _fetch_memory_payload(pipeline, clean_uid, turn_limit=80)
    cases = _fetch_user_cases(pipeline, clean_uid)
    chats, canvas_docs, firestore_connected = await asyncio.to_thread(
        _fetch_user_chats_and_canvas,
        fb_dir,
        clean_uid,
        chat_limit=50,
        msg_limit=100,
        canvas_limit=50,
    )

    return _json_safe(
        {
            "uid": clean_uid,
            "profile": profile,
            "auth_record": auth_record,
            "usage": usage,
            "api_events": api_events,
            "stt_events": stt_events,
            "feedback": feedback,
            "memory": memory,
            "cases": cases,
            "chats": chats,
            "canvas_docs": canvas_docs,
            "firestore_connected": firestore_connected,
        }
    )


@router.get("/users/{uid}/chats/{chat_id}")
async def get_admin_user_chat_messages(
    uid: str,
    chat_id: str,
    request: Request,
    limit: int = Query(default=500, ge=1, le=500),
) -> dict[str, Any]:
    """Return full serialized message list (up to 500) for a user's Firestore chat thread."""
    clean_uid = (uid or "").strip()
    clean_chat_id = (chat_id or "").strip()
    if not clean_uid or not clean_chat_id:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid uid or chat_id.")
    fb_dir = getattr(request.app.state, "firebase_admin_dir", None)
    client = fb_dir.get_firestore_client() if fb_dir is not None else None
    if client is None:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Firestore Admin SDK is not configured on this server.",
        )

    def _load() -> Optional[tuple[list[dict[str, Any]], int]]:
        chat_ref = client.collection("users").document(clean_uid).collection("chats").document(clean_chat_id)
        snap = chat_ref.get()
        if not getattr(snap, "exists", False):
            return None
        return _fetch_firestore_chat_messages(chat_ref, limit=limit)

    result = await asyncio.to_thread(_load)
    if result is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Chat '{clean_chat_id}' not found for user '{clean_uid}'.",
        )
    messages, total_count = result
    return _json_safe(
        {
            "uid": clean_uid,
            "chat_id": clean_chat_id,
            "message_count": total_count,
            "messages": messages,
        }
    )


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
