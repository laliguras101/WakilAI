"""Per-user SQLite Case, Hearing (peshi/tarekh), and Deadline (myad) tracker."""

from __future__ import annotations

import datetime as dt
import re
import sqlite3
import threading
import uuid
from pathlib import Path
from typing import Any, Optional


def _now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).isoformat()


def _sanitize_uid(raw: Optional[str]) -> str:
    value = (raw or "").strip()
    if not value:
        return "anonymous"
    return re.sub(r"[^a-zA-Z0-9_\-]", "_", value)[:128] or "anonymous"


class CaseTrackerStore:
    """Thread-safe per-user case & hearing tracker with reschedule history."""

    def __init__(self, db_path: Path | str = "data/user_cases.db", *, state_sync: Any = None) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._state_sync = state_sync
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def attach_state_sync(self, state_sync: Any) -> None:
        """Attach an optional FirebaseStateSync mirror for cluster-wide court case sync."""
        self._state_sync = state_sync

    def _init_schema(self) -> None:
        with self._lock, self._conn:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS user_cases (
                    id TEXT PRIMARY KEY,
                    user_id TEXT NOT NULL,
                    case_no TEXT NOT NULL DEFAULT '',
                    title TEXT NOT NULL,
                    court TEXT NOT NULL DEFAULT '',
                    parties TEXT NOT NULL DEFAULT '',
                    case_type TEXT NOT NULL DEFAULT '',
                    next_date TEXT NOT NULL DEFAULT '',
                    date_kind TEXT NOT NULL DEFAULT 'peshi',
                    status TEXT NOT NULL DEFAULT 'active',
                    notes TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_cases_user ON user_cases(user_id, next_date)"
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS case_events (
                    id TEXT PRIMARY KEY,
                    case_id TEXT NOT NULL,
                    user_id TEXT NOT NULL,
                    event_date TEXT NOT NULL,
                    outcome TEXT NOT NULL,
                    previous_next_date TEXT NOT NULL DEFAULT '',
                    new_next_date TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL
                )
                """
            )

    def add_case(
        self,
        user_id: str,
        *,
        title: str,
        case_no: str = "",
        court: str = "",
        parties: str = "",
        case_type: str = "",
        next_date: str = "",
        date_kind: str = "peshi",
        notes: str = "",
    ) -> dict[str, Any]:
        uid = _sanitize_uid(user_id)
        cid = f"case_{uuid.uuid4().hex[:10]}"
        now = _now_iso()
        kind = date_kind.strip().lower() if date_kind else "peshi"
        if kind not in ("peshi", "tarekh", "myad"):
            kind = "peshi"
        with self._lock, self._conn:
            self._conn.execute(
                """
                INSERT INTO user_cases
                (id, user_id, case_no, title, court, parties, case_type, next_date, date_kind, status, notes, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'active', ?, ?, ?)
                """,
                (
                    cid, uid, case_no.strip()[:80], title.strip()[:200], court.strip()[:160],
                    parties.strip()[:240], case_type.strip()[:100], next_date.strip()[:32],
                    kind, notes.strip()[:1500], now, now,
                ),
            )
        created = self.get_case(uid, cid) or {"id": cid, "title": title}
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.upsert_case(uid, created)
        return created

    def get_case(self, user_id: str, case_ref: str) -> Optional[dict[str, Any]]:
        uid = _sanitize_uid(user_id)
        ref = (case_ref or "").strip()
        if not ref:
            return None
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM user_cases WHERE user_id = ? AND (id = ? OR LOWER(case_no) = LOWER(?)) LIMIT 1",
                (uid, ref, ref),
            ).fetchone()
            if row is None:
                row = self._conn.execute(
                    "SELECT * FROM user_cases WHERE user_id = ? AND LOWER(title) LIKE ? LIMIT 1",
                    (uid, f"%{ref.lower()}%"),
                ).fetchone()
            if row is None:
                return None
            events = self._conn.execute(
                "SELECT event_date, outcome, previous_next_date, new_next_date, created_at FROM case_events WHERE case_id = ? ORDER BY created_at DESC LIMIT 12",
                (row["id"],),
            ).fetchall()
        data = dict(row)
        data["events"] = [dict(e) for e in events]
        return data

    def list_cases(self, user_id: str, *, include_closed: bool = False) -> list[dict[str, Any]]:
        uid = _sanitize_uid(user_id)
        sql = "SELECT * FROM user_cases WHERE user_id = ?"
        params: list[Any] = [uid]
        if not include_closed:
            sql += " AND status != 'closed'"
        sql += " ORDER BY CASE WHEN next_date = '' THEN 1 ELSE 0 END, next_date ASC, updated_at DESC LIMIT 60"
        with self._lock:
            rows = self._conn.execute(sql, params).fetchall()
        return [dict(r) for r in rows]

    def log_outcome(
        self,
        user_id: str,
        case_ref: str,
        *,
        outcome: str,
        new_next_date: str = "",
        date_kind: str = "",
        event_date: str = "",
    ) -> dict[str, Any]:
        uid = _sanitize_uid(user_id)
        existing = self.get_case(uid, case_ref)
        if existing is None:
            return {"ok": False, "error": f"No matching case found for '{case_ref}'."}
        prev_date = str(existing.get("next_date") or "")
        next_d = new_next_date.strip()[:32]
        ev_d = event_date.strip()[:32] or dt.date.today().isoformat()
        now = _now_iso()
        eid = f"ev_{uuid.uuid4().hex[:10]}"
        new_kind = date_kind.strip().lower() if date_kind else str(existing.get("date_kind") or "peshi")
        if new_kind not in ("peshi", "tarekh", "myad"):
            new_kind = "peshi"
        with self._lock, self._conn:
            self._conn.execute(
                """
                INSERT INTO case_events(id, case_id, user_id, event_date, outcome, previous_next_date, new_next_date, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (eid, existing["id"], uid, ev_d, outcome.strip()[:600], prev_date, next_d, now),
            )
            if next_d:
                self._conn.execute(
                    "UPDATE user_cases SET next_date = ?, date_kind = ?, updated_at = ? WHERE id = ? AND user_id = ?",
                    (next_d, new_kind, now, existing["id"], uid),
                )
            else:
                self._conn.execute(
                    "UPDATE user_cases SET updated_at = ? WHERE id = ? AND user_id = ?",
                    (now, existing["id"], uid),
                )
        updated = self.get_case(uid, existing["id"])
        if updated and self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.upsert_case(uid, updated)
        return {"ok": True, "case": updated, "rescheduled": f"{prev_date} -> {next_d}" if (prev_date and next_d) else ""}

    def update_status(self, user_id: str, case_ref: str, status: str) -> dict[str, Any]:
        uid = _sanitize_uid(user_id)
        existing = self.get_case(uid, case_ref)
        if existing is None:
            return {"ok": False, "error": f"No matching case found for '{case_ref}'."}
        st = (status or "active").strip().lower()
        if st not in ("active", "pending", "closed"):
            st = "active"
        with self._lock, self._conn:
            self._conn.execute(
                "UPDATE user_cases SET status = ?, updated_at = ? WHERE id = ? AND user_id = ?",
                (st, _now_iso(), existing["id"], uid),
            )
        updated = self.get_case(uid, existing["id"])
        if updated and self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.upsert_case(uid, updated)
        return {"ok": True, "case": updated}

    def delete_case(self, user_id: str, case_ref: str) -> dict[str, Any]:
        uid = _sanitize_uid(user_id)
        existing = self.get_case(uid, case_ref)
        if existing is None:
            return {"ok": False, "error": f"No matching case found for '{case_ref}'."}
        with self._lock, self._conn:
            self._conn.execute("DELETE FROM case_events WHERE case_id = ? AND user_id = ?", (existing["id"], uid))
            self._conn.execute("DELETE FROM user_cases WHERE id = ? AND user_id = ?", (existing["id"], uid))
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.delete_case(uid, existing["id"])
        return {"ok": True, "deleted_case_id": existing["id"], "deleted_title": existing["title"]}

    def today_summary(self, user_id: str) -> dict[str, Any]:
        today_ad = dt.date.today().isoformat()
        cases = self.list_cases(user_id, include_closed=False)
        upcoming = []
        overdue_unlogged = []
        for c in cases:
            nd = str(c.get("next_date") or "").strip()
            if not nd:
                upcoming.append(c)
                continue
            if re.match(r"^20\d{2}-\d{2}-\d{2}$", nd) and int(nd[:4]) < 2040 and nd < today_ad:
                overdue_unlogged.append(c)
            else:
                upcoming.append(c)
        return {
            "today_ad": today_ad,
            "active_count": len(cases),
            "upcoming_or_scheduled": upcoming,
            "needs_outcome_log": overdue_unlogged,
        }

    def close(self) -> None:
        with self._lock:
            try:
                self._conn.close()
            except Exception:
                pass
