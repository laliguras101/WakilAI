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
import logging
import math
import re
import sqlite3
import threading
import uuid
from datetime import date, datetime, timezone
from pathlib import Path
from typing import Any, Literal, Optional, Sequence

from app.memory.guard import SensitiveDataGuard
from app.nepal_time import ad_to_bs_str, extract_event_date_ad, format_date_badge, nepal_now

logger = logging.getLogger(__name__)

USER_CHAR_BUDGET = 1400
MEMORY_CHAR_BUDGET = 2200
ENTRY_MAX_CHARS = 600
MAX_DISMISSED_KEYS = 100
EPISODIC_HALF_LIFE_DAYS = 45.0
COMPRESSION_PRIORITY_THRESHOLD = 60

BucketType = Literal["user", "memory"]
MemoryKind = Literal["durable", "episodic"]

_DURABLE_PATTERNS: tuple[tuple[re.Pattern[str], int, str], ...] = (
    (re.compile(r"\b(?:my name is|call me|i am called)\b|मेरो नाम", re.I), 88, "name"),
    (re.compile(r"\b(?:i live in|i am from|i'm from|based in|my district is|residing in)\b|म .+ बस्छु|मेरो घर", re.I), 82, "location"),
    (re.compile(r"\b(?:i am an?|i work as|my profession is)\s+(?:advocate|lawyer|student|engineer|judge|paralegal|founder|owner|teacher|doctor|officer|clerk)\b|म (?:वकिल|अधिवक्ता|विद्यार्थी)", re.I), 84, "role"),
    (re.compile(r"\b(?:prefer|always reply|respond in|speak in|keep answers|in nepali|in english|nepglish)\b|नेपालीमा|छोटो उत्तर", re.I), 78, "pref"),
    (re.compile(r"\b(?:remember that|don't forget|please remember|note that|always remember)\b|याद राख्नु|बिर्सनु नहुने", re.I), 90, ""),
)
_EPISODIC_HIGH_RE = re.compile(
    r"\b(?:peshi|hearing|tarekh|myad|deadline|summons|court date|filed a case|filing|notice received|police complaint|fir|appeal due|bail|injunction|agreement tomorrow|contract due)\b|"
    r"पेशी|तारेख|म्याद|मुद्दा|उजुरी|निवेदन|सूचना|अदालत",
    re.I,
)
_LEGAL_CONTEXT_RE = re.compile(
    r"\b(?:land|property|tenant|landlord|rent|divorce|alimony|partition|inheritance|company|tax|salary|labour|employment|termination|cheque|bounce|fraud|assault|cyber|loan|interest|mortgage|citizenship|passport|visa|contract|agreement)\b|"
    r"जग्गा|अंशबण्डा|सम्बन्धविच्छेद|कम्पनी|कर|तलब|चेक|ठगी|सम्झौता|नागरिकता|घरभाडा",
    re.I,
)
_CASUAL_RE = re.compile(
    r"^\s*(?:hi|hello|hey|namaste|namaskar|thanks|thank you|ok|okay|bye|good morning|good night|नमस्ते|धन्यवाद|ठिक छ)[!.\s]*$",
    re.I,
)
_TOKEN_RE = re.compile(r"[A-Za-z0-9\u0900-\u097F]{2,}")
_STOP_TOKENS = frozenset({"the", "and", "for", "with", "that", "this", "what", "from", "have", "about", "your", "when", "where", "will", "would", "can", "could", "nepal", "law", "legal"})


def _content_tokens(text: str) -> set[str]:
    return {t.lower() for t in _TOKEN_RE.findall(text or "") if t.lower() not in _STOP_TOKENS}


def _infer_slot_key(text: str) -> str:
    low = (text or "").strip().lower()
    for pat, _, slot in _DURABLE_PATTERNS:
        if slot and pat.search(low):
            return slot
    return ""


def score_text_priority(
    text: str,
    bucket: str = "memory",
    *,
    pinned: bool = False,
    source: str = "auto",
    reference_ad: Optional[date] = None,
) -> tuple[int, MemoryKind, str]:
    """Compute `(priority_pct 0..100, kind durable|episodic, event_date AD ISO)`."""
    clean = (text or "").strip()
    if not clean:
        return (0, "episodic", "")
    ref_d = reference_ad or nepal_now().date()
    ev_date = extract_event_date_ad(clean, reference_ad=ref_d)

    if _CASUAL_RE.match(clean):
        return (10, "episodic", "")

    score = 45
    kind: MemoryKind = "durable" if bucket == "user" else "episodic"

    if bucket == "user":
        score = max(score, 72)

    for pat, pat_score, _ in _DURABLE_PATTERNS:
        if pat.search(clean):
            score = max(score, pat_score)
            kind = "durable" if not ev_date else "episodic"

    if _EPISODIC_HIGH_RE.search(clean):
        score = max(score, 88 if ev_date else 76)
        kind = "episodic"
    elif ev_date:
        score = max(score, 80)
        kind = "episodic"
    elif _LEGAL_CONTEXT_RE.search(clean):
        score = max(score, 64)

    if source == "manual":
        score = max(score, 75)
    if pinned:
        score = max(score, 95)

    return (max(0, min(100, int(score))), kind, ev_date)


def _age_days(iso_ts: str, today_ad: date) -> float:
    try:
        dt = datetime.fromisoformat(str(iso_ts).replace("Z", "+00:00"))
        ref_d = dt.date() if dt.tzinfo is None else dt.astimezone(timezone.utc).date()
        return max(0.0, float((today_ad - ref_d).days))
    except Exception:
        return 0.0


def _recency_factor(iso_ts: str, today_ad: date, half_life_days: float = 30.0) -> float:
    age = _age_days(iso_ts, today_ad)
    return math.exp(-age / max(1.0, half_life_days))


def is_event_past(event_date: str, today_ad: Optional[date] = None) -> bool:
    ev = str(event_date or "").strip()
    if not ev or not re.match(r"^\d{4}-\d{2}-\d{2}$", ev):
        return False
    ref = today_ad or nepal_now().date()
    return ev < ref.isoformat()


def effective_priority_pct(entry: dict[str, Any], *, today_ad: Optional[date] = None) -> int:
    """Apply durable non-decay vs episodic gentle decay + reinforcement boost."""
    ref = today_ad or nepal_now().date()
    base = int(entry.get("priority_pct") if entry.get("priority_pct") is not None else 70)
    if entry.get("pinned"):
        return max(95, min(100, base))
    kind = str(entry.get("kind") or ("durable" if entry.get("bucket") == "user" else "episodic"))
    boost = min(12, int(entry.get("access_count") or 0) * 2)
    if kind == "durable":
        return max(0, min(100, base + boost))
    age = _age_days(str(entry.get("updated_at") or entry.get("created_at") or ""), ref)
    decayed = base * math.exp(-age / EPISODIC_HALF_LIFE_DAYS)
    if is_event_past(str(entry.get("event_date") or ""), ref):
        decayed *= 0.65
    return max(0, min(100, int(round(decayed + boost))))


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

    def __init__(
        self,
        db_path: Path | str = "backend/data/user_memory.db",
        *,
        state_sync: Any = None,
    ) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._state_sync = state_sync
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def attach_state_sync(self, state_sync: Any) -> None:
        """Attach an optional FirebaseStateSync mirror for multi-server dated memory sync."""
        self._state_sync = state_sync

    def _init_schema(self) -> None:
        with self._lock, self._conn:
            self._conn.execute("PRAGMA busy_timeout=5000;")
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
            self._ensure_columns(
                "memory_entries",
                {
                    "kind": "TEXT NOT NULL DEFAULT 'durable'",
                    "priority_pct": "INTEGER NOT NULL DEFAULT 70",
                    "event_date": "TEXT NOT NULL DEFAULT ''",
                    "access_count": "INTEGER NOT NULL DEFAULT 0",
                    "last_accessed_at": "TEXT NOT NULL DEFAULT ''",
                },
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_mem_user_bucket ON memory_entries(user_id, bucket, updated_at)"
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS memory_turn_scores (
                    fts_rowid INTEGER PRIMARY KEY,
                    user_id TEXT NOT NULL,
                    chat_id TEXT NOT NULL,
                    role TEXT NOT NULL,
                    priority_pct INTEGER NOT NULL DEFAULT 50,
                    event_date TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_turn_scores_user ON memory_turn_scores(user_id, created_at)"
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

    def _ensure_columns(self, table: str, columns: dict[str, str]) -> None:
        existing = {
            str(r["name"])
            for r in self._conn.execute(f"PRAGMA table_info({table});").fetchall()
        }
        for col_name, col_def in columns.items():
            if col_name not in existing:
                self._conn.execute(f"ALTER TABLE {table} ADD COLUMN {col_name} {col_def};")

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
            if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
                remote = self._state_sync.get_memory_prefs(uid)
                if isinstance(remote, dict):
                    return {
                        "user_id": uid,
                        "memory_paused": bool(remote.get("memory_paused", False)),
                        "hide_suggested_topics": bool(remote.get("hide_suggested_topics", False)),
                        "dismissed_topic_keys": [str(k) for k in (remote.get("dismissed_topic_keys") or [])][:MAX_DISMISSED_KEYS],
                        "preferred_script": str(remote.get("preferred_script") or "auto"),
                        "response_style": str(remote.get("response_style") or "balanced"),
                        "updated_at": str(remote.get("updated_at") or _utc_now_iso()),
                    }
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
        updated = self.get_prefs(uid)
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.push_memory_prefs(uid, updated)
        return updated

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
        entries = [self._row_to_entry(r) for r in rows]
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            remote_items = self._state_sync.list_memory_entries(uid) or []
            by_id = {e["id"]: e for e in entries}
            for ri in remote_items:
                rid = str(ri.get("id") or "").strip()
                if not rid:
                    continue
                if bucket in ("user", "memory") and str(ri.get("bucket") or "memory") != bucket:
                    continue
                if rid not in by_id or str(ri.get("updated_at") or "") > str(by_id[rid].get("updated_at") or ""):
                    merged = {
                        "id": rid,
                        "user_id": uid,
                        "bucket": "user" if str(ri.get("bucket")) == "user" else "memory",
                        "content": str(ri.get("content") or ""),
                        "pinned": bool(ri.get("pinned")),
                        "source": "manual" if str(ri.get("source")) == "manual" else "auto",
                        "kind": "episodic" if str(ri.get("kind")) == "episodic" else "durable",
                        "priority_pct": int(ri.get("priority_pct") if ri.get("priority_pct") is not None else 70),
                        "event_date": str(ri.get("event_date") or ""),
                        "access_count": int(ri.get("access_count") or 0),
                        "last_accessed_at": str(ri.get("last_accessed_at") or ""),
                        "created_at": str(ri.get("created_at") or _utc_now_iso()),
                        "updated_at": str(ri.get("updated_at") or _utc_now_iso()),
                    }
                    merged["is_past"] = is_event_past(merged["event_date"])
                    merged["display_date"] = format_date_badge(merged["updated_at"], event_date=merged["event_date"])
                    by_id[rid] = merged
            entries = sorted(
                by_id.values(),
                key=lambda e: (
                    0 if e["bucket"] == "memory" else 0,
                    e["bucket"],
                    -(1 if e["pinned"] else 0),
                    -effective_priority_pct(e),
                ),
            )
        return entries

    @staticmethod
    def _row_to_entry(row: sqlite3.Row) -> dict[str, Any]:
        keys = set(row.keys())
        updated_at = str(row["updated_at"])
        event_date = str(row["event_date"]) if "event_date" in keys and row["event_date"] else ""
        kind = str(row["kind"]) if "kind" in keys and row["kind"] else ("durable" if row["bucket"] == "user" else "episodic")
        priority_pct = int(row["priority_pct"]) if "priority_pct" in keys and row["priority_pct"] is not None else 70
        access_count = int(row["access_count"]) if "access_count" in keys and row["access_count"] is not None else 0
        last_accessed = str(row["last_accessed_at"]) if "last_accessed_at" in keys and row["last_accessed_at"] else ""
        return {
            "id": str(row["id"]),
            "user_id": str(row["user_id"]),
            "bucket": str(row["bucket"]),
            "content": str(row["content"]),
            "pinned": bool(row["pinned"]),
            "source": str(row["source"]),
            "kind": kind,
            "priority_pct": priority_pct,
            "event_date": event_date,
            "is_past": is_event_past(event_date),
            "access_count": access_count,
            "last_accessed_at": last_accessed,
            "display_date": format_date_badge(updated_at, event_date=event_date),
            "created_at": str(row["created_at"]),
            "updated_at": updated_at,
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

    def render_frozen_snapshot(
        self,
        user_id: str,
        *,
        query: str = "",
        today_ad: Optional[date] = None,
    ) -> str:
        """Build a dated prompt-cache-friendly memory block + query-relevant episodic tail."""
        uid = _sanitize_user_id(user_id)
        ref_ad = today_ad or nepal_now().date()
        ref_iso = ref_ad.isoformat()
        prefs = self.get_prefs(uid)
        entries = self.list_entries(uid)

        user_lines: list[str] = []
        core_mem_lines: list[str] = []
        episodic_pool: list[dict[str, Any]] = []

        for e in entries:
            badge = format_date_badge(
                e["updated_at"],
                event_date=str(e.get("event_date") or ""),
                today_ad=ref_iso,
            )
            line = f"- [{badge}] {e['content']}" if badge else f"- {e['content']}"
            eff = effective_priority_pct(e, today_ad=ref_ad)
            if e["bucket"] == "user":
                user_lines.append(line)
            elif e["pinned"] or str(e.get("kind")) == "durable" or eff >= 70:
                core_mem_lines.append(line)
            else:
                episodic_pool.append(e)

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
            blocks.append("USER PROFILE (dated; known about this user):\n" + "\n".join(user_lines))
        if core_mem_lines:
            blocks.append(
                "LONG-TERM MEMORY (dated; treat `[PAST]` events as already passed, NOT upcoming):\n"
                + "\n".join(core_mem_lines)
            )
        # Dynamic relevance-ranked episodic tail: 0.45*keyword + 0.30*priority + 0.25*recency
        if episodic_pool:
            q_tokens = _content_tokens(query)
            scored: list[tuple[float, dict[str, Any]]] = []
            for e in episodic_pool:
                e_tokens = _content_tokens(e["content"])
                kw_rel = (len(q_tokens & e_tokens) / max(1, len(q_tokens))) if q_tokens else 0.0
                if q_tokens and kw_rel <= 0.0 and not e.get("event_date"):
                    continue
                eff_norm = effective_priority_pct(e, today_ad=ref_ad) / 100.0
                rec = _recency_factor(e["updated_at"], ref_ad, EPISODIC_HALF_LIFE_DAYS)
                rank = 0.45 * kw_rel + 0.30 * eff_norm + 0.25 * rec
                scored.append((rank, e))
            scored.sort(key=lambda pair: pair[0], reverse=True)
            rel_lines = []
            for _, e in scored[:6]:
                badge = format_date_badge(
                    e["updated_at"],
                    event_date=str(e.get("event_date") or ""),
                    today_ad=ref_iso,
                )
                rel_lines.append(f"- [{badge}] {e['content']}" if badge else f"- {e['content']}")
            if rel_lines:
                blocks.append("RELEVANT DATED CONTEXT:\n" + "\n".join(rel_lines))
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
            prio, kind, ev_date = score_text_priority(
                normalized,
                bucket,
                pinned=pinned,
                source=source,
            )
            self._conn.execute(
                """
                INSERT INTO memory_entries(
                    id, user_id, bucket, content, pinned, source,
                    kind, priority_pct, event_date, access_count, last_accessed_at,
                    created_at, updated_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, '', ?, ?)
                """,
                (entry_id, uid, bucket, normalized, int(pinned), source, kind, prio, ev_date, now, now),
            )
            event = self._record_audit(uid, entry_id, bucket, "add", new_content=normalized)
            row = self._conn.execute(
                "SELECT * FROM memory_entries WHERE id = ? AND user_id = ?",
                (entry_id, uid),
            ).fetchone()
        entry_dict = self._row_to_entry(row)
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.upsert_memory_entry(uid, entry_dict)
        return {"ok": True, "entry": entry_dict, "event": event}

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
            prio, kind, ev_date = score_text_priority(
                normalized,
                next_bucket,
                pinned=next_pinned,
                source=str(existing["source"]),
            )
            now = _utc_now_iso()
            self._conn.execute(
                """
                UPDATE memory_entries
                SET bucket = ?, content = ?, pinned = ?, kind = ?, priority_pct = ?, event_date = ?, updated_at = ?
                WHERE id = ? AND user_id = ?
                """,
                (next_bucket, normalized, int(next_pinned), kind, prio, ev_date, now, entry_id, uid),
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
        entry_dict = self._row_to_entry(updated)
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.upsert_memory_entry(uid, entry_dict)
        return {"ok": True, "entry": entry_dict, "event": event}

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
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.delete_memory_entry(uid, entry_id)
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
            self._conn.execute("DELETE FROM memory_turn_scores WHERE user_id = ?", (uid,))
            self._conn.execute("DELETE FROM memory_audit_events WHERE user_id = ?", (uid,))
            deleted = cur.rowcount
        if self._state_sync is not None and getattr(self._state_sync, "enabled", False):
            self._state_sync.clear_memory_entries(uid)
        return deleted

    # ------------------------------------------------------------------
    # Episodic FTS5 session recall (priority + recency re-ranked)
    # ------------------------------------------------------------------

    def index_turn(self, user_id: str, chat_id: str, role: str, content: str) -> None:
        uid = _sanitize_user_id(user_id)
        clean = (content or "").strip()
        if not clean or len(clean) < 3:
            return
        if SensitiveDataGuard.check(clean) is not None:
            return
        now = _utc_now_iso()
        safe_cid = str(chat_id or "default")[:128]
        safe_role = str(role)[:20]
        prio, _, ev_date = score_text_priority(clean, "memory", source="auto")
        if safe_role.lower() == "assistant":
            prio = min(prio, 55)
        try:
            with self._lock, self._conn:
                cur = self._conn.execute(
                    "INSERT INTO memory_sessions_fts(user_id, chat_id, role, content, created_at) VALUES (?, ?, ?, ?, ?)",
                    (uid, safe_cid, safe_role, clean[:4000], now),
                )
                rowid = int(cur.lastrowid or 0)
                if rowid:
                    self._conn.execute(
                        """
                        INSERT OR REPLACE INTO memory_turn_scores(fts_rowid, user_id, chat_id, role, priority_pct, event_date, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                        (rowid, uid, safe_cid, safe_role, prio, ev_date, now),
                    )
        except sqlite3.DatabaseError as exc:
            logger.warning("Failed to index memory turn (FTS5/SQLite): %s", exc)

    def compress_session_to_memory(
        self,
        user_id: str,
        turns: Sequence[dict[str, Any]],
        *,
        min_priority: int = COMPRESSION_PRIORITY_THRESHOLD,
    ) -> list[dict[str, Any]]:
        """Promote high-priority dated user facts (`>= min_priority%`) into memory, superseding old slots."""
        uid = _sanitize_user_id(user_id)
        if self.get_prefs(uid)["memory_paused"]:
            return []
        events: list[dict[str, Any]] = []
        existing = self.list_entries(uid)
        for turn in turns:
            role = str(turn.get("role") or "").strip().lower()
            if role not in ("user", "voice"):
                continue
            raw_text = re.sub(r"\s+", " ", str(turn.get("text") or turn.get("content") or "")).strip()
            if len(raw_text) < 8 or len(raw_text) > ENTRY_MAX_CHARS:
                continue
            if SensitiveDataGuard.check(raw_text) is not None:
                continue
            slot = _infer_slot_key(raw_text)
            bucket: BucketType = "user" if slot in ("name", "location", "role", "pref") else "memory"
            prio, kind, ev_date = score_text_priority(raw_text, bucket, source="auto")
            if prio < min_priority or (kind != "durable" and not ev_date and not slot and prio < 76):
                continue
            # Only promote concrete personal/dated facts, never generic questions.
            if raw_text.endswith("?") and not ev_date and not slot:
                continue
            res: Optional[dict[str, Any]] = None
            if slot:
                prior_slot = next(
                    (e for e in existing if e["bucket"] == bucket and _infer_slot_key(e["content"]) == slot),
                    None,
                )
                if prior_slot is not None and prior_slot["content"].lower() != raw_text.lower():
                    res = self.update_entry(uid, prior_slot["id"], content=raw_text)
            if res is None:
                res = self.add_entry(uid, bucket, raw_text, source="auto")
            if res.get("ok") and res.get("event") and not res.get("duplicate"):
                events.append(res["event"])
                existing = self.list_entries(uid)
        return events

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
        fetch_n = max(24, safe_limit * 4)
        ref_ad = nepal_now().date()
        with self._lock:
            try:
                rows = self._conn.execute(
                    """
                    SELECT
                        f.rowid AS fts_rowid,
                        f.chat_id,
                        f.role,
                        snippet(memory_sessions_fts, 3, '', '', '...', 24) AS excerpt,
                        f.created_at,
                        f.rank AS bm25_rank,
                        COALESCE(s.priority_pct, 50) AS priority_pct,
                        COALESCE(s.event_date, '') AS event_date
                    FROM memory_sessions_fts f
                    LEFT JOIN memory_turn_scores s ON s.fts_rowid = f.rowid
                    WHERE f.user_id = ? AND memory_sessions_fts MATCH ?
                    ORDER BY f.rank
                    LIMIT ?
                    """,
                    (uid, fts_query, fetch_n),
                ).fetchall()
            except sqlite3.DatabaseError as exc:
                logger.warning("memory_sessions_fts search failed: %s", exc)
                return []
        if not rows:
            return []
        # Re-rank: 0.45 * relevance + 0.30 * priority + 0.25 * recency
        # SQLite FTS5 bm25 `rank` is negative (more negative = better match).
        mags = [max(0.0, -float(r["bm25_rank"] or 0.0)) for r in rows]
        max_mag = max(mags) if mags else 0.0
        scored: list[tuple[float, dict[str, Any]]] = []
        for mag, r in zip(mags, rows):
            rel_norm = (mag / max_mag) if max_mag > 0 else 1.0
            prio = int(r["priority_pct"] or 50)
            created_at = str(r["created_at"])
            ev_date = str(r["event_date"] or "")
            rec_norm = _recency_factor(created_at, ref_ad, 30.0)
            final_score = 0.45 * rel_norm + 0.30 * (prio / 100.0) + 0.25 * rec_norm
            scored.append(
                (
                    final_score,
                    {
                        "chat_id": str(r["chat_id"]),
                        "role": str(r["role"]),
                        "excerpt": str(r["excerpt"]),
                        "created_at": created_at,
                        "bs_date": ad_to_bs_str(created_at),
                        "event_date": ev_date,
                        "is_past": is_event_past(ev_date, ref_ad),
                        "priority_pct": prio,
                    },
                )
            )
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [item for _, item in scored[:safe_limit]]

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
            except sqlite3.DatabaseError as exc:
                logger.warning("memory_sessions_fts get_recent_turns failed: %s", exc)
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
            try:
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
            except sqlite3.DatabaseError as exc:
                logger.warning("memory_sessions_fts suggestions lookup failed: %s", exc)
                rows = []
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
