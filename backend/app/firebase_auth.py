"""Optional Firebase ID token verification for FastAPI routes."""

from __future__ import annotations

import asyncio
import hashlib
import threading
import time
from collections import OrderedDict
from functools import lru_cache
from typing import Any, Optional

from fastapi import HTTPException, Request, status
from google.auth.transport.requests import Request as GoogleAuthRequest
from google.oauth2 import id_token

from app.config import Settings, get_settings

_JWT_CACHE_MAX = 512
_JWT_CACHE_TTL_SECONDS = 60.0
_jwt_cache_lock = threading.Lock()
_jwt_cache: OrderedDict[str, tuple[float, dict[str, Any]]] = OrderedDict()


@lru_cache(maxsize=1)
def _google_request_adapter() -> GoogleAuthRequest:
    """Return a cached HTTP transport adapter for Google public certificate fetches."""
    return GoogleAuthRequest()


def _jwt_cache_key(token: str, project_id: str) -> str:
    return hashlib.sha256(f"{project_id}:{token}".encode("utf-8")).hexdigest()


def _get_cached_claims(token: str, project_id: str) -> Optional[dict[str, Any]]:
    key = _jwt_cache_key(token, project_id)
    now = time.monotonic()
    with _jwt_cache_lock:
        entry = _jwt_cache.get(key)
        if entry is None:
            return None
        expires_at, claims = entry
        if now >= expires_at:
            _jwt_cache.pop(key, None)
            return None
        _jwt_cache.move_to_end(key)
        return dict(claims)


def _set_cached_claims(token: str, project_id: str, claims: dict[str, Any]) -> None:
    now_wall = time.time()
    exp = float(claims.get("exp") or 0.0)
    remaining = max(0.0, exp - now_wall - 5.0) if exp else _JWT_CACHE_TTL_SECONDS
    ttl = min(_JWT_CACHE_TTL_SECONDS, remaining)
    if ttl <= 0.0:
        return
    key = _jwt_cache_key(token, project_id)
    with _jwt_cache_lock:
        _jwt_cache[key] = (time.monotonic() + ttl, dict(claims))
        _jwt_cache.move_to_end(key)
        while len(_jwt_cache) > _JWT_CACHE_MAX:
            _jwt_cache.popitem(last=False)


def clear_jwt_cache() -> None:
    """Clear the verified JWT micro-cache (useful in tests)."""
    with _jwt_cache_lock:
        _jwt_cache.clear()


def verify_firebase_id_token(token: str, project_id: str) -> dict[str, Any]:
    """Verify a Firebase Auth ID JWT against Google's public certs (with 60s TTL cache)."""
    cached = _get_cached_claims(token, project_id)
    if cached is not None:
        return cached
    claims = id_token.verify_firebase_token(
        token,
        _google_request_adapter(),
        audience=project_id,
    )
    if not isinstance(claims, dict) or not claims.get("sub"):
        raise ValueError("Invalid Firebase token payload.")
    _set_cached_claims(token, project_id, claims)
    return claims


async def verify_firebase_if_required(
    request: Request,
) -> Optional[dict[str, Any]]:
    """Enforce Firebase Auth only when `FIREBASE_AUTH_REQUIRED=true` in settings."""
    settings = getattr(request.app.state, "settings", None) or get_settings()
    if not settings.firebase_auth_required:
        return None

    existing = getattr(request.state, "firebase_claims", None)
    if isinstance(existing, dict) and existing.get("sub"):
        return existing

    project_id = (settings.firebase_project_id or "").strip()
    if not project_id:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="FIREBASE_AUTH_REQUIRED=true requires FIREBASE_PROJECT_ID.",
        )

    auth_header = request.headers.get("Authorization", "").strip()
    if not auth_header.lower().startswith("bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing Bearer Firebase ID token.",
        )

    token = auth_header[7:].strip()
    if not token:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Empty Bearer Firebase ID token.",
        )

    try:
        claims = await asyncio.to_thread(verify_firebase_id_token, token, project_id)
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"Invalid Firebase ID token: {exc}",
        ) from exc

    request.state.firebase_claims = claims
    admin_store = getattr(request.app.state, "admin_store", None)
    if admin_store is not None:
        uid = str(claims.get("sub") or "")
        email = str(claims.get("email") or "").strip().lower()
        name = str(claims.get("name") or "").strip()
        email_verified = claims.get("email_verified") is True
        is_chat = request.url.path.startswith("/api/v1/chat") or request.url.path.startswith("/v1/chat")
        if hasattr(admin_store, "record_user_seen_async"):
            suspended = admin_store.record_user_seen_async(
                uid=uid,
                email=email,
                display_name=name,
                email_verified=email_verified,
                is_chat=is_chat,
            )
        else:
            suspended = admin_store.record_user_seen(
                uid=uid,
                email=email,
                display_name=name,
                email_verified=email_verified,
                is_chat=is_chat,
            )
        is_admin = (claims.get("admin") is True) or (
            email and email_verified and email in settings.admin_email_set()
        )
        if suspended and not is_admin:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Account suspended by administrator.",
            )
    return claims


async def require_admin_if_required(
    request: Request,
) -> Optional[dict[str, Any]]:
    """Enforce admin-only access on corpus/ingestion routes when auth is required."""
    settings = getattr(request.app.state, "settings", None) or get_settings()
    if not settings.firebase_auth_required:
        return None

    claims = await verify_firebase_if_required(request)
    if not claims:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing Bearer Firebase ID token.",
        )

    if claims.get("admin") is True:
        return claims

    email = str(claims.get("email") or "").strip().lower()
    email_verified = claims.get("email_verified") is True
    if email and email_verified and email in settings.admin_email_set():
        return claims

    raise HTTPException(
        status_code=status.HTTP_403_FORBIDDEN,
        detail="Admin privileges required.",
    )
