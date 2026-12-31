"""Persistent SQLite store for real Admin Console telemetry, observed users, audit logs, and runtime config."""

from __future__ import annotations

import json
import math
import queue
import sqlite3
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Optional

NEPAL_TZ = timezone(timedelta(hours=5, minutes=45))
_DAY_SHORT = ("M", "T", "W", "T", "F", "S", "S")
_DAY_FULL = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")

DEFAULT_RUNTIME_CONFIG: dict[str, Any] = {
    "strict_grounding": False,
    "maintenance_mode": False,
    "default_temperature": 0.2,
    "default_max_tokens": 2048,
    "retention_days": 30,
    "system_prompt_override": "",
}

# Approximate blended USD per 1M tokens for operational cost tracking.
_MODEL_PRICING_PER_1M: tuple[tuple[str, float, float], ...] = (
    ("gemini-4-helium", 1.25, 5.0),
    ("gemini-4-hydrogen", 0.30, 1.5),
    ("gemini-4-live", 3.00, 12.0),
    ("gemini-3.5-flash", 0.15, 0.6),
    ("gemini-3.1-flash", 0.10, 0.4),
    ("gemini-2.5-pro", 1.25, 10.0),
    ("gemini-2.5-flash", 0.15, 0.6),
    ("gpt-4o-mini", 0.15, 0.6),
    ("gpt-4o", 2.50, 10.0),
)


def estimate_cost_usd(model: str, prompt_tokens: int, completion_tokens: int) -> float:
    low = (model or "").strip().lower()
    in_rate, out_rate = 0.30, 1.20
    for prefix, ir, orate in _MODEL_PRICING_PER_1M:
        if prefix in low:
            in_rate, out_rate = ir, orate
            break
    cost = (max(0, prompt_tokens) * in_rate + max(0, completion_tokens) * out_rate) / 1_000_000.0
    return round(cost, 6)


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _nepal_date_key(dt: Optional[datetime] = None) -> str:
    ref = dt or datetime.now(timezone.utc)
    return ref.astimezone(NEPAL_TZ).strftime("%Y-%m-%d")


class AdminTelemetryStore:
    """Thread-safe SQLite store backing `/api/v1/admin/*` endpoints."""

    def __init__(self, db_path: Path, *, state_sync: Any = None) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._started_at = time.monotonic()
        self._state_sync = state_sync
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._suspended_lock = threading.Lock()
        self._suspended_uids: set[str] = set()
        self._write_queue: queue.Queue[Optional[tuple[str, dict[str, Any]]]] = queue.Queue(maxsize=4096)
        self._dropped_writes = 0
        self._init_schema()
        self._load_suspended_cache()
        self._writer_stop = threading.Event()
        self._writer_thread = threading.Thread(
            target=self._writer_loop,
            name="wakil-admin-writer",
            daemon=True,
        )
        self._writer_thread.start()

    def attach_state_sync(self, state_sync: Any) -> None:
        """Attach an optional FirebaseStateSync mirror for cluster-wide operational state."""
        self._state_sync = state_sync

    def _init_schema(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute("PRAGMA synchronous=NORMAL;")
            self._conn.execute("PRAGMA busy_timeout=5000;")
            self._conn.execute("PRAGMA mmap_size=67108864;")
            self._conn.execute("PRAGMA cache_size=-32000;")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS api_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts_iso TEXT NOT NULL,
                    date_key TEXT NOT NULL,
                    method TEXT NOT NULL,
                    path TEXT NOT NULL,
                    status_code INTEGER NOT NULL,
                    latency_ms INTEGER NOT NULL,
                    user_uid TEXT,
                    user_email TEXT,
                    is_error INTEGER NOT NULL DEFAULT 0,
                    is_chat INTEGER NOT NULL DEFAULT 0,
                    detail TEXT NOT NULL DEFAULT ''
                );
                """
            )
            self._ensure_columns(
                "api_events",
                {
                    "app_version": "TEXT NOT NULL DEFAULT ''",
                    "platform": "TEXT NOT NULL DEFAULT ''",
                    "language": "TEXT NOT NULL DEFAULT ''",
                    "model_used": "TEXT NOT NULL DEFAULT ''",
                    "prompt_tokens": "INTEGER NOT NULL DEFAULT 0",
                    "completion_tokens": "INTEGER NOT NULL DEFAULT 0",
                    "total_tokens": "INTEGER NOT NULL DEFAULT 0",
                    "est_cost_usd": "REAL NOT NULL DEFAULT 0.0",
                    "used_rag": "INTEGER NOT NULL DEFAULT 0",
                    "used_nkp": "INTEGER NOT NULL DEFAULT 0",
                    "used_web": "INTEGER NOT NULL DEFAULT 0",
                    "error_code": "TEXT NOT NULL DEFAULT ''",
                },
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_api_events_date ON api_events(date_key);"
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_api_events_user ON api_events(user_uid, id DESC);"
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS observed_users (
                    uid TEXT PRIMARY KEY,
                    email TEXT NOT NULL DEFAULT '',
                    display_name TEXT NOT NULL DEFAULT '',
                    email_verified INTEGER NOT NULL DEFAULT 0,
                    first_seen_at TEXT NOT NULL,
                    last_seen_at TEXT NOT NULL,
                    request_count INTEGER NOT NULL DEFAULT 0,
                    chat_count INTEGER NOT NULL DEFAULT 0,
                    suspended INTEGER NOT NULL DEFAULT 0,
                    note TEXT NOT NULL DEFAULT ''
                );
                """
            )
            self._ensure_columns(
                "observed_users",
                {
                    "total_tokens": "INTEGER NOT NULL DEFAULT 0",
                    "est_cost_usd": "REAL NOT NULL DEFAULT 0.0",
                    "last_platform": "TEXT NOT NULL DEFAULT ''",
                    "last_app_version": "TEXT NOT NULL DEFAULT ''",
                    "last_language": "TEXT NOT NULL DEFAULT ''",
                    "feedback_up": "INTEGER NOT NULL DEFAULT 0",
                    "feedback_down": "INTEGER NOT NULL DEFAULT 0",
                    "feedback_flags": "INTEGER NOT NULL DEFAULT 0",
                },
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS feedback_flags (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts_iso TEXT NOT NULL,
                    user_uid TEXT NOT NULL DEFAULT '',
                    user_email TEXT NOT NULL DEFAULT '',
                    chat_id TEXT NOT NULL DEFAULT '',
                    message_id TEXT NOT NULL DEFAULT '',
                    rating TEXT NOT NULL,
                    reason TEXT NOT NULL DEFAULT '',
                    model_used TEXT NOT NULL DEFAULT '',
                    query_excerpt TEXT NOT NULL DEFAULT '',
                    response_excerpt TEXT NOT NULL DEFAULT '',
                    citations_json TEXT NOT NULL DEFAULT '[]',
                    resolved INTEGER NOT NULL DEFAULT 0,
                    resolution_note TEXT NOT NULL DEFAULT '',
                    resolved_at TEXT NOT NULL DEFAULT '',
                    resolved_by TEXT NOT NULL DEFAULT ''
                );
                """
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS stt_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts_iso TEXT NOT NULL,
                    date_key TEXT NOT NULL,
                    user_uid TEXT NOT NULL DEFAULT '',
                    model_used TEXT NOT NULL DEFAULT '',
                    mode TEXT NOT NULL DEFAULT '',
                    locale TEXT NOT NULL DEFAULT '',
                    latency_ms INTEGER NOT NULL DEFAULT 0,
                    used_fallback INTEGER NOT NULL DEFAULT 0,
                    ok INTEGER NOT NULL DEFAULT 1
                );
                """
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS audit_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts_iso TEXT NOT NULL,
                    code TEXT NOT NULL,
                    title TEXT NOT NULL,
                    actor_email TEXT NOT NULL DEFAULT '',
                    is_alert INTEGER NOT NULL DEFAULT 0
                );
                """
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS runtime_config (
                    key TEXT PRIMARY KEY,
                    value_json TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    updated_by TEXT NOT NULL DEFAULT 'system'
                );
                """
            )
            now = _utc_now_iso()
            for key, value in DEFAULT_RUNTIME_CONFIG.items():
                self._conn.execute(
                    """
                    INSERT OR IGNORE INTO runtime_config (key, value_json, updated_at, updated_by)
                    VALUES (?, ?, ?, 'system');
                    """,
                    (key, json.dumps(value), now),
                )
            self._conn.commit()

    def _ensure_columns(self, table: str, columns: dict[str, str]) -> None:
        existing = {
            str(r["name"])
            for r in self._conn.execute(f"PRAGMA table_info({table});").fetchall()
        }
        for col_name, col_def in columns.items():
            if col_name not in existing:
                self._conn.execute(f"ALTER TABLE {table} ADD COLUMN {col_name} {col_def};")

    def _load_suspended_cache(self) -> None:
        try:
            with self._lock:
                rows = self._conn.execute(
                    "SELECT uid FROM observed_users WHERE suspended = 1;"
                ).fetchall()
            with self._suspended_lock:
                self._suspended_uids = {str(r["uid"]) for r in rows if r["uid"]}
        except Exception:
            pass

    def _enqueue_write(self, kind: str, payload: dict[str, Any]) -> None:
        try:
            self._write_queue.put_nowait((kind, payload))
        except queue.Full:
            self._dropped_writes += 1

    def _writer_loop(self) -> None:
        while not self._writer_stop.is_set() or not self._write_queue.empty():
            batch: list[tuple[str, dict[str, Any]]] = []
            try:
                item = self._write_queue.get(timeout=0.25)
                if item is None:
                    break
                batch.append(item)
            except queue.Empty:
                continue
            while len(batch) < 32:
                try:
                    nxt = self._write_queue.get_nowait()
                    if nxt is None:
                        self._writer_stop.set()
                        break
                    batch.append(nxt)
                except queue.Empty:
                    break
            for kind, payload in batch:
                try:
                    if kind == "user_seen":
                        self.record_user_seen(**payload)
                    elif kind == "api_event":
                        self.record_api_event(**payload)
                except Exception:
                    pass

    def record_user_seen_async(
        self,
        *,
        uid: str,
        email: str = "",
        display_name: str = "",
        email_verified: bool = False,
        is_chat: bool = False,
    ) -> bool:
        """Non-blocking user observation; returns cached suspension status immediately."""
        if not uid:
            return False
        self._enqueue_write(
            "user_seen",
            {
                "uid": uid,
                "email": email,
                "display_name": display_name,
                "email_verified": email_verified,
                "is_chat": is_chat,
            },
        )
        with self._suspended_lock:
            return uid in self._suspended_uids

    def record_api_event_async(self, **kwargs: Any) -> None:
        """Queue an API telemetry event for batched background persistence."""
        self._enqueue_write("api_event", dict(kwargs))

    def close(self) -> None:
        self._writer_stop.set()
        try:
            self._write_queue.put_nowait(None)
        except Exception:
            pass
        if hasattr(self, "_writer_thread") and self._writer_thread.is_alive():
            self._writer_thread.join(timeout=2.0)
        with self._lock:
            try:
                self._conn.close()
            except Exception:
                pass

    @property
    def uptime_seconds(self) -> int:
        return max(0, int(time.monotonic() - self._started_at))

    # ------------------------------------------------------------------
    # Users & Auth Observation
    # ------------------------------------------------------------------

    def record_user_seen(
        self,
        *,
        uid: str,
        email: str = "",
        display_name: str = "",
        email_verified: bool = False,
        is_chat: bool = False,
    ) -> bool:
        """Upsert an observed Firebase user and return whether the user is suspended."""
        if not uid:
            return False
        now = _utc_now_iso()
        clean_email = (email or "").strip().lower()
        clean_name = (display_name or "").strip()
        with self._lock:
            row = self._conn.execute(
                "SELECT suspended FROM observed_users WHERE uid = ?;",
                (uid,),
            ).fetchone()
            if row is None:
                self._conn.execute(
                    """
                    INSERT INTO observed_users
                        (uid, email, display_name, email_verified, first_seen_at, last_seen_at,
                         request_count, chat_count, suspended, note)
                    VALUES (?, ?, ?, ?, ?, ?, 1, ?, 0, '');
                    """,
                    (uid, clean_email, clean_name, 1 if email_verified else 0, now, now, 1 if is_chat else 0),
                )
                suspended = False
            else:
                self._conn.execute(
                    """
                    UPDATE observed_users
                    SET email = CASE WHEN ? != '' THEN ? ELSE email END,
                        display_name = CASE WHEN ? != '' THEN ? ELSE display_name END,
                        email_verified = CASE WHEN ? = 1 THEN 1 ELSE email_verified END,
                        last_seen_at = ?,
                        request_count = request_count + 1,
                        chat_count = chat_count + ?
                    WHERE uid = ?;
                    """,
                    (
                        clean_email,
                        clean_email,
                        clean_name,
                        clean_name,
                        1 if email_verified else 0,
                        now,
                        1 if is_chat else 0,
                        uid,
                    ),
                )
                suspended = bool(row["suspended"])
            self._conn.commit()
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.record_user_seen(
                uid=uid,
                email=clean_email,
                display_name=clean_name,
                email_verified=email_verified,
                is_chat=is_chat,
            )
        return suspended

    def is_user_suspended(self, uid: str) -> bool:
        if not uid:
            return False
        with self._lock:
            row = self._conn.execute(
                "SELECT suspended FROM observed_users WHERE uid = ?;",
                (uid,),
            ).fetchone()
        return bool(row and row["suspended"])

    def list_users(
        self,
        *,
        admin_emails: frozenset[str],
        query: str = "",
        status_filter: str = "all",
    ) -> list[dict[str, Any]]:
        clean_q = (query or "").strip().lower()
        clean_status = (status_filter or "all").strip().lower()
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM observed_users ORDER BY last_seen_at DESC LIMIT 500;"
            ).fetchall()

        results: list[dict[str, Any]] = []
        by_uid: dict[str, dict[str, Any]] = {}
        seen_emails: set[str] = set()
        for row in rows:
            email = (row["email"] or "").strip().lower()
            seen_emails.add(email)
            is_admin = email in admin_emails
            suspended = bool(row["suspended"])
            role_status = "ADMIN" if is_admin else ("SUSPENDED" if suspended else "ACTIVE")
            if clean_status == "admin" and role_status != "ADMIN":
                continue
            if clean_status == "suspended" and role_status != "SUSPENDED":
                continue
            if clean_status == "active" and role_status != "ACTIVE":
                continue
            haystack = f"{row['uid']} {email} {row['display_name']} {row['note']}".lower()
            if clean_q and clean_q not in haystack:
                continue
            entry = {
                "uid": row["uid"],
                "email": email,
                "display_name": row["display_name"] or email or row["uid"],
                "email_verified": bool(row["email_verified"]),
                "account_status": role_status,
                "is_admin": is_admin,
                "suspended": suspended,
                "request_count": int(row["request_count"] or 0),
                "chat_count": int(row["chat_count"] or 0),
                "total_tokens": int(row["total_tokens"] or 0),
                "est_cost_usd": round(float(row["est_cost_usd"] or 0.0), 6),
                "last_platform": str(row["last_platform"] or ""),
                "last_app_version": str(row["last_app_version"] or ""),
                "last_language": str(row["last_language"] or ""),
                "feedback_up": int(row["feedback_up"] or 0),
                "feedback_down": int(row["feedback_down"] or 0),
                "feedback_flags": int(row["feedback_flags"] or 0),
                "note": row["note"] or "",
                "first_seen_at": row["first_seen_at"],
                "last_seen_at": row["last_seen_at"],
            }
            results.append(entry)
            by_uid[str(row["uid"])] = entry

        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            remote_users = self._state_sync.list_users(limit=500) or []
            for ru in remote_users:
                r_uid = str(ru.get("uid") or "").strip()
                if not r_uid:
                    continue
                r_email = str(ru.get("email") or "").strip().lower()
                is_admin = r_email in admin_emails
                if r_uid in by_uid:
                    cur = by_uid[r_uid]
                    cur["request_count"] = max(cur["request_count"], int(ru.get("request_count") or 0))
                    cur["chat_count"] = max(cur["chat_count"], int(ru.get("chat_count") or 0))
                    cur["total_tokens"] = max(cur["total_tokens"], int(ru.get("total_tokens") or 0))
                    cur["est_cost_usd"] = round(
                        max(cur["est_cost_usd"], float(ru.get("est_cost_usd") or 0.0)), 6
                    )
                    cur["feedback_up"] = max(cur["feedback_up"], int(ru.get("feedback_up") or 0))
                    cur["feedback_down"] = max(cur["feedback_down"], int(ru.get("feedback_down") or 0))
                    cur["feedback_flags"] = max(cur["feedback_flags"], int(ru.get("feedback_flags") or 0))
                    if ru.get("suspended") is True and not is_admin:
                        cur["suspended"] = True
                        cur["account_status"] = "SUSPENDED"
                    if not cur.get("note") and ru.get("note"):
                        cur["note"] = str(ru["note"])
                    if str(ru.get("last_seen_at") or "") > str(cur.get("last_seen_at") or ""):
                        cur["last_seen_at"] = str(ru.get("last_seen_at") or "")
                        for fld in ("last_platform", "last_app_version", "last_language"):
                            if ru.get(fld):
                                cur[fld] = str(ru[fld])
                    if ru.get("last_node_id"):
                        cur["last_node_id"] = str(ru["last_node_id"])
                else:
                    r_suspended = bool(ru.get("suspended")) and not is_admin
                    role_status = "ADMIN" if is_admin else ("SUSPENDED" if r_suspended else "ACTIVE")
                    if clean_status == "admin" and role_status != "ADMIN":
                        continue
                    if clean_status == "suspended" and role_status != "SUSPENDED":
                        continue
                    if clean_status == "active" and role_status != "ACTIVE":
                        continue
                    r_name = str(ru.get("display_name") or r_email or r_uid)
                    r_note = str(ru.get("note") or "")
                    haystack = f"{r_uid} {r_email} {r_name} {r_note}".lower()
                    if clean_q and clean_q not in haystack:
                        continue
                    if r_email:
                        seen_emails.add(r_email)
                    entry = {
                        "uid": r_uid,
                        "email": r_email,
                        "display_name": r_name,
                        "email_verified": bool(ru.get("email_verified")),
                        "account_status": role_status,
                        "is_admin": is_admin,
                        "suspended": r_suspended,
                        "request_count": int(ru.get("request_count") or 0),
                        "chat_count": int(ru.get("chat_count") or 0),
                        "total_tokens": int(ru.get("total_tokens") or 0),
                        "est_cost_usd": round(float(ru.get("est_cost_usd") or 0.0), 6),
                        "last_platform": str(ru.get("last_platform") or ""),
                        "last_app_version": str(ru.get("last_app_version") or ""),
                        "last_language": str(ru.get("last_language") or ""),
                        "feedback_up": int(ru.get("feedback_up") or 0),
                        "feedback_down": int(ru.get("feedback_down") or 0),
                        "feedback_flags": int(ru.get("feedback_flags") or 0),
                        "last_node_id": str(ru.get("last_node_id") or ""),
                        "note": r_note,
                        "first_seen_at": str(ru.get("first_seen_at") or ""),
                        "last_seen_at": str(ru.get("last_seen_at") or ""),
                    }
                    results.append(entry)
                    by_uid[r_uid] = entry

        # Surface configured allowlisted admins even before they hit their first API call.
        for admin_email in sorted(admin_emails):
            if admin_email in seen_emails:
                continue
            if clean_status not in ("all", "admin"):
                continue
            if clean_q and clean_q not in admin_email:
                continue
            results.append(
                {
                    "uid": f"allowlist:{admin_email}",
                    "email": admin_email,
                    "display_name": admin_email.split("@", 1)[0],
                    "email_verified": True,
                    "account_status": "ADMIN",
                    "is_admin": True,
                    "suspended": False,
                    "request_count": 0,
                    "chat_count": 0,
                    "note": "Allowlisted admin (no authenticated API calls observed yet).",
                    "first_seen_at": "",
                    "last_seen_at": "",
                }
            )
        return results

    def update_user_moderation(
        self,
        *,
        uid: str,
        admin_emails: frozenset[str],
        actor_email: str,
        suspended: Optional[bool] = None,
        note: Optional[str] = None,
    ) -> Optional[dict[str, Any]]:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM observed_users WHERE uid = ?;",
                (uid,),
            ).fetchone()
            if row is None:
                return None
            email = (row["email"] or "").strip().lower()
            if suspended is True and email in admin_emails:
                raise ValueError("Cannot suspend an allowlisted administrator.")
            new_suspended = int(suspended) if suspended is not None else int(row["suspended"])
            new_note = note.strip()[:500] if note is not None else (row["note"] or "")
            self._conn.execute(
                "UPDATE observed_users SET suspended = ?, note = ? WHERE uid = ?;",
                (new_suspended, new_note, uid),
            )
            self._conn.commit()
        with self._suspended_lock:
            if new_suspended:
                self._suspended_uids.add(uid)
            else:
                self._suspended_uids.discard(uid)
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.push_user_moderation(
                uid=uid,
                suspended=suspended,
                note=note,
            )
        action = (
            f"Suspended {email or uid}"
            if suspended is True
            else f"Reactivated {email or uid}"
            if suspended is False
            else f"Updated note for {email or uid}"
        )
        self.record_audit_event(
            code="MOD",
            title=action,
            actor_email=actor_email,
            is_alert=bool(suspended),
        )
        updated = self.list_users(admin_emails=admin_emails, query=uid)
        for item in updated:
            if item["uid"] == uid:
                return item
        return None

    # ------------------------------------------------------------------
    # API Telemetry & Audit Events
    # ------------------------------------------------------------------

    def record_api_event(
        self,
        *,
        method: str,
        path: str,
        status_code: int,
        latency_ms: int,
        user_uid: Optional[str] = None,
        user_email: Optional[str] = None,
        detail: str = "",
        app_version: str = "",
        platform: str = "",
        language: str = "",
        model_used: str = "",
        prompt_tokens: int = 0,
        completion_tokens: int = 0,
        total_tokens: int = 0,
        used_rag: bool = False,
        used_nkp: bool = False,
        used_web: bool = False,
        error_code: str = "",
    ) -> None:
        now = datetime.now(timezone.utc)
        is_error = 1 if status_code >= 400 else 0
        is_chat = 1 if path.startswith("/api/v1/chat") or path.startswith("/v1/chat") else 0
        p_tok = max(0, int(prompt_tokens or 0))
        c_tok = max(0, int(completion_tokens or 0))
        t_tok = max(p_tok + c_tok, int(total_tokens or 0))
        cost = estimate_cost_usd(model_used, p_tok, c_tok) if t_tok > 0 else 0.0
        err_cls = (error_code or (f"HTTP_{status_code}" if status_code >= 400 else "")).strip()[:40]
        clean_uid = (user_uid or "").strip()
        clean_ver = (app_version or "").strip()[:40]
        clean_plat = (platform or "").strip().lower()[:24]
        clean_lang = (language or "").strip().upper()[:12]
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO api_events
                    (ts_iso, date_key, method, path, status_code, latency_ms,
                     user_uid, user_email, is_error, is_chat, detail,
                     app_version, platform, language, model_used,
                     prompt_tokens, completion_tokens, total_tokens, est_cost_usd,
                     used_rag, used_nkp, used_web, error_code)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                (
                    now.isoformat(),
                    _nepal_date_key(now),
                    method,
                    path,
                    int(status_code),
                    max(0, int(latency_ms)),
                    clean_uid,
                    (user_email or "").strip().lower(),
                    is_error,
                    is_chat,
                    detail[:300],
                    clean_ver,
                    clean_plat,
                    clean_lang,
                    (model_used or "").strip()[:80],
                    p_tok,
                    c_tok,
                    t_tok,
                    cost,
                    1 if used_rag else 0,
                    1 if used_nkp else 0,
                    1 if used_web else 0,
                    err_cls,
                ),
            )
            if clean_uid:
                self._conn.execute(
                    """
                    UPDATE observed_users
                    SET total_tokens = total_tokens + ?,
                        est_cost_usd = est_cost_usd + ?,
                        last_platform = CASE WHEN ? != '' THEN ? ELSE last_platform END,
                        last_app_version = CASE WHEN ? != '' THEN ? ELSE last_app_version END,
                        last_language = CASE WHEN ? != '' THEN ? ELSE last_language END
                    WHERE uid = ?;
                    """,
                    (
                        t_tok,
                        cost,
                        clean_plat,
                        clean_plat,
                        clean_ver,
                        clean_ver,
                        clean_lang,
                        clean_lang,
                        clean_uid,
                    ),
                )
            self._conn.commit()
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.record_api_event(
                date_key=_nepal_date_key(now),
                is_chat=bool(is_chat),
                is_error=bool(is_error),
                latency_ms=max(0, int(latency_ms)),
                user_uid=clean_uid,
                app_version=clean_ver,
                platform=clean_plat,
                language=clean_lang,
                model_used=(model_used or "").strip()[:80],
                prompt_tokens=p_tok,
                completion_tokens=c_tok,
                total_tokens=t_tok,
                est_cost_usd=cost,
                used_rag=bool(used_rag),
                used_nkp=bool(used_nkp),
                used_web=bool(used_web),
                error_code=err_cls,
            )
        if status_code >= 500:
            self.record_audit_event(
                code="ERR",
                title=f"{method} {path} returned HTTP {status_code} ({latency_ms}ms)",
                actor_email=user_email or "",
                is_alert=True,
            )

    def record_stt_event(
        self,
        *,
        user_uid: str = "",
        model_used: str = "",
        mode: str = "",
        locale: str = "",
        latency_ms: int = 0,
        used_fallback: bool = False,
        ok: bool = True,
    ) -> None:
        now = datetime.now(timezone.utc)
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO stt_events
                    (ts_iso, date_key, user_uid, model_used, mode, locale, latency_ms, used_fallback, ok)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                (
                    now.isoformat(),
                    _nepal_date_key(now),
                    (user_uid or "").strip()[:128],
                    (model_used or "").strip()[:80],
                    (mode or "").strip()[:24],
                    (locale or "").strip()[:20],
                    max(0, int(latency_ms or 0)),
                    1 if used_fallback else 0,
                    1 if ok else 0,
                ),
            )
            self._conn.commit()
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.record_stt_event(
                date_key=_nepal_date_key(now),
                used_fallback=bool(used_fallback),
                ok=bool(ok),
            )

    def record_feedback(
        self,
        *,
        rating: str,
        user_uid: str = "",
        user_email: str = "",
        chat_id: str = "",
        message_id: str = "",
        reason: str = "",
        model_used: str = "",
        query_excerpt: str = "",
        response_excerpt: str = "",
        citations: Optional[list[str]] = None,
    ) -> dict[str, Any]:
        clean_rating = (rating or "").strip().lower()
        if clean_rating not in ("up", "down", "flag"):
            raise ValueError("rating must be 'up', 'down', or 'flag'.")
        now = _utc_now_iso()
        # Only retain excerpts when user explicitly reports/dislikes a response.
        keep_excerpt = clean_rating in ("down", "flag")
        q_ex = (query_excerpt or "").strip()[:600] if keep_excerpt else ""
        r_ex = (response_excerpt or "").strip()[:1200] if keep_excerpt else ""
        c_json = json.dumps((citations or [])[:10], ensure_ascii=False) if keep_excerpt else "[]"
        clean_uid = (user_uid or "").strip()
        with self._lock:
            cur = self._conn.execute(
                """
                INSERT INTO feedback_flags
                    (ts_iso, user_uid, user_email, chat_id, message_id, rating, reason,
                     model_used, query_excerpt, response_excerpt, citations_json, resolved)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                (
                    now,
                    clean_uid,
                    (user_email or "").strip().lower(),
                    (chat_id or "").strip()[:128],
                    (message_id or "").strip()[:128],
                    clean_rating,
                    (reason or "").strip()[:400],
                    (model_used or "").strip()[:80],
                    q_ex,
                    r_ex,
                    c_json,
                    1 if clean_rating == "up" else 0,
                ),
            )
            fid = int(cur.lastrowid or 0)
            if clean_uid:
                col = (
                    "feedback_up"
                    if clean_rating == "up"
                    else "feedback_flags"
                    if clean_rating == "flag"
                    else "feedback_down"
                )
                self._conn.execute(
                    f"UPDATE observed_users SET {col} = {col} + 1 WHERE uid = ?;",
                    (clean_uid,),
                )
            self._conn.commit()
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.record_feedback(
                {
                    "id": fid,
                    "ts_iso": now,
                    "user_uid": clean_uid,
                    "user_email": (user_email or "").strip().lower(),
                    "chat_id": (chat_id or "").strip()[:128],
                    "message_id": (message_id or "").strip()[:128],
                    "rating": clean_rating,
                    "reason": (reason or "").strip()[:400],
                    "model_used": (model_used or "").strip()[:80],
                    "query_excerpt": q_ex,
                    "response_excerpt": r_ex,
                    "citations": list(citations or [])[:10] if keep_excerpt else [],
                    "resolved": clean_rating == "up",
                }
            )
        if clean_rating == "flag":
            self.record_audit_event(
                code="FLAG",
                title=f"User flagged response ({reason[:80] or 'review requested'})",
                actor_email=user_email or clean_uid,
                is_alert=True,
            )
        return {"id": fid, "rating": clean_rating, "ts_iso": now}

    def list_feedback(self, *, only_open: bool = False, limit: int = 50) -> list[dict[str, Any]]:
        safe_limit = max(1, min(200, int(limit)))
        where = "WHERE rating IN ('down', 'flag') AND resolved = 0" if only_open else "WHERE rating IN ('down', 'flag')"
        with self._lock:
            rows = self._conn.execute(
                f"SELECT * FROM feedback_flags {where} ORDER BY id DESC LIMIT ?;",
                (safe_limit,),
            ).fetchall()
        out: list[dict[str, Any]] = []
        for row in rows:
            try:
                cits = json.loads(row["citations_json"] or "[]")
            except Exception:
                cits = []
            out.append(
                {
                    "id": int(row["id"]),
                    "ts_iso": row["ts_iso"],
                    "user_uid": row["user_uid"],
                    "user_email": row["user_email"],
                    "chat_id": row["chat_id"],
                    "message_id": row["message_id"],
                    "rating": row["rating"],
                    "reason": row["reason"],
                    "model_used": row["model_used"],
                    "query_excerpt": row["query_excerpt"],
                    "response_excerpt": row["response_excerpt"],
                    "citations": cits,
                    "resolved": bool(row["resolved"]),
                    "resolution_note": row["resolution_note"],
                    "resolved_at": row["resolved_at"],
                    "resolved_by": row["resolved_by"],
                }
            )
        return out

    def resolve_feedback(
        self,
        feedback_id: int,
        *,
        resolved: bool,
        resolution_note: str = "",
        actor_email: str = "",
    ) -> Optional[dict[str, Any]]:
        now = _utc_now_iso() if resolved else ""
        with self._lock:
            row = self._conn.execute("SELECT id FROM feedback_flags WHERE id = ?;", (int(feedback_id),)).fetchone()
            if row is None:
                return None
            self._conn.execute(
                """
                UPDATE feedback_flags
                SET resolved = ?, resolution_note = ?, resolved_at = ?, resolved_by = ?
                WHERE id = ?;
                """,
                (1 if resolved else 0, (resolution_note or "").strip()[:400], now, actor_email[:200], int(feedback_id)),
            )
            self._conn.commit()
        self.record_audit_event(
            code="FLAG",
            title=f"{'Resolved' if resolved else 'Reopened'} feedback item #{feedback_id}",
            actor_email=actor_email,
            is_alert=False,
        )
        for item in self.list_feedback(only_open=False, limit=200):
            if item["id"] == int(feedback_id):
                if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
                    self._state_sync.record_feedback(item)
                return item
        return None

    def record_audit_event(
        self,
        *,
        code: str,
        title: str,
        actor_email: str = "",
        is_alert: bool = False,
    ) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO audit_events (ts_iso, code, title, actor_email, is_alert)
                VALUES (?, ?, ?, ?, ?);
                """,
                (_utc_now_iso(), code.upper()[:16], title[:300], actor_email[:200], 1 if is_alert else 0),
            )
            self._conn.commit()
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.record_audit_event(
                code=code,
                title=title,
                actor_email=actor_email,
                is_alert=is_alert,
            )

    def list_audit_events(self, limit: int = 50) -> list[dict[str, Any]]:
        safe_limit = max(1, min(200, int(limit)))
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM audit_events ORDER BY id DESC LIMIT ?;",
                (safe_limit,),
            ).fetchall()
        return [
            {
                "id": int(row["id"]),
                "ts_iso": row["ts_iso"],
                "code": row["code"],
                "title": row["title"],
                "actor_email": row["actor_email"],
                "is_alert": bool(row["is_alert"]),
            }
            for row in rows
        ]

    def prune_old_events(self, retention_days: Optional[int] = None, actor_email: str = "") -> dict[str, int]:
        days = retention_days if retention_days is not None else int(self.get_config()["retention_days"])
        days = max(1, min(365, int(days)))
        cutoff = (datetime.now(timezone.utc) - timedelta(days=days)).isoformat()
        with self._lock:
            cur_api = self._conn.execute("DELETE FROM api_events WHERE ts_iso < ?;", (cutoff,))
            cur_audit = self._conn.execute("DELETE FROM audit_events WHERE ts_iso < ?;", (cutoff,))
            cur_fb = self._conn.execute("DELETE FROM feedback_flags WHERE ts_iso < ?;", (cutoff,))
            cur_stt = self._conn.execute("DELETE FROM stt_events WHERE ts_iso < ?;", (cutoff,))
            self._conn.commit()
            deleted_api = cur_api.rowcount or 0
            deleted_audit = cur_audit.rowcount or 0
            deleted_fb = cur_fb.rowcount or 0
            deleted_stt = cur_stt.rowcount or 0
        self.record_audit_event(
            code="SYNC",
            title=f"Pruned {deleted_api} API, {deleted_audit} audit, {deleted_fb} feedback & {deleted_stt} STT rows >{days}d",
            actor_email=actor_email,
            is_alert=False,
        )
        return {
            "deleted_api_events": deleted_api,
            "deleted_audit_events": deleted_audit,
            "deleted_feedback_events": deleted_fb,
            "deleted_stt_events": deleted_stt,
            "retention_days": days,
        }

    # ------------------------------------------------------------------
    # Runtime Config
    # ------------------------------------------------------------------

    def get_config(self) -> dict[str, Any]:
        with self._lock:
            rows = self._conn.execute("SELECT key, value_json FROM runtime_config;").fetchall()
        cfg = dict(DEFAULT_RUNTIME_CONFIG)
        for row in rows:
            try:
                cfg[row["key"]] = json.loads(row["value_json"])
            except Exception:
                continue
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            remote_cfg = self._state_sync.get_config()
            if isinstance(remote_cfg, dict):
                for key in DEFAULT_RUNTIME_CONFIG:
                    if key in remote_cfg and remote_cfg[key] is not None:
                        cfg[key] = remote_cfg[key]
        return cfg

    def update_config(self, patch: dict[str, Any], actor_email: str = "") -> dict[str, Any]:
        current = self.get_config()
        changes: list[str] = []
        now = _utc_now_iso()

        def sanitize(key: str, val: Any) -> Any:
            if key in ("strict_grounding", "maintenance_mode"):
                return bool(val)
            if key == "default_temperature":
                return round(max(0.0, min(1.0, float(val))), 2)
            if key == "default_max_tokens":
                return max(128, min(8192, int(val)))
            if key == "retention_days":
                return max(1, min(365, int(val)))
            if key == "system_prompt_override":
                return str(val or "").strip()[:4000]
            return val

        with self._lock:
            for key, raw_val in patch.items():
                if key not in DEFAULT_RUNTIME_CONFIG or raw_val is None:
                    continue
                clean_val = sanitize(key, raw_val)
                if current.get(key) != clean_val:
                    changes.append(f"{key}={clean_val}")
                self._conn.execute(
                    """
                    INSERT INTO runtime_config (key, value_json, updated_at, updated_by)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET
                        value_json = excluded.value_json,
                        updated_at = excluded.updated_at,
                        updated_by = excluded.updated_by;
                    """,
                    (key, json.dumps(clean_val), now, actor_email[:200]),
                )
            self._conn.commit()
        if changes:
            self.record_audit_event(
                code="CONFIG",
                title="Updated runtime config: " + ", ".join(changes[:6]),
                actor_email=actor_email,
                is_alert=("maintenance_mode=True" in changes),
            )
        updated = self.get_config()
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            # Re-read local values only so newly saved patch isn't masked by stale cache.
            with self._lock:
                local_rows = self._conn.execute("SELECT key, value_json FROM runtime_config;").fetchall()
            local_cfg = dict(DEFAULT_RUNTIME_CONFIG)
            for row in local_rows:
                try:
                    local_cfg[row["key"]] = json.loads(row["value_json"])
                except Exception:
                    continue
            self._state_sync.push_config(local_cfg, actor_email=actor_email)
            return local_cfg
        return updated

    # ------------------------------------------------------------------
    # Real Aggregated Metrics
    # ------------------------------------------------------------------

    def get_metrics(self, *, admin_emails: frozenset[str]) -> dict[str, Any]:
        now_np = datetime.now(timezone.utc).astimezone(NEPAL_TZ)
        today_key = now_np.strftime("%Y-%m-%d")
        cutoff_24h = (datetime.now(timezone.utc) - timedelta(hours=24)).isoformat()

        week_dates = [(now_np - timedelta(days=offset)).date() for offset in range(6, -1, -1)]
        week_keys = [d.strftime("%Y-%m-%d") for d in week_dates]

        with self._lock:
            user_totals = self._conn.execute(
                """
                SELECT
                    COUNT(*) AS total_users,
                    SUM(CASE WHEN last_seen_at >= ? THEN 1 ELSE 0 END) AS active_24h,
                    SUM(CASE WHEN suspended = 1 THEN 1 ELSE 0 END) AS suspended_users
                FROM observed_users;
                """,
                (cutoff_24h,),
            ).fetchone()

            req_totals = self._conn.execute(
                """
                SELECT
                    COUNT(*) AS total_requests,
                    SUM(CASE WHEN date_key = ? THEN 1 ELSE 0 END) AS daily_requests,
                    SUM(CASE WHEN date_key = ? AND is_chat = 1 THEN 1 ELSE 0 END) AS daily_chats,
                    SUM(CASE WHEN is_chat = 1 THEN 1 ELSE 0 END) AS total_chats,
                    SUM(CASE WHEN is_error = 1 THEN 1 ELSE 0 END) AS total_errors,
                    SUM(CASE WHEN date_key = ? AND is_error = 1 THEN 1 ELSE 0 END) AS daily_errors,
                    SUM(prompt_tokens) AS prompt_tokens,
                    SUM(completion_tokens) AS completion_tokens,
                    SUM(total_tokens) AS total_tokens,
                    SUM(est_cost_usd) AS total_est_cost_usd,
                    SUM(CASE WHEN date_key = ? THEN total_tokens ELSE 0 END) AS daily_tokens,
                    SUM(CASE WHEN date_key = ? THEN est_cost_usd ELSE 0 END) AS daily_est_cost_usd,
                    SUM(CASE WHEN is_chat = 1 AND used_rag = 1 THEN 1 ELSE 0 END) AS rag_chats,
                    SUM(CASE WHEN is_chat = 1 AND used_nkp = 1 THEN 1 ELSE 0 END) AS nkp_chats,
                    SUM(CASE WHEN is_chat = 1 AND used_web = 1 THEN 1 ELSE 0 END) AS web_chats
                FROM api_events;
                """,
                (today_key, today_key, today_key, today_key, today_key),
            ).fetchone()

            lat_rows = self._conn.execute(
                "SELECT latency_ms FROM api_events ORDER BY id DESC LIMIT 500;"
            ).fetchall()

            day_counts_rows = self._conn.execute(
                """
                SELECT date_key, COUNT(*) AS cnt
                FROM api_events
                WHERE date_key >= ?
                GROUP BY date_key;
                """,
                (week_keys[0],),
            ).fetchall()

            model_rows = self._conn.execute(
                "SELECT model_used AS k, COUNT(*) AS c FROM api_events WHERE model_used != '' GROUP BY model_used ORDER BY c DESC LIMIT 8;"
            ).fetchall()
            lang_rows = self._conn.execute(
                "SELECT language AS k, COUNT(*) AS c FROM api_events WHERE language != '' GROUP BY language ORDER BY c DESC LIMIT 8;"
            ).fetchall()
            plat_rows = self._conn.execute(
                "SELECT platform AS k, COUNT(*) AS c FROM api_events WHERE platform != '' GROUP BY platform ORDER BY c DESC LIMIT 8;"
            ).fetchall()
            ver_rows = self._conn.execute(
                "SELECT app_version AS k, COUNT(*) AS c FROM api_events WHERE app_version != '' GROUP BY app_version ORDER BY c DESC LIMIT 8;"
            ).fetchall()
            err_rows = self._conn.execute(
                "SELECT error_code AS k, COUNT(*) AS c FROM api_events WHERE error_code != '' GROUP BY error_code ORDER BY c DESC LIMIT 8;"
            ).fetchall()
            fb_totals = self._conn.execute(
                """
                SELECT
                    SUM(CASE WHEN rating = 'up' THEN 1 ELSE 0 END) AS up_cnt,
                    SUM(CASE WHEN rating = 'down' THEN 1 ELSE 0 END) AS down_cnt,
                    SUM(CASE WHEN rating = 'flag' THEN 1 ELSE 0 END) AS flag_cnt,
                    SUM(CASE WHEN rating IN ('down', 'flag') AND resolved = 0 THEN 1 ELSE 0 END) AS open_cnt
                FROM feedback_flags;
                """
            ).fetchone()
            stt_totals = self._conn.execute(
                """
                SELECT
                    COUNT(*) AS total_cnt,
                    SUM(CASE WHEN used_fallback = 0 AND ok = 1 THEN 1 ELSE 0 END) AS gemini_ok,
                    SUM(CASE WHEN used_fallback = 1 THEN 1 ELSE 0 END) AS fallback_cnt
                FROM stt_events;
                """
            ).fetchone()

        latencies = sorted(int(r["latency_ms"]) for r in lat_rows if r["latency_ms"] is not None)
        avg_lat = int(round(sum(latencies) / len(latencies))) if latencies else 0
        p50_lat = (
            latencies[min(len(latencies) - 1, math.ceil(0.50 * len(latencies)) - 1)]
            if latencies
            else 0
        )
        p95_lat = (
            latencies[min(len(latencies) - 1, math.ceil(0.95 * len(latencies)) - 1)]
            if latencies
            else 0
        )
        p99_lat = (
            latencies[min(len(latencies) - 1, math.ceil(0.99 * len(latencies)) - 1)]
            if latencies
            else 0
        )

        counts_by_date = {r["date_key"]: int(r["cnt"]) for r in day_counts_rows}
        cluster_synced = bool(self._state_sync is not None and getattr(self._state_sync, "enabled", False))
        node_breakdown: dict[str, int] = {}
        remote_total_req = 0
        remote_total_chats = 0
        remote_total_err = 0
        remote_daily_req = 0
        remote_daily_chats = 0
        remote_daily_err = 0
        remote_daily_tokens = 0
        remote_daily_cost = 0.0
        remote_total_tokens = 0
        remote_total_cost = 0.0
        remote_stt_total = 0
        remote_stt_gemini = 0
        remote_stt_fallback = 0
        if cluster_synced:
            remote_days = self._state_sync.get_daily_metrics(week_keys) or []
            for rd in remote_days:
                dk = str(rd.get("date_key") or "")
                r_req = int(rd.get("total_requests") or 0)
                r_chat = int(rd.get("total_chats") or 0)
                r_err = int(rd.get("total_errors") or 0)
                r_tok = int(rd.get("total_tokens") or 0)
                r_cost = float(rd.get("est_cost_usd") or 0.0)
                if dk:
                    counts_by_date[dk] = max(counts_by_date.get(dk, 0), r_req)
                remote_total_req += r_req
                remote_total_chats += r_chat
                remote_total_err += r_err
                remote_total_tokens += r_tok
                remote_total_cost += r_cost
                remote_stt_total += int(rd.get("stt_total") or 0)
                remote_stt_gemini += int(rd.get("stt_gemini_hits") or 0)
                remote_stt_fallback += int(rd.get("stt_fallback_hits") or 0)
                if dk == today_key:
                    remote_daily_req = r_req
                    remote_daily_chats = r_chat
                    remote_daily_err = r_err
                    remote_daily_tokens = r_tok
                    remote_daily_cost = r_cost
                nodes_map = rd.get("nodes")
                if isinstance(nodes_map, dict):
                    for n_key, n_val in nodes_map.items():
                        node_breakdown[str(n_key)] = node_breakdown.get(str(n_key), 0) + int(n_val or 0)

        max_cnt = max((counts_by_date.get(k, 0) for k in week_keys), default=0)
        weekly_volume = []
        total_week = 0
        peak_day = ""
        peak_count = 0
        for d, k in zip(week_dates, week_keys):
            cnt = counts_by_date.get(k, 0)
            total_week += cnt
            if cnt > peak_count:
                peak_count = cnt
                peak_day = _DAY_FULL[d.weekday()]
            weekly_volume.append(
                {
                    "date_key": k,
                    "short_day": _DAY_SHORT[d.weekday()],
                    "full_day": _DAY_FULL[d.weekday()],
                    "count": cnt,
                    "ratio": round(cnt / max_cnt, 3) if max_cnt > 0 else 0.0,
                }
            )

        observed_count = int(user_totals["total_users"] or 0)
        total_req = max(int(req_totals["total_requests"] or 0), remote_total_req)
        total_err = max(int(req_totals["total_errors"] or 0), remote_total_err)
        total_chats = max(int(req_totals["total_chats"] or 0), remote_total_chats)
        chat_denom = total_chats if total_chats > 0 else 1

        return {
            "total_users": observed_count,
            "allowlisted_admin_count": len(admin_emails),
            "active_users_24h": int(user_totals["active_24h"] or 0),
            "suspended_users": int(user_totals["suspended_users"] or 0),
            "total_requests": total_req,
            "total_chats": total_chats,
            "daily_requests": max(int(req_totals["daily_requests"] or 0), remote_daily_req),
            "daily_chats": max(int(req_totals["daily_chats"] or 0), remote_daily_chats),
            "weekly_requests": total_week,
            "avg_latency_ms": avg_lat,
            "p50_latency_ms": p50_lat,
            "p95_latency_ms": p95_lat,
            "p99_latency_ms": p99_lat,
            "error_count": total_err,
            "daily_error_count": max(int(req_totals["daily_errors"] or 0), remote_daily_err),
            "error_rate_pct": round((total_err / total_req) * 100.0, 2) if total_req > 0 else 0.0,
            "prompt_tokens": int(req_totals["prompt_tokens"] or 0),
            "completion_tokens": int(req_totals["completion_tokens"] or 0),
            "total_tokens": max(int(req_totals["total_tokens"] or 0), remote_total_tokens),
            "daily_tokens": max(int(req_totals["daily_tokens"] or 0), remote_daily_tokens),
            "total_est_cost_usd": round(max(float(req_totals["total_est_cost_usd"] or 0.0), remote_total_cost), 6),
            "daily_est_cost_usd": round(max(float(req_totals["daily_est_cost_usd"] or 0.0), remote_daily_cost), 6),
            "tool_hit_rates": {
                "rag_pct": round((int(req_totals["rag_chats"] or 0) / chat_denom) * 100.0, 1) if total_chats else 0.0,
                "nkp_pct": round((int(req_totals["nkp_chats"] or 0) / chat_denom) * 100.0, 1) if total_chats else 0.0,
                "web_pct": round((int(req_totals["web_chats"] or 0) / chat_denom) * 100.0, 1) if total_chats else 0.0,
            },
            "model_breakdown": {str(r["k"]): int(r["c"]) for r in model_rows},
            "language_breakdown": {str(r["k"]): int(r["c"]) for r in lang_rows},
            "platform_breakdown": {str(r["k"]): int(r["c"]) for r in plat_rows},
            "app_version_breakdown": {str(r["k"]): int(r["c"]) for r in ver_rows},
            "error_code_breakdown": {str(r["k"]): int(r["c"]) for r in err_rows},
            "node_breakdown": node_breakdown,
            "cluster_synced": cluster_synced,
            "feedback_totals": {
                "up": int(fb_totals["up_cnt"] or 0),
                "down": int(fb_totals["down_cnt"] or 0),
                "flagged": int(fb_totals["flag_cnt"] or 0),
                "open_review": int(fb_totals["open_cnt"] or 0),
            },
            "stt_usage": {
                "total": max(int(stt_totals["total_cnt"] or 0), remote_stt_total),
                "gemini_hits": max(int(stt_totals["gemini_ok"] or 0), remote_stt_gemini),
                "fallback_hits": max(int(stt_totals["fallback_cnt"] or 0), remote_stt_fallback),
            },
            "peak_day": peak_day or "No traffic yet",
            "uptime_seconds": self.uptime_seconds,
            "weekly_volume": weekly_volume,
        }

    # ------------------------------------------------------------------
    # Single-User 360° Inspection Helpers
    # ------------------------------------------------------------------

    def get_user_summary(
        self,
        uid: str,
        admin_emails: frozenset[str] = frozenset(),
    ) -> dict[str, Any]:
        """Return merged SQLite + state_sync profile and usage breakdowns for one user."""
        clean_uid = (uid or "").strip()
        is_allowlist_pseudo = clean_uid.startswith("allowlist:")
        pseudo_email = clean_uid.split(":", 1)[1].strip().lower() if is_allowlist_pseudo else ""

        with self._lock:
            user_row = self._conn.execute(
                "SELECT * FROM observed_users WHERE uid = ?;",
                (clean_uid,),
            ).fetchone()
            req_totals = self._conn.execute(
                """
                SELECT
                    COUNT(*) AS total_requests,
                    SUM(CASE WHEN is_chat = 1 THEN 1 ELSE 0 END) AS total_chats,
                    SUM(CASE WHEN is_error = 1 THEN 1 ELSE 0 END) AS error_count,
                    SUM(prompt_tokens) AS prompt_tokens,
                    SUM(completion_tokens) AS completion_tokens,
                    SUM(total_tokens) AS total_tokens,
                    SUM(est_cost_usd) AS total_est_cost_usd
                FROM api_events
                WHERE user_uid = ?;
                """,
                (clean_uid,),
            ).fetchone()
            lat_rows = self._conn.execute(
                "SELECT latency_ms FROM api_events WHERE user_uid = ? ORDER BY id DESC LIMIT 500;",
                (clean_uid,),
            ).fetchall()
            model_rows = self._conn.execute(
                "SELECT model_used AS k, COUNT(*) AS c FROM api_events WHERE user_uid = ? AND model_used != '' GROUP BY model_used ORDER BY c DESC LIMIT 12;",
                (clean_uid,),
            ).fetchall()
            lang_rows = self._conn.execute(
                "SELECT language AS k, COUNT(*) AS c FROM api_events WHERE user_uid = ? AND language != '' GROUP BY language ORDER BY c DESC LIMIT 12;",
                (clean_uid,),
            ).fetchall()
            plat_rows = self._conn.execute(
                "SELECT platform AS k, COUNT(*) AS c FROM api_events WHERE user_uid = ? AND platform != '' GROUP BY platform ORDER BY c DESC LIMIT 12;",
                (clean_uid,),
            ).fetchall()
            ver_rows = self._conn.execute(
                "SELECT app_version AS k, COUNT(*) AS c FROM api_events WHERE user_uid = ? AND app_version != '' GROUP BY app_version ORDER BY c DESC LIMIT 12;",
                (clean_uid,),
            ).fetchall()
            err_rows = self._conn.execute(
                "SELECT error_code AS k, COUNT(*) AS c FROM api_events WHERE user_uid = ? AND error_code != '' GROUP BY error_code ORDER BY c DESC LIMIT 12;",
                (clean_uid,),
            ).fetchall()
            stt_totals = self._conn.execute(
                """
                SELECT
                    COUNT(*) AS total_cnt,
                    SUM(CASE WHEN used_fallback = 0 AND ok = 1 THEN 1 ELSE 0 END) AS gemini_ok,
                    SUM(CASE WHEN used_fallback = 1 THEN 1 ELSE 0 END) AS fallback_cnt
                FROM stt_events
                WHERE user_uid = ?;
                """,
                (clean_uid,),
            ).fetchone()
            fb_totals = self._conn.execute(
                """
                SELECT
                    SUM(CASE WHEN rating = 'up' THEN 1 ELSE 0 END) AS up_cnt,
                    SUM(CASE WHEN rating = 'down' THEN 1 ELSE 0 END) AS down_cnt,
                    SUM(CASE WHEN rating = 'flag' THEN 1 ELSE 0 END) AS flag_cnt
                FROM feedback_flags
                WHERE user_uid = ?;
                """,
                (clean_uid,),
            ).fetchone()

        email = str(user_row["email"] or "").strip().lower() if user_row else pseudo_email
        display_name = (
            str(user_row["display_name"] or "").strip()
            if user_row
            else (pseudo_email.split("@", 1)[0] if pseudo_email else "")
        )
        email_verified = bool(user_row["email_verified"]) if user_row else is_allowlist_pseudo
        suspended = bool(user_row["suspended"]) if user_row else False
        note = str(user_row["note"] or "") if user_row else (
            "Allowlisted admin (no authenticated API calls observed yet)." if is_allowlist_pseudo else ""
        )
        first_seen_at = str(user_row["first_seen_at"] or "") if user_row else ""
        last_seen_at = str(user_row["last_seen_at"] or "") if user_row else ""
        last_platform = str(user_row["last_platform"] or "") if user_row else ""
        last_app_version = str(user_row["last_app_version"] or "") if user_row else ""
        last_language = str(user_row["last_language"] or "") if user_row else ""
        last_node_id = ""
        obs_requests = int(user_row["request_count"] or 0) if user_row else 0
        obs_chats = int(user_row["chat_count"] or 0) if user_row else 0
        obs_tokens = int(user_row["total_tokens"] or 0) if user_row else 0
        obs_cost = float(user_row["est_cost_usd"] or 0.0) if user_row else 0.0
        obs_fb_up = int(user_row["feedback_up"] or 0) if user_row else 0
        obs_fb_down = int(user_row["feedback_down"] or 0) if user_row else 0
        obs_fb_flags = int(user_row["feedback_flags"] or 0) if user_row else 0

        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            remote_users = self._state_sync.list_users(limit=500) or []
            ru = next((item for item in remote_users if str(item.get("uid") or "").strip() == clean_uid), None)
            if isinstance(ru, dict):
                if not email and ru.get("email"):
                    email = str(ru["email"]).strip().lower()
                if not display_name and ru.get("display_name"):
                    display_name = str(ru["display_name"]).strip()
                email_verified = email_verified or bool(ru.get("email_verified"))
                if ru.get("suspended") is True:
                    suspended = True
                if not note and ru.get("note"):
                    note = str(ru["note"])
                if not first_seen_at and ru.get("first_seen_at"):
                    first_seen_at = str(ru["first_seen_at"])
                r_last = str(ru.get("last_seen_at") or "")
                if r_last > last_seen_at:
                    last_seen_at = r_last
                    last_platform = str(ru.get("last_platform") or last_platform)
                    last_app_version = str(ru.get("last_app_version") or last_app_version)
                    last_language = str(ru.get("last_language") or last_language)
                if ru.get("last_node_id"):
                    last_node_id = str(ru["last_node_id"])
                obs_requests = max(obs_requests, int(ru.get("request_count") or 0))
                obs_chats = max(obs_chats, int(ru.get("chat_count") or 0))
                obs_tokens = max(obs_tokens, int(ru.get("total_tokens") or 0))
                obs_cost = max(obs_cost, float(ru.get("est_cost_usd") or 0.0))
                obs_fb_up = max(obs_fb_up, int(ru.get("feedback_up") or 0))
                obs_fb_down = max(obs_fb_down, int(ru.get("feedback_down") or 0))
                obs_fb_flags = max(obs_fb_flags, int(ru.get("feedback_flags") or 0))

        is_admin = bool(email and email in admin_emails)
        suspended = suspended and not is_admin
        account_status = "ADMIN" if is_admin else ("SUSPENDED" if suspended else "ACTIVE")

        latencies = sorted(int(r["latency_ms"]) for r in lat_rows if r["latency_ms"] is not None)
        avg_lat = int(round(sum(latencies) / len(latencies))) if latencies else 0
        p95_lat = (
            latencies[min(len(latencies) - 1, math.ceil(0.95 * len(latencies)) - 1)]
            if latencies
            else 0
        )

        ev_requests = int(req_totals["total_requests"] or 0)
        ev_chats = int(req_totals["total_chats"] or 0)
        ev_tokens = int(req_totals["total_tokens"] or 0)
        ev_cost = float(req_totals["total_est_cost_usd"] or 0.0)
        total_requests = max(obs_requests, ev_requests)
        total_chats = max(obs_chats, ev_chats)
        total_tokens = max(obs_tokens, ev_tokens)
        total_cost = round(max(obs_cost, ev_cost), 6)
        fb_up = max(obs_fb_up, int(fb_totals["up_cnt"] or 0))
        fb_down = max(obs_fb_down, int(fb_totals["down_cnt"] or 0))
        fb_flags = max(obs_fb_flags, int(fb_totals["flag_cnt"] or 0))

        return {
            "uid": clean_uid,
            "email": email,
            "display_name": display_name or email or clean_uid,
            "email_verified": email_verified,
            "account_status": account_status,
            "is_admin": is_admin,
            "suspended": suspended,
            "request_count": total_requests,
            "chat_count": total_chats,
            "total_requests": total_requests,
            "total_chats": total_chats,
            "prompt_tokens": int(req_totals["prompt_tokens"] or 0),
            "completion_tokens": int(req_totals["completion_tokens"] or 0),
            "total_tokens": total_tokens,
            "est_cost_usd": total_cost,
            "total_est_cost_usd": total_cost,
            "error_count": int(req_totals["error_count"] or 0),
            "avg_latency_ms": avg_lat,
            "p95_latency_ms": p95_lat,
            "stt_total": int(stt_totals["total_cnt"] or 0),
            "stt_gemini_hits": int(stt_totals["gemini_ok"] or 0),
            "stt_fallback_hits": int(stt_totals["fallback_cnt"] or 0),
            "model_breakdown": {str(r["k"]): int(r["c"]) for r in model_rows},
            "language_breakdown": {str(r["k"]): int(r["c"]) for r in lang_rows},
            "platform_breakdown": {str(r["k"]): int(r["c"]) for r in plat_rows},
            "app_version_breakdown": {str(r["k"]): int(r["c"]) for r in ver_rows},
            "error_code_breakdown": {str(r["k"]): int(r["c"]) for r in err_rows},
            "last_platform": last_platform,
            "last_app_version": last_app_version,
            "last_language": last_language,
            "last_node_id": last_node_id,
            "feedback_up": fb_up,
            "feedback_down": fb_down,
            "feedback_flags": fb_flags,
            "note": note,
            "first_seen_at": first_seen_at,
            "last_seen_at": last_seen_at,
        }

    def list_user_api_events(self, uid: str, limit: int = 100) -> list[dict[str, Any]]:
        """Return recent API telemetry events for a single user UID."""
        clean_uid = (uid or "").strip()
        safe_limit = max(1, min(500, int(limit)))
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM api_events WHERE user_uid = ? ORDER BY id DESC LIMIT ?;",
                (clean_uid, safe_limit),
            ).fetchall()
        return [
            {
                "id": int(row["id"]),
                "ts_iso": row["ts_iso"],
                "date_key": row["date_key"],
                "method": row["method"],
                "path": row["path"],
                "status_code": int(row["status_code"]),
                "latency_ms": int(row["latency_ms"]),
                "app_version": str(row["app_version"] or ""),
                "platform": str(row["platform"] or ""),
                "language": str(row["language"] or ""),
                "model_used": str(row["model_used"] or ""),
                "prompt_tokens": int(row["prompt_tokens"] or 0),
                "completion_tokens": int(row["completion_tokens"] or 0),
                "total_tokens": int(row["total_tokens"] or 0),
                "est_cost_usd": round(float(row["est_cost_usd"] or 0.0), 6),
                "used_rag": bool(row["used_rag"]),
                "used_nkp": bool(row["used_nkp"]),
                "used_web": bool(row["used_web"]),
                "error_code": str(row["error_code"] or ""),
                "detail": str(row["detail"] or ""),
            }
            for row in rows
        ]

    def list_user_stt_events(self, uid: str, limit: int = 50) -> list[dict[str, Any]]:
        """Return recent dictation/STT events for a single user UID."""
        clean_uid = (uid or "").strip()
        safe_limit = max(1, min(200, int(limit)))
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM stt_events WHERE user_uid = ? ORDER BY id DESC LIMIT ?;",
                (clean_uid, safe_limit),
            ).fetchall()
        return [
            {
                "id": int(row["id"]),
                "ts_iso": row["ts_iso"],
                "date_key": row["date_key"],
                "model_used": str(row["model_used"] or ""),
                "mode": str(row["mode"] or ""),
                "locale": str(row["locale"] or ""),
                "latency_ms": int(row["latency_ms"] or 0),
                "used_fallback": bool(row["used_fallback"]),
                "ok": bool(row["ok"]),
            }
            for row in rows
        ]

    def list_user_feedback(self, uid: str, limit: int = 100) -> list[dict[str, Any]]:
        """Return all feedback records (up/down/flag) submitted by a single user UID."""
        clean_uid = (uid or "").strip()
        safe_limit = max(1, min(200, int(limit)))
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM feedback_flags WHERE user_uid = ? ORDER BY id DESC LIMIT ?;",
                (clean_uid, safe_limit),
            ).fetchall()
        out: list[dict[str, Any]] = []
        for row in rows:
            try:
                cits = json.loads(row["citations_json"] or "[]")
            except Exception:
                cits = []
            out.append(
                {
                    "id": int(row["id"]),
                    "ts_iso": row["ts_iso"],
                    "user_uid": row["user_uid"],
                    "user_email": row["user_email"],
                    "chat_id": row["chat_id"],
                    "message_id": row["message_id"],
                    "rating": row["rating"],
                    "reason": row["reason"],
                    "model_used": row["model_used"],
                    "query_excerpt": row["query_excerpt"],
                    "response_excerpt": row["response_excerpt"],
                    "citations": cits,
                    "resolved": bool(row["resolved"]),
                    "resolution_note": row["resolution_note"],
                    "resolved_at": row["resolved_at"],
                    "resolved_by": row["resolved_by"],
                }
            )
        return out
