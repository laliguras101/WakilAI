"""Speech-to-text voice dictation transcript normalization endpoint (`US-18`)."""

from __future__ import annotations

import re
import unicodedata

from fastapi import APIRouter, HTTPException, status

from app.rag.tokenizer import (
    expand_query_tokens,
    extract_section_numbers,
    normalize_nepali_digits,
)
from app.schemas import DictationNormalizeRequest, DictationNormalizeResponse

router = APIRouter(prefix="/api/v1/dictation", tags=["Legal Chat"])

_DEVANAGARI_RE = re.compile(r"[\u0900-\u097F]")
_ZERO_WIDTH_RE = re.compile(r"[\u200b\u200c\u200d\ufeff]")
_WHITESPACE_RE = re.compile(r"\s+")
_WAKIL_PHONETIC_EN_RE = re.compile(
    r"\b(?:vakil|bakil|vakeel|bakeel|wakeel|wakell|waqil|vaquil|baqil|"
    r"wakhil|vakhil|bakhil|wekil|vekil|bekil|vakheel|bakheel|wakheel|wacil|vacil)\b",
    flags=re.IGNORECASE,
)
_WAKIL_PHONETIC_NE_RE = re.compile(r"(?:वाकील|बकिल|भकिल|बाकिल|भाकिल)")


def normalize_wakil_name(text: str) -> str:
    """Normalize common STT mishearings (Vakil/Bakil/Vakeel/etc.) to Wakil."""
    return _WAKIL_PHONETIC_NE_RE.sub("वाकिल", _WAKIL_PHONETIC_EN_RE.sub("Wakil", text))


def normalize_dictation_transcript(
    transcript: str,
    locale: str = "auto",
) -> DictationNormalizeResponse:
    """Normalize raw STT output while preserving punctuation, bilingual script, and sections."""
    cleaned = unicodedata.normalize("NFC", transcript)
    cleaned = _ZERO_WIDTH_RE.sub("", cleaned)
    cleaned = normalize_nepali_digits(cleaned)
    cleaned = normalize_wakil_name(cleaned)
    cleaned = _WHITESPACE_RE.sub(" ", cleaned).strip()
    if not cleaned:
        raise ValueError("Transcript cannot be empty after normalization.")

    has_devanagari = bool(_DEVANAGARI_RE.search(cleaned))
    if has_devanagari or locale == "ne-NP":
        detected_language = "NP"
    else:
        detected_language = "EN"

    return DictationNormalizeResponse(
        normalized_text=cleaned,
        detected_language=detected_language,
        sender="VOICE",
        section_numbers=extract_section_numbers(cleaned),
        expanded_tokens=expand_query_tokens(cleaned),
    )


@router.post("/normalize", response_model=DictationNormalizeResponse)
async def normalize_dictated_query(
    body: DictationNormalizeRequest,
) -> DictationNormalizeResponse:
    """Clean and enrich a voice-dictated Nepali, English, or Nepglish legal transcript."""
    try:
        return normalize_dictation_transcript(body.transcript, locale=body.locale)
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=str(exc),
        ) from exc
