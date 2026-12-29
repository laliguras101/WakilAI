"""Optional Firebase Admin SDK directory helper for the Wakil Admin Console.

Gracefully degrades when `firebase-admin` is not installed or
`FIREBASE_SERVICE_ACCOUNT_PATH` is unset/missing, so the backend always boots
cleanly while still supporting full Firebase Auth listing, disabling, and
refresh-token revocation once a service account JSON is mounted.
"""

from __future__ import annotations

import logging
import threading
from pathlib import Path
from typing import Any, Optional

logger = logging.getLogger(__name__)


class FirebaseAdminDirectory:
    """Thread-safe lazy wrapper around `firebase_admin.auth`."""

    def __init__(self, service_account_path: Optional[str] = None, project_id: Optional[str] = None) -> None:
        self._path = (service_account_path or "").strip()
        self._project_id = (project_id or "").strip() or None
        self._lock = threading.Lock()
        self._initialized = False
        self._available = False
        self._auth: Any = None
        self._app: Any = None
        self._firestore: Any = None
        self._init_error: str = ""
        self._try_init()

    @property
    def is_configured(self) -> bool:
        return self._available and self._auth is not None

    @property
    def status_note(self) -> str:
        if self.is_configured:
            return "Firebase Admin SDK connected"
        if not self._path:
            return "FIREBASE_SERVICE_ACCOUNT_PATH not configured (showing observed API users)"
        return self._init_error or "Firebase Admin SDK unavailable"

    def _try_init(self) -> None:
        with self._lock:
            if self._initialized:
                return
            self._initialized = True
            if not self._path:
                return
            cred_path = Path(self._path)
            if not cred_path.is_file():
                self._init_error = f"Service account file not found: {cred_path.name}"
                return
            try:
                import firebase_admin  # type: ignore
                from firebase_admin import auth, credentials  # type: ignore
            except ImportError:
                self._init_error = "firebase-admin package is not installed in this environment"
                return
            try:
                app_name = "wakil-admin-directory"
                try:
                    app = firebase_admin.get_app(app_name)
                except ValueError:
                    cred = credentials.Certificate(str(cred_path))
                    options = {"projectId": self._project_id} if self._project_id else None
                    app = firebase_admin.initialize_app(cred, options=options, name=app_name)
                self._auth = auth
                self._app = app
                self._available = True
            except Exception as exc:
                self._init_error = f"Failed to initialize Firebase Admin SDK: {type(exc).__name__}"
                logger.warning("Firebase Admin SDK init failed: %s", exc)

    def get_firestore_client(self) -> Any:
        """Return a cached `google.cloud.firestore.Client` bound to the Admin SDK app, or `None`."""
        if not self.is_configured:
            return None
        with self._lock:
            if self._firestore is not None:
                return self._firestore
            try:
                from firebase_admin import firestore as fb_firestore  # type: ignore

                self._firestore = fb_firestore.client(app=self._app)
                return self._firestore
            except Exception as exc:
                logger.warning("Firebase Admin Firestore client init failed: %s", exc)
                return None

    def list_auth_users(self, max_users: int = 500) -> list[dict[str, Any]]:
        """Return Firebase Auth users when configured; otherwise an empty list."""
        if not self.is_configured:
            return []
        out: list[dict[str, Any]] = []
        try:
            page = self._auth.list_users(app=self._app)
            for user in page.iterate_all():
                providers = [
                    str(getattr(p, "provider_id", "") or "")
                    for p in (getattr(user, "provider_data", None) or [])
                    if getattr(p, "provider_id", None)
                ]
                meta = getattr(user, "user_metadata", None)
                out.append(
                    {
                        "uid": str(getattr(user, "uid", "") or ""),
                        "email": str(getattr(user, "email", "") or "").strip().lower(),
                        "display_name": str(getattr(user, "display_name", "") or "").strip(),
                        "email_verified": bool(getattr(user, "email_verified", False)),
                        "disabled": bool(getattr(user, "disabled", False)),
                        "providers": providers,
                        "creation_ms": getattr(meta, "creation_timestamp", None),
                        "last_sign_in_ms": getattr(meta, "last_sign_in_timestamp", None),
                    }
                )
                if len(out) >= max_users:
                    break
        except Exception as exc:
            logger.warning("Firebase Admin list_users failed: %s", exc)
        return out

    def get_auth_user(self, uid: str) -> Optional[dict[str, Any]]:
        """Return a single Firebase Auth user record dict, or None when unavailable/not found."""
        clean_uid = (uid or "").strip()
        if not self.is_configured or not clean_uid:
            return None
        try:
            user = self._auth.get_user(clean_uid, app=self._app)
        except Exception as exc:
            if type(exc).__name__ == "UserNotFoundError":
                logger.debug("Firebase Admin user not found for %s", clean_uid)
            else:
                logger.warning("Firebase Admin get_user failed for %s: %s", clean_uid, exc)
            return None
        providers = [
            str(getattr(p, "provider_id", "") or "")
            for p in (getattr(user, "provider_data", None) or [])
            if getattr(p, "provider_id", None)
        ]
        meta = getattr(user, "user_metadata", None)
        raw_claims = getattr(user, "custom_claims", None)
        custom_claims = dict(raw_claims) if isinstance(raw_claims, dict) else {}
        return {
            "uid": str(getattr(user, "uid", "") or ""),
            "email": str(getattr(user, "email", "") or "").strip().lower(),
            "display_name": str(getattr(user, "display_name", "") or "").strip(),
            "email_verified": bool(getattr(user, "email_verified", False)),
            "disabled": bool(getattr(user, "disabled", False)),
            "phone_number": str(getattr(user, "phone_number", "") or "").strip(),
            "photo_url": str(getattr(user, "photo_url", "") or "").strip(),
            "providers": providers,
            "custom_claims": custom_claims,
            "creation_ms": getattr(meta, "creation_timestamp", None),
            "last_sign_in_ms": getattr(meta, "last_sign_in_timestamp", None),
            "last_refresh_ms": getattr(meta, "last_refresh_timestamp", None),
            "tokens_valid_after_ms": getattr(user, "tokens_valid_after_timestamp", None),
        }

    def set_user_disabled(self, uid: str, disabled: bool) -> bool:
        if not self.is_configured or not uid:
            return False
        try:
            self._auth.update_user(uid, disabled=bool(disabled), app=self._app)
            return True
        except Exception as exc:
            logger.warning("Firebase Admin update_user failed for %s: %s", uid, exc)
            return False

    def revoke_refresh_tokens(self, uid: str) -> bool:
        if not self.is_configured or not uid:
            return False
        try:
            self._auth.revoke_refresh_tokens(uid, app=self._app)
            return True
        except Exception as exc:
            logger.warning("Firebase Admin revoke_refresh_tokens failed for %s: %s", uid, exc)
            return False
