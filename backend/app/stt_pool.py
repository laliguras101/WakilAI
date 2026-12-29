"""Independent per-(model, key) rotation pool for Gemini Speech-to-Text models.

Uses the exact same `GEMINI_API_KEYS` / `GEMINI_API_KEY` secret pool configured
in `Settings`, but maintains completely separate cooldown and cursor state from
chat (`gemini-4-helium`) and Live voice (`gemini-4-live`). Rate-limiting a key
on one model never blocks that key on another STT model or chat model.
"""

from __future__ import annotations

import threading
import time
from typing import Iterator

from app.config import Settings

# Domain vocabulary hints (<=1,000 terms supported by Gemini Transcribe models)
# so Nepal statutory, court, and bilingual legal terms transcribe accurately.
NEPAL_LEGAL_CUSTOM_VOCABULARY: tuple[str, ...] = (
    "Wakil",
    "वाकिल",
    "Muluki Civil Code",
    "Muluki Dewani Samhita",
    "मुलुकी देवानी संहिता",
    "Muluki Criminal Code",
    "Muluki Aparadh Samhita",
    "मुलुकी अपराध संहिता",
    "Muluki Civil Procedure Code",
    "मुलुकी देवानी कार्यविधि संहिता",
    "Muluki Criminal Procedure Code",
    "मुलुकी फौजदारी कार्यविधि संहिता",
    "Constitution of Nepal",
    "नेपालको संविधान",
    "NKP",
    "नेकाप",
    "नजिर",
    "फैसला",
    "नि.नं.",
    "सर्वोच्च अदालत",
    "उच्च अदालत",
    "जिल्ला अदालत",
    "फिरादपत्र",
    "प्रतिउत्तरपत्र",
    "जाहेरी",
    "धरौटी",
    "हदम्याद",
    "अंशबण्डा",
    "मानाचामल",
    "सम्बन्धविच्छेद",
    "घरबहाल",
    "घरबेटी",
    "बहाल",
    "करार",
    "चेक अनादर",
    "बैंकिङ कसुर",
    "कर्तव्य ज्यान",
    "कीर्ते",
    "जालसाजी",
    "ठगी",
    "गाली बेइज्जती",
    "परमादेश",
    "बन्दीप्रत्यक्षीकरण",
    "उत्प्रेषण",
    "पेशी",
    "Labour Act 2074",
    "श्रम ऐन",
    "Companies Act 2063",
    "कम्पनी ऐन",
    "Electronic Transactions Act 2063",
    "विद्युतीय कारोबार ऐन",
    "Consumer Protection Act 2075",
    "उपभोक्ता संरक्षण ऐन",
    "Evidence Act 2031",
    "प्रमाण ऐन",
    "Income Tax Act 2058",
    "आयकर ऐन",
    "VAT",
    "Nepal Law Commission",
)


class GeminiSTTPool:
    """Thread-safe round-robin `(model, api_key)` selector with independent cooldowns."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._cursors: dict[str, int] = {}
        self._cooldowns: dict[tuple[str, str], float] = {}

    @staticmethod
    def _classify_cooldown_seconds(exc: Exception) -> float:
        msg = str(exc).lower()
        if any(
            tok in msg
            for tok in (
                "api key not valid",
                "api_key_invalid",
                "expired",
                "suspended",
                "permission_denied",
                "403",
                "401",
                "unauthenticated",
            )
        ):
            return 86400.0
        if any(tok in msg for tok in ("404", "not found", "unsupported", "unknown model")):
            return 3600.0
        if any(tok in msg for tok in ("per day", "daily", "rpd", "perday")):
            return 3600.0
        return 60.0

    def iter_candidates(
        self,
        settings: Settings,
        models: list[str],
    ) -> list[tuple[str, str]]:
        """Return ordered `(model, api_key)` pairs preferring healthy entries.

        For each model in priority order, healthy keys rotate round-robin using
        that model's own cursor. Cooling-down pairs are skipped unless every
        candidate is cooling down (in which case none are returned so callers
        fall back immediately to on-device STT instead of stalling).
        """
        keys = settings.gemini_api_key_pool()
        if not keys or not models:
            return []
        now = time.monotonic()
        ordered: list[tuple[str, str]] = []
        n = len(keys)
        with self._lock:
            for model in models:
                start = self._cursors.get(model, 0) % n
                advanced = False
                for offset in range(n):
                    idx = (start + offset) % n
                    key = keys[idx]
                    if self._cooldowns.get((model, key), 0.0) <= now:
                        if not advanced:
                            self._cursors[model] = (idx + 1) % n
                            advanced = True
                        ordered.append((model, key))
        return ordered

    def mark_cooldown(self, model: str, api_key: str, exc: Exception) -> float:
        """Cool down ONLY the `(model, api_key)` pair that failed."""
        duration = self._classify_cooldown_seconds(exc)
        with self._lock:
            self._cooldowns[(model, api_key)] = time.monotonic() + duration
        return duration

    def mark_model_unavailable(self, model: str, settings: Settings, seconds: float = 3600.0) -> None:
        """Mark all keys for a single STT model unavailable (e.g. HTTP 404 model name)."""
        until = time.monotonic() + seconds
        with self._lock:
            for key in settings.gemini_api_key_pool():
                self._cooldowns[(model, key)] = until

    def status(self, settings: Settings) -> dict[str, object]:
        """Return non-secret health summary for `/api/v1/admin/telemetry`."""
        keys = settings.gemini_api_key_pool()
        now = time.monotonic()
        all_models = list(
            dict.fromkeys(
                settings.gemini_stt_live_model_list() + settings.gemini_stt_batch_model_list()
            )
        )
        per_model: dict[str, dict[str, int]] = {}
        with self._lock:
            for model in all_models:
                healthy = sum(
                    1 for key in keys if self._cooldowns.get((model, key), 0.0) <= now
                )
                per_model[model] = {
                    "healthy_keys": healthy,
                    "cooling_keys": max(0, len(keys) - healthy),
                }
        return {
            "total_keys": len(keys),
            "live_models": settings.gemini_stt_live_model_list(),
            "batch_models": settings.gemini_stt_batch_model_list(),
            "models": per_model,
        }


# Process-wide singleton shared by `/api/v1/dictation/transcribe` and `/api/v1/dictation/live`.
stt_pool = GeminiSTTPool()
