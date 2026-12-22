"""Thread-safe SQLite + FTS5 registry for official Nepal legal templates."""

from __future__ import annotations

import hashlib
import re
import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

from app.templates.catalog import OFFICIAL_SEED_TEMPLATES


def _utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _tokenize_fts(query: str) -> str:
    tokens = [
        t
        for t in re.findall(r"[\w\u0900-\u097F]{2,}", (query or "").strip())
        if t.lower() not in {"the", "and", "for", "with", "form", "draft", "create", "make", "write", "nepal", "nepali", "template"}
    ]
    if not tokens:
        return ""
    return " OR ".join(f'"{t}"*' for t in tokens[:10])


class TemplateStore:
    """Stores curated official blueprints + downloaded `.gov.np` legal templates."""

    def __init__(
        self,
        db_path: Path | str = "backend/data/templates.db",
        files_dir: Path | str = "backend/data/templates_files",
    ) -> None:
        self.db_path = Path(db_path)
        self.files_dir = Path(files_dir)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.files_dir.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()
        self.ensure_seeded()

    def _init_schema(self) -> None:
        with self._lock, self._conn:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS legal_templates (
                    id TEXT PRIMARY KEY,
                    slug TEXT NOT NULL UNIQUE,
                    title TEXT NOT NULL,
                    doc_type TEXT NOT NULL DEFAULT 'document',
                    language TEXT NOT NULL DEFAULT 'EN',
                    authority TEXT NOT NULL DEFAULT '',
                    source_url TEXT NOT NULL DEFAULT '',
                    keywords TEXT NOT NULL DEFAULT '',
                    content_markdown TEXT NOT NULL,
                    file_path TEXT NOT NULL DEFAULT '',
                    sha256 TEXT NOT NULL DEFAULT '',
                    is_official_download INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                """
                CREATE VIRTUAL TABLE IF NOT EXISTS legal_templates_fts USING fts5(
                    slug UNINDEXED,
                    title,
                    doc_type,
                    authority,
                    keywords,
                    content_markdown,
                    tokenize='unicode61'
                )
                """
            )

    def ensure_seeded(self) -> int:
        inserted = 0
        for item in OFFICIAL_SEED_TEMPLATES:
            if self.get_by_slug(item["slug"]) is None:
                self.upsert_template(
                    slug=item["slug"],
                    title=item["title"],
                    doc_type=item["doc_type"],
                    language=item["language"],
                    authority=item["authority"],
                    source_url=item["source_url"],
                    keywords=item["keywords"],
                    content_markdown=item["content_markdown"],
                    is_official_download=False,
                )
                inserted += 1
        return inserted

    def _row_to_dict(self, row: sqlite3.Row, *, include_content: bool = True) -> dict[str, Any]:
        out: dict[str, Any] = {
            "id": row["id"],
            "slug": row["slug"],
            "title": row["title"],
            "doc_type": row["doc_type"],
            "language": row["language"],
            "authority": row["authority"],
            "source_url": row["source_url"],
            "keywords": row["keywords"],
            "file_path": row["file_path"],
            "is_official_download": bool(row["is_official_download"]),
            "updated_at": row["updated_at"],
        }
        if include_content:
            out["content_markdown"] = row["content_markdown"]
        else:
            out["preview"] = re.sub(r"\s+", " ", row["content_markdown"])[:240]
        return out

    def upsert_template(
        self,
        *,
        slug: str,
        title: str,
        doc_type: str,
        language: str,
        authority: str,
        source_url: str,
        keywords: str,
        content_markdown: str,
        file_path: str = "",
        is_official_download: bool = False,
    ) -> dict[str, Any]:
        now = _utc_now()
        clean_slug = re.sub(r"[^a-z0-9\u0900-\u097F_-]+", "-", slug.strip().lower()).strip("-")[:120]
        if not clean_slug:
            clean_slug = f"tpl-{uuid.uuid4().hex[:10]}"
        sha = hashlib.sha256(content_markdown.encode("utf-8", errors="replace")).hexdigest()
        lang = "NP" if (language or "").upper() == "NP" else "EN"
        with self._lock, self._conn:
            existing = self._conn.execute(
                "SELECT id FROM legal_templates WHERE slug = ?", (clean_slug,)
            ).fetchone()
            if existing is not None:
                tpl_id = existing["id"]
                self._conn.execute(
                    """
                    UPDATE legal_templates
                    SET title=?, doc_type=?, language=?, authority=?, source_url=?,
                        keywords=?, content_markdown=?, file_path=?, sha256=?,
                        is_official_download=?, updated_at=?
                    WHERE slug=?
                    """,
                    (
                        title[:220],
                        doc_type[:48],
                        lang,
                        authority[:220],
                        source_url[:600],
                        keywords[:400],
                        content_markdown,
                        file_path[:400],
                        sha,
                        int(bool(is_official_download)),
                        now,
                        clean_slug,
                    ),
                )
                self._conn.execute("DELETE FROM legal_templates_fts WHERE slug = ?", (clean_slug,))
            else:
                tpl_id = f"tpl_{uuid.uuid4().hex[:12]}"
                self._conn.execute(
                    """
                    INSERT INTO legal_templates
                    (id, slug, title, doc_type, language, authority, source_url, keywords,
                     content_markdown, file_path, sha256, is_official_download, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        tpl_id,
                        clean_slug,
                        title[:220],
                        doc_type[:48],
                        lang,
                        authority[:220],
                        source_url[:600],
                        keywords[:400],
                        content_markdown,
                        file_path[:400],
                        sha,
                        int(bool(is_official_download)),
                        now,
                        now,
                    ),
                )
            self._conn.execute(
                """
                INSERT INTO legal_templates_fts
                (slug, title, doc_type, authority, keywords, content_markdown)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (clean_slug, title[:220], doc_type[:48], authority[:220], keywords[:400], content_markdown[:24000]),
            )
            row = self._conn.execute("SELECT * FROM legal_templates WHERE id = ?", (tpl_id,)).fetchone()
            return self._row_to_dict(row, include_content=True)

    def get_by_id(self, template_id: str) -> Optional[dict[str, Any]]:
        with self._lock:
            row = self._conn.execute("SELECT * FROM legal_templates WHERE id = ?", (template_id,)).fetchone()
            return self._row_to_dict(row, include_content=True) if row else None

    def get_by_slug(self, slug: str) -> Optional[dict[str, Any]]:
        with self._lock:
            row = self._conn.execute("SELECT * FROM legal_templates WHERE slug = ?", (slug,)).fetchone()
            return self._row_to_dict(row, include_content=True) if row else None

    def list_templates(
        self,
        *,
        doc_type: Optional[str] = None,
        language: Optional[str] = None,
        limit: int = 40,
    ) -> list[dict[str, Any]]:
        clauses: list[str] = []
        params: list[Any] = []
        if doc_type and doc_type.strip().lower() not in ("", "all", "document"):
            clauses.append("lower(doc_type) = ?")
            params.append(doc_type.strip().lower())
        if language and language.strip().upper() in ("EN", "NP"):
            clauses.append("language = ?")
            params.append(language.strip().upper())
        where = (" WHERE " + " AND ".join(clauses)) if clauses else ""
        params.append(max(1, min(100, int(limit))))
        with self._lock:
            rows = self._conn.execute(
                f"SELECT * FROM legal_templates{where} ORDER BY is_official_download DESC, updated_at DESC LIMIT ?",
                params,
            ).fetchall()
        return [self._row_to_dict(r, include_content=False) for r in rows]

    def search_local(
        self,
        query: str,
        *,
        doc_type: Optional[str] = None,
        language: Optional[str] = None,
        limit: int = 6,
    ) -> list[dict[str, Any]]:
        fts_q = _tokenize_fts(query)
        if not fts_q:
            return self.list_templates(doc_type=doc_type, language=language, limit=limit)
        max_rows = max(1, min(20, int(limit)))
        with self._lock:
            try:
                rows = self._conn.execute(
                    """
                    SELECT t.*, bm25(legal_templates_fts) AS rank
                    FROM legal_templates_fts
                    JOIN legal_templates t ON t.slug = legal_templates_fts.slug
                    WHERE legal_templates_fts MATCH ?
                    ORDER BY rank ASC, t.is_official_download DESC
                    LIMIT ?
                    """,
                    (fts_q, max_rows * 2),
                ).fetchall()
            except sqlite3.OperationalError:
                return []
        hits: list[dict[str, Any]] = []
        for r in rows:
            if doc_type and doc_type.strip().lower() not in ("", "all", "document"):
                if r["doc_type"].lower() != doc_type.strip().lower():
                    continue
            if language and language.strip().upper() in ("EN", "NP"):
                if r["language"].upper() != language.strip().upper():
                    continue
            d = self._row_to_dict(r, include_content=True)
            d["rank"] = float(r["rank"])
            hits.append(d)
            if len(hits) >= max_rows:
                break
        return hits

    def count(self) -> int:
        with self._lock:
            row = self._conn.execute("SELECT COUNT(*) FROM legal_templates").fetchone()
            return int(row[0]) if row else 0

    def close(self) -> None:
        with self._lock:
            try:
                self._conn.close()
            except Exception:
                pass
