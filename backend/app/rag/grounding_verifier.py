"""Lightweight deterministic grounding verifier for WakilAI answers.

Checks every cited Section/Article/Dafa/Dhara number, deadline/period, and NPR
monetary figure in a generated legal answer against the retrieved statutory
RAG chunks, NKP precedents, and live web search results. Zero extra LLM cost.
"""

from __future__ import annotations

import re
from typing import Any, Mapping, Sequence

_DEVANAGARI_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")

# English and Nepali number-word mappings so statutory prose like
# "twenty thousand rupees", "One Hundred Thousand", "thirty-five days",
# "पैँतीस दिन", "बीस हजार", "एक लाख" verifies accurately against digits.
_EN_UNITS: dict[str, int] = {
    "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
    "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
    "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
}
_EN_TENS: dict[str, int] = {
    "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
    "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
}
_EN_SCALES: dict[str, int] = {
    "hundred": 100,
    "thousand": 1000,
    "lakh": 100_000,
    "lakhs": 100_000,
    "million": 1_000_000,
    "crore": 10_000_000,
    "crores": 10_000_000,
}
_EN_NUM_WORD_RE = re.compile(
    r"\b(?:(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|"
    r"eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|"
    r"twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|"
    r"hundred|thousand|lakhs?|million|crores?|and)\b[\s-]*)+",
    re.IGNORECASE,
)

# Common Nepali statutory number words (cardinal + common spelling variants).
_NE_BASE_NUMBERS: dict[str, int] = {
    "एक": 1, "दुई": 2, "दुइ": 2, "तीन": 3, "तिन": 3, "चार": 4, "पाँच": 5, "पांच": 5,
    "छ": 6, "सात": 7, "आठ": 8, "नौ": 9, "दश": 10, "दस": 10,
    "एघार": 11, "बाह्र": 12, "तेह्र": 13, "चौध": 14, "पन्ध्र": 15, "सोह्र": 16,
    "सत्र": 17, "अठार": 18, "उन्नाइस": 19, "बीस": 20, "बिस": 20,
    "एक्काइस": 21, "चौबीस": 24, "पच्चीस": 25, "पच्चिस": 25,
    "तीस": 30, "तिस": 30, "पैँतीस": 35, "पैतीस": 35, "पैंतीस": 35,
    "चालीस": 40, "चालिस": 40, "पैंतालीस": 45, "पैंतालिस": 45,
    "पचास": 50, "साठी": 60, "सत्तरी": 70, "असी": 80, "नब्बे": 90,
}
_NE_SCALES: dict[str, int] = {
    "सय": 100,
    "हजार": 1000,
    "लाख": 100_000,
    "करोड": 10_000_000,
}
_NE_WORD_COMBO_RE = re.compile(
    r"(?:(एक|दुई|दुइ|तीन|तिन|चार|पाँच|पांच|छ|सात|आठ|नौ|दश|दस|पन्ध्र|बीस|बिस|"
    r"पच्चीस|पच्चिस|तीस|तिस|पैँतीस|पैतीस|पैंतीस|चालीस|चालिस|पचास|साठी|सत्तरी|असी|नब्बे)\s*)?"
    r"(सय|हजार|लाख|करोड)"
    r"(?:\s*(एक|दुई|दुइ|तीन|तिन|चार|पाँच|पांच|छ|सात|आठ|नौ|दश|दस))?"
)


def _extract_word_numbers(text: str) -> set[str]:
    """Extract normalized integer digit strings from English and Nepali number words."""
    found: set[str] = set()
    for match in _EN_NUM_WORD_RE.finditer(text):
        tokens = [t for t in re.split(r"[\s-]+", match.group(0).lower().strip()) if t and t != "and"]
        if not tokens:
            continue
        total = 0
        current = 0
        saw_number = False
        for tok in tokens:
            if tok in _EN_UNITS:
                current += _EN_UNITS[tok]
                saw_number = True
            elif tok in _EN_TENS:
                current += _EN_TENS[tok]
                saw_number = True
            elif tok == "hundred":
                current = (current or 1) * 100
                saw_number = True
            elif tok in _EN_SCALES:
                scale = _EN_SCALES[tok]
                total += (current or 1) * scale
                current = 0
                saw_number = True
        if saw_number:
            val = total + current
            if val > 0:
                found.add(str(val))

    for word, val in _NE_BASE_NUMBERS.items():
        if word == "छ":
            if re.search(r"(?<![\u0900-\u097F])छ\s*(?:दिन|महिना|वर्ष|साल|हप्ता|सय|हजार|लाख|करोड|रुपैयाँ)", text):
                found.add("6")
        elif re.search(rf"(?<![\u0900-\u097F]){re.escape(word)}(?![\u0900-\u097F])", text):
            found.add(str(val))

    for match in _NE_WORD_COMBO_RE.finditer(text):
        prefix, scale_word, suffix = match.group(1), match.group(2), match.group(3)
        mult = _NE_BASE_NUMBERS.get(prefix, 1) if prefix else 1
        val = mult * _NE_SCALES[scale_word]
        if suffix and suffix in _NE_BASE_NUMBERS:
            val += _NE_BASE_NUMBERS[suffix]
        if val > 0:
            found.add(str(val))

    return found

_SECTION_RE = re.compile(
    r"(?:\b(?:Section|Sec\.?|Article|Art\.?|Clause|Dafa|Dhara)\s*\.?\s*(\d{1,4}(?:\(\d+\))?)"
    r"|(?:दफा|धारा)\s*([0-9०-९]{1,4}))",
    re.IGNORECASE,
)
_PERIOD_RE = re.compile(
    r"\b(\d{1,4})\s*(?:-|\s)?\s*(days?|months?|years?|weeks?|दिन|महिना|वर्ष|हप्ता)\b",
    re.IGNORECASE,
)
_AMOUNT_RE = re.compile(
    r"(?:NPR|NRs\.?|Rs\.?|रु\.?)\s*(\d[\d,]{1,12}(?:\.\d+)?)",
    re.IGNORECASE,
)


def _norm_digits(text: str) -> str:
    return (text or "").translate(_DEVANAGARI_DIGITS)


def _extract_source_blob(
    citations: Sequence[Any],
    web_results: Sequence[Any] = (),
    nkp_precedents: Sequence[Mapping[str, Any]] = (),
) -> str:
    parts: list[str] = []
    for c in citations:
        if isinstance(c, Mapping):
            parts.append(str(c.get("text") or ""))
            parts.append(str(c.get("citation_label") or ""))
            parts.append(str(c.get("act_name") or ""))
            parts.append(str(c.get("section_num") or ""))
        else:
            parts.append(str(getattr(c, "text", "") or ""))
            parts.append(str(getattr(c, "citation_label", "") or ""))
            parts.append(str(getattr(c, "act_name", "") or ""))
            parts.append(str(getattr(c, "section_num", "") or ""))
    for w in web_results:
        if isinstance(w, Mapping):
            parts.append(str(w.get("title") or ""))
            parts.append(str(w.get("snippet") or ""))
            parts.append(str(w.get("content") or ""))
        else:
            parts.append(str(getattr(w, "title", "") or ""))
            parts.append(str(getattr(w, "snippet", "") or ""))
            parts.append(str(getattr(w, "content", "") or ""))
    for p in nkp_precedents:
        parts.append(str(p.get("decision_id") or ""))
        parts.append(str(p.get("title") or ""))
        parts.append(str(p.get("snippet") or ""))
    return _norm_digits(" \n ".join(parts)).lower()


def verify_answer_grounding(
    answer: str,
    *,
    citations: Sequence[Any] = (),
    web_results: Sequence[Any] = (),
    nkp_precedents: Sequence[Mapping[str, Any]] = (),
) -> dict[str, Any]:
    """Verify specific cited section numbers, durations, and monetary figures against sources."""
    clean_answer = _norm_digits(answer or "")
    has_sources = bool(citations or web_results or nkp_precedents)
    if not clean_answer.strip() or not has_sources:
        return {
            "status": "ungrounded",
            "grounding_score": 0.0,
            "verified_claims": [],
            "unverified_claims": [],
        }

    source_blob = _extract_source_blob(citations, web_results, nkp_precedents)
    source_word_nums = _extract_word_numbers(source_blob)
    verified: list[str] = []
    unverified: list[str] = []
    seen: set[str] = set()

    # 1. Section / Article / Dafa / Dhara references.
    for match in _SECTION_RE.finditer(clean_answer):
        raw_num = (match.group(1) or match.group(2) or "").strip()
        base_num = raw_num.split("(", 1)[0]
        if not base_num:
            continue
        label = f"Sec/Art {raw_num}"
        if label in seen:
            continue
        seen.add(label)
        # Word-boundary check against normalized source blob.
        if re.search(rf"(?<!\d){re.escape(base_num)}(?!\d)", source_blob):
            verified.append(label)
        else:
            unverified.append(label)

    # 2. Statutory durations / deadlines.
    for match in _PERIOD_RE.finditer(clean_answer):
        num = match.group(1)
        unit = match.group(2).lower()
        label = f"{num} {unit}"
        if label in seen:
            continue
        seen.add(label)
        if re.search(rf"(?<!\d){re.escape(num)}(?!\d)", source_blob) or num in source_word_nums:
            verified.append(label)
        else:
            unverified.append(label)

    # 3. Monetary amounts (comma-insensitive + English/Nepali number words).
    compact_blob = source_blob.replace(",", "")
    for match in _AMOUNT_RE.finditer(clean_answer):
        raw_amt = match.group(1).replace(",", "")
        norm_amt = raw_amt.split(".", 1)[0]
        if not raw_amt or raw_amt == "0":
            continue
        label = f"NPR {match.group(1)}"
        if label in seen:
            continue
        seen.add(label)
        if raw_amt in compact_blob or norm_amt in source_word_nums:
            verified.append(label)
        else:
            unverified.append(label)

    total = len(verified) + len(unverified)
    if total == 0:
        # No numeric/section assertions extracted; sources were still attached.
        return {
            "status": "verified",
            "grounding_score": 1.0,
            "verified_claims": [],
            "unverified_claims": [],
        }
    score = round(len(verified) / total, 4)
    if not unverified:
        status = "verified"
    elif score >= 0.5:
        status = "partial"
    else:
        status = "ungrounded"
    return {
        "status": status,
        "grounding_score": score,
        "verified_claims": verified[:25],
        "unverified_claims": unverified[:25],
    }
