"""Shared cluster-wide Firestore state sync powered by Firebase Admin SDK.

Synchronizes the maximum practical operational state across all active WakilAI
servers without fragile peer-to-peer SQLite replication:
  - `/server_state/config`                       : shared runtime guardrails & maintenance mode
  - `/server_state/users/items/{uid}`            : shared observed user directory & suspension
  - `/server_state/feedback/items/{id}`          : shared user-flagged / disliked queue (no `up` excerpts)
  - `/server_state/audit_events/items/{id}`      : shared audit, error, config & corpus events
  - `/server_state/daily_metrics/items/{date}`   : cluster-wide atomic metric/token/cost/STT rollups
  - `/server_state/nodes/items/{node_id}`        : live server heartbeat, corpus_version & key-pool health
  - `/server_state/cases/{uid}/items/{case_id}`  : synced court case & peshi/tarekh/myad tracker

Client access to `/server_state/**` stays denied by Firestore's default-deny rule;
only backend servers holding the Admin SDK service account JSON read/write here.
When `FIREBASE_SERVICE_ACCOUNT_PATH` is not configured, every call is a clean no-op
and each server falls back seamlessly to local SQLite.
"""

from __future__ import annotations

import logging
import re
import socket
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from typing import Any, Mapping, Optional

logger = logging.getLogger(__name__)

_SAFE_KEY_RE = re.compile(r"[^a-zA-Z0-9_\-:.]")


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _safe_map_key(raw: str) -> str:
    cleaned = _SAFE_KEY_RE.sub("_", (raw or "").strip())[:64]
    return cleaned or "unknown"


def _default_node_id(configured: Optional[str]) -> str:
    raw = (configured or "").strip() or socket.gethostname() or "wakil-node"
    return _SAFE_KEY_RE.sub("-", raw).strip("-")[:48] or "wakil-node"


class _DefaultIncrement:
    """Fallback increment sentinel used only when `google.cloud.firestore` isn't imported (tests)."""

    def __init__(self, value: int | float) -> None:
        self.value = value


def _firestore_increment(value: int | float) -> Any:
    try:
        from google.cloud import firestore as gc_firestore  # type: ignore

        return gc_firestore.Increment(value)
    except Exception:
        return _DefaultIncrement(value)


class FirebaseStateSync:
    """Thread-safe, non-blocking Firestore state mirror for multi-server WakilAI deployments."""

    def __init__(
        self,
        *,
        firestore_client: Any = None,
        node_id: Optional[str] = None,
        public_url: Optional[str] = None,
        enabled: bool = True,
        cache_ttl_seconds: float = 15.0,
    ) -> None:
        self._client = firestore_client if enabled else None
        self.node_id = _default_node_id(node_id)
        self.public_url = (public_url or "").strip().rstrip("/")
        self._cache_ttl = max(1.0, float(cache_ttl_seconds))
        self._pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix="wakil-fb-sync")
        self._lock = threading.Lock()
        self._config_cache: Optional[dict[str, Any]] = None
        self._config_fetched_at = 0.0
        self._closed = False

    @property
    def enabled(self) -> bool:
        return self._client is not None and not self._closed

    @property
    def status_note(self) -> str:
        if self.enabled:
            return f"Cluster Firestore sync active (node={self.node_id})"
        return "Local SQLite only (mount FIREBASE_SERVICE_ACCOUNT_PATH to sync across servers)"

    def _submit(self, fn: Any, *args: Any, **kwargs: Any) -> None:
        if not self.enabled:
            return
        try:
            self._pool.submit(self._run_safe, fn, *args, **kwargs)
        except Exception as exc:
            logger.debug("FirebaseStateSync submit skipped: %s", exc)

    @staticmethod
    def _run_safe(fn: Any, *args: Any, **kwargs: Any) -> None:
        try:
            fn(*args, **kwargs)
        except Exception as exc:
            logger.warning("FirebaseStateSync background write failed: %s", exc)

    def close(self) -> None:
        with self._lock:
            self._closed = True
        try:
            self._pool.shutdown(wait=True, cancel_futures=False)
        except Exception:
            pass

    # ------------------------------------------------------------------
    # Shared Runtime Config (`/server_state/config`)
    # ------------------------------------------------------------------

    def get_config(self) -> Optional[dict[str, Any]]:
        if not self.enabled:
            return None
        now = time.monotonic()
        with self._lock:
            if self._config_cache is not None and (now - self._config_fetched_at) < self._cache_ttl:
                return dict(self._config_cache)
        try:
            snap = self._client.collection("server_state").document("config").get()
            if getattr(snap, "exists", False):
                data = snap.to_dict() or {}
                with self._lock:
                    self._config_cache = dict(data)
                    self._config_fetched_at = time.monotonic()
                return dict(data)
        except Exception as exc:
            logger.debug("FirebaseStateSync get_config failed: %s", exc)
        return None

    def push_config(self, config: Mapping[str, Any], *, actor_email: str = "") -> None:
        if not self.enabled:
            return
        payload = {
            **dict(config),
            "updated_at": _utc_now_iso(),
            "updated_by": (actor_email or "")[:200],
            "updated_by_node": self.node_id,
        }
        with self._lock:
            self._config_cache = dict(payload)
            self._config_fetched_at = time.monotonic()
        self._submit(
            lambda: self._client.collection("server_state").document("config").set(payload, merge=True)
        )

    # ------------------------------------------------------------------
    # Shared Users Directory (`/server_state/users/items/{uid}`)
    # ------------------------------------------------------------------

    def record_user_seen(
        self,
        *,
        uid: str,
        email: str = "",
        display_name: str = "",
        email_verified: bool = False,
        is_chat: bool = False,
    ) -> None:
        if not self.enabled or not uid:
            return
        payload: dict[str, Any] = {
            "uid": uid,
            "last_seen_at": _utc_now_iso(),
            "last_node_id": self.node_id,
            "request_count": _firestore_increment(1),
        }
        if is_chat:
            payload["chat_count"] = _firestore_increment(1)
        if email:
            payload["email"] = email.strip().lower()
        if display_name:
            payload["display_name"] = display_name.strip()
        if email_verified:
            payload["email_verified"] = True
        self._submit(
            lambda: self._client.collection("server_state")
            .document("users")
            .collection("items")
            .document(uid)
            .set(payload, merge=True)
        )

    def push_user_moderation(
        self,
        *,
        uid: str,
        suspended: Optional[bool] = None,
        note: Optional[str] = None,
    ) -> None:
        if not self.enabled or not uid:
            return
        payload: dict[str, Any] = {"uid": uid, "updated_at": _utc_now_iso()}
        if suspended is not None:
            payload["suspended"] = bool(suspended)
        if note is not None:
            payload["note"] = note.strip()[:500]
        self._submit(
            lambda: self._client.collection("server_state")
            .document("users")
            .collection("items")
            .document(uid)
            .set(payload, merge=True)
        )

    def list_users(self, *, limit: int = 500) -> Optional[list[dict[str, Any]]]:
        if not self.enabled:
            return None
        try:
            docs = (
                self._client.collection("server_state")
                .document("users")
                .collection("items")
                .limit(limit)
                .stream()
            )
            return [d.to_dict() or {} for d in docs]
        except Exception as exc:
            logger.debug("FirebaseStateSync list_users failed: %s", exc)
            return None

    # ------------------------------------------------------------------
    # Cluster-Wide Daily Metrics Rollup (`/server_state/daily_metrics/items/{date}`)
    # ------------------------------------------------------------------

    def record_api_event(
        self,
        *,
        date_key: str,
        is_chat: bool,
        is_error: bool,
        latency_ms: int,
        user_uid: str = "",
        app_version: str = "",
        platform: str = "",
        language: str = "",
        model_used: str = "",
        prompt_tokens: int = 0,
        completion_tokens: int = 0,
        total_tokens: int = 0,
        est_cost_usd: float = 0.0,
        used_rag: bool = False,
        used_nkp: bool = False,
        used_web: bool = False,
        error_code: str = "",
    ) -> None:
        if not self.enabled:
            return
        update: dict[str, Any] = {
            "date_key": date_key,
            "updated_at": _utc_now_iso(),
            "total_requests": _firestore_increment(1),
            "latency_sum_ms": _firestore_increment(max(0, int(latency_ms))),
            f"nodes.{_safe_map_key(self.node_id)}": _firestore_increment(1),
        }
        if is_chat:
            update["total_chats"] = _firestore_increment(1)
            if used_rag:
                update["rag_chats"] = _firestore_increment(1)
            if used_nkp:
                update["nkp_chats"] = _firestore_increment(1)
            if used_web:
                update["web_chats"] = _firestore_increment(1)
        if is_error:
            update["total_errors"] = _firestore_increment(1)
        if prompt_tokens:
            update["prompt_tokens"] = _firestore_increment(int(prompt_tokens))
        if completion_tokens:
            update["completion_tokens"] = _firestore_increment(int(completion_tokens))
        if total_tokens:
            update["total_tokens"] = _firestore_increment(int(total_tokens))
        if est_cost_usd:
            update["est_cost_usd"] = _firestore_increment(round(float(est_cost_usd), 6))
        if model_used:
            update[f"models.{_safe_map_key(model_used)}"] = _firestore_increment(1)
        if language:
            update[f"languages.{_safe_map_key(language)}"] = _firestore_increment(1)
        if platform:
            update[f"platforms.{_safe_map_key(platform)}"] = _firestore_increment(1)
        if app_version:
            update[f"app_versions.{_safe_map_key(app_version)}"] = _firestore_increment(1)
        if error_code:
            update[f"error_codes.{_safe_map_key(error_code)}"] = _firestore_increment(1)

        shard_id = f"{date_key}__{_safe_map_key(self.node_id)}"

        def _write() -> None:
            self._client.collection("server_state").document("daily_metrics").collection("items").document(
                shard_id
            ).set(update, merge=True)
            if user_uid and (total_tokens or est_cost_usd or platform or app_version or language):
                u_patch: dict[str, Any] = {
                    "uid": user_uid,
                    "last_node_id": self.node_id,
                    "last_seen_at": _utc_now_iso(),
                }
                if total_tokens:
                    u_patch["total_tokens"] = _firestore_increment(int(total_tokens))
                if est_cost_usd:
                    u_patch["est_cost_usd"] = _firestore_increment(round(float(est_cost_usd), 6))
                if platform:
                    u_patch["last_platform"] = platform
                if app_version:
                    u_patch["last_app_version"] = app_version
                if language:
                    u_patch["last_language"] = language
                self._client.collection("server_state").document("users").collection("items").document(
                    user_uid
                ).set(u_patch, merge=True)

        self._submit(_write)

    def record_stt_event(self, *, date_key: str, used_fallback: bool, ok: bool) -> None:
        if not self.enabled:
            return
        patch: dict[str, Any] = {
            "date_key": date_key,
            "stt_total": _firestore_increment(1),
        }
        if not used_fallback and ok:
            patch["stt_gemini_hits"] = _firestore_increment(1)
        if used_fallback:
            patch["stt_fallback_hits"] = _firestore_increment(1)
        shard_id = f"{date_key}__{_safe_map_key(self.node_id)}"
        self._submit(
            lambda: self._client.collection("server_state")
            .document("daily_metrics")
            .collection("items")
            .document(shard_id)
            .set(patch, merge=True)
        )

    def get_daily_metrics(self, date_keys: list[str]) -> Optional[list[dict[str, Any]]]:
        if not self.enabled:
            return None
        by_date: dict[str, dict[str, Any]] = {}
        try:
            col = self._client.collection("server_state").document("daily_metrics").collection("items")
            wanted = set(date_keys)
            for snap in col.stream():
                data = snap.to_dict() or {}
                dk = str(data.get("date_key") or snap.id.split("__", 1)[0])
                if dk not in wanted:
                    continue
                acc = by_date.setdefault(dk, {"date_key": dk})
                for k, v in data.items():
                    if k in ("date_key", "updated_at"):
                        if k == "updated_at" and str(v) > str(acc.get("updated_at") or ""):
                            acc[k] = v
                    elif isinstance(v, dict):
                        sub = acc.setdefault(k, {})
                        for sk, sv in v.items():
                            if isinstance(sv, (int, float)):
                                sub[sk] = sub.get(sk, 0) + sv
                    elif isinstance(v, (int, float)):
                        acc[k] = acc.get(k, 0) + v
            return [by_date[dk] for dk in date_keys if dk in by_date]
        except Exception as exc:
            logger.debug("FirebaseStateSync get_daily_metrics failed: %s", exc)
            return None

    # ------------------------------------------------------------------
    # Shared Feedback Queue & Audit Log
    # ------------------------------------------------------------------

    def record_feedback(self, item: Mapping[str, Any]) -> None:
        if not self.enabled:
            return
        rating = str(item.get("rating") or "").lower()
        doc_id = f"{self.node_id}_{item.get('id') or uuid.uuid4().hex[:8]}"
        keep_excerpt = rating in ("down", "flag")
        payload = {
            "doc_id": doc_id,
            "node_id": self.node_id,
            "local_id": int(item.get("id") or 0),
            "ts_iso": str(item.get("ts_iso") or _utc_now_iso()),
            "user_uid": str(item.get("user_uid") or ""),
            "user_email": str(item.get("user_email") or ""),
            "chat_id": str(item.get("chat_id") or ""),
            "message_id": str(item.get("message_id") or ""),
            "rating": rating,
            "reason": str(item.get("reason") or "")[:400],
            "model_used": str(item.get("model_used") or "")[:80],
            "query_excerpt": str(item.get("query_excerpt") or "")[:600] if keep_excerpt else "",
            "response_excerpt": str(item.get("response_excerpt") or "")[:1200] if keep_excerpt else "",
            "citations": list(item.get("citations") or [])[:10] if keep_excerpt else [],
            "resolved": bool(item.get("resolved", rating == "up")),
            "resolution_note": str(item.get("resolution_note") or "")[:400],
            "resolved_at": str(item.get("resolved_at") or ""),
            "resolved_by": str(item.get("resolved_by") or ""),
        }
        self._submit(
            lambda: self._client.collection("server_state")
            .document("feedback")
            .collection("items")
            .document(doc_id)
            .set(payload, merge=True)
        )
        uid = payload["user_uid"]
        if uid and rating in ("up", "down", "flag"):
            field = "feedback_up" if rating == "up" else ("feedback_flags" if rating == "flag" else "feedback_down")
            self._submit(
                lambda: self._client.collection("server_state")
                .document("users")
                .collection("items")
                .document(uid)
                .set({"uid": uid, field: _firestore_increment(1)}, merge=True)
            )

    def record_audit_event(
        self,
        *,
        code: str,
        title: str,
        actor_email: str = "",
        is_alert: bool = False,
    ) -> None:
        if not self.enabled:
            return
        doc_id = f"{int(time.time() * 1000)}_{self.node_id}_{uuid.uuid4().hex[:6]}"
        payload = {
            "id": doc_id,
            "node_id": self.node_id,
            "ts_iso": _utc_now_iso(),
            "code": code.upper()[:16],
            "title": title[:300],
            "actor_email": actor_email[:200],
            "is_alert": bool(is_alert),
        }
        self._submit(
            lambda: self._client.collection("server_state")
            .document("audit_events")
            .collection("items")
            .document(doc_id)
            .set(payload)
        )

    # ------------------------------------------------------------------
    # Live Node Heartbeat & Registry Sync
    # ------------------------------------------------------------------

    def push_node_heartbeat(self, info: Mapping[str, Any], *, sync_public: bool = True) -> None:
        if not self.enabled:
            return
        now_iso = _utc_now_iso()
        active = bool(info.get("active", True))
        status_str = str(info.get("status") or ("ok" if active else "offline")).strip().lower()
        payload = {
            **dict(info),
            "node_id": self.node_id,
            "public_url": self.public_url,
            "active": active,
            "status": status_str,
            "offline_reason": "" if active else str(info.get("offline_reason") or "degraded")[:80],
            "last_poll_at": now_iso,
            "last_heartbeat_at": now_iso,
        }
        self._submit(
            lambda: self._client.collection("server_state")
            .document("nodes")
            .collection("items")
            .document(self.node_id)
            .set(payload, merge=True)
        )
        if sync_public and self.public_url.startswith("https://"):
            self._submit(self._publish_node_poll_to_registry, payload)

    def mark_node_offline(self, *, reason: str = "shutdown") -> None:
        """Synchronously emit an offline poll so clients disable this server immediately."""
        if not self.enabled:
            return
        now_iso = _utc_now_iso()
        payload = {
            "node_id": self.node_id,
            "public_url": self.public_url,
            "active": False,
            "status": "offline",
            "offline_reason": str(reason)[:80],
            "last_poll_at": now_iso,
            "last_heartbeat_at": now_iso,
        }
        self._run_safe(
            lambda: self._client.collection("server_state")
            .document("nodes")
            .collection("items")
            .document(self.node_id)
            .set(payload, merge=True)
        )
        if self.public_url.startswith("https://"):
            self._run_safe(self._publish_node_poll_to_registry, payload)

    def _publish_node_poll_to_registry(self, payload: Mapping[str, Any]) -> None:
        url = str(payload.get("public_url") or self.public_url or "").strip().rstrip("/")
        if not url.startswith("https://"):
            return
        node_key = _safe_map_key(self.node_id)
        doc_ref = self._client.collection("app_config").document("backend_nodes")
        poll_entry = {
            "url": url,
            "node_id": self.node_id,
            "active": bool(payload.get("active", True)),
            "status": str(payload.get("status") or "ok"),
            "last_poll_at": str(payload.get("last_poll_at") or _utc_now_iso()),
            "corpus_version": str(payload.get("corpus_version") or ""),
        }
        urls: list[str] = []
        try:
            snap = doc_ref.get()
            if getattr(snap, "exists", False):
                existing = snap.to_dict() or {}
                for item in (existing.get("urls") or []):
                    clean = str(item).strip().rstrip("/")
                    if clean.startswith("https://") and clean not in urls:
                        urls.append(clean)
        except Exception:
            pass
        if url not in urls and len(urls) < 20:
            urls.append(url)
        doc_ref.set(
            {
                "urls": urls,
                "nodes": {node_key: poll_entry},
                "updatedAt": datetime.now(timezone.utc),
            },
            merge=True,
        )

    def list_nodes(self) -> list[dict[str, Any]]:
        if not self.enabled:
            return []
        try:
            docs = (
                self._client.collection("server_state")
                .document("nodes")
                .collection("items")
                .stream()
            )
            return [d.to_dict() or {} for d in docs]
        except Exception as exc:
            logger.debug("FirebaseStateSync list_nodes failed: %s", exc)
            return []

    def sync_public_registry(self, *, max_age_minutes: int = 10) -> dict[str, Any]:
        """Publish recently active HTTPS node URLs and live activeness polls into `/app_config/backend_nodes`."""
        if not self.enabled:
            return {"synced": False, "reason": "firebase_state_sync_disabled", "urls": []}
        cutoff = datetime.now(timezone.utc) - timedelta(minutes=max(1, max_age_minutes))
        urls: list[str] = []
        nodes_map: dict[str, dict[str, Any]] = {}
        for node in self.list_nodes():
            url = str(node.get("public_url") or "").strip().rstrip("/")
            if not url.startswith("https://"):
                continue
            hb = str(node.get("last_poll_at") or node.get("last_heartbeat_at") or "").strip()
            active = bool(node.get("active", True)) and str(node.get("status") or "ok").lower() == "ok"
            try:
                if hb and datetime.fromisoformat(hb.replace("Z", "+00:00")) < cutoff:
                    active = False
            except Exception:
                continue
            node_id = str(node.get("node_id") or "")
            if node_id:
                nodes_map[_safe_map_key(node_id)] = {
                    "url": url,
                    "node_id": node_id,
                    "active": active,
                    "status": "ok" if active else "offline",
                    "last_poll_at": hb or _utc_now_iso(),
                    "corpus_version": str(node.get("corpus_version") or ""),
                }
            if active and url not in urls:
                urls.append(url)
            if len(urls) >= 20:
                break
        if not urls and not nodes_map:
            return {"synced": False, "reason": "no_active_https_nodes", "urls": []}
        self._client.collection("app_config").document("backend_nodes").set(
            {"urls": urls, "nodes": nodes_map, "updatedAt": datetime.now(timezone.utc)},
            merge=True,
        )
        return {"synced": True, "urls": urls, "nodes": nodes_map}

    # ------------------------------------------------------------------
    # Court Case Sync (`/server_state/cases/{uid}/items/{case_id}`)
    # ------------------------------------------------------------------

    def upsert_case(self, user_id: str, case: Mapping[str, Any]) -> None:
        if not self.enabled or not user_id or not case.get("id"):
            return
        cid = str(case["id"])
        payload = {**dict(case), "updated_by_node": self.node_id}
        self._submit(
            lambda: self._client.collection("server_state")
            .document("cases")
            .collection(user_id)
            .document(cid)
            .set(payload, merge=True)
        )

    def delete_case(self, user_id: str, case_id: str) -> None:
        if not self.enabled or not user_id or not case_id:
            return
        self._submit(
            lambda: self._client.collection("server_state")
            .document("cases")
            .collection(user_id)
            .document(case_id)
            .delete()
        )

    # ------------------------------------------------------------------
    # Dated Memory & Prefs Sync (`/server_state/memory/{uid}/items/{entry_id}`)
    # ------------------------------------------------------------------

    def upsert_memory_entry(self, user_id: str, entry: Mapping[str, Any]) -> None:
        if not self.enabled or not user_id or not entry.get("id"):
            return
        eid = str(entry["id"])
        payload = {**dict(entry), "updated_by_node": self.node_id}
        self._submit(
            lambda: self._client.collection("server_state")
            .document("memory")
            .collection(user_id)
            .document(eid)
            .set(payload, merge=True)
        )

    def delete_memory_entry(self, user_id: str, entry_id: str) -> None:
        if not self.enabled or not user_id or not entry_id:
            return
        self._submit(
            lambda: self._client.collection("server_state")
            .document("memory")
            .collection(user_id)
            .document(entry_id)
            .delete()
        )

    def list_memory_entries(self, user_id: str, *, limit: int = 200) -> Optional[list[dict[str, Any]]]:
        if not self.enabled or not user_id:
            return None
        try:
            docs = (
                self._client.collection("server_state")
                .document("memory")
                .collection(user_id)
                .limit(limit)
                .stream()
            )
            return [d.to_dict() or {} for d in docs]
        except Exception as exc:
            logger.debug("FirebaseStateSync list_memory_entries failed: %s", exc)
            return None

    def clear_memory_entries(self, user_id: str) -> None:
        if not self.enabled or not user_id:
            return

        def _wipe() -> None:
            col = self._client.collection("server_state").document("memory").collection(user_id)
            for snap in col.stream():
                snap.reference.delete() if hasattr(snap, "reference") else col.document(snap.id).delete()

        self._submit(_wipe)

    def push_memory_prefs(self, user_id: str, prefs: Mapping[str, Any]) -> None:
        if not self.enabled or not user_id:
            return
        payload = {**dict(prefs), "updated_by_node": self.node_id}
        self._submit(
            lambda: self._client.collection("server_state")
            .document("memory_prefs")
            .collection("items")
            .document(user_id)
            .set(payload, merge=True)
        )

    def get_memory_prefs(self, user_id: str) -> Optional[dict[str, Any]]:
        if not self.enabled or not user_id:
            return None
        try:
            snap = (
                self._client.collection("server_state")
                .document("memory_prefs")
                .collection("items")
                .document(user_id)
                .get()
            )
            if getattr(snap, "exists", False):
                return snap.to_dict() or {}
        except Exception as exc:
            logger.debug("FirebaseStateSync get_memory_prefs failed: %s", exc)
        return None

    # ------------------------------------------------------------------
    # Canvas Documents Sync (`/server_state/canvas_docs/{uid}/{doc_id}`)
    # ------------------------------------------------------------------

    def upsert_canvas_doc(self, user_id: str, doc: Mapping[str, Any]) -> None:
        if not self.enabled or not user_id:
            return
        doc_id = str(doc.get("doc_id") or doc.get("id") or "").strip()
        if not doc_id:
            return
        content_md = str(doc.get("content_markdown") or doc.get("contentMarkdown") or "")
        word_count = int(doc.get("wordCount") or len(content_md.split())) if content_md.strip() else 0
        payload = {
            "id": doc_id,
            "user_id": user_id,
            "title": str(doc.get("title") or "Untitled Document").strip()[:200],
            "docType": str(doc.get("doc_type") or doc.get("docType") or "document").strip()[:60],
            "language": str(doc.get("language") or "EN").strip()[:12],
            "wordCount": word_count,
            "summary": str(doc.get("summary") or doc.get("change_summary") or "").strip()[:1000],
            "citations": [str(c) for c in (doc.get("citations") or [])[:20]],
            "chatId": str(doc.get("chat_id") or doc.get("chatId") or "").strip()[:128],
            "contentMarkdown": content_md[:60000],
            "updatedAt": str(doc.get("updated_at") or doc.get("updatedAt") or _utc_now_iso()),
            "updated_by_node": self.node_id,
        }
        self._submit(
            lambda: self._client.collection("server_state")
            .document("canvas_docs")
            .collection(user_id)
            .document(doc_id)
            .set(payload, merge=True)
        )

    def list_canvas_docs(self, user_id: str, *, limit: int = 50) -> list[dict[str, Any]]:
        if not self.enabled or not user_id:
            return []
        try:
            docs = (
                self._client.collection("server_state")
                .document("canvas_docs")
                .collection(user_id)
                .limit(limit)
                .stream()
            )
            return [d.to_dict() or {} for d in docs]
        except Exception as exc:
            logger.debug("FirebaseStateSync list_canvas_docs failed: %s", exc)
            return []

    # ------------------------------------------------------------------
    # FCM Push Notification Tokens & Offline Chat Reply Delivery
    # ------------------------------------------------------------------

    def register_push_token(self, user_id: str, token: str, *, platform: str = "android") -> None:
        import hashlib

        uid = (user_id or "").strip()
        tok = (token or "").strip()
        if not self.enabled or not uid or not tok:
            return
        tok_id = hashlib.sha256(tok.encode("utf-8")).hexdigest()[:24]
        self._submit(
            lambda: self._client.collection("server_state")
            .document("push_tokens")
            .collection(uid)
            .document(tok_id)
            .set(
                {
                    "token": tok,
                    "platform": (platform or "android").strip().lower()[:24],
                    "node_id": self.node_id,
                    "updated_at": _utc_now_iso(),
                },
                merge=True,
            )
        )

    def remove_push_token(self, user_id: str, token: str) -> None:
        import hashlib

        uid = (user_id or "").strip()
        tok = (token or "").strip()
        if not self.enabled or not uid or not tok:
            return
        tok_id = hashlib.sha256(tok.encode("utf-8")).hexdigest()[:24]
        self._submit(
            lambda: self._client.collection("server_state")
            .document("push_tokens")
            .collection(uid)
            .document(tok_id)
            .delete()
        )

    def send_chat_reply_push(
        self,
        user_id: str,
        *,
        chat_id: str,
        reply_text: str,
        title: str = "Wakil replied",
    ) -> None:
        """Send background FCM push notification when a chat reply finishes while app is off/backgrounded."""
        uid = (user_id or "").strip()
        if not self.enabled or not uid:
            return
        clean = re.sub(r"<wakil-choices\b[^>]*>[\s\S]*?(?:</wakil-choices>|$)", "", reply_text or "", flags=re.I)
        clean = re.sub(r"<canvas-doc\b[^>]*>[\s\S]*?(?:</canvas-doc>|$)", "[Draft ready in Canvas]", clean, flags=re.I)
        clean = re.sub(r"[*_`#]+", "", clean)
        clean = re.sub(r"\s+", " ", clean).strip()
        preview = (clean[:157] + "…") if len(clean) > 160 else (clean or "Your legal answer is ready.")

        def _send() -> None:
            from firebase_admin import messaging  # type: ignore

            col = self._client.collection("server_state").document("push_tokens").collection(uid)
            snaps = list(col.limit(10).stream())
            if not snaps:
                return
            tok_refs = []
            tokens = []
            for snap in snaps:
                data = snap.to_dict() or {}
                tok = str(data.get("token") or "").strip()
                if tok:
                    tokens.append(tok)
                    tok_refs.append(snap.reference)
            if not tokens:
                return
            msg = messaging.MulticastMessage(
                tokens=tokens,
                notification=messaging.Notification(title=title[:80], body=preview),
                data={
                    "type": "chat_reply",
                    "chat_id": str(chat_id or "default")[:128],
                },
                android=messaging.AndroidConfig(
                    priority="high",
                    notification=messaging.AndroidNotification(
                        channel_id="wakil_replies",
                        priority="high",
                    ),
                ),
            )
            resp = messaging.send_each_for_multicast(msg)
            for ref, item in zip(tok_refs, resp.responses):
                if not item.success and item.exception is not None:
                    code = type(item.exception).__name__
                    if code in ("UnregisteredError", "SenderIdMismatchError", "InvalidArgumentError"):
                        try:
                            ref.delete()
                        except Exception:
                            pass

        self._submit(_send)

    def save_detached_chat_reply(
        self,
        user_id: str,
        *,
        chat_id: str,
        reply_text: str,
        citations: Optional[list[str]] = None,
        has_canvas_doc: bool = False,
        canvas_doc_id: str = "",
    ) -> None:
        """Persist a reply completed after client disconnect into Firestore so it awaits the user."""
        uid = (user_id or "").strip()
        cid = (chat_id or "").strip()[:128]
        content = (reply_text or "").strip()[:10000]
        if not self.enabled or not uid or not cid or cid == "default" or not content:
            return
        safe_cits = [str(c)[:200] for c in (citations or [])[:10] if str(c).strip()]
        msg_id = f"bg_{int(time.time() * 1000)}_{uuid.uuid4().hex[:6]}"
        now_dt = datetime.now(timezone.utc)

        def _save() -> None:
            chat_ref = self._client.collection("users").document(uid).collection("chats").document(cid)
            snap = chat_ref.get()
            if not getattr(snap, "exists", False):
                return
            chat_ref.collection("messages").document(msg_id).set(
                {
                    "userId": uid,
                    "chatId": cid,
                    "sender": "ASSISTANT",
                    "content": content,
                    "citations": safe_cits,
                    "hasCanvasDoc": bool(has_canvas_doc),
                    "canvasDocId": str(canvas_doc_id or "")[:128],
                    "flagged": False,
                    "createdAt": now_dt,
                }
            )
            chat_ref.set(
                {
                    "lastMessage": content[:5000],
                    "updatedAt": now_dt,
                },
                merge=True,
            )

        self._submit(_save)

    # ------------------------------------------------------------------
    # App Release Sync (`/server_state/app_release`)
    # ------------------------------------------------------------------

    def set_app_release(self, manifest: Mapping[str, Any]) -> None:
        if not self.enabled:
            return
        payload = dict(manifest)
        payload["updated_by_node"] = self.node_id
        payload.setdefault("updated_by_node_url", self.public_url)
        payload["synced_at"] = _utc_now_iso()
        self._submit(
            lambda: self._client.collection("server_state")
            .document("app_release")
            .set(payload, merge=True)
        )

    def get_app_release(self) -> Optional[dict[str, Any]]:
        if not self.enabled:
            return None
        try:
            snap = (
                self._client.collection("server_state")
                .document("app_release")
                .get()
            )
            if getattr(snap, "exists", False):
                data = snap.to_dict()
                return dict(data) if isinstance(data, dict) else None
        except Exception as exc:
            logger.debug("FirebaseStateSync get_app_release failed: %s", exc)
        return None
