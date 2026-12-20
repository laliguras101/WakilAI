"""Conservative Devanagari repair and text-quality scoring for extracted legal text.

Law Commission PDFs frequently extract with visual-order glyphs (legacy fonts
or broken ToUnicode CMaps), producing text like ``नपे ालको`` (should be
``नेपालको``), ``संिोधन`` or runs of duplicated glyphs.  The repair rules here
only apply transforms that cannot turn valid Devanagari into invalid text:
a word may never begin with a vowel sign, a consonant may never carry two
post-base signs, and a vowel sign is never separated from its neighbour by a
space.  Digits and dandas are never collapsed.  Quality scoring then lets
ingestion drop unrecoverable chunks instead of indexing garbage.
"""

from __future__ import annotations

import re
from typing import Any, Sequence, TypeVar

_DEVANAGARI_RE = re.compile(r"[\u0900-\u097F]")
_CONS = "\u0915-\u0939\u0958-\u095F"
_VOWEL_SIGNS = "\u093E-\u094C\u0962\u0963"
_MATRA_OR_VIRAMA = "\u093A-\u094D\u0962\u0963"
_POST_BASE = "\u093E-\u094C"
_PUA_RE = re.compile(r"[\uE000-\uF8FF]")

_CTRL_RE = re.compile(r"[\u00AD\uFEFF\u200B\u0000-\u0008\u000B\u000C\u000E-\u001F]")
# Never merge a space when the next token starts with `ि` (pre-base sign):
# that is a new word, and merging would let the matra swap cross the boundary.
_SPACE_BETWEEN_SIGNS_RE = re.compile(
    rf"([{_MATRA_OR_VIRAMA}])\s+(?![ि\u200C\u200D])([{_MATRA_OR_VIRAMA}])"
)
# A consonant can never carry two post-base signs in valid Devanagari: the
# first sign belongs to the preceding consonant (visual-order extraction).
# `ि` is pre-base and is never moved by this rule.
_STACKED_POST_SIGNS_RE = re.compile(
    rf"(?<=[{_CONS}])([{_CONS}])((?!\u093F)[{_POST_BASE}])([{_POST_BASE}])"
)
_LEADING_I_RE = re.compile(rf"(?<![\u0900-\u097F])ि([{_CONS}](?:\u094D[{_CONS}])*)")
_DOUBLE_VOWEL_SIGN_RE = re.compile(r"([\u093E-\u094C])\1")
# Repeated-glyph artifacts only ever affect Devanagari letters/signs; digits,
# dandas and Latin text (URLs such as `www`) are preserved exactly.
_CHAR_RUN_RE = re.compile(r"([\u0900-\u097F])\1{2,}")

_BAD_WORD_RE = re.compile(
    rf"^[{_VOWEL_SIGNS}]"                       # word starts with a vowel sign
    rf"|[{_CONS}][\u0947\u0948][{_POST_BASE}]"  # two post-base signs on one consonant
    rf"|([\u0900-\u097F])\1{{2,}}"              # 3+ repeated Devanagari glyphs
    rf"|\ufffd"                                # replacement character
)

_MAX_REPAIR_PASSES = 3


def _collapse_glyph_run(match: re.Match[str]) -> str:
    """Collapse 3+ identical Devanagari glyphs, but never digits or dandas."""
    char = match.group(1)
    if char.isdigit() or char in "।॥":
        return match.group(0)
    return char


def _repair_once(text: str) -> str:
    repaired = _SPACE_BETWEEN_SIGNS_RE.sub(r"\1\2", text)
    for _ in range(_MAX_REPAIR_PASSES):
        next_pass = _STACKED_POST_SIGNS_RE.sub(r"\2\1\3", repaired)
        if next_pass == repaired:
            break
        repaired = next_pass
    repaired = _LEADING_I_RE.sub(r"\1ि", repaired)
    repaired = _DOUBLE_VOWEL_SIGN_RE.sub(r"\1", repaired)
    return _CHAR_RUN_RE.sub(_collapse_glyph_run, repaired)


def repair_devanagari_text(text: str) -> str:
    """Apply only lossless Devanagari normalizations; valid text is unchanged.

    Runs to a fixed point (max three passes), so ``repair(repair(x)) == repair(x)``.
    """
    if not text:
        return text
    repaired = _CTRL_RE.sub("", text)
    for _ in range(_MAX_REPAIR_PASSES):
        next_pass = _repair_once(repaired)
        if next_pass == repaired:
            break
        repaired = next_pass
    return repaired


def score_text_quality(text: str) -> float:
    """Return a 0..1 quality score (1 = clean) for extracted chunk text.

    Devanagari words are penalized for impossible glyph sequences using the
    whole word count as the denominator, so one bad word in a mostly-English
    chunk is not fatal.  Private-use glyphs (broken font CMaps) and
    replacement characters are always penalized.
    """
    if not text or not text.strip():
        return 0.0
    words = text.split()
    if not words:
        return 0.0
    bad = sum(
        1
        for word in words
        if _DEVANAGARI_RE.search(word) and _BAD_WORD_RE.search(word)
    )
    pua = len(_PUA_RE.findall(text))
    junk = text.count("\ufffd") + len(_CTRL_RE.findall(text))
    penalty = (bad + pua + junk) / len(words) + pua / max(len(text), 1)
    return round(max(0.0, min(1.0, 1.0 - penalty)), 4)


_ChunkT = TypeVar("_ChunkT")


def chunk_text_quality(chunk: Any) -> float:
    """Read a chunk's stored ``metadata['text_quality']`` (default 1.0)."""
    meta = getattr(chunk, "metadata", None)
    if not isinstance(meta, dict):
        return 1.0
    try:
        return float(meta.get("text_quality", 1.0))
    except (TypeError, ValueError):
        return 1.0


def filter_low_quality_chunks(
    chunks: Sequence[_ChunkT],
    min_quality: float,
) -> list[_ChunkT]:
    """Drop chunks scoring below `min_quality` (no-op when threshold <= 0)."""
    if min_quality <= 0:
        return list(chunks)
    return [c for c in chunks if chunk_text_quality(c) >= min_quality]