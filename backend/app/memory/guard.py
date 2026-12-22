"""Privacy guardrails preventing storage of sensitive legal IDs or secrets."""

from __future__ import annotations

import re
from typing import Optional

_BLOCK_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    (
        "API key or secret token",
        re.compile(
            r"\b(?:AIza[0-9A-Za-z\-_]{20,}|sk-[0-9A-Za-z\-_]{16,}|gh[pousr]_[0-9A-Za-z]{20,}|Bearer\s+[0-9A-Za-z\-_.]{20,})\b",
            re.IGNORECASE,
        ),
    ),
    (
        "password or OTP",
        re.compile(
            r"(?i)\b(?:password|passcode|pin\s*code|otp|one[\s-]?time\s+password|cvv|cvc)\s*(?:is|=|:)\s*\S+"
        ),
    ),
    (
        "card number",
        re.compile(r"\b(?:\d[ -]?){13,19}\b"),
    ),
    (
        "citizenship, passport, or license number",
        re.compile(
            r"(?i)\b(?:citizenship|nagarikta|नागरिकता|passport|license|licence|national\s+id|nid|pan\s*(?:no|number)?)\s*(?:no\.?|number|#|:|is)?\s*[A-Z0-9\-/]{5,}\b"
        ),
    ),
    (
        "bank account number",
        re.compile(
            r"(?i)\b(?:bank\s+account|account\s*(?:no\.?|number)|iban|routing\s*(?:no\.?|number))\s*(?:#|:|is)?\s*[A-Z0-9\-]{6,}\b"
        ),
    ),
]


class SensitiveDataGuard:
    """Blocks sensitive credentials, IDs, and financial identifiers from memory."""

    @staticmethod
    def check(text: str) -> Optional[str]:
        """Return a rejection reason if `text` contains sensitive data, else None."""
        cleaned = (text or "").strip()
        if not cleaned:
            return "Memory entry cannot be empty."
        for label, pattern in _BLOCK_PATTERNS:
            if pattern.search(cleaned):
                return f"Blocked for privacy: cannot save {label} to memory."
        return None
