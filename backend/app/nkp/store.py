"""Growing server-side SQLite + FTS5 cache for Nepal Kanoon Patrika (NKP) precedents.

No local NKP corpus index is required. Discovered precedents from live
`nkp.gov.np` / `supremecourt.gov.np` searches are deduplicated by NKP decision
identifier or canonical URL and persisted here so future queries reuse real
found Supreme Court rulings instantly and the store grows organically.
"""

from __future__ import annotations

import re
import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional, Sequence
from urllib.parse import urlparse

_DECISION_EN_RE = re.compile(
    r"(?:NKP\s*(?:20\d{2}|21\d{2})?[^\d]{0,18}(?:Decision|D\.?N\.?|DN|No\.?|#)\s*#?\s*(\d{3,6})"
    r"|नि\.?\s*नं\.?\s*([0-9०-९]{3,6}))",
    re.IGNORECASE,
)
_YEAR_BS_RE = re.compile(r"\b(20\d{2}|21\d{2})\b")
_DEVANAGARI_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")
_ALLOWED_NKP_DOMAINS = ("nkp.gov.np", "supremecourt.gov.np")


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _normalize_digits(text: str) -> str:
    return (text or "").translate(_DEVANAGARI_DIGITS)


def extract_nkp_decision_id(title: str, snippet: str = "", url: str = "") -> str:
    """Extract a normalized NKP decision identifier if present (e.g. `NKP #10245`)."""
    combined = _normalize_digits(f"{title} {snippet} {url}")
    match = _DECISION_EN_RE.search(combined)
    if match:
        num = match.group(1) or match.group(2)
        year_match = _YEAR_BS_RE.search(combined)
        if num:
            if year_match:
                return f"NKP {year_match.group(1)} Decision #{num}"
            return f"NKP Decision #{num}"
    return ""


def _is_nkp_domain(url: str) -> bool:
    try:
        host = urlparse(url).netloc.lower()
        if host.startswith("www."):
            host = host[4:]
        return any(host == d or host.endswith(f".{d}") for d in _ALLOWED_NKP_DOMAINS)
    except Exception:
        return False


def _decision_key_for(decision_id: str, url: str, title: str) -> str:
    if decision_id:
        return re.sub(r"\s+", " ", decision_id.strip().lower())
    clean_url = (url or "").strip().lower().rstrip("/")
    if clean_url:
        return f"url:{clean_url}"
    return f"title:{re.sub(r'\\s+', ' ', (title or '').strip().lower())[:160]}"


class NKPStore:
    """Thread-safe SQLite + FTS5 cache of real discovered NKP precedents."""

    def __init__(self, db_path: Path | str = "backend/data/nkp_cache.db") -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock, self._conn:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS nkp_precedents (
                    id TEXT PRIMARY KEY,
                    decision_key TEXT NOT NULL UNIQUE,
                    decision_id TEXT NOT NULL DEFAULT '',
                    title TEXT NOT NULL,
                    snippet TEXT NOT NULL DEFAULT '',
                    url TEXT NOT NULL,
                    domain TEXT NOT NULL DEFAULT '',
                    query_origin TEXT NOT NULL DEFAULT '',
                    hit_count INTEGER NOT NULL DEFAULT 1,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                """
                CREATE VIRTUAL TABLE IF NOT EXISTS nkp_precedents_fts USING fts5(
                    decision_key UNINDEXED,
                    decision_id,
                    title,
                    snippet,
                    query_origin,
                    tokenize='unicode61'
                )
                """
            )

    def search_cached(self, query: str, *, limit: int = 4) -> list[dict[str, Any]]:
        """Return matching cached NKP decisions discovered from earlier user queries."""
        tokens = [
            tok
            for tok in re.findall(r"[\w\u0900-\u097F]{2,}", _normalize_digits(query))
            if tok.lower() not in {"the", "and", "for", "with", "what", "how", "under", "nepal", "law", "act"}
        ]
        if not tokens:
            return []
        fts_query = " OR ".join(f'"{t}"*' for t in tokens[:8])
        max_rows = max(1, min(10, int(limit)))
        with self._lock:
            try:
                rows = self._conn.execute(
                    """
                    SELECT p.id, p.decision_id, p.title, p.snippet, p.url, p.domain,
                           p.hit_count, p.updated_at, bm25(nkp_precedents_fts) AS rank
                    FROM nkp_precedents_fts
                    JOIN nkp_precedents p ON p.decision_key = nkp_precedents_fts.decision_key
                    WHERE nkp_precedents_fts MATCH ?
                    ORDER BY rank ASC, p.hit_count DESC
                    LIMIT ?
                    """,
                    (fts_query, max_rows),
                ).fetchall()
            except sqlite3.OperationalError:
                return []
        return [
            {
                "id": row["id"],
                "decision_id": row["decision_id"],
                "title": row["title"],
                "snippet": row["snippet"],
                "url": row["url"],
                "domain": row["domain"],
                "source": "nkp_cache",
            }
            for row in rows
        ]

    def upsert_web_results(
        self,
        query: str,
        results: Sequence[Any],
        *,
        limit: int = 5,
    ) -> list[dict[str, Any]]:
        """Persist real NKP/Supreme Court web results and return structured precedent records."""
        now = _utc_now_iso()
        stored: list[dict[str, Any]] = []
        with self._lock, self._conn:
            for item in results:
                if len(stored) >= limit:
                    break
                if isinstance(item, dict):
                    url = str(item.get("url") or "").strip()
                    title = str(item.get("title") or "").strip()
                    snippet = str(item.get("content") or item.get("snippet") or "").strip()
                    domain = str(item.get("domain") or "").strip()
                else:
                    url = str(getattr(item, "url", "") or "").strip()
                    title = str(getattr(item, "title", "") or "").strip()
                    snippet = str(
                        getattr(item, "content", None) or getattr(item, "snippet", "") or ""
                    ).strip()
                    domain = str(getattr(item, "domain", "") or "").strip()
                if not url or not title:
                    continue
                if not _is_nkp_domain(url):
                    continue
                if not domain:
                    try:
                        host = urlparse(url).netloc.lower()
                        domain = host[4:] if host.startswith("www.") else host
                    except Exception:
                        domain = "nkp.gov.np"
                decision_id = extract_nkp_decision_id(title, snippet, url)
                dkey = _decision_key_for(decision_id, url, title)
                clean_snippet = re.sub(r"\s+", " ", snippet)[:600]
                existing = self._conn.execute(
                    "SELECT id, hit_count, snippet FROM nkp_precedents WHERE decision_key = ?",
                    (dkey,),
                ).fetchone()
                if existing is not None:
                    best_snippet = (
                        clean_snippet
                        if len(clean_snippet) > len(existing["snippet"] or "")
                        else (existing["snippet"] or "")
                    )
                    self._conn.execute(
                        """
                        UPDATE nkp_precedents
                        SET title = ?, snippet = ?, url = ?, domain = ?,
                            hit_count = hit_count + 1, updated_at = ?
                        WHERE decision_key = ?
                        """,
                        (title[:260], best_snippet, url, domain, now, dkey),
                    )
                    self._conn.execute(
                        "DELETE FROM nkp_precedents_fts WHERE decision_key = ?",
                        (dkey,),
                    )
                    rec_id = existing["id"]
                    merged_snippet = best_snippet
                else:
                    rec_id = f"nkp_{uuid.uuid4().hex[:12]}"
                    self._conn.execute(
                        """
                        INSERT INTO nkp_precedents
                        (id, decision_key, decision_id, title, snippet, url, domain,
                         query_origin, hit_count, created_at, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
                        """,
                        (
                            rec_id,
                            dkey,
                            decision_id,
                            title[:260],
                            clean_snippet,
                            url,
                            domain,
                            re.sub(r"\s+", " ", (query or "").strip())[:240],
                            now,
                            now,
                        ),
                    )
                    merged_snippet = clean_snippet
                self._conn.execute(
                    """
                    INSERT INTO nkp_precedents_fts (decision_key, decision_id, title, snippet, query_origin)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    (
                        dkey,
                        decision_id,
                        title[:260],
                        merged_snippet,
                        re.sub(r"\s+", " ", (query or "").strip())[:240],
                    ),
                )
                stored.append(
                    {
                        "id": rec_id,
                        "decision_id": decision_id,
                        "title": title[:260],
                        "snippet": merged_snippet,
                        "url": url,
                        "domain": domain,
                        "source": "nkp_web",
                    }
                )
        return stored

    def count(self) -> int:
        """Return total cached NKP decisions learned from queries."""
        with self._lock:
            row = self._conn.execute("SELECT COUNT(*) FROM nkp_precedents").fetchone()
            return int(row[0]) if row else 0

    def close(self) -> None:
        with self._lock:
            try:
                self._conn.close()
            except Exception:
                pass
