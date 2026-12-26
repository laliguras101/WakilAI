"""Growing server-side SQLite + FTS5 store for real Nepal Kanoon Patrika (NKP) precedents.

Supports both:
  1. Full structured Supreme Court decisions parsed directly from `nkp.gov.np/full_detail/{id}`
     (Decision No., BS year, volume/issue, case number, bench, parties, cited precedents,
     related statutes, and holding excerpt).
  2. Live discovered `nkp.gov.np` / `supremecourt.gov.np` search results (skipping generic
     homepage stubs with empty decision metadata).

Includes bilingual EN -> NP legal term expansion inside `search_cached()` so English
queries seamlessly match Nepali-script NKP Supreme Court rulings.
"""

from __future__ import annotations

import re
import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from html import unescape
from pathlib import Path
from typing import Any, Optional, Sequence
from urllib.parse import urlparse

_DECISION_EN_RE = re.compile(
    r"(?:NKP\s*(?:20\d{2}|21\d{2})?[^\d]{0,18}(?:Decision|D\.?N\.?|DN|No\.?|#)\s*#?\s*(\d{3,6})"
    r"|निर्णय\s*नं\.?\s*([0-9०-९]{3,6})"
    r"|नि\.?\s*नं\.?\s*([0-9०-९]{3,6}))",
    re.IGNORECASE,
)
_YEAR_BS_RE = re.compile(r"\b(20\d{2}|21\d{2})\b")
_DEVANAGARI_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")
_ALLOWED_NKP_DOMAINS = ("nkp.gov.np", "supremecourt.gov.np")
_GENERIC_TITLES = frozenset(
    {
        "नेपाल कानून पत्रिका",
        "nepal kanoon patrika",
        "supremecourt.gov.np",
        "supreme court of nepal",
        "सर्वोच्च अदालत :: supreme court of nepal",
        "सर्वोच्च अदालत नेपाल",
        "nkp.gov.np",
    }
)

# Bilingual EN -> NP terms so English statutory queries retrieve Nepali NKP holdings.
_NKP_BILINGUAL_MAP: tuple[tuple[tuple[str, ...], tuple[str, ...]], ...] = (
    (("privacy", "article 28"), ("गोपनीयता", "संविधान", "मौलिक हक")),
    (("writ", "habeas", "mandamus", "certiorari", "article 133"), ("उत्प्रेषण", "परमादेश", "बन्दीप्रत्यक्षीकरण", "रिट")),
    (("rent", "tenancy", "tenant", "landlord", "evict", "gharbeti"), ("घरबहाल", "बहाल", "भाडा")),
    (("contract", "breach", "damages"), ("करार", "क्षतिपूर्ति")),
    (("divorce", "alimony", "custody", "marriage"), ("सम्बन्धविच्छेद", "विवाह", "मानाचामल")),
    (("partition", "inheritance", "ansha", "anshabanda", "property", "daughter"), ("अंश", "अंशबण्डा", "अपुताली", "सम्पत्ति")),
    (("defamation", "libel", "slander", "gali", "beijjati"), ("गाली", "बेइज्जती", "मानहानि")),
    (("fraud", "cheating", "forgery", "kirtte", "theft"), ("ठगी", "कीर्ते", "चोरी")),
    (("rape", "murder", "homicide", "assault", "kidnap"), ("ज्यान", "कर्तव्य", "करणी", "अपहरण", "कुटपिट")),
    (("cheque", "check", "bounce", "dishonour", "banking"), ("चेक", "अनादर", "बैंकिङ", "बैंक")),
    (("cyber", "electronic", "online", "social media", "hacking"), ("विद्युतीय", "साइबर", "कारोबार")),
    (("labour", "labor", "salary", "termination", "dismiss", "overtime", "leave"), ("श्रम", "पारिश्रमिक", "बर्खास्त", "पुनर्बहाली")),
    (("company", "shareholder", "director", "ocr", "liquidation"), ("कम्पनी", "शेयरधनी", "सञ्चालक")),
    (("tax", "vat", "income tax", "revenue"), ("आयकर", "कर", "मूल्य अभिवृद्धि")),
    (("consumer", "defective", "expired", "refund"), ("उपभोक्ता", "क्षतिपूर्ति")),
    (("traffic", "vehicle", "accident", "drunk", "license"), ("सवारी", "दुर्घटना", "मापसे", "लाइसेन्स")),
    (("evidence", "witness", "burden", "confession"), ("प्रमाण", "साक्षी", "बयान")),
    (("bail", "arrest", "fir", "remand", "limitation"), ("धरौटी", "पक्राउ", "थुना", "हदम्याद", "जाहेरी")),
)


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _normalize_digits(text: str) -> str:
    return (text or "").translate(_DEVANAGARI_DIGITS)


def extract_nkp_decision_id(title: str, snippet: str = "", url: str = "") -> str:
    """Extract a normalized NKP decision identifier if present (e.g. `NKP 2080 Decision #11149`)."""
    combined = _normalize_digits(f"{title} {snippet} {url}")
    match = _DECISION_EN_RE.search(combined)
    if match:
        num = match.group(1) or match.group(2) or match.group(3)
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


def _is_generic_stub(title: str, decision_id: str, snippet: str) -> bool:
    clean_t = re.sub(r"\s+", " ", (title or "").strip().lower())
    if decision_id:
        return False
    if clean_t in _GENERIC_TITLES:
        return True
    return len((snippet or "").strip()) < 35


def _decision_key_for(decision_id: str, url: str, title: str) -> str:
    if decision_id:
        return re.sub(r"\s+", " ", decision_id.strip().lower())
    clean_url = (url or "").strip().lower().rstrip("/")
    if clean_url:
        return f"url:{clean_url}"
    return f"title:{re.sub(r'\s+', ' ', (title or '').strip().lower())[:160]}"


def parse_nkp_detail_html(html_text: str, url: str) -> Optional[dict[str, Any]]:
    """Parse structured Supreme Court ruling metadata from `nkp.gov.np/full_detail/{id}` HTML."""
    if not html_text:
        return None
    raw = re.sub(r"<script[\s\S]*?</script>|<style[\s\S]*?</style>", " ", html_text, flags=re.I)
    raw = re.sub(r"<(?:br|/p|/div|/tr|/li|/h[1-6])[^>]*>", "\n", raw, flags=re.I)
    raw = re.sub(r"<[^>]+>", " ", raw)
    lines = [re.sub(r"\s+", " ", unescape(ln)).strip() for ln in raw.splitlines()]
    lines = [ln for ln in lines if ln]
    joined = "\n".join(lines)

    # Find decision headline e.g. `निर्णय नं. १११४९ - जबरजस्ती करणी उद्योग`
    dn_match = re.search(r"निर्णय\s*नं\.?\s*([0-9०-९]{3,6})\s*[-–—:]?\s*([^\n]{0,160})", joined)
    if not dn_match:
        return None
    dn_num = _normalize_digits(dn_match.group(1))
    subject = dn_match.group(2).strip(" -–—:")
    year_m = re.search(r"साल\s*:\s*([0-9०-९]{4})", joined)
    vol_m = re.search(r"भाग\s*:\s*([0-9०-९]{1,3})", joined)
    ed_m = re.search(r"अंक\s*:\s*([0-9०-९]{1,2})", joined)
    date_m = re.search(r"फैसला\s*मिति\s*:\s*([0-9०-९/।\-]{6,14})", joined)
    case_no_m = re.search(r"([0-9०-९]{3}-[A-Z]{2,3}-[0-9०-९]{3,5})", _normalize_digits(joined))
    laws_m = re.search(r"सम्बद्ध\s*कानून\s*:\s*([\s\S]{4,400}?)(?:अवलम्बित\s*नजिर|प्रकरण|आदेश|फैसला|१\.|विषय|$)", joined)
    cited_m = re.search(r"अवलम्बित\s*नजिर\s*:\s*([\s\S]{4,350}?)(?:सम्बद्ध\s*कानून|प्रकरण|विषय|$)", joined)
    judges = re.findall(r"माननीय\s+न्यायाधीश\s+[^\n]{3,60}", joined)[:5]
    parties_m = re.findall(r"(?:निवेदक/वादी|विपक्षी/प्रतिवादी)\s*:\s*([^\n]{3,140})", joined)[:2]

    year_bs = _normalize_digits(year_m.group(1)) if year_m else ""
    vol = _normalize_digits(vol_m.group(1)) if vol_m else ""
    ed = _normalize_digits(ed_m.group(1)) if ed_m else ""
    decision_date = _normalize_digits(date_m.group(1)) if date_m else ""
    decision_id = f"NKP {year_bs} Decision #{dn_num}" if year_bs else f"NKP Decision #{dn_num}"
    title = f"{decision_id} — {subject}" if subject else decision_id

    # Extract concise ratio/holding lines (around सिद्धान्त / प्रकरण / ठहर)
    holding_parts: list[str] = []
    if subject:
        holding_parts.append(f"मुद्दा: {subject}")
    if case_no_m:
        holding_parts.append(f"मुद्दा नं.: {case_no_m.group(1)}")
    if decision_date:
        holding_parts.append(f"फैसला मिति: {decision_date}")
    if laws_m:
        laws_clean = re.sub(r"\s+", " ", laws_m.group(1)).strip()
        holding_parts.append(f"सम्बद्ध कानून: {laws_clean[:220]}")
    if cited_m:
        cited_clean = re.sub(r"\s+", " ", cited_m.group(1)).strip()
        holding_parts.append(f"अवलम्बित नजिर: {cited_clean[:180]}")
    ratio_m = re.search(r"(?:सिद्धान्त|ठहर|निर्णयको\s+सार)\s*[:：]?\s*([\s\S]{30,420})", joined)
    if ratio_m:
        holding_parts.append(re.sub(r"\s+", " ", ratio_m.group(1)).strip()[:300])
    elif len(lines) > 35:
        for ln in lines[25:80]:
            if len(ln) >= 70 and not ln.startswith(("माननीय", "विद्वान्", "निर्णय", "Toggle", "शब्दबाट")):
                holding_parts.append(ln[:260])
                break

    return {
        "decision_id": decision_id,
        "year_bs": year_bs,
        "volume": vol,
        "issue": ed,
        "decision_date": decision_date,
        "case_no": case_no_m.group(1) if case_no_m else "",
        "title": title[:260],
        "judges": "; ".join(judges)[:300],
        "parties": " vs ".join(parties_m)[:280],
        "related_laws": re.sub(r"\s+", " ", laws_m.group(1)).strip()[:400] if laws_m else "",
        "cited_precedents": re.sub(r"\s+", " ", cited_m.group(1)).strip()[:320] if cited_m else "",
        "snippet": " | ".join(holding_parts)[:800],
        "url": url,
        "domain": "nkp.gov.np",
    }


def _expand_nkp_query_tokens(query: str) -> list[str]:
    norm = _normalize_digits(query or "")
    low = norm.lower()
    tokens = [
        tok
        for tok in re.findall(r"[\w\u0900-\u097F]{2,}", norm)
        if tok.lower() not in {"the", "and", "for", "with", "what", "how", "under", "nepal", "law", "act", "code", "sec", "section"}
    ]
    seen = {t.lower() for t in tokens}
    for triggers, np_terms in _NKP_BILINGUAL_MAP:
        if any(tr in low for tr in triggers):
            for nt in np_terms:
                if nt not in seen:
                    seen.add(nt)
                    tokens.append(nt)
    return tokens[:14]


class NKPStore:
    """Thread-safe SQLite + FTS5 store of real discovered & seeded NKP precedents."""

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
                    year_bs TEXT NOT NULL DEFAULT '',
                    volume TEXT NOT NULL DEFAULT '',
                    issue TEXT NOT NULL DEFAULT '',
                    decision_date TEXT NOT NULL DEFAULT '',
                    case_no TEXT NOT NULL DEFAULT '',
                    judges TEXT NOT NULL DEFAULT '',
                    parties TEXT NOT NULL DEFAULT '',
                    related_laws TEXT NOT NULL DEFAULT '',
                    cited_precedents TEXT NOT NULL DEFAULT '',
                    hit_count INTEGER NOT NULL DEFAULT 1,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
                """
            )
            # Safe additive migrations for pre-existing `nkp_cache.db` files.
            existing_cols = {
                row[1] for row in self._conn.execute("PRAGMA table_info(nkp_precedents)").fetchall()
            }
            for col in (
                "year_bs",
                "volume",
                "issue",
                "decision_date",
                "case_no",
                "judges",
                "parties",
                "related_laws",
                "cited_precedents",
            ):
                if col not in existing_cols:
                    self._conn.execute(f"ALTER TABLE nkp_precedents ADD COLUMN {col} TEXT NOT NULL DEFAULT ''")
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

    def purge_generic_stubs(self) -> int:
        """Remove useless generic homepage rows lacking decision IDs or substantive text."""
        removed = 0
        with self._lock, self._conn:
            rows = self._conn.execute(
                "SELECT decision_key, title, decision_id, snippet FROM nkp_precedents"
            ).fetchall()
            for r in rows:
                if _is_generic_stub(r["title"], r["decision_id"], r["snippet"]):
                    self._conn.execute("DELETE FROM nkp_precedents WHERE decision_key = ?", (r["decision_key"],))
                    self._conn.execute("DELETE FROM nkp_precedents_fts WHERE decision_key = ?", (r["decision_key"],))
                    removed += 1
        return removed

    def upsert_structured_precedent(
        self,
        record: dict[str, Any],
        *,
        query_origin: str = "",
        source: str = "nkp_official",
    ) -> Optional[dict[str, Any]]:
        url = str(record.get("url") or "").strip()
        title = str(record.get("title") or "").strip()
        snippet = str(record.get("snippet") or "").strip()
        if not url or not title or not _is_nkp_domain(url):
            return None
        decision_id = str(record.get("decision_id") or "").strip() or extract_nkp_decision_id(title, snippet, url)
        if _is_generic_stub(title, decision_id, snippet):
            return None
        dkey = _decision_key_for(decision_id, url, title)
        domain = str(record.get("domain") or "nkp.gov.np").strip()
        now = _utc_now_iso()
        clean_snippet = re.sub(r"\s+", " ", snippet)[:800]
        related_laws = str(record.get("related_laws") or "")[:400]
        fts_snippet = f"{clean_snippet} {related_laws} {record.get('parties') or ''}".strip()

        with self._lock, self._conn:
            existing = self._conn.execute(
                "SELECT id, snippet FROM nkp_precedents WHERE decision_key = ?", (dkey,)
            ).fetchone()
            if existing is not None:
                rec_id = existing["id"]
                best_snippet = clean_snippet if len(clean_snippet) >= len(existing["snippet"] or "") else existing["snippet"]
                self._conn.execute(
                    """
                    UPDATE nkp_precedents
                    SET title=?, snippet=?, url=?, domain=?, year_bs=?, volume=?, issue=?,
                        decision_date=?, case_no=?, judges=?, parties=?, related_laws=?,
                        cited_precedents=?, hit_count=hit_count+1, updated_at=?
                    WHERE decision_key=?
                    """,
                    (
                        title[:260],
                        best_snippet,
                        url,
                        domain,
                        str(record.get("year_bs") or ""),
                        str(record.get("volume") or ""),
                        str(record.get("issue") or ""),
                        str(record.get("decision_date") or ""),
                        str(record.get("case_no") or ""),
                        str(record.get("judges") or ""),
                        str(record.get("parties") or ""),
                        related_laws,
                        str(record.get("cited_precedents") or ""),
                        now,
                        dkey,
                    ),
                )
                self._conn.execute("DELETE FROM nkp_precedents_fts WHERE decision_key = ?", (dkey,))
            else:
                rec_id = f"nkp_{uuid.uuid4().hex[:12]}"
                best_snippet = clean_snippet
                self._conn.execute(
                    """
                    INSERT INTO nkp_precedents
                    (id, decision_key, decision_id, title, snippet, url, domain, query_origin,
                     year_bs, volume, issue, decision_date, case_no, judges, parties,
                     related_laws, cited_precedents, hit_count, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
                    """,
                    (
                        rec_id,
                        dkey,
                        decision_id,
                        title[:260],
                        best_snippet,
                        url,
                        domain,
                        re.sub(r"\s+", " ", (query_origin or "").strip())[:240],
                        str(record.get("year_bs") or ""),
                        str(record.get("volume") or ""),
                        str(record.get("issue") or ""),
                        str(record.get("decision_date") or ""),
                        str(record.get("case_no") or ""),
                        str(record.get("judges") or ""),
                        str(record.get("parties") or ""),
                        related_laws,
                        str(record.get("cited_precedents") or ""),
                        now,
                        now,
                    ),
                )
            self._conn.execute(
                """
                INSERT INTO nkp_precedents_fts (decision_key, decision_id, title, snippet, query_origin)
                VALUES (?, ?, ?, ?, ?)
                """,
                (dkey, decision_id, title[:260], fts_snippet[:1200], re.sub(r"\s+", " ", (query_origin or "").strip())[:240]),
            )
        return {
            "id": rec_id,
            "decision_id": decision_id,
            "title": title[:260],
            "snippet": best_snippet,
            "url": url,
            "domain": domain,
            "source": source,
        }

    def search_cached(self, query: str, *, limit: int = 4) -> list[dict[str, Any]]:
        """Return matching cached NKP decisions using bilingual EN <-> NP FTS5 expansion."""
        tokens = _expand_nkp_query_tokens(query)
        if not tokens:
            return []
        fts_query = " OR ".join(f'"{t}"*' for t in tokens)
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
                    ORDER BY (CASE WHEN p.decision_id != '' THEN 0 ELSE 1 END) ASC, rank ASC, p.hit_count DESC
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
            if not _is_generic_stub(row["title"], row["decision_id"], row["snippet"])
        ]

    def upsert_web_results(
        self,
        query: str,
        results: Sequence[Any],
        *,
        limit: int = 5,
    ) -> list[dict[str, Any]]:
        """Persist real substantive NKP/Supreme Court web results (skipping generic homepage stubs)."""
        stored: list[dict[str, Any]] = []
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
                snippet = str(getattr(item, "content", None) or getattr(item, "snippet", "") or "").strip()
                domain = str(getattr(item, "domain", "") or "").strip()
            if not url or not title or not _is_nkp_domain(url):
                continue
            if not domain:
                try:
                    host = urlparse(url).netloc.lower()
                    domain = host[4:] if host.startswith("www.") else host
                except Exception:
                    domain = "nkp.gov.np"
            rec = self.upsert_structured_precedent(
                {
                    "title": title,
                    "snippet": snippet,
                    "url": url,
                    "domain": domain,
                },
                query_origin=query,
                source="nkp_web",
            )
            if rec is not None:
                stored.append(rec)
        return stored

    def count(self) -> int:
        with self._lock:
            row = self._conn.execute("SELECT COUNT(*) FROM nkp_precedents").fetchone()
            return int(row[0]) if row else 0

    def existing_urls(self) -> set[str]:
        with self._lock:
            rows = self._conn.execute("SELECT url FROM nkp_precedents WHERE url != ''").fetchall()
            return {str(r[0]).strip().lower().rstrip("/") for r in rows}

    def get_by_decision_number(self, decision_no: str) -> Optional[dict[str, Any]]:
        """Look up a single structured NKP ruling by decision number (e.g. '11383', 'नि.नं. ११३८३', or 'NKP 2075 Decision #10076')."""
        digits = _normalize_digits(decision_no or "")
        # Prefer explicit decision-number markers so a leading BS year (e.g. 2075) is never mistaken for the decision ID.
        m = (
            re.search(r"#\s*(\d{3,6})\b", digits)
            or re.search(r"(?:नि\.?\s*नं\.?|decision\s*(?:no\.?|#)?)\s*(\d{3,6})\b", digits, re.IGNORECASE)
        )
        if m:
            num = m.group(1)
        else:
            all_nums = re.findall(r"\b(\d{3,6})\b", digits)
            if not all_nums:
                return None
            num = all_nums[-1]
        with self._lock:
            row = self._conn.execute(
                """
                SELECT id, decision_id, title, snippet, url, domain, year_bs, volume, issue,
                       decision_date, case_no, judges, parties, related_laws, cited_precedents
                FROM nkp_precedents
                WHERE decision_id LIKE ?
                LIMIT 1
                """,
                (f"%#{num}",),
            ).fetchone()
        if row is None:
            return None
        data = dict(row)
        data["source"] = "nkp_cache"
        return data

    def close(self) -> None:
        with self._lock:
            try:
                self._conn.close()
            except Exception:
                pass
