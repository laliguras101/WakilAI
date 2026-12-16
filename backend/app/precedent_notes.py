"""Link retrieved NKP (Nepal Kanoon Patrika) chunks to statutory chunks as
Supreme Court precedent notes (`US-32`).

A precedent note is only attached when an NKP chunk demonstrably refers to the
same act/section as the statutory chunk it annotates (explicit linkage
metadata, a matching linked section, or a ``Sec. <num>`` / ``Dafa <num>``
mention in the NKP text together with an act-name match).  Unlinked NKP
chunks are ignored so the client never renders a fabricated precedent.
"""

from __future__ import annotations

import re
from typing import Any, Iterable, Sequence

from app.schemas import CategoryEnum, RetrievedChunk, SupremeCourtPrecedentNote

_DEVANAGARI_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")
_SECTION_MENTION_RE = re.compile(
    r"(?:sec(?:tion)?|dafa|दफा)\.?\s*(\d{1,4})",
    re.IGNORECASE,
)
_DECISION_RE = re.compile(
    r"(NKP\s*\d{4}\s*(?:Decision\s*)?#?\s*\d+|Decision\s*#\s*\d+)",
    re.IGNORECASE,
)
_BENCH_RE = re.compile(
    r"\b(Full Bench|Division Bench|Single Bench|Special Bench|Constitutional Bench)\b",
    re.IGNORECASE,
)
_ACT_STOPWORDS = {"section", "article", "chapter", "code", "act", "the"}
_MAX_NOTES_PER_CHUNK = 3
_SUMMARY_MAX_CHARS = 600


def _normalize_digits(value: Any) -> str:
    return str(value or "").translate(_DEVANAGARI_DIGITS).strip()


def _normalize_section(value: Any) -> str:
    text = _normalize_digits(value).lower()
    text = re.sub(r"^(sec(?:tion)?|dafa|article)\.?\s*", "", text)
    return text.strip().strip(".")


def _meta_str(metadata: dict[str, Any], *keys: str) -> str:
    for key in keys:
        raw = metadata.get(key)
        if isinstance(raw, str) and raw.strip():
            return raw.strip()
        if raw is not None and not isinstance(raw, (dict, list)):
            text = str(raw).strip()
            if text:
                return text
    return ""


def _act_tokens(value: str) -> set[str]:
    tokens = set(re.findall(r"[a-z]{4,}", (value or "").lower()))
    return tokens - _ACT_STOPWORDS


def _is_nkp_act_name(value: str) -> bool:
    lowered = (value or "").lower()
    return "nkp" in lowered or "kanoon patrika" in lowered or "kanun patrika" in lowered


def is_precedent_chunk(chunk: RetrievedChunk) -> bool:
    """Return whether a retrieved chunk is an NKP / precedent source."""
    if chunk.category == CategoryEnum.NKP:
        return True
    if chunk.metadata.get("is_precedent") is True:
        return True
    if chunk.metadata.get("is_precedent") == "true":
        return True
    return _is_nkp_act_name(chunk.citation_label)


def _linked_section(chunk: RetrievedChunk) -> str:
    explicit = _meta_str(
        chunk.metadata,
        "linked_section_num",
        "linked_section",
        "related_section_num",
        "related_section",
    )
    if explicit:
        return _normalize_section(explicit)
    return _normalize_section(chunk.section_num)


def _linked_act(chunk: RetrievedChunk) -> str:
    explicit = _meta_str(
        chunk.metadata,
        "linked_act_name",
        "related_act_name",
        "related_act",
    )
    if explicit:
        return explicit
    if _is_nkp_act_name(chunk.act_name):
        return ""
    return (chunk.act_name or "").strip()


def _mentioned_sections(text: str) -> set[str]:
    normalized = (text or "").translate(_DEVANAGARI_DIGITS)
    return {_normalize_section(m.group(1)) for m in _SECTION_MENTION_RE.finditer(normalized)}


def _act_matches(nkp: RetrievedChunk, target: RetrievedChunk) -> bool:
    target_act = (target.act_name or "").strip()
    if not target_act:
        return True
    nkp_act = _linked_act(nkp)
    if nkp_act:
        if nkp_act.lower() == target_act.lower():
            return True
        if _act_tokens(nkp_act) & _act_tokens(target_act):
            return True
        return False
    haystack = f"{nkp.act_name} {nkp.citation_label} {nkp.text}".lower()
    if target_act.lower() in haystack:
        return True
    return bool(_act_tokens(target_act) & _act_tokens(haystack))


def _explicitly_linked(nkp: RetrievedChunk, target: RetrievedChunk) -> bool:
    linked_act = _meta_str(nkp.metadata, "linked_act_name", "related_act_name")
    linked_sec = _normalize_section(
        _meta_str(
            nkp.metadata,
            "linked_section_num",
            "linked_section",
            "related_section_num",
            "related_section",
        )
    )
    target_sec = _normalize_section(target.section_num)
    if linked_sec and target_sec and linked_sec == target_sec:
        if not linked_act or linked_act.lower() == (target.act_name or "").strip().lower():
            return True
    return False


def chunk_links_to_precedent(nkp: RetrievedChunk, target: RetrievedChunk) -> bool:
    """Return whether NKP chunk `nkp` demonstrably interprets `target`."""
    if nkp.chunk_id and nkp.chunk_id == target.chunk_id:
        return False
    if _explicitly_linked(nkp, target):
        return True
    target_sec = _normalize_section(target.section_num)
    if not target_sec:
        return False
    nkp_sec = _linked_section(nkp)
    if nkp_sec == target_sec and _act_matches(nkp, target):
        return True
    if target_sec in _mentioned_sections(nkp.text):
        return _act_matches(nkp, target)
    return False


def _extract_decision_number(chunk: RetrievedChunk) -> str:
    explicit = _meta_str(
        chunk.metadata,
        "decision_number",
        "decision_no",
        "decisionNumber",
        "nkp_decision",
        "nkp_decision_number",
    )
    if explicit:
        return explicit
    match = _DECISION_RE.search(f"{chunk.citation_label} {chunk.text}")
    if match:
        return re.sub(r"\s+", " ", match.group(1)).strip()
    if chunk.citation_label.strip():
        return chunk.citation_label.strip()
    return chunk.doc_id or "Supreme Court Precedent"


def _extract_bench_type(chunk: RetrievedChunk) -> str:
    explicit = _meta_str(chunk.metadata, "bench_type", "benchType", "bench")
    if explicit:
        return explicit
    match = _BENCH_RE.search(chunk.text or "")
    return match.group(1).title() if match else ""


def _clip_summary(text: str) -> str:
    cleaned = re.sub(r"\s+", " ", (text or "")).strip()
    if len(cleaned) <= _SUMMARY_MAX_CHARS:
        return cleaned
    return cleaned[:_SUMMARY_MAX_CHARS].rsplit(" ", 1)[0].strip() + "…"


def build_precedent_note(
    nkp: RetrievedChunk,
    target: RetrievedChunk,
) -> SupremeCourtPrecedentNote:
    """Build a structured precedent note from an NKP chunk linked to `target`."""
    summary_en = _meta_str(nkp.metadata, "summary_en", "summaryEn", "summary")
    if not summary_en:
        summary_en = _clip_summary(nkp.text)
    summary_np = _meta_str(
        nkp.metadata, "summary_np", "summaryNP", "summary_ne", "summaryNe"
    )
    return SupremeCourtPrecedentNote(
        decision_number=_extract_decision_number(nkp),
        bench_type=_extract_bench_type(nkp),
        summary_en=summary_en,
        summary_np=summary_np,
        citation_label=(nkp.citation_label or "").strip(),
        linked_act_name=(target.act_name or "").strip(),
        linked_section_num=_normalize_section(target.section_num),
    )


def _notes_from_target_metadata(target: RetrievedChunk) -> list[SupremeCourtPrecedentNote]:
    raw = target.metadata.get("precedent_notes")
    if not isinstance(raw, list):
        return []
    notes: list[SupremeCourtPrecedentNote] = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        try:
            notes.append(SupremeCourtPrecedentNote.model_validate(item))
        except Exception:
            continue
    return notes


def notes_for_target(
    target: RetrievedChunk,
    candidates: Sequence[RetrievedChunk],
) -> list[SupremeCourtPrecedentNote]:
    """Resolve up to three precedent notes linked to `target`."""
    embedded = _notes_from_target_metadata(target)
    if embedded:
        return embedded[:_MAX_NOTES_PER_CHUNK]
    if target.precedent_notes:
        return list(target.precedent_notes)[:_MAX_NOTES_PER_CHUNK]
    notes: list[SupremeCourtPrecedentNote] = []
    seen: set[str] = set()
    for candidate in candidates:
        if not is_precedent_chunk(candidate):
            continue
        if not chunk_links_to_precedent(candidate, target):
            continue
        note = build_precedent_note(candidate, target)
        key = note.decision_number.strip().lower()
        if key in seen:
            continue
        seen.add(key)
        notes.append(note)
        if len(notes) >= _MAX_NOTES_PER_CHUNK:
            break
    return notes


def attach_precedent_notes(
    citations: Sequence[RetrievedChunk],
    supplementary: Iterable[RetrievedChunk] = (),
) -> list[RetrievedChunk]:
    """Return copies of `citations` with linked NKP precedent notes attached.

    Original chunk instances are never mutated; chunks without any linked
    precedent keep ``precedent_notes == []``.
    """
    pool = list(citations) + list(supplementary)
    attached: list[RetrievedChunk] = []
    for chunk in citations:
        if is_precedent_chunk(chunk):
            attached.append(chunk)
            continue
        notes = notes_for_target(chunk, pool)
        if notes:
            attached.append(chunk.model_copy(update={"precedent_notes": notes}))
        else:
            attached.append(chunk)
    return attached