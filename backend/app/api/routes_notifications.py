"""FCM device token registration routes for offline/background chat reply notifications."""

from __future__ import annotations

from fastapi import APIRouter, HTTPException, Request, status
from pydantic import BaseModel, Field

router = APIRouter(prefix="/api/v1/notifications", tags=["Notifications"])


class PushTokenRequest(BaseModel):
    token: str = Field(..., min_length=16, max_length=4096)
    platform: str = Field(default="android", max_length=24)


def _resolved_uid(request: Request) -> str:
    claims = getattr(request.state, "firebase_claims", None) or {}
    uid = str(claims.get("sub") or "").strip()
    if not uid:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Authenticated user required to register notification tokens.",
        )
    return uid


@router.post("/token")
async def register_push_token(body: PushTokenRequest, request: Request) -> dict:
    """Register or refresh an FCM token for background chat reply delivery."""
    uid = _resolved_uid(request)
    state_sync = getattr(request.app.state, "state_sync", None)
    if state_sync is None or not getattr(state_sync, "enabled", False):
        return {"ok": False, "reason": "firebase_state_sync_disabled"}
    state_sync.register_push_token(uid, body.token, platform=body.platform)
    return {"ok": True}


@router.delete("/token")
async def unregister_push_token(body: PushTokenRequest, request: Request) -> dict:
    """Remove an FCM token on sign-out so replies stop pushing to this device."""
    uid = _resolved_uid(request)
    state_sync = getattr(request.app.state, "state_sync", None)
    if state_sync is not None and getattr(state_sync, "enabled", False):
        state_sync.remove_push_token(uid, body.token)
    return {"ok": True}
