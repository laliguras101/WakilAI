"""Hermes-style bounded SQLite + FTS5 user memory store for WakilAI.

Design (inspired by Hermes Agent's memory architecture):
- Two bounded curated buckets per user:
  - ``user`` (<= 1,400 chars): name, language/script, location, communication style.
  - ``memory`` (<= 2,200 chars): durable facts, recurring topics, preferences, context.
- Frozen snapshot rendered once per session for prompt-cache efficiency.
- Atomic ``add`` / ``replace`` / ``remove`` operations prevent contradictions.
- Pinned entries are never auto-evicted.
- SQLite FTS5 episodic index searches past non-temporary conversations.
- Undo audit events allow instant one-tap reversal of any auto-saved memory.
- Strict per-user isolation by ``user_id``.
"""

from __future__ import annotations

import json
import re
import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Literal, Optional, Sequence

from app.memory.guard import SensitiveDataGuard

USER_CHAR_BUDGET = 1400
MEMORY_CHAR_BUDGET = 2200
ENTRY_MAX_CHARS = 600
MAX_DISMISSED_KEYS = 100

BucketType = Literal["user", "memory"]


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _sanitize_user_id(raw: Optional[str]) -> str:
    value = (raw or "").strip()
    if not value:
        return "anonymous"
    return re.sub(r"[^a-zA-Z0-9_\-]", "_", value)[:128] or "anonymous"


def _normalize_content(raw: str) -> str:
    return re.sub(r"\s+", " ", (raw or "").strip())[:ENTRY_MAX_CHARS]


class HermesMemoryStore:
    """Thread-safe SQLite + FTS5 bounded user memory store."""

    def __init__(self, db_path: Path | str = "backend/data/user_memory.db") -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock, self._conn:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute("PRAGMA foreign_keys=ON;")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS memory_entries (
                    id TEXT PRIMARY KEY,
                    user_id TEXT NOT NULL,
                    bucket TEXT NOT NULL CHECK(bucket IN ('user', 'memory')),
                    content TEXT NOT NULL,
                    pinned INTEGER NOT NULL DEFAULT 0,
                    source TEXT NOT NULL DEFAULT 'auto' CHECK(source IN ('auto', 'manual')),
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_mem_user_bucket ON memory_entries(user_id, bucket, updated_at)"
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS user_personalization_prefs (
                    user_id TEXT PRIMARY KEY,
                    memory_paused INTEGER NOT NULL DEFAULT 0,
                    hide_suggested_topics INTEGER NOT NULL DEFAULT 0,
                    dismissed_topic_keys TEXT NOT NULL DEFAULT '[]',
                    preferred_script TEXT NOT NULL DEFAULT 'auto',
                    response_style TEXT NOT NULL DEFAULT 'balanced',
                    updated_at TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS memory_audit_events (
                    id TEXT PRIMARY KEY,
                    user_id TEXT NOT NULL,
                    entry_id TEXT NOT NULL,
                    bucket TEXT NOT NULL,
                    action TEXT NOT NULL CHECK(action IN ('add', 'replace', 'remove')),
                    previous_content TEXT,
                    previous_pinned INTEGER,
                    previous_source TEXT,
                    new_content TEXT,
                    created_at TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                """
                CREATE VIRTUAL TABLE IF NOT EXISTS memory_sessions_fts
                USING fts5(
                    user_id UNINDEXED,
                    chat_id UNINDEXED,
                    role,
                    content,
                    created_at UNINDEXED
                )
                """
            )

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    # ------------------------------------------------------------------
    # Preferences
    # ------------------------------------------------------------------

    def get_prefs(self, user_id: str) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM user_personalization_prefs WHERE user_id = ?",
                (uid,),
            ).fetchone()
        if row is None:
            return {
                "user_id": uid,
                "memory_paused": False,
                "hide_suggested_topics": False,
                "dismissed_topic_keys": [],
                "preferred_script": "auto",
                "response_style": "balanced",
                "updated_at": _utc_now_iso(),
            }
        try:
            dismissed = json.loads(row["dismissed_topic_keys"] or "[]")
            if not isinstance(dismissed, list):
                dismissed = []
        except ValueError:
            dismissed = []
        return {
            "user_id": uid,
            "memory_paused": bool(row["memory_paused"]),
            "hide_suggested_topics": bool(row["hide_suggested_topics"]),
            "dismissed_topic_keys": [str(k) for k in dismissed if str(k).strip()][:MAX_DISMISSED_KEYS],
            "preferred_script": str(row["preferred_script"] or "auto"),
            "response_style": str(row["response_style"] or "balanced"),
            "updated_at": str(row["updated_at"]),
        }

    def update_prefs(
        self,
        user_id: str,
        *,
        memory_paused: Optional[bool] = None,
        hide_suggested_topics: Optional[bool] = None,
        dismissed_topic_keys: Optional[Sequence[str]] = None,
        preferred_script: Optional[str] = None,
        response_style: Optional[str] = None,
    ) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        current = self.get_prefs(uid)
        next_paused = current["memory_paused"] if memory_paused is None else bool(memory_paused)
        next_hide = (
            current["hide_suggested_topics"]
            if hide_suggested_topics is None
            else bool(hide_suggested_topics)
        )
        if dismissed_topic_keys is None:
            next_dismissed = current["dismissed_topic_keys"]
        else:
            seen: set[str] = set()
            next_dismissed = []
            for key in dismissed_topic_keys:
                clean = str(key).strip()[:160]
                if clean and clean not in seen:
                    seen.add(clean)
                    next_dismissed.append(clean)
                if len(next_dismissed) >= MAX_DISMISSED_KEYS:
                    break
        allowed_scripts = {"auto", "EN", "NP", "NEPGLISH"}
        next_script = (
            preferred_script
            if preferred_script in allowed_scripts
            else current["preferred_script"]
        )
        allowed_styles = {"concise", "balanced", "detailed"}
        next_style = (
            response_style
            if response_style in allowed_styles
            else current["response_style"]
        )
        now = _utc_now_iso()
        with self._lock, self._conn:
            self._conn.execute(
                """
                INSERT INTO user_personalization_prefs(
                    user_id, memory_paused, hide_suggested_topics,
                    dismissed_topic_keys, preferred_script, response_style, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(user_id) DO UPDATE SET
                    memory_paused = excluded.memory_paused,
                    hide_suggested_topics = excluded.hide_suggested_topics,
                    dismissed_topic_keys = excluded.dismissed_topic_keys,
                    preferred_script = excluded.preferred_script,
                    response_style = excluded.response_style,
                    updated_at = excluded.updated_at
                """,
                (
                    uid,
                    int(next_paused),
                    int(next_hide),
                    json.dumps(next_dismissed, ensure_ascii=False),
                    next_script,
                    next_style,
                    now,
                ),
            )
        return self.get_prefs(uid)

    # ------------------------------------------------------------------
    # Entries (bounded USER + MEMORY buckets)
    # ------------------------------------------------------------------

    @staticmethod
    def _budget_for(bucket: BucketType) -> int:
        return USER_CHAR_BUDGET if bucket == "user" else MEMORY_CHAR_BUDGET

    def list_entries(
        self,
        user_id: str,
        *,
        bucket: Optional[BucketType] = None,
    ) -> list[dict[str, Any]]:
        uid = _sanitize_user_id(user_id)
        with self._lock:
            if bucket in ("user", "memory"):
                rows = self._conn.execute(
                    """
                    SELECT * FROM memory_entries
                    WHERE user_id = ? AND bucket = ?
                    ORDER BY pinned DESC, updated_at DESC
                    """,
                    (uid, bucket),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    """
                    SELECT * FROM memory_entries
                    WHERE user_id = ?
                    ORDER BY bucket ASC, pinned DESC, updated_at DESC
                    """,
                    (uid,),
                ).fetchall()
        return [self._row_to_entry(r) for r in rows]

    @staticmethod
    def _row_to_entry(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": str(row["id"]),
            "user_id": str(row["user_id"]),
            "bucket": str(row["bucket"]),
            "content": str(row["content"]),
            "pinned": bool(row["pinned"]),
            "source": str(row["source"]),
            "created_at": str(row["created_at"]),
            "updated_at": str(row["updated_at"]),
        }

    def get_snapshot_payload(self, user_id: str) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        entries = self.list_entries(uid)
        user_entries = [e for e in entries if e["bucket"] == "user"]
        mem_entries = [e for e in entries if e["bucket"] == "memory"]
        user_chars = sum(len(e["content"]) for e in user_entries)
        mem_chars = sum(len(e["content"]) for e in mem_entries)
        return {
            "user_id": uid,
            "prefs": self.get_prefs(uid),
            "user_entries": user_entries,
            "memory_entries": mem_entries,
            "budgets": {
                "user_used": user_chars,
                "user_max": USER_CHAR_BUDGET,
                "memory_used": mem_chars,
                "memory_max": MEMORY_CHAR_BUDGET,
            },
        }

    def render_frozen_snapshot(self, user_id: str) -> str:
        """Build a deterministic frozen memory block for system-prompt prefix caching."""
        uid = _sanitize_user_id(user_id)
        prefs = self.get_prefs(uid)
        entries = self.list_entries(uid)
        user_lines = [f"- {e['content']}" for e in entries if e["bucket"] == "user"]
        mem_lines = [f"- {e['content']}" for e in entries if e["bucket"] == "memory"]

        blocks: list[str] = []
        style = prefs.get("response_style") or "balanced"
        script = prefs.get("preferred_script") or "auto"
        pref_hints: list[str] = []
        if style == "concise":
            pref_hints.append("Keep answers concise and direct.")
        elif style == "detailed":
            pref_hints.append("Provide thorough explanations with statutory nuances when relevant.")
        if script == "NP":
            pref_hints.append("Prefer Nepali (Devanagari).")
        elif script == "EN":
            pref_hints.append("Prefer clear English.")
        elif script == "NEPGLISH":
            pref_hints.append("Prefer plain English with key Nepali legal terms in parentheses.")
        if pref_hints:
            blocks.append("RESPONSE PREFERENCES:\n" + "\n".join(f"- {h}" for h in pref_hints))
        if user_lines:
            blocks.append("USER PROFILE (known about this user):\n" + "\n".join(user_lines))
        if mem_lines:
            blocks.append("LONG-TERM MEMORY (relevant facts & context):\n" + "\n".join(mem_lines))
        return "\n\n".join(blocks)

    def _evict_if_needed(self, uid: str, bucket: BucketType, incoming_len: int) -> None:
        budget = self._budget_for(bucket)
        rows = self._conn.execute(
            """
            SELECT id, content, pinned FROM memory_entries
            WHERE user_id = ? AND bucket = ?
            ORDER BY pinned ASC, updated_at ASC
            """,
            (uid, bucket),
        ).fetchall()
        total = sum(len(str(r["content"])) for r in rows) + incoming_len
        for row in rows:
            if total <= budget:
                break
            if bool(row["pinned"]):
                continue
            self._conn.execute("DELETE FROM memory_entries WHERE id = ? AND user_id = ?", (row["id"], uid))
            total -= len(str(row["content"]))

    def _record_audit(
        self,
        uid: str,
        entry_id: str,
        bucket: str,
        action: str,
        *,
        previous_content: Optional[str] = None,
        previous_pinned: Optional[bool] = None,
        previous_source: Optional[str] = None,
        new_content: Optional[str] = None,
    ) -> dict[str, Any]:
        event_id = f"ev_{uuid.uuid4().hex[:16]}"
        now = _utc_now_iso()
        self._conn.execute(
            """
            INSERT INTO memory_audit_events(
                id, user_id, entry_id, bucket, action,
                previous_content, previous_pinned, previous_source,
                new_content, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                event_id,
                uid,
                entry_id,
                bucket,
                action,
                previous_content,
                None if previous_pinned is None else int(previous_pinned),
                previous_source,
                new_content,
                now,
            ),
        )
        return {
            "event_id": event_id,
            "entry_id": entry_id,
            "bucket": bucket,
            "action": action,
            "content": new_content or previous_content or "",
        }

    def add_entry(
        self,
        user_id: str,
        bucket: BucketType,
        content: str,
        *,
        pinned: bool = False,
        source: Literal["auto", "manual"] = "manual",
    ) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        if bucket not in ("user", "memory"):
            return {"ok": False, "error": "Bucket must be 'user' or 'memory'."}
        if source == "auto" and self.get_prefs(uid)["memory_paused"]:
            return {"ok": False, "error": "Memory learning is paused by user."}
        normalized = _normalize_content(content)
        violation = SensitiveDataGuard.check(normalized)
        if violation:
            return {"ok": False, "error": violation}

        now = _utc_now_iso()
        with self._lock, self._conn:
            dup = self._conn.execute(
                """
                SELECT * FROM memory_entries
                WHERE user_id = ? AND bucket = ? AND lower(content) = lower(?)
                """,
                (uid, bucket, normalized),
            ).fetchone()
            if dup is not None:
                return {"ok": True, "duplicate": True, "entry": self._row_to_entry(dup)}

            self._evict_if_needed(uid, bucket, len(normalized))
            entry_id = f"mem_{uuid.uuid4().hex[:16]}"
            self._conn.execute(
                """
                INSERT INTO memory_entries(id, user_id, bucket, content, pinned, source, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (entry_id, uid, bucket, normalized, int(pinned), source, now, now),
            )
            event = self._record_audit(uid, entry_id, bucket, "add", new_content=normalized)
            row = self._conn.execute(
                "SELECT * FROM memory_entries WHERE id = ? AND user_id = ?",
                (entry_id, uid),
            ).fetchone()
        return {"ok": True, "entry": self._row_to_entry(row), "event": event}

    def update_entry(
        self,
        user_id: str,
        entry_id: str,
        *,
        content: Optional[str] = None,
        pinned: Optional[bool] = None,
        bucket: Optional[BucketType] = None,
    ) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        with self._lock, self._conn:
            existing = self._conn.execute(
                "SELECT * FROM memory_entries WHERE id = ? AND user_id = ?",
                (entry_id, uid),
            ).fetchone()
            if existing is None:
                return {"ok": False, "error": "Memory entry not found."}
            next_bucket: BucketType = (
                bucket if bucket in ("user", "memory") else existing["bucket"]  # type: ignore[assignment]
            )
            if content is not None:
                normalized = _normalize_content(content)
                violation = SensitiveDataGuard.check(normalized)
                if violation:
                    return {"ok": False, "error": violation}
                delta = len(normalized) - (
                    len(str(existing["content"])) if next_bucket == existing["bucket"] else 0
                )
                if delta > 0:
                    self._evict_if_needed(uid, next_bucket, delta)
            else:
                normalized = str(existing["content"])
            next_pinned = bool(existing["pinned"]) if pinned is None else bool(pinned)
            now = _utc_now_iso()
            self._conn.execute(
                """
                UPDATE memory_entries
                SET bucket = ?, content = ?, pinned = ?, updated_at = ?
                WHERE id = ? AND user_id = ?
                """,
                (next_bucket, normalized, int(next_pinned), now, entry_id, uid),
            )
            event = self._record_audit(
                uid,
                entry_id,
                next_bucket,
                "replace",
                previous_content=str(existing["content"]),
                previous_pinned=bool(existing["pinned"]),
                previous_source=str(existing["source"]),
                new_content=normalized,
            )
            updated = self._conn.execute(
                "SELECT * FROM memory_entries WHERE id = ? AND user_id = ?",
                (entry_id, uid),
            ).fetchone()
        return {"ok": True, "entry": self._row_to_entry(updated), "event": event}

    def replace_by_match(
        self,
        user_id: str,
        bucket: BucketType,
        old_text: str,
        new_content: str,
        *,
        source: Literal["auto", "manual"] = "auto",
    ) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        if source == "auto" and self.get_prefs(uid)["memory_paused"]:
            return {"ok": False, "error": "Memory learning is paused by user."}
        needle = (old_text or "").strip().lower()
        if not needle:
            return self.add_entry(uid, bucket, new_content, source=source)
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM memory_entries WHERE user_id = ? AND bucket = ?",
                (uid, bucket),
            ).fetchall()
            match = next((r for r in rows if needle in str(r["content"]).lower()), None)
        if match is None:
            return self.add_entry(uid, bucket, new_content, source=source)
        return self.update_entry(uid, str(match["id"]), content=new_content)

    def remove_entry(self, user_id: str, entry_id: str) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        with self._lock, self._conn:
            existing = self._conn.execute(
                "SELECT * FROM memory_entries WHERE id = ? AND user_id = ?",
                (entry_id, uid),
            ).fetchone()
            if existing is None:
                return {"ok": False, "error": "Memory entry not found."}
            self._conn.execute(
                "DELETE FROM memory_entries WHERE id = ? AND user_id = ?",
                (entry_id, uid),
            )
            event = self._record_audit(
                uid,
                entry_id,
                str(existing["bucket"]),
                "remove",
                previous_content=str(existing["content"]),
                previous_pinned=bool(existing["pinned"]),
                previous_source=str(existing["source"]),
            )
        return {"ok": True, "deleted_id": entry_id, "event": event}

    def remove_by_match(self, user_id: str, bucket: BucketType, text: str) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        needle = (text or "").strip().lower()
        if not needle:
            return {"ok": False, "error": "Provide text to remove."}
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM memory_entries WHERE user_id = ? AND bucket = ?",
                (uid, bucket),
            ).fetchall()
            match = next((r for r in rows if needle in str(r["content"]).lower()), None)
        if match is None:
            return {"ok": False, "error": "No matching memory entry found."}
        return self.remove_entry(uid, str(match["id"]))

    def undo_event(self, user_id: str, event_id: str) -> dict[str, Any]:
        uid = _sanitize_user_id(user_id)
        now = _utc_now_iso()
        with self._lock, self._conn:
            ev = self._conn.execute(
                "SELECT * FROM memory_audit_events WHERE id = ? AND user_id = ?",
                (event_id, uid),
            ).fetchone()
            if ev is None:
                return {"ok": False, "error": "Undo event not found."}
            action = str(ev["action"])
            entry_id = str(ev["entry_id"])
            bucket = str(ev["bucket"])
            if action == "add":
                self._conn.execute(
                    "DELETE FROM memory_entries WHERE id = ? AND user_id = ?",
                    (entry_id, uid),
                )
            elif action == "replace" and ev["previous_content"] is not None:
                self._conn.execute(
                    """
                    UPDATE memory_entries
                    SET content = ?, pinned = ?, updated_at = ?
                    WHERE id = ? AND user_id = ?
                    """,
                    (
                        str(ev["previous_content"]),
                        int(ev["previous_pinned"] or 0),
                        now,
                        entry_id,
                        uid,
                    ),
                )
            elif action == "remove" and ev["previous_content"] is not None:
                self._conn.execute(
                    """
                    INSERT OR REPLACE INTO memory_entries(id, user_id, bucket, content, pinned, source, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        entry_id,
                        uid,
                        bucket,
                        str(ev["previous_content"]),
                        int(ev["previous_pinned"] or 0),
                        str(ev["previous_source"] or "auto"),
                        now,
                        now,
                    ),
                )
            self._conn.execute("DELETE FROM memory_audit_events WHERE id = ?", (event_id,))
        return {"ok": True, "undone_action": action, "entry_id": entry_id}

    def clear_all(self, user_id: str) -> int:
        uid = _sanitize_user_id(user_id)
        with self._lock, self._conn:
            cur = self._conn.execute("DELETE FROM memory_entries WHERE user_id = ?", (uid,))
            self._conn.execute("DELETE FROM memory_sessions_fts WHERE user_id = ?", (uid,))
            self._conn.execute("DELETE FROM memory_audit_events WHERE user_id = ?", (uid,))
            return cur.rowcount

    # ------------------------------------------------------------------
    # Episodic FTS5 session recall
    # ------------------------------------------------------------------

    def index_turn(self, user_id: str, chat_id: str, role: str, content: str) -> None:
        uid = _sanitize_user_id(user_id)
        clean = (content or "").strip()
        if not clean or len(clean) < 3:
            return
        if SensitiveDataGuard.check(clean) is not None:
            return
        with self._lock, self._conn:
            self._conn.execute(
                "INSERT INTO memory_sessions_fts(user_id, chat_id, role, content, created_at) VALUES (?, ?, ?, ?, ?)",
                (uid, str(chat_id or "default")[:128], str(role)[:20], clean[:4000], _utc_now_iso()),
            )

    def search_sessions(
        self,
        user_id: str,
        query: str,
        *,
        limit: int = 6,
    ) -> list[dict[str, Any]]:
        uid = _sanitize_user_id(user_id)
        tokens = re.findall(r"[A-Za-z0-9\u0900-\u097F]{2,}", query or "")
        if not tokens:
            return []
        fts_query = " OR ".join(f'"{tok}"' for tok in tokens[:8])
        safe_limit = max(1, min(12, int(limit)))
        with self._lock:
            try:
                rows = self._conn.execute(
                    """
                    SELECT chat_id, role, snippet(memory_sessions_fts, 3, '', '', '...', 24) AS excerpt, created_at
                    FROM memory_sessions_fts
                    WHERE user_id = ? AND memory_sessions_fts MATCH ?
                    ORDER BY rank
                    LIMIT ?
                    """,
                    (uid, fts_query, safe_limit),
                ).fetchall()
            except sqlite3.OperationalError:
                return []
        return [
            {
                "chat_id": str(r["chat_id"]),
                "role": str(r["role"]),
                "excerpt": str(r["excerpt"]),
                "created_at": str(r["created_at"]),
            }
            for r in rows
        ]

    def get_recent_turns(
        self,
        user_id: str,
        chat_id: str,
        *,
        limit: int = 30,
    ) -> list[dict[str, str]]:
        """Return the latest non-temporary turns for a single `chat_id` in chronological order."""
        uid = _sanitize_user_id(user_id)
        cid = str(chat_id or "").strip()[:128]
        if not cid:
            return []
        safe_limit = max(1, min(60, int(limit)))
        with self._lock:
            try:
                rows = self._conn.execute(
                    """
                    SELECT role, content
                    FROM memory_sessions_fts
                    WHERE user_id = ? AND chat_id = ?
                    ORDER BY rowid DESC
                    LIMIT ?
                    """,
                    (uid, cid, safe_limit),
                ).fetchall()
            except sqlite3.OperationalError:
                return []
        turns: list[dict[str, str]] = []
        for r in reversed(rows):
            text = str(r["content"] or "").strip()
            if not text:
                continue
            role = "assistant" if str(r["role"] or "").lower() == "assistant" else "user"
            turns.append({"role": role, "text": text})
        return turns

    # ------------------------------------------------------------------
    # Personalized Suggested Topics (zero static hardcoded junk when learned)
    # ------------------------------------------------------------------

    def generate_suggested_topics(
        self,
        user_id: str,
        *,
        language: str = "EN",
        limit: int = 3,
    ) -> list[dict[str, str]]:
        """Derive personalized, dismissible topic prompts strictly from this user's memory & chats."""
        uid = _sanitize_user_id(user_id)
        prefs = self.get_prefs(uid)
        if prefs["hide_suggested_topics"]:
            return []
        dismissed = set(prefs["dismissed_topic_keys"])
        is_np = (language or "").strip().upper() == "NP"

        candidates: list[dict[str, str]] = []
        entries = self.list_entries(uid)
        for entry in entries[:6]:
            text = entry["content"].strip()
            if len(text) < 6:
                continue
            key = f"mem_{entry['id']}"
            prompt = (
                f"यस विषयमा नेपाली कानुन अनुसार अझ स्पष्ट पार्नुहोस्: {text}"
                if is_np
                else f"What Nepal law applies to: {text}?"
            )
            candidates.append({"key": key, "prompt": prompt, "source": "memory"})

        if len(candidates) < limit:
            with self._lock:
                rows = self._conn.execute(
                    """
                    SELECT chat_id, content FROM memory_sessions_fts
                    WHERE user_id = ? AND role = 'user'
                    ORDER BY rowid DESC
                    LIMIT 12
                    """,
                    (uid,),
                ).fetchall()
            seen_prompts: set[str] = {c["prompt"].lower() for c in candidates}
            for row in rows:
                excerpt = re.sub(r"\s+", " ", str(row["content"])).strip()
                if len(excerpt) < 12 or len(excerpt) > 120:
                    continue
                key = f"hist_{abs(hash(excerpt.lower())) % 1000000}"
                prompt = (
                    f"यसको अर्को कानुनी कदम के हो: {excerpt}"
                    if is_np
                    else f"Follow up on: {excerpt}"
                )
                if prompt.lower() in seen_prompts:
                    continue
                seen_prompts.add(prompt.lower())
                candidates.append({"key": key, "prompt": prompt, "source": "history"})

        filtered = [c for c in candidates if c["key"] not in dismissed]
        return filtered[: max(0, limit)]
