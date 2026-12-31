"""Model-agnostic LLM router supporting KiloAI, Google Gemini, and any OpenAI-compatible gateway."""

from __future__ import annotations

import asyncio
import inspect
import json
import re
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, AsyncIterator, Awaitable, Callable, Mapping, Optional, Sequence, Union

import httpx
from google import genai
from google.genai import types
from openai import AsyncOpenAI

from app.cache import cache_manager, normalize_cache_text, stable_cache_key
from app.config import Settings, get_settings
from app.llm.prompts import DEFAULT_LEGAL_TEMPERATURE
from app.llm.tools import ToolCall
from app.observability import observability
from app.schemas import LLMOverride, ModelInfo

ToolExecutor = Callable[[str, dict[str, Any]], Awaitable[dict[str, Any]]]

_KILO_CATALOG_TTL_SECONDS = 300.0
_SECRET_PATTERNS = (
    re.compile(r"AIza[0-9A-Za-z_\-]{20,}"),
    re.compile(r"sk-[0-9A-Za-z_\-]{12,}"),
    re.compile(r"thk_(?:live|test)_[0-9A-Za-z._\-]{6,}"),
    re.compile(r"eyJ[0-9A-Za-z_\-]{10,}\.[0-9A-Za-z_\-]{10,}\.[0-9A-Za-z_\-]{10,}"),
    re.compile(r"(Bearer\s+)[0-9A-Za-z._\-+/=]{8,}", re.IGNORECASE),
)

# Curated offline fallback catalog when https://api.kilo.ai/api/gateway/models is unreachable.
KILO_FALLBACK_MODELS: tuple[dict[str, Any], ...] = (
    {
        "id": "kilo-auto/free",
        "name": "Kilo Auto Free",
        "is_free": True,
        "context_length": 200000,
        "description": "Automatic free-tier model router on KiloAI Gateway.",
    },
    {
        "id": "nvidia/nemotron-3.5-super-vl:free",
        "name": "NVIDIA Nemotron 3.5 Super VL (Free)",
        "is_free": True,
        "context_length": 262144,
        "description": "Free multimodal reasoning model on KiloAI.",
    },
    {
        "id": "inclusionai/ling-3.2-flash:free",
        "name": "InclusionAI Ling 3.2 Flash (Free)",
        "is_free": True,
        "context_length": 131072,
        "description": "Fast free general model on KiloAI.",
    },
    {
        "id": "openrouter/free",
        "name": "OpenRouter Free Router",
        "is_free": True,
        "context_length": 131072,
        "description": "Free auto-selected OpenRouter model via KiloAI.",
    },
    {
        "id": "nvidia/nemotron-3-ultra-550b-a55b:free",
        "name": "NVIDIA Nemotron 3 Ultra 550B (Free)",
        "is_free": True,
        "context_length": 131072,
        "description": "High-capacity free MoE model on KiloAI.",
    },
)

CURATED_GEMINI_MODELS: tuple[dict[str, Any], ...] = (
    {
        "id": "gemini-4-helium",
        "name": "Gemini 4 Helium",
        "is_free": False,
        "context_length": 1048576,
        "description": "Primary Gemini 4 model (5 RPM / 250K TPM / 20 RPD per key).",
    },
    {
        "id": "gemini-4-hydrogen",
        "name": "Gemini 4 Hydrogen",
        "is_free": False,
        "context_length": 1048576,
        "description": "Flagship Gemini 4 Hydrogen model (5 RPM / 250K TPM / 20 RPD per key).",
    },
    {
        "id": "gemini-3.5-flash-lite",
        "name": "Gemini 3.5 Flash Lite",
        "is_free": False,
        "context_length": 1048576,
        "description": "High-quota daily workhorse (15 RPM / 250K TPM / 500 RPD per key).",
    },
    {
        "id": "gemini-3.1-flash-lite",
        "name": "Gemini 3.1 Flash Lite",
        "is_free": False,
        "context_length": 1048576,
        "description": "High-quota backup (15 RPM / 250K TPM / 500 RPD per key).",
    },
    {
        "id": "gemini-3.8-flash",
        "name": "Gemini 3.8 Flash",
        "is_free": False,
        "context_length": 1048576,
        "description": "Latest fast Gemini 3.8 Flash (5 RPM / 250K TPM / 20 RPD per key).",
    },
    {
        "id": "gemini-3.6-flash",
        "name": "Gemini 3.6 Flash",
        "is_free": False,
        "context_length": 1048576,
        "description": "Balanced Gemini 3.6 Flash (5 RPM / 250K TPM / 20 RPD per key).",
    },
    {
        "id": "gemma-4-31b-it",
        "name": "Gemma 4 31B IT",
        "is_free": False,
        "context_length": 131072,
        "description": "Massive-quota fallback (30 RPM / 16K TPM / 14.4K RPD per key; no thinking).",
    },
    {
        "id": "gemma-4-26b-a4b-it",
        "name": "Gemma 4 26B A4B IT",
        "is_free": False,
        "context_length": 131072,
        "description": "Massive-quota MoE fallback (30 RPM / 16K TPM / 14.4K RPD per key; no thinking).",
    },
    {
        "id": "gemini-2.5-flash-lite",
        "name": "Gemini 2.5 Flash Lite (Legacy Fallback)",
        "is_free": False,
        "context_length": 1048576,
        "description": "Legacy emergency fallback (10 RPM / 250K TPM / 20 RPD per key).",
    },
    {
        "id": "gemini-2.5-flash",
        "name": "Gemini 2.5 Flash (Legacy Fallback)",
        "is_free": False,
        "context_length": 1048576,
        "description": "Emergency fallback when newer families are unavailable.",
    },
)

_HIGH_DIFFICULTY_RE = re.compile(
    r"\b(?:draft|write|create|generate|prepare|contract|agreement|lease|nda|affidavit|"
    r"petition|complaint|firadpatra|pratiuttar|memorandum|articles of association|"
    r"legal notice|demand notice|termination notice|power of attorney|compare|analyze|"
    r"analyse|constitutional|precedent|nkp|supreme court|multi[-\s]?step|amendment|"
    r"extract|summarize pdf)\b|(?:मस्यौदा|फिरादपत्र|प्रतिउत्तर|सम्झौता|करार|निवेदन|वारेसनामा|संवैधानिक|नजिर)",
    re.IGNORECASE,
)
_MEDIUM_DIFFICULTY_RE = re.compile(
    r"\b(?:law|act|code|section|sec\.?|article|art\.?|clause|dafa|dhara|penalty|fine|"
    r"punishment|notice|deadline|limitation|tax|vat|labour|labor|rent|tenancy|evict|"
    r"gharbeti|divorce|marriage|inheritance|ansha|property|cheque|bounce|cyber|defamation|"
    r"consumer|traffic|bail|fir|company|shareholder|privacy|copyright|rights?)\b|"
    r"(?:ऐन|संहिता|धारा|दफा|सजाय|जरिमाना|हदम्याद|म्याद|कानुन|कानून|कर|श्रम|बहाल|सम्बन्धविच्छेद|अंश|चेक|उजुरी|अधिकार)",
    re.IGNORECASE,
)
_GREETING_RE = re.compile(
    r"^\s*(?:hi+|hello+|hey+|namaste|namaskar|good\s+(?:morning|afternoon|evening)|"
    r"thanks?|thank\s+you|bye+|ok+|okay|cool|great|k\s*cha|sanchai|नमस्ते|नमस्कार|धन्यवाद)\W*$",
    re.IGNORECASE,
)


GEMINI_DECISION_MODELS: tuple[str, ...] = (
    "gemini-decision-2",
    "gemini-decision-1",
)

_DECISION_ROUTING_QUESTIONS: dict[str, dict[str, Any]] = {
    "thinking_level": {
        "type": "choice",
        "instructions": (
            "Choose the minimum Gemini thinking level needed to answer this "
            "Nepal legal assistant user message accurately."
        ),
        "criteria": {
            "minimal": (
                "Casual greeting, small talk, simple thanks, or personal "
                "chit-chat needing no legal research or multi-step reasoning."
            ),
            "low": (
                "Simple factual lookup, glossary definition, short clarification, "
                "or direct single-concept question."
            ),
            "medium": (
                "Everyday Nepal statutory question (e.g., rent notice period, fine, "
                "deadline, rights, procedure) needing statute lookup and concise explanation."
            ),
            "high": (
                "Complex legal drafting (plaint, contract, petition, MOA/AOA, legal notice), "
                "multi-step precedent/NKP comparison, constitutional conflict, PDF/document "
                "extraction, or amendment reconciliation."
            ),
        },
    },
    "needs_rag": {
        "type": "noul",
        "instructions": (
            "Does answering this message require looking up Nepalese statutes, "
            "laws, or Supreme Court precedents?"
        ),
    },
}


def _extract_last_user_query(messages: Sequence[Mapping[str, Any]]) -> tuple[str, bool]:
    for msg in reversed(messages):
        if str(msg.get("role") or "").lower() == "user":
            content = str(msg.get("content") or "").strip()
            if content.startswith("Using only the tool results already provided"):
                continue
            has_binary = bool(msg.get("_gemini_binary_parts"))
            return content, has_binary
    return "", False


def _infer_query_difficulty(messages: Sequence[Mapping[str, Any]]) -> str:
    """Classify the latest user turn as `minimal`, `low`, `medium`, or `high`."""
    last_user_msg: Optional[Mapping[str, Any]] = None
    for msg in reversed(messages):
        if str(msg.get("role") or "").lower() == "user":
            content = str(msg.get("content") or "").strip()
            if content.startswith("Using only the tool results already provided"):
                continue
            last_user_msg = msg
            break
    if last_user_msg is None:
        return "low"
    text = str(last_user_msg.get("content") or "").strip()
    has_binary = bool(last_user_msg.get("_gemini_binary_parts"))
    if has_binary or "[Attached PDF:" in text or "[Attached Word document:" in text:
        return "high"
    if _GREETING_RE.match(text):
        return "minimal"
    if _HIGH_DIFFICULTY_RE.search(text):
        return "high"
    if len(text) >= 240 and _MEDIUM_DIFFICULTY_RE.search(text):
        return "high"
    if _MEDIUM_DIFFICULTY_RE.search(text):
        return "medium"
    if len(text) <= 32 and "?" not in text:
        return "minimal"
    return "low"


def _compact_messages_for_low_tpm(
    messages: Sequence[Mapping[str, Any]],
    *,
    max_total_chars: int = 24000,
) -> list[dict[str, Any]]:
    """Trim older/tool payloads cleanly so Gemma 4 (16K TPM cap) never overflows."""
    items = [dict(m) for m in messages]
    if not items:
        return items

    def _size(seq: Sequence[Mapping[str, Any]]) -> int:
        return sum(len(str(m.get("content") or "")) for m in seq)

    if _size(items) <= max_total_chars:
        return items

    # 1. Trim verbose tool payloads first (keeping citations and top text).
    for m in items:
        if str(m.get("role") or "").lower() == "tool":
            c = str(m.get("content") or "")
            if len(c) > 2200:
                m["content"] = c[:2200] + "\n...[trimmed for 16K TPM budget]"
    if _size(items) <= max_total_chars:
        return items

    # 2. Trim middle conversation history (preserve system prompt + latest 2 messages).
    if len(items) > 4:
        system = [items[0]] if str(items[0].get("role") or "").lower() == "system" else []
        tail = items[-3:]
        middle = items[len(system) : -3]
        while middle and _size(system + middle + tail) > max_total_chars:
            middle.pop(0)
        items = system + middle + tail

    # 3. Hard-cap system prompt if still over budget.
    if items and str(items[0].get("role") or "").lower() == "system" and _size(items) > max_total_chars:
        excess = _size(items) - max_total_chars
        sys_txt = str(items[0].get("content") or "")
        keep = max(2500, len(sys_txt) - excess)
        items[0]["content"] = sys_txt[:keep]
    return items


def _thinking_config_for(
    model_name: str,
    difficulty: str,
    *,
    include_thoughts: bool = False,
    disable_thinking: bool = False,
    is_tool_round: bool = False,
) -> Any:
    """Build SDK `ThinkingConfig` tailored to model family, round, and query difficulty."""
    if not hasattr(types, "ThinkingConfig"):
        return None
    low_m = (model_name or "").lower()
    if "gemma" in low_m:
        return None
    if disable_thinking:
        if "2.5" in low_m:
            return types.ThinkingConfig(thinking_budget=0)
        if "gemini-3" in low_m or "gemini-4" in low_m:
            return types.ThinkingConfig(thinking_level="MINIMAL", include_thoughts=False)
        return None
    if "gemini-3" in low_m or "gemini-4" in low_m:
        lvl_map = {
            "minimal": "MINIMAL",
            "low": "LOW",
            "medium": "MEDIUM",
            "high": "HIGH",
        }
        level = lvl_map.get(difficulty, "MEDIUM")
        # Intermediate tool-calling rounds only pick tool names/args; keep thinking fast.
        if is_tool_round:
            if "flash-lite" in low_m:
                level = "MINIMAL"
            elif level in ("MEDIUM", "HIGH"):
                level = "LOW"
        # Measured latency: gemini-3.5-flash-lite jumps from ~1.3s (LOW) to ~8.9s (MEDIUM).
        elif "flash-lite" in low_m and difficulty in ("minimal", "low", "medium"):
            level = "LOW" if difficulty != "minimal" else "MINIMAL"
        if "gemini-4" in low_m and level == "MINIMAL":
            level = "LOW"
        return types.ThinkingConfig(thinking_level=level, include_thoughts=include_thoughts)
    if "2.5" in low_m:
        budget_map = {"minimal": 0, "low": 512, "medium": 1536, "high": 4096}
        eff_budget = 256 if is_tool_round else budget_map.get(difficulty, 1536)
        return types.ThinkingConfig(
            thinking_budget=eff_budget,
            include_thoughts=include_thoughts if difficulty != "minimal" else False,
        )
    return None

_kilo_catalog_lock = asyncio.Lock()
_kilo_catalog_cache: dict[str, Any] = {"ts": 0.0, "models": None}


class LLMProviderError(RuntimeError):
    """Sanitized upstream LLM invocation failure."""


class LLMConfigurationError(LLMProviderError):
    """Raised when required provider credentials or endpoint configuration are missing."""


@dataclass(slots=True)
class ResolvedLLMRoute:
    """Normalized routing decision for a single LLM request."""

    provider: str
    model: str
    base_url: Optional[str]
    api_key: Optional[str] = field(repr=False)
    temperature: float = DEFAULT_LEGAL_TEMPERATURE
    max_tokens: int = 2048


@dataclass(slots=True)
class LLMCompletionResult:
    """Normalized response returned by `LLMRouter.complete`."""

    content: str
    provider: str
    model: str
    usage: dict[str, int] = field(default_factory=dict)
    finish_reason: str = "stop"


@dataclass(slots=True)
class LLMStreamChunk:
    """Single incremental token delta emitted by `LLMRouter.stream`."""

    delta: str
    provider: str
    model: str
    finish_reason: Optional[str] = None
    usage: Optional[dict[str, int]] = None
    # Real Gemini reasoning/thought summary delta (when emitted by model).
    thought_delta: str = ""
    # Set on agentic streams around tool rounds: {"type": "tool_start"|"tool_result", "name": ...}
    tool_event: Optional[dict[str, Any]] = None


def sanitize_error_message(
    message: object,
    secrets: Sequence[Optional[str]] = (),
) -> str:
    """Redact API keys and Bearer tokens before returning or logging any error message."""
    text = str(message or "Unknown LLM provider error")
    for secret in secrets:
        if secret and len(secret.strip()) >= 4:
            text = text.replace(secret.strip(), "***REDACTED***")
    for pattern in _SECRET_PATTERNS:
        if pattern.groups:
            text = pattern.sub(r"\1***REDACTED***", text)
        else:
            text = pattern.sub("***REDACTED***", text)
    return text


def _is_kilo_item_free(item: Mapping[str, Any]) -> bool:
    """Detect free-tier KiloAI models from `isFree`, `:free` suffix, or zero pricing."""
    if item.get("isFree") is True or item.get("is_free") is True:
        return True
    model_id = str(item.get("id", "")).strip().lower()
    if model_id.endswith(":free") or model_id in {"kilo-auto/free", "openrouter/free"}:
        return True
    pricing = item.get("pricing")
    if isinstance(pricing, Mapping):
        prompt_cost = str(pricing.get("prompt", "")).strip()
        completion_cost = str(pricing.get("completion", "")).strip()
        if prompt_cost in {"0", "0.0", "0.00"} and completion_cost in {"0", "0.0", "0.00"}:
            return True
    return False


async def list_kilo_models(
    *,
    free_only: bool = False,
    force_refresh: bool = False,
    settings: Optional[Settings] = None,
) -> list[ModelInfo]:
    """Fetch and cache the live KiloAI model catalog with graceful offline fallback."""
    cfg = settings or get_settings()
    now = time.monotonic()

    async with _kilo_catalog_lock:
        cached_models = _kilo_catalog_cache.get("models")
        cached_ts = float(_kilo_catalog_cache.get("ts") or 0.0)
        if not force_refresh and cached_models is not None and (now - cached_ts) < _KILO_CATALOG_TTL_SECONDS:
            models = list(cached_models)
        else:
            models = await _fetch_kilo_catalog(cfg)
            _kilo_catalog_cache["models"] = models
            _kilo_catalog_cache["ts"] = time.monotonic()

    available = bool(cfg.kilocode_api_key)
    normalized: list[ModelInfo] = []
    for item in models:
        is_free = bool(item.is_free)
        if free_only and not is_free:
            continue
        normalized.append(
            item.model_copy(
                update={
                    "available": available,
                    "base_url": cfg.kilo_base_url,
                }
            )
        )
    return normalized


async def _fetch_kilo_catalog(cfg: Settings) -> list[ModelInfo]:
    """Retrieve models from KiloAI `/models` endpoint, falling back offline on failure."""
    url = f"{cfg.kilo_base_url.rstrip('/')}/models"
    try:
        from app.http_client import get_shared_http_client

        client = get_shared_http_client()
        resp = await client.get(url, timeout=10.0)
        resp.raise_for_status()
        payload = resp.json()
        raw_items = payload.get("data", payload) if isinstance(payload, dict) else payload
        if not isinstance(raw_items, list) or not raw_items:
            raise ValueError("Empty Kilo catalog payload")

        parsed: list[ModelInfo] = []
        for entry in raw_items:
            if not isinstance(entry, Mapping) or not entry.get("id"):
                continue
            model_id = str(entry["id"])
            ctx_len = entry.get("context_length")
            if ctx_len is None and isinstance(entry.get("top_provider"), Mapping):
                ctx_len = entry["top_provider"].get("context_length")
            parsed.append(
                ModelInfo(
                    id=model_id,
                    provider="kilo",
                    name=str(entry.get("name") or model_id),
                    is_free=_is_kilo_item_free(entry),
                    context_length=int(ctx_len) if isinstance(ctx_len, (int, float)) else None,
                    description=str(entry.get("description") or "") or None,
                    supports_streaming=True,
                    available=bool(cfg.kilocode_api_key),
                    base_url=cfg.kilo_base_url,
                )
            )
        if parsed:
            return parsed
    except Exception:
        pass

    return [
        ModelInfo(
            id=item["id"],
            provider="kilo",
            name=item["name"],
            is_free=bool(item["is_free"]),
            context_length=item.get("context_length"),
            description=item.get("description"),
            supports_streaming=True,
            available=bool(cfg.kilocode_api_key),
            base_url=cfg.kilo_base_url,
        )
        for item in KILO_FALLBACK_MODELS
    ]


def _normalize_message_list(messages: Sequence[Mapping[str, Any]]) -> list[dict[str, str]]:
    """Normalize role/content dicts cleanly for OpenAI-compatible and Gemini adapters."""
    cleaned: list[dict[str, str]] = []
    for msg in messages:
        role = str(msg.get("role", "user")).strip().lower()
        content = msg.get("content", "")
        if isinstance(content, list):
            parts = [
                str(p.get("text", ""))
                for p in content
                if isinstance(p, Mapping) and p.get("type") == "text"
            ]
            text = "\n".join(parts)
        else:
            text = str(content or "")
        if role in ("system", "user", "assistant", "tool"):
            cleaned.append({"role": role, "content": text})
    return cleaned


def _split_gemini_messages(
    messages: Sequence[Mapping[str, str]],
) -> tuple[Optional[str], list[types.Content]]:
    """Separate system instruction from user/model turns for `google-genai`."""
    system_parts: list[str] = []
    contents: list[types.Content] = []
    for msg in messages:
        role = msg["role"]
        text = msg["content"]
        if role == "system":
            if text.strip():
                system_parts.append(text.strip())
            continue
        gemini_role = "model" if role == "assistant" else "user"
        contents.append(
            types.Content(
                role=gemini_role,
                parts=[types.Part.from_text(text=text)],
            )
        )
    if not contents:
        contents.append(
            types.Content(
                role="user",
                parts=[types.Part.from_text(text=" ")],
            )
        )
    system_instruction = "\n\n".join(system_parts) if system_parts else None
    return system_instruction, contents


@dataclass
class _AgentRoundResult:
    """Result of a single non-streaming agentic LLM round (may request tool calls)."""

    content: str
    tool_calls: list[ToolCall] = field(default_factory=list)
    finish_reason: str = "stop"
    usage: dict[str, int] = field(default_factory=dict)
    gemini_raw_parts: list[Any] = field(default_factory=list)


def _safe_json_loads(raw: Any) -> Any:
    if isinstance(raw, (dict, list)):
        return raw
    if raw is None:
        return {}
    if isinstance(raw, str):
        text = raw.strip()
        if not text:
            return {}
        try:
            return json.loads(text)
        except Exception:
            return {}
    return {}


def _tool_arguments_dict(raw: Any) -> dict[str, Any]:
    parsed = _safe_json_loads(raw)
    if isinstance(parsed, dict):
        return parsed
    return {"value": parsed} if parsed not in (None, "") else {}


def _sum_usage(total: Mapping[str, int], delta: Mapping[str, int]) -> dict[str, int]:
    keys = ("prompt_tokens", "completion_tokens", "total_tokens")
    merged = dict(total or {})
    for key in keys:
        added = int((delta or {}).get(key, 0) or 0)
        if added:
            merged[key] = int(merged.get(key, 0) or 0) + added
    return merged


def _openai_tool_calls_from_message(msg_obj: Any) -> list[ToolCall]:
    """Extract canonical `ToolCall`s from an OpenAI-compatible response message."""
    calls: list[ToolCall] = []
    for raw in getattr(msg_obj, "tool_calls", None) or []:
        fn = getattr(raw, "function", None)
        name = str(getattr(fn, "name", "") or "").strip()
        if not name and isinstance(raw, Mapping):
            fn_map = raw.get("function") or {}
            name = str(fn_map.get("name") or "").strip()
            args = _tool_arguments_dict(fn_map.get("arguments"))
            call_id = str(raw.get("id") or "")
        else:
            args = _tool_arguments_dict(getattr(fn, "arguments", None))
            call_id = str(getattr(raw, "id", "") or "")
        if not name:
            continue
        calls.append(ToolCall(id=call_id or f"call_{uuid.uuid4().hex[:12]}", name=name, arguments=args))
    return calls


def _gemini_function_calls_from(obj: Any) -> list[Any]:
    """Extract raw Gemini function call objects from a response or stream chunk."""
    calls: list[Any] = []
    try:
        direct = getattr(obj, "function_calls", None)
        if direct:
            calls.extend(list(direct))
    except Exception:
        pass
    if calls:
        return calls
    for cand in getattr(obj, "candidates", None) or []:
        content = getattr(cand, "content", None)
        for part in getattr(content, "parts", None) or []:
            fc = getattr(part, "function_call", None)
            if fc is not None and getattr(fc, "name", None):
                calls.append(fc)
    return calls


def _gemini_tool_calls_from(response: Any) -> list[ToolCall]:
    calls: list[ToolCall] = []
    for fc in _gemini_function_calls_from(response):
        name = str(getattr(fc, "name", "") or "").strip()
        if not name:
            continue
        raw_args = getattr(fc, "args", None)
        args = dict(raw_args) if isinstance(raw_args, Mapping) else _tool_arguments_dict(raw_args)
        call_id = str(getattr(fc, "id", "") or "")
        calls.append(ToolCall(id=call_id or f"call_{uuid.uuid4().hex[:12]}", name=name, arguments=args))
    return calls


def _build_gemini_agent_contents(
    messages: Sequence[Mapping[str, Any]],
) -> tuple[Optional[str], list[types.Content]]:
    """Convert canonical OpenAI-style agent messages (incl. tool calls/results) to Gemini contents."""
    system_parts: list[str] = []
    contents: list[types.Content] = []
    pending_tool_parts: list[types.Part] = []

    def flush_tool_parts() -> None:
        if pending_tool_parts:
            contents.append(types.Content(role="user", parts=list(pending_tool_parts)))
            pending_tool_parts.clear()

    for msg in messages:
        role = str(msg.get("role", "user")).strip().lower()
        if role == "system":
            flush_tool_parts()
            text = str(msg.get("content") or "").strip()
            if text:
                system_parts.append(text)
            continue
        if role == "tool":
            result_obj = _safe_json_loads(msg.get("content"))
            if not isinstance(result_obj, dict):
                result_obj = {"result": result_obj}
            pending_tool_parts.append(
                types.Part.from_function_response(
                    name=str(msg.get("name") or ""),
                    response=result_obj,
                )
            )
            continue

        flush_tool_parts()
        if role == "assistant":
            raw_gemini_parts = msg.get("_gemini_raw_parts")
            if raw_gemini_parts:
                contents.append(types.Content(role="model", parts=list(raw_gemini_parts)))
                continue
            parts: list[types.Part] = []
            content_text = msg.get("content")
            if isinstance(content_text, str) and content_text.strip():
                parts.append(types.Part.from_text(text=content_text))
            for tc in msg.get("tool_calls") or []:
                if not isinstance(tc, Mapping):
                    continue
                fn = tc.get("function") or {}
                args = _tool_arguments_dict(fn.get("arguments") if isinstance(fn, Mapping) else None)
                parts.append(
                    types.Part.from_function_call(
                        name=str(fn.get("name") or "") if isinstance(fn, Mapping) else "",
                        args=args,
                    )
                )
            if not parts:
                parts.append(types.Part.from_text(text=" "))
            contents.append(types.Content(role="model", parts=parts))
        else:
            user_parts: list[types.Part] = [
                types.Part.from_text(text=str(msg.get("content") or " "))
            ]
            for bp in msg.get("_gemini_binary_parts") or []:
                if isinstance(bp, Mapping) and bp.get("data") and bp.get("mime_type"):
                    raw_bytes = bp["data"]
                    if isinstance(raw_bytes, (bytes, bytearray)):
                        user_parts.append(
                            types.Part.from_bytes(
                                data=bytes(raw_bytes),
                                mime_type=str(bp["mime_type"]),
                            )
                        )
            contents.append(types.Content(role="user", parts=user_parts))

    flush_tool_parts()
    if not contents:
        contents.append(
            types.Content(role="user", parts=[types.Part.from_text(text=" ")])
        )
    system_instruction = "\n\n".join(system_parts) if system_parts else None
    return system_instruction, contents


def _gemini_tools_from_openai_specs(
    tools: Optional[Sequence[Mapping[str, Any]]],
) -> Optional[list[types.Tool]]:
    """Build `types.Tool` entries from OpenAI-style function specs."""
    declarations: list[types.FunctionDeclaration] = []
    for spec in tools or []:
        if not isinstance(spec, Mapping):
            continue
        fn = spec.get("function")
        if not isinstance(fn, Mapping):
            continue
        name = str(fn.get("name") or "").strip()
        if not name:
            continue
        params = fn.get("parameters")
        if not isinstance(params, Mapping):
            params = {"type": "object", "properties": {}}
        declarations.append(
            types.FunctionDeclaration(
                name=name,
                description=str(fn.get("description") or ""),
                parameters_json_schema=dict(params),
            )
        )
    if not declarations:
        return None
    return [types.Tool(function_declarations=declarations)]


async def _safe_execute_tool(
    executor: ToolExecutor,
    call: ToolCall,
) -> dict[str, Any]:
    """Run a tool call, turning unexpected errors into a JSON tool result for the model."""
    try:
        result = await executor(call.name, call.arguments)
        if isinstance(result, Mapping):
            return dict(result)
        return {"result": result}
    except Exception as exc:  # pragma: no cover - defensive
        return {"error": f"Tool {call.name} failed: {type(exc).__name__}"}


class LLMRouter:
    """Routes completion and streaming requests across KiloAI, Gemini, and OpenAI-compatible gateways."""

    def __init__(self, settings: Optional[Settings] = None) -> None:
        self.settings = settings or get_settings()
        self._openai_clients: dict[tuple[str, str], AsyncOpenAI] = {}
        self._gemini_clients: dict[tuple[str, int], Any] = {}
        self._gemini_key_cursor: int = 0
        self._gemini_key_cooldowns: dict[str, float] = {}
        self._gemini_model_cooldowns: dict[str, float] = {}
        self._sticky_decision_key: Optional[str] = None

    def _get_gemini_client(self, api_key: str, timeout_ms: int) -> Any:
        cache_key = (api_key, timeout_ms)
        client = self._gemini_clients.get(cache_key)
        if client is None:
            client = genai.Client(
                api_key=api_key,
                http_options=types.HttpOptions(
                    api_version="v1beta",
                    timeout=timeout_ms,
                    retry_options=types.HttpRetryOptions(attempts=1, initial_delay=0.2, max_delay=0.5),
                ),
            )
            self._gemini_clients[cache_key] = client
        return client

    @staticmethod
    def _is_gemini_model_failover_error(exc: Exception) -> bool:
        """True for capacity/overload/timeout/missing-model errors (rotate model, not key)."""
        if isinstance(exc, (TimeoutError, asyncio.TimeoutError)):
            return True
        msg = str(exc).lower()
        return any(
            tok in msg
            for tok in (
                "503",
                "unavailable",
                "high demand",
                "overloaded",
                "deadline_exceeded",
                "timed out",
                "timeout",
                "404",
                "not_found",
                "not found",
                "500 internal",
            )
        )

    def _mark_gemini_model_cooldown(self, model: str, exc: Exception) -> None:
        msg = str(exc).lower()
        if "404" in msg or "not_found" in msg or "not found" in msg:
            duration = 3600.0
        else:
            duration = 300.0
        self._gemini_model_cooldowns[model] = time.monotonic() + duration

    def _is_gemini_model_cooled_down(self, model: str) -> bool:
        return self._gemini_model_cooldowns.get(model, 0.0) > time.monotonic()

    @staticmethod
    def _first_chunk_timeout_for(model: str) -> float:
        low_m = (model or "").lower()
        if low_m.startswith(("gemini-4-", "gemini-3.8-", "gemini-3.6-")):
            return 8.0
        return 15.0

    async def decide_query_profile(
        self,
        query: str,
        *,
        has_attachments: bool = False,
        override: Optional[LLMOverride] = None,
    ) -> dict[str, Any]:
        """Classify query thinking level and RAG need via Gemini Decisions API (`gemini-decision-2` -> `gemini-decision-1`).

        Results are cached in `cache_manager.routing` and fall back instantaneously
        to regex heuristics if offline or no Gemini key is configured.
        """
        t0 = time.perf_counter()
        clean_q = (query or "").strip()
        if not clean_q:
            return {"thinking_level": "minimal", "confidence": 1.0, "needs_rag": 0.01, "model": "fast_rule"}
        if has_attachments or "[Attached PDF:" in clean_q or "[Attached Word document:" in clean_q:
            return {"thinking_level": "high", "confidence": 1.0, "needs_rag": 0.5, "model": "fast_rule"}
        if _GREETING_RE.match(clean_q):
            return {"thinking_level": "minimal", "confidence": 1.0, "needs_rag": 0.01, "model": "fast_rule"}

        pool = self._gemini_pool()
        groq_key = (self.settings.groq_api_key or "").strip()
        req_key = (override.api_key if override else None) or None
        usable_key = req_key if (req_key and (override is None or (override.provider or "gemini") == "gemini")) else None
        cache_key = stable_cache_key(
            "routing",
            normalize_cache_text(clean_q),
            bool(has_attachments),
            bool(pool or usable_key),
            bool(groq_key),
        )
        hit, cached_profile = cache_manager.routing.get(cache_key)
        if hit and isinstance(cached_profile, dict):
            observability.record_cache("routing", "HIT")
            observability.record_stage("decision_ms", 0.0)
            return dict(cached_profile)
        observability.record_cache("routing", "MISS")

        # Ultra-low-latency Groq smart JSON router (falls back immediately to Gemini Decisions API).
        if groq_key:
            groq_profile = await self._decide_with_groq(clean_q, groq_key)
            if groq_profile is not None:
                cache_manager.routing.set(cache_key, groq_profile)
                observability.record_stage("decision_ms", (time.perf_counter() - t0) * 1000.0)
                return groq_profile

        if not pool and not usable_key:
            lvl = _infer_query_difficulty([{"role": "user", "content": clean_q}])
            profile = {"thinking_level": lvl, "confidence": 0.0, "needs_rag": 0.5, "model": "regex_fallback"}
            cache_manager.routing.set(cache_key, profile)
            observability.record_stage("decision_ms", (time.perf_counter() - t0) * 1000.0)
            return profile

        now = time.monotonic()
        ordered_models = [
            m for m in GEMINI_DECISION_MODELS if self._gemini_model_cooldowns.get(m, 0.0) <= now
        ] or list(GEMINI_DECISION_MODELS)
        trimmed_q = clean_q[:2000]

        for model_id in ordered_models:
            tried_keys: set[str] = set()
            max_tries = min(3, len(pool)) if (pool and not usable_key) else 1
            sticky = self._sticky_decision_key
            if usable_key:
                current_key = usable_key
            elif sticky and sticky in pool and self._gemini_key_cooldowns.get(sticky, 0.0) <= now:
                current_key = sticky
            else:
                current_key = self._next_gemini_key()
            for attempt in range(max_tries):
                if not current_key:
                    break
                tried_keys.add(current_key)
                try:
                    client = self._get_gemini_client(current_key, 12000)
                    res = await asyncio.wait_for(
                        client.aio.decisions.create(
                            model=model_id,
                            input=trimmed_q,
                            questions=_DECISION_ROUTING_QUESTIONS,
                            timeout=10.0,
                        ),
                        timeout=4.5,
                    )
                    if not usable_key:
                        self._sticky_decision_key = current_key
                    answers = getattr(res, "answers", None) or {}
                    level_ans = answers.get("thinking_level")
                    rag_ans = answers.get("needs_rag")
                    choice = str(getattr(level_ans, "choice", "") or "").lower().strip()
                    conf = float(getattr(level_ans, "confidence", 0.0) or 0.0)
                    needs_rag = float(getattr(rag_ans, "noul", 0.5) if rag_ans is not None else 0.5)
                    if choice not in ("minimal", "low", "medium", "high"):
                        choice = _infer_query_difficulty([{"role": "user", "content": clean_q}])
                    # Safety floor on low-certainty classifications so legal prompts never under-think.
                    if conf < 0.55:
                        if choice == "minimal":
                            choice = "low"
                        elif choice == "low" and needs_rag >= 0.55:
                            choice = "medium"
                    profile = {
                        "thinking_level": choice,
                        "confidence": round(conf, 4),
                        "needs_rag": round(needs_rag, 4),
                        "model": model_id,
                    }
                    cache_manager.routing.set(cache_key, profile)
                    observability.record_stage("decision_ms", (time.perf_counter() - t0) * 1000.0)
                    return profile
                except Exception as exc:
                    if not usable_key and self._sticky_decision_key == current_key:
                        self._sticky_decision_key = None
                    if self._is_gemini_model_failover_error(exc):
                        self._mark_gemini_model_cooldown(model_id, exc)
                        break
                    if pool and not usable_key and self._is_gemini_key_failover_error(exc):
                        self._mark_gemini_key_cooldown(current_key, exc)
                        nxt = self._next_gemini_key(exclude=tried_keys)
                        if nxt and attempt + 1 < max_tries:
                            current_key = nxt
                            continue
                    break

        lvl = _infer_query_difficulty([{"role": "user", "content": clean_q}])
        profile = {"thinking_level": lvl, "confidence": 0.0, "needs_rag": 0.5, "model": "regex_fallback"}
        cache_manager.routing.set(cache_key, profile, ttl_seconds=120.0)
        observability.record_stage("decision_ms", (time.perf_counter() - t0) * 1000.0)
        return profile

    async def _decide_with_groq(self, query: str, api_key: str) -> Optional[dict[str, Any]]:
        """Ultra-low-latency JSON routing classifier on Groq (`~150-300ms`)."""
        base = (self.settings.groq_base_url or "https://api.groq.com/openai/v1").rstrip("/")
        model_id = (self.settings.groq_router_model or "openai/gpt-oss-20b").strip()
        payload: dict[str, Any] = {
            "model": model_id,
            "temperature": 0.0,
            "max_tokens": 300,
            "reasoning_effort": "low",
            "response_format": {"type": "json_object"},
            "messages": [
                {
                    "role": "system",
                    "content": (
                        "Classify a Nepalese legal assistant query into strict JSON ONLY: "
                        '{"thinking_level":"minimal|low|medium|high","confidence":0.0-1.0,"needs_rag":0.0-1.0}. '
                        "minimal=greetings/thanks/identity, low=simple definition or casual chat, "
                        "medium=standard legal question/procedure, high=complex analysis, drafting, multi-statute, or case strategy."
                    ),
                },
                {"role": "user", "content": query[:1500]},
            ],
        }
        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
            "User-Agent": "wakil-router/1.0",
        }
        try:
            from app.http_client import get_shared_http_client

            client = get_shared_http_client()
            resp = await client.post(
                f"{base}/chat/completions",
                headers=headers,
                json=payload,
                timeout=httpx.Timeout(2.5, connect=1.2),
            )
            if resp.status_code != 200:
                return None
            data = resp.json()
            raw_content = str(
                ((data.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
            ).strip()
            parsed = json.loads(raw_content)
            choice = str(parsed.get("thinking_level") or "").lower().strip()
            conf = float(parsed.get("confidence", 0.0) or 0.0)
            needs_rag = float(parsed.get("needs_rag", 0.5) or 0.5)
            if choice not in ("minimal", "low", "medium", "high"):
                return None
            # Safety floor so legal queries never under-think on uncertain classifications.
            if conf < 0.55:
                if choice == "minimal":
                    choice = "low"
                elif choice == "low" and needs_rag >= 0.55:
                    choice = "medium"
            return {
                "thinking_level": choice,
                "confidence": round(max(0.0, min(1.0, conf)), 4),
                "needs_rag": round(max(0.0, min(1.0, needs_rag)), 4),
                "model": f"groq:{model_id}",
            }
        except Exception:
            return None

    def key_pool_status(self) -> dict[str, Any]:
        """Return non-secret Gemini key and model cooldown counts for observability."""
        pool = self._gemini_pool()
        now = time.monotonic()
        cooling_keys = sum(1 for k in pool if self._gemini_key_cooldowns.get(k, 0.0) > now)
        cooling_models = sorted(
            m for m, until in self._gemini_model_cooldowns.items() if until > now
        )
        return {
            "total_keys": len(pool),
            "healthy_keys": max(0, len(pool) - cooling_keys),
            "cooling_keys": cooling_keys,
            "cooling_models": cooling_models,
        }

    def _gemini_pool(self) -> list[str]:
        return self.settings.gemini_api_key_pool()

    def _next_gemini_key(self, exclude: Optional[set[str]] = None) -> Optional[str]:
        """Select the next healthy Gemini key round-robin, respecting cooldowns."""
        pool = self._gemini_pool()
        if not pool:
            return None
        now = time.monotonic()
        blocked = exclude or set()
        n = len(pool)
        start = self._gemini_key_cursor % n
        # Pass 1: healthy (not cooling down) and not excluded.
        for offset in range(n):
            idx = (start + offset) % n
            key = pool[idx]
            if key in blocked:
                continue
            if self._gemini_key_cooldowns.get(key, 0.0) <= now:
                self._gemini_key_cursor = (idx + 1) % n
                return key
        # Pass 2: pick the non-excluded key whose cooldown expires soonest.
        candidates = [k for k in pool if k not in blocked]
        if not candidates:
            return None
        best = min(candidates, key=lambda k: self._gemini_key_cooldowns.get(k, 0.0))
        return best

    @staticmethod
    def _is_gemini_key_failover_error(exc: Exception) -> bool:
        msg = str(exc).lower()
        return any(
            tok in msg
            for tok in (
                "429",
                "resource_exhausted",
                "quota",
                "rate limit",
                "403",
                "permission_denied",
                "api key not valid",
                "api_key_invalid",
                "api key expired",
                "suspended",
                "unauthenticated",
                "401",
                "503",
                "unavailable",
                "high demand",
                "overloaded",
                "deadline_exceeded",
                "500",
                "internal error",
            )
        )

    def _mark_gemini_key_cooldown(self, key: str, exc: Exception) -> None:
        msg = str(exc).lower()
        if any(tok in msg for tok in ("api key not valid", "api_key_invalid", "expired", "suspended", "permission_denied", "403", "401")):
            duration = 86400.0
        elif any(tok in msg for tok in ("per day", "daily", "rpd", "perday")):
            duration = 3600.0
        elif any(tok in msg for tok in ("503", "unavailable", "high demand", "overloaded", "deadline_exceeded", "500", "internal error")):
            duration = 20.0
        else:
            duration = 90.0
        self._gemini_key_cooldowns[key] = time.monotonic() + duration

    async def aclose(self) -> None:
        """Close cached async OpenAI and Gemini HTTP clients cleanly."""
        for client in self._openai_clients.values():
            try:
                await client.close()
            except Exception:
                pass
        self._openai_clients.clear()
        for client in self._gemini_clients.values():
            try:
                aio_client = getattr(client, "aio", None)
                aclose = getattr(aio_client, "aclose", None)
                if callable(aclose):
                    await aclose()
            except Exception:
                pass
        self._gemini_clients.clear()

    def _collect_secrets(self, override: Optional[LLMOverride] = None) -> list[Optional[str]]:
        secrets: list[Optional[str]] = [
            self.settings.kilocode_api_key,
            self.settings.gemini_api_key,
            self.settings.openai_api_key,
            self.settings.tavily_api_key,
            self.settings.qdrant_api_key,
            override.api_key if override else None,
        ]
        secrets.extend(self._gemini_pool())
        return secrets

    def resolve_route(
        self,
        override: Optional[LLMOverride] = None,
        *,
        temperature: Optional[float] = None,
        max_tokens: Optional[int] = None,
    ) -> ResolvedLLMRoute:
        """Determine concrete provider, model, gateway base URL, and credentials."""
        req_provider = (override.provider.strip().lower() if override and override.provider else None)
        req_model = (override.model.strip() if override and override.model else None)
        req_base_url = (override.base_url.strip().rstrip("/") if override and override.base_url else None)
        req_key = (override.api_key.strip() if override and override.api_key else None)

        resolved_temp = (
            override.temperature
            if override and override.temperature is not None
            else (temperature if temperature is not None else self.settings.default_temperature)
        )
        resolved_max_tokens = (
            override.max_tokens
            if override and override.max_tokens is not None
            else (max_tokens if max_tokens is not None else self.settings.default_max_tokens)
        )

        # Normalize aliases
        if req_provider in ("openai", "custom", "ollama", "openrouter"):
            req_provider = "openai_compatible"

        # If caller explicitly passed a custom base_url without setting provider to kilo, route via openai_compatible.
        if req_base_url and (not req_provider or req_provider == "auto"):
            req_provider = "openai_compatible"

        # Parse explicit model prefixes like `kilo/kilo-auto/free`, `gemini/gemini-2.5-flash`, `openai/gpt-4o-mini`.
        # Preserve vendor prefixes like `openai/gpt-4o-mini` when targeting custom gateways (e.g., OpenRouter).
        if req_model:
            lowered = req_model.lower()
            if lowered.startswith("openai_compatible/"):
                req_provider = req_provider if req_provider and req_provider != "auto" else "openai_compatible"
                req_model = req_model[len("openai_compatible/") :]
            elif not req_base_url:
                if lowered.startswith("kilo/") and req_provider in (None, "auto", "kilo"):
                    req_provider = "kilo"
                    req_model = req_model[5:]
                elif lowered.startswith("gemini/") and req_provider in (None, "auto", "gemini"):
                    req_provider = "gemini"
                    req_model = req_model[7:]
                elif lowered.startswith("openai/") and req_provider in (None, "auto"):
                    req_provider = "openai_compatible"
                    req_model = req_model[7:]

        # Infer provider from model naming conventions when still `auto` or unset.
        if not req_provider or req_provider == "auto":
            if req_model:
                lowered = req_model.lower()
                if lowered.startswith("kilo-auto/") or lowered.endswith(":free") or lowered == "openrouter/free":
                    req_provider = "kilo"
                elif lowered.startswith(("gemini-", "gemma-")):
                    req_provider = "gemini"

        if not req_provider or req_provider == "auto":
            default_prov = self.settings.default_llm_provider
            if default_prov != "auto":
                req_provider = default_prov
            elif self.settings.kilocode_api_key:
                req_provider = "kilo"
            elif self._gemini_pool():
                req_provider = "gemini"
            elif self.settings.openai_api_key or self.settings.openai_base_url:
                req_provider = "openai_compatible"
            else:
                req_provider = "kilo"

        if req_provider == "kilo":
            return ResolvedLLMRoute(
                provider="kilo",
                model=req_model or self.settings.default_kilo_model,
                base_url=req_base_url or self.settings.kilo_base_url,
                api_key=req_key or self.settings.kilocode_api_key,
                temperature=resolved_temp,
                max_tokens=resolved_max_tokens,
            )

        if req_provider == "gemini":
            return ResolvedLLMRoute(
                provider="gemini",
                model=req_model or self.settings.default_gemini_model,
                base_url=None,
                api_key=req_key or self._next_gemini_key(),
                temperature=resolved_temp,
                max_tokens=resolved_max_tokens,
            )

        if req_provider == "openai_compatible":
            return ResolvedLLMRoute(
                provider="openai_compatible",
                model=req_model or self.settings.default_openai_model,
                base_url=req_base_url or self.settings.openai_base_url,
                api_key=req_key or self.settings.openai_api_key,
                temperature=resolved_temp,
                max_tokens=resolved_max_tokens,
            )

        raise LLMConfigurationError(f"Unsupported LLM provider: {req_provider}")

    def _get_openai_client(self, base_url: Optional[str], api_key: str) -> AsyncOpenAI:
        cache_key = (base_url or "", api_key)
        client = self._openai_clients.get(cache_key)
        if client is None:
            kwargs: dict[str, Any] = {
                "api_key": api_key,
                "timeout": self.settings.llm_timeout,
            }
            if base_url:
                kwargs["base_url"] = base_url
            client = AsyncOpenAI(**kwargs)
            self._openai_clients[cache_key] = client
        return client

    def _validate_route_credentials(self, route: ResolvedLLMRoute) -> str:
        if route.provider == "kilo":
            if not route.api_key:
                raise LLMConfigurationError(
                    "Missing KiloAI API key. Set KILOCODE_API_KEY in backend/.env or supply an API key per request."
                )
            return route.api_key
        if route.provider == "gemini":
            if not route.api_key:
                raise LLMConfigurationError(
                    "Missing Gemini API key. Set GEMINI_API_KEY in backend/.env or supply an API key per request."
                )
            return route.api_key
        if route.provider == "openai_compatible":
            if route.api_key:
                return route.api_key
            # Local OpenAI-compatible gateways (Ollama, LM Studio, vLLM) often accept dummy keys.
            if route.base_url:
                return "not-needed"
            raise LLMConfigurationError(
                "Missing OpenAI-compatible credentials. Set OPENAI_API_KEY or supply base_url + api_key per request."
            )
        raise LLMConfigurationError(f"Unsupported provider: {route.provider}")

    def _is_unpinned_auto(self, override: Optional[LLMOverride]) -> bool:
        """True when neither settings nor caller pinned a specific provider, model, or base_url."""
        if self.settings.default_llm_provider != "auto":
            return False
        if override is None:
            return True
        return not (override.provider or override.model or override.base_url)

    def _candidate_routes(
        self,
        override: Optional[LLMOverride] = None,
        *,
        temperature: Optional[float] = None,
        max_tokens: Optional[int] = None,
        difficulty: str = "medium",
    ) -> list[ResolvedLLMRoute]:
        """Return primary route, plus configured fallbacks ordered by query difficulty."""
        primary = self.resolve_route(override, temperature=temperature, max_tokens=max_tokens)
        if not self._is_unpinned_auto(override):
            caller_pinned = bool(
                override
                and (
                    (override.provider and override.provider.strip())
                    or (override.model and override.model.strip())
                    or (override.base_url and override.base_url.strip())
                )
            )
            if (
                not caller_pinned
                and self.settings.default_llm_provider == "gemini"
                and primary.provider == "gemini"
                and self._gemini_pool()
            ):
                req_key = override.api_key.strip() if override and override.api_key else None
                if difficulty == "minimal":
                    fallback_models = (
                        "gemini-3.1-flash-lite",
                        "gemini-3.5-flash-lite",
                        "gemini-2.5-flash-lite",
                        "gemini-3-flash-preview",
                        primary.model,
                        "gemini-4-hydrogen",
                    )
                elif difficulty == "low":
                    fallback_models = (
                        "gemini-3.5-flash-lite",
                        "gemini-3.1-flash-lite",
                        "gemini-3-flash-preview",
                        primary.model,
                        "gemini-4-hydrogen",
                        "gemini-3.8-flash",
                        "gemini-2.5-flash-lite",
                    )
                else:
                    fallback_models = (
                        primary.model,
                        "gemini-4-hydrogen",
                        "gemini-3.8-flash",
                        "gemini-3-flash-preview",
                        "gemini-3.5-flash-lite",
                        "gemini-3.1-flash-lite",
                        "gemini-2.5-flash-lite",
                    )
                routes_g: list[ResolvedLLMRoute] = []
                seen_g: set[str] = set()
                for gm in fallback_models:
                    if gm not in seen_g:
                        seen_g.add(gm)
                        routes_g.append(
                            ResolvedLLMRoute(
                                provider="gemini",
                                model=gm,
                                base_url=None,
                                api_key=req_key or self._next_gemini_key(),
                                temperature=primary.temperature,
                                max_tokens=primary.max_tokens,
                            )
                        )
                now = time.monotonic()
                healthy_g = [r for r in routes_g if self._gemini_model_cooldowns.get(r.model, 0.0) <= now]
                cooling_g = [r for r in routes_g if self._gemini_model_cooldowns.get(r.model, 0.0) > now]
                # Roll into Groq's smartest models only after healthy Gemini models.
                groq_routes: list[ResolvedLLMRoute] = []
                groq_key = (self.settings.groq_api_key or "").strip()
                if groq_key:
                    groq_base = (self.settings.groq_base_url or "https://api.groq.com/openai/v1").rstrip("/")
                    for gm_raw in (self.settings.groq_model_pool or "").split(","):
                        gm = gm_raw.strip()
                        if gm:
                            groq_routes.append(
                                ResolvedLLMRoute(
                                    provider="openai_compatible",
                                    model=gm,
                                    base_url=groq_base,
                                    api_key=groq_key,
                                    temperature=primary.temperature,
                                    max_tokens=primary.max_tokens,
                                )
                            )
                return healthy_g + groq_routes + cooling_g
            return [primary]

        routes: list[ResolvedLLMRoute] = []
        seen: set[tuple[str, str, Optional[str]]] = set()

        def _push(route: ResolvedLLMRoute) -> None:
            key = (route.provider, route.model, route.base_url)
            if key not in seen:
                seen.add(key)
                routes.append(route)

        req_key = override.api_key.strip() if override and override.api_key else None
        if self.settings.kilocode_api_key:
            _push(
                ResolvedLLMRoute(
                    provider="kilo",
                    model=self.settings.default_kilo_model,
                    base_url=self.settings.kilo_base_url,
                    api_key=req_key or self.settings.kilocode_api_key,
                    temperature=primary.temperature,
                    max_tokens=primary.max_tokens,
                )
            )
        if self._gemini_pool():
            if difficulty == "minimal":
                order = (
                    "gemini-3.1-flash-lite",
                    "gemini-3.5-flash-lite",
                    "gemini-3-flash-preview",
                    "gemini-2.5-flash-lite",
                    "gemma-4-26b-a4b-it",
                    self.settings.default_gemini_model,
                )
            elif difficulty == "low":
                order = (
                    "gemini-3.1-flash-lite",
                    "gemini-3.5-flash-lite",
                    "gemini-3-flash-preview",
                    "gemini-2.5-flash-lite",
                    self.settings.default_gemini_model,
                    "gemini-4-hydrogen",
                    "gemini-3.8-flash",
                )
            elif difficulty == "high":
                # Live 62-key health probe: 3-flash-preview (1.36s), 3.1-flash-lite (1.07s),
                # and 3.5-flash-lite (1.89s) have 32/62 healthy keys; flagship 4.x stays fallback
                # behind them so users never stall 70s on "Starting..." during 503/timeout waves.
                order = (
                    "gemini-3-flash-preview",
                    "gemini-3.5-flash-lite",
                    "gemini-3.1-flash-lite",
                    self.settings.default_gemini_model,
                    "gemini-4-hydrogen",
                    "gemini-3.8-flash",
                    "gemini-3.6-flash",
                    "gemini-2.5-flash-lite",
                    "gemma-4-26b-a4b-it",
                )
            else:
                order = (
                    "gemini-3-flash-preview",
                    "gemini-3.1-flash-lite",
                    "gemini-3.5-flash-lite",
                    self.settings.default_gemini_model,
                    "gemini-4-hydrogen",
                    "gemini-3.8-flash",
                    "gemini-3.6-flash",
                    "gemini-2.5-flash-lite",
                    "gemma-4-26b-a4b-it",
                )
            for gm in order:
                _push(
                    ResolvedLLMRoute(
                        provider="gemini",
                        model=gm,
                        base_url=None,
                        api_key=req_key or self._next_gemini_key(),
                        temperature=primary.temperature,
                        max_tokens=primary.max_tokens,
                    )
                )
        if difficulty in ("minimal", "low", "medium"):
            _push(primary)
        if self.settings.openai_api_key or self.settings.openai_base_url:
            _push(
                ResolvedLLMRoute(
                    provider="openai_compatible",
                    model=self.settings.default_openai_model,
                    base_url=self.settings.openai_base_url,
                    api_key=req_key or self.settings.openai_api_key,
                    temperature=primary.temperature,
                    max_tokens=primary.max_tokens,
                )
            )
        # Include Groq's smartest models in the rolling fallback pool (Gemini stays first).
        groq_key = (self.settings.groq_api_key or "").strip()
        if groq_key:
            groq_base = (self.settings.groq_base_url or "https://api.groq.com/openai/v1").rstrip("/")
            for gm_raw in (self.settings.groq_model_pool or "").split(","):
                gm = gm_raw.strip()
                if not gm:
                    continue
                _push(
                    ResolvedLLMRoute(
                        provider="openai_compatible",
                        model=gm,
                        base_url=groq_base,
                        api_key=groq_key,
                        temperature=primary.temperature,
                        max_tokens=primary.max_tokens,
                    )
                )
        # Partition healthy routes ahead of cooled-down Gemini models (keeps cooled models as last resort).
        now = time.monotonic()
        healthy = [r for r in routes if r.provider != "gemini" or self._gemini_model_cooldowns.get(r.model, 0.0) <= now]
        cooling = [r for r in routes if r.provider == "gemini" and self._gemini_model_cooldowns.get(r.model, 0.0) > now]
        return healthy + cooling

    async def complete(
        self,
        messages: Sequence[Mapping[str, Any]],
        *,
        llm: Optional[LLMOverride] = None,
        temperature: Optional[float] = None,
        max_tokens: Optional[int] = None,
        top_p: Optional[float] = None,
        stop: Optional[Union[str, list[str]]] = None,
    ) -> LLMCompletionResult:
        """Run a non-streaming chat completion against the resolved provider (with auto-failover if unpinned)."""
        difficulty = _infer_query_difficulty(messages)
        routes = self._candidate_routes(
            llm, temperature=temperature, max_tokens=max_tokens, difficulty=difficulty
        )
        normalized_messages = _normalize_message_list(messages)
        secrets = self._collect_secrets(llm)

        last_error: Optional[Exception] = None
        for idx, route in enumerate(routes):
            try:
                return await self._complete_route(
                    route,
                    normalized_messages,
                    secrets=secrets,
                    top_p=top_p,
                    stop=stop,
                )
            except (LLMConfigurationError, LLMProviderError) as exc:
                last_error = exc
                if idx == len(routes) - 1:
                    raise
        assert last_error is not None
        raise last_error

    async def _complete_route(
        self,
        route: ResolvedLLMRoute,
        normalized_messages: list[dict[str, str]],
        *,
        secrets: Sequence[Optional[str]],
        top_p: Optional[float],
        stop: Optional[Union[str, list[str]]],
    ) -> LLMCompletionResult:
        """Execute a non-streaming completion on a single concrete `ResolvedLLMRoute`."""
        api_key = self._validate_route_credentials(route)

        if route.provider in ("kilo", "openai_compatible"):
            client = self._get_openai_client(route.base_url, api_key)
            kwargs: dict[str, Any] = {
                "model": route.model,
                "messages": normalized_messages,
                "temperature": route.temperature,
                "max_tokens": route.max_tokens,
                "stream": False,
            }
            if top_p is not None:
                kwargs["top_p"] = top_p
            if stop is not None:
                kwargs["stop"] = stop

            try:
                response = await client.chat.completions.create(**kwargs)
            except Exception as exc:
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"{route.provider} completion failed: {safe_msg}") from exc

            choice = response.choices[0] if getattr(response, "choices", None) else None
            content = ""
            finish_reason = "stop"
            if choice is not None:
                msg_obj = getattr(choice, "message", None)
                content = str(getattr(msg_obj, "content", "") or "")
                finish_reason = str(getattr(choice, "finish_reason", None) or "stop")
            usage_obj = getattr(response, "usage", None)
            usage = {
                "prompt_tokens": int(getattr(usage_obj, "prompt_tokens", 0) or 0),
                "completion_tokens": int(getattr(usage_obj, "completion_tokens", 0) or 0),
                "total_tokens": int(getattr(usage_obj, "total_tokens", 0) or 0),
            }
            return LLMCompletionResult(
                content=content,
                provider=route.provider,
                model=route.model,
                usage=usage,
                finish_reason=finish_reason,
            )

        # Gemini via official google-genai SDK (with fast round-robin pool failover on 429/quota/auth)
        eff_messages = (
            _compact_messages_for_low_tpm(normalized_messages)
            if "gemma" in route.model.lower()
            else normalized_messages
        )
        system_instruction, contents = _split_gemini_messages(eff_messages)
        stop_sequences = [stop] if isinstance(stop, str) else list(stop) if stop else None
        config = types.GenerateContentConfig(
            system_instruction=system_instruction,
            temperature=route.temperature,
            max_output_tokens=route.max_tokens,
            top_p=top_p,
            stop_sequences=stop_sequences,
        )
        pool = self._gemini_pool()
        use_pool = api_key in pool
        tried_keys: set[str] = set()
        max_key_tries = min(10, len(pool)) if use_pool else 1
        current_key = api_key
        response = None
        last_exc: Optional[Exception] = None
        for attempt in range(max_key_tries):
            tried_keys.add(current_key)
            try:
                timeout_ms = int(min(float(self.settings.llm_timeout), 25.0) * 1000)
                client = self._get_gemini_client(current_key, timeout_ms)
                response = await asyncio.wait_for(
                    client.aio.models.generate_content(
                        model=route.model,
                        contents=contents,
                        config=config,
                    ),
                    timeout=self._first_chunk_timeout_for(route.model) + 6.0,
                )
                break
            except Exception as exc:
                last_exc = exc
                if self._is_gemini_model_failover_error(exc):
                    self._mark_gemini_model_cooldown(route.model, exc)
                    safe_msg = sanitize_error_message(exc, secrets)
                    raise LLMProviderError(f"gemini completion failed ({route.model}): {safe_msg}") from exc
                if use_pool and self._is_gemini_key_failover_error(exc):
                    self._mark_gemini_key_cooldown(current_key, exc)
                    nxt = self._next_gemini_key(exclude=tried_keys)
                    if nxt and attempt + 1 < max_key_tries:
                        current_key = nxt
                        continue
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"gemini completion failed: {safe_msg}") from exc
        if response is None:
            safe_msg = sanitize_error_message(last_exc or RuntimeError("Gemini failed"), secrets)
            raise LLMProviderError(f"gemini completion failed: {safe_msg}")

        text = _extract_gemini_text(response)
        usage_meta = getattr(response, "usage_metadata", None)
        usage = {
            "prompt_tokens": int(getattr(usage_meta, "prompt_token_count", 0) or 0),
            "completion_tokens": int(getattr(usage_meta, "candidates_token_count", 0) or 0),
            "total_tokens": int(getattr(usage_meta, "total_token_count", 0) or 0),
        }
        return LLMCompletionResult(
            content=text,
            provider="gemini",
            model=route.model,
            usage=usage,
            finish_reason="stop",
        )

    async def stream(
        self,
        messages: Sequence[Mapping[str, Any]],
        *,
        llm: Optional[LLMOverride] = None,
        temperature: Optional[float] = None,
        max_tokens: Optional[int] = None,
        top_p: Optional[float] = None,
        stop: Optional[Union[str, list[str]]] = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        """Yield incremental text deltas asynchronously from the resolved LLM provider."""
        difficulty = _infer_query_difficulty(messages)
        routes = self._candidate_routes(
            llm, temperature=temperature, max_tokens=max_tokens, difficulty=difficulty
        )
        normalized_messages = _normalize_message_list(messages)
        secrets = self._collect_secrets(llm)

        last_error: Optional[Exception] = None
        for idx, route in enumerate(routes):
            emitted_any = False
            try:
                async for chunk in self._stream_route(
                    route,
                    normalized_messages,
                    secrets=secrets,
                    top_p=top_p,
                    stop=stop,
                ):
                    if chunk.delta:
                        emitted_any = True
                    yield chunk
                return
            except (LLMConfigurationError, LLMProviderError) as exc:
                last_error = exc
                if emitted_any or idx == len(routes) - 1:
                    raise
        assert last_error is not None
        raise last_error

    async def _stream_route(
        self,
        route: ResolvedLLMRoute,
        normalized_messages: list[dict[str, str]],
        *,
        secrets: Sequence[Optional[str]],
        top_p: Optional[float],
        stop: Optional[Union[str, list[str]]],
    ) -> AsyncIterator[LLMStreamChunk]:
        """Stream token deltas from a single concrete `ResolvedLLMRoute`."""
        api_key = self._validate_route_credentials(route)

        if route.provider in ("kilo", "openai_compatible"):
            client = self._get_openai_client(route.base_url, api_key)
            kwargs: dict[str, Any] = {
                "model": route.model,
                "messages": normalized_messages,
                "temperature": route.temperature,
                "max_tokens": route.max_tokens,
                "stream": True,
            }
            if top_p is not None:
                kwargs["top_p"] = top_p
            if stop is not None:
                kwargs["stop"] = stop

            try:
                stream_obj = await client.chat.completions.create(**kwargs)
                async for chunk in stream_obj:
                    choices = getattr(chunk, "choices", None) or []
                    if not choices:
                        continue
                    choice = choices[0]
                    delta_obj = getattr(choice, "delta", None)
                    delta_text = str(getattr(delta_obj, "content", "") or "")
                    finish_reason = getattr(choice, "finish_reason", None)
                    if delta_text or finish_reason:
                        yield LLMStreamChunk(
                            delta=delta_text,
                            provider=route.provider,
                            model=route.model,
                            finish_reason=finish_reason,
                        )
            except Exception as exc:
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"{route.provider} streaming failed: {safe_msg}") from exc
            return

        # Gemini streaming via official google-genai SDK
        eff_messages = (
            _compact_messages_for_low_tpm(normalized_messages)
            if "gemma" in route.model.lower()
            else normalized_messages
        )
        system_instruction, contents = _split_gemini_messages(eff_messages)
        stop_sequences = [stop] if isinstance(stop, str) else list(stop) if stop else None
        config = types.GenerateContentConfig(
            system_instruction=system_instruction,
            temperature=route.temperature,
            max_output_tokens=route.max_tokens,
            top_p=top_p,
            stop_sequences=stop_sequences,
        )
        pool = self._gemini_pool()
        use_pool = api_key in pool
        tried_keys: set[str] = set()
        max_key_tries = min(10, len(pool)) if use_pool else 1
        current_key = api_key
        first_timeout = self._first_chunk_timeout_for(route.model)
        for attempt in range(max_key_tries):
            tried_keys.add(current_key)
            emitted_any = False
            try:
                timeout_ms = int(min(float(self.settings.llm_timeout), 30.0) * 1000)
                client = self._get_gemini_client(current_key, timeout_ms)
                stream_call = client.aio.models.generate_content_stream(
                    model=route.model,
                    contents=contents,
                    config=config,
                )
                stream_iter = await asyncio.wait_for(
                    stream_call if inspect.isawaitable(stream_call) else asyncio.sleep(0, result=stream_call),
                    timeout=first_timeout,
                )
                aiter = stream_iter.__aiter__()
                try:
                    first_chunk = await asyncio.wait_for(aiter.__anext__(), timeout=first_timeout)
                except StopAsyncIteration:
                    first_chunk = None
                last_usage: Optional[dict[str, int]] = None
                raw_gemini_parts: list[Any] = []

                async def _iter_chunks():
                    if first_chunk is not None:
                        yield first_chunk
                    async for item in aiter:
                        yield item

                async for chunk in _iter_chunks():
                    for cand in getattr(chunk, "candidates", None) or []:
                        cand_content = getattr(cand, "content", None)
                        for part in getattr(cand_content, "parts", None) or []:
                            # Keep raw parts (including thought_signature) for multi-round tool calls.
                            if getattr(part, "function_call", None) is not None or getattr(part, "thought_signature", None) is not None or getattr(part, "text", None):
                                raw_gemini_parts.append(part)
                    usage_meta = getattr(chunk, "usage_metadata", None)
                    if usage_meta is not None:
                        last_usage = {
                            "prompt_tokens": int(getattr(usage_meta, "prompt_token_count", 0) or 0),
                            "completion_tokens": int(getattr(usage_meta, "candidates_token_count", 0) or 0),
                            "total_tokens": int(getattr(usage_meta, "total_token_count", 0) or 0),
                        }
                    delta_text = _extract_gemini_text(chunk)
                    if delta_text:
                        emitted_any = True
                        yield LLMStreamChunk(
                            delta=delta_text,
                            provider="gemini",
                            model=route.model,
                            usage=last_usage,
                        )
                yield LLMStreamChunk(
                    delta="",
                    provider="gemini",
                    model=route.model,
                    finish_reason="stop",
                    usage=last_usage,
                )
                return
            except Exception as exc:
                if not emitted_any and self._is_gemini_model_failover_error(exc):
                    self._mark_gemini_model_cooldown(route.model, exc)
                    safe_msg = sanitize_error_message(exc, secrets)
                    raise LLMProviderError(f"gemini streaming failed ({route.model}): {safe_msg}") from exc
                if not emitted_any and use_pool and self._is_gemini_key_failover_error(exc):
                    self._mark_gemini_key_cooldown(current_key, exc)
                    nxt = self._next_gemini_key(exclude=tried_keys)
                    if nxt and attempt + 1 < max_key_tries:
                        current_key = nxt
                        continue
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"gemini streaming failed: {safe_msg}") from exc

    # ------------------------------------------------------------------
    # Agentic tool-calling loops (model decides when to call RAG / web)
    # ------------------------------------------------------------------

    async def complete_with_tools(
        self,
        messages: Sequence[Mapping[str, Any]],
        *,
        tool_executor: ToolExecutor,
        tools: Optional[Sequence[Mapping[str, Any]]] = None,
        llm: Optional[LLMOverride] = None,
        temperature: Optional[float] = None,
        max_tokens: Optional[int] = None,
        top_p: Optional[float] = None,
        stop: Optional[Union[str, list[str]]] = None,
        max_tool_rounds: int = 4,
        difficulty_override: Optional[str] = None,
    ) -> LLMCompletionResult:
        """Run a completion where the model may call tools (executed via `tool_executor`) until it answers."""
        if difficulty_override in ("minimal", "low", "medium", "high"):
            difficulty = difficulty_override
        else:
            q_text, has_bin = _extract_last_user_query(messages)
            profile = await self.decide_query_profile(q_text, has_attachments=has_bin, override=llm)
            difficulty = str(profile.get("thinking_level") or _infer_query_difficulty(messages))
        routes = self._candidate_routes(
            llm, temperature=temperature, max_tokens=max_tokens, difficulty=difficulty
        )
        secrets = self._collect_secrets(llm)
        working_messages = [dict(m) for m in messages]
        tool_specs = [dict(t) for t in tools] if tools else None

        eff_tool_rounds = (
            min(max_tool_rounds, 2)
            if difficulty in ("minimal", "low", "medium")
            else max_tool_rounds
        )
        last_error: Optional[Exception] = None
        for idx, route in enumerate(routes):
            try:
                return await self._run_complete_agent_route(
                    route,
                    working_messages,
                    tool_executor=tool_executor,
                    tools=tool_specs,
                    secrets=secrets,
                    top_p=top_p,
                    stop=stop,
                    max_tool_rounds=eff_tool_rounds,
                    difficulty=difficulty,
                )
            except (LLMConfigurationError, LLMProviderError) as exc:
                last_error = exc
                if idx == len(routes) - 1:
                    raise
        assert last_error is not None
        raise last_error

    async def _run_complete_agent_route(
        self,
        route: ResolvedLLMRoute,
        messages: list[dict[str, Any]],
        *,
        tool_executor: ToolExecutor,
        tools: Optional[list[dict[str, Any]]],
        secrets: Sequence[Optional[str]],
        top_p: Optional[float],
        stop: Optional[Union[str, list[str]]],
        max_tool_rounds: int,
        difficulty: Optional[str] = None,
    ) -> LLMCompletionResult:
        working = [dict(m) for m in messages]
        total_usage: dict[str, int] = {}
        last_content = ""
        last_finish = "stop"
        did_empty_retry = False

        total_rounds = max(1, max_tool_rounds + 1)
        for round_idx in range(total_rounds):
            allow_tools = bool(tools) and round_idx < max_tool_rounds
            result = await self._complete_route_agent_round(
                route,
                working,
                tools=tools if allow_tools else None,
                secrets=secrets,
                top_p=top_p,
                stop=stop,
                difficulty=difficulty,
            )
            total_usage = _sum_usage(total_usage, result.usage)
            last_content = result.content
            last_finish = result.finish_reason

            if not result.tool_calls or not allow_tools:
                if not (last_content or "").strip() and not did_empty_retry:
                    did_empty_retry = True
                    retry_messages = list(working)
                    retry_messages.append(
                        {
                            "role": "user",
                            "content": (
                                "Using only the tool results already provided above, write a "
                                "clear, concise, grounded final answer now with exact inline "
                                "citations. Do not request any more tools."
                            ),
                        }
                    )
                    retry_route = ResolvedLLMRoute(
                        provider=route.provider,
                        model=route.model,
                        base_url=route.base_url,
                        api_key=route.api_key,
                        temperature=route.temperature,
                        max_tokens=max(route.max_tokens, 4096),
                    )
                    retry_result = await self._complete_route_agent_round(
                        retry_route,
                        retry_messages,
                        tools=None,
                        secrets=secrets,
                        top_p=top_p,
                        stop=stop,
                        disable_thinking=True,
                    )
                    total_usage = _sum_usage(total_usage, retry_result.usage)
                    if (retry_result.content or "").strip():
                        last_content = retry_result.content
                        last_finish = retry_result.finish_reason
                return LLMCompletionResult(
                    content=last_content,
                    provider=route.provider,
                    model=route.model,
                    usage=total_usage,
                    finish_reason=last_finish if last_finish != "tool_calls" else "stop",
                )

            assistant_msg: dict[str, Any] = {
                "role": "assistant",
                "content": result.content or "",
                "tool_calls": [
                    {
                        "id": call.id,
                        "type": "function",
                        "function": {
                            "name": call.name,
                            "arguments": json.dumps(call.arguments, ensure_ascii=False),
                        },
                    }
                    for call in result.tool_calls
                ],
            }
            if result.gemini_raw_parts:
                assistant_msg["_gemini_raw_parts"] = result.gemini_raw_parts
            working.append(assistant_msg)
            for call in result.tool_calls:
                tool_result = await _safe_execute_tool(tool_executor, call)
                working.append(
                    {
                        "role": "tool",
                        "tool_call_id": call.id,
                        "name": call.name,
                        "content": json.dumps(tool_result, ensure_ascii=False, default=str),
                    }
                )

        return LLMCompletionResult(
            content=last_content,
            provider=route.provider,
            model=route.model,
            usage=total_usage,
            finish_reason="stop",
        )

    async def _complete_route_agent_round(
        self,
        route: ResolvedLLMRoute,
        messages: list[dict[str, Any]],
        *,
        tools: Optional[list[dict[str, Any]]],
        secrets: Sequence[Optional[str]],
        top_p: Optional[float],
        stop: Optional[Union[str, list[str]]],
        disable_thinking: bool = False,
        difficulty: Optional[str] = None,
    ) -> _AgentRoundResult:
        api_key = self._validate_route_credentials(route)

        if route.provider in ("kilo", "openai_compatible"):
            client = self._get_openai_client(route.base_url, api_key)
            kwargs: dict[str, Any] = {
                "model": route.model,
                "messages": messages,
                "temperature": route.temperature,
                "max_tokens": route.max_tokens,
                "stream": False,
            }
            if top_p is not None:
                kwargs["top_p"] = top_p
            if stop is not None:
                kwargs["stop"] = stop
            if tools:
                kwargs["tools"] = tools
                kwargs["tool_choice"] = "auto"

            try:
                response = await client.chat.completions.create(**kwargs)
            except Exception as exc:
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"{route.provider} completion failed: {safe_msg}") from exc

            choice = response.choices[0] if getattr(response, "choices", None) else None
            content = ""
            finish_reason = "stop"
            tool_calls: list[ToolCall] = []
            if choice is not None:
                msg_obj = getattr(choice, "message", None)
                content = str(getattr(msg_obj, "content", "") or "")
                finish_reason = str(getattr(choice, "finish_reason", None) or "stop")
                tool_calls = _openai_tool_calls_from_message(msg_obj)
            usage_obj = getattr(response, "usage", None)
            usage = {
                "prompt_tokens": int(getattr(usage_obj, "prompt_tokens", 0) or 0),
                "completion_tokens": int(getattr(usage_obj, "completion_tokens", 0) or 0),
                "total_tokens": int(getattr(usage_obj, "total_tokens", 0) or 0),
            }
            return _AgentRoundResult(
                content=content,
                tool_calls=tool_calls,
                finish_reason=finish_reason,
                usage=usage,
            )

        # Gemini via google-genai SDK (with fast round-robin pool failover on 429/quota/auth)
        eff_messages = (
            _compact_messages_for_low_tpm(messages)
            if "gemma" in route.model.lower()
            else messages
        )
        system_instruction, contents = _build_gemini_agent_contents(eff_messages)
        config_kwargs: dict[str, Any] = {
            "system_instruction": system_instruction,
            "temperature": route.temperature,
            "max_output_tokens": route.max_tokens,
            "top_p": top_p,
        }
        stop_sequences = [stop] if isinstance(stop, str) else list(stop) if stop else None
        if stop_sequences:
            config_kwargs["stop_sequences"] = stop_sequences
        gemini_tools = _gemini_tools_from_openai_specs(tools)
        if gemini_tools:
            config_kwargs["tools"] = gemini_tools
        thinking_cfg = _thinking_config_for(
            route.model,
            difficulty or _infer_query_difficulty(messages),
            include_thoughts=False,
            disable_thinking=disable_thinking,
            is_tool_round=bool(tools),
        )
        if thinking_cfg is not None:
            config_kwargs["thinking_config"] = thinking_cfg
        config = types.GenerateContentConfig(**config_kwargs)
        pool = self._gemini_pool()
        use_pool = api_key in pool
        tried_keys: set[str] = set()
        max_key_tries = min(10, len(pool)) if use_pool else 1
        current_key = api_key
        response = None
        last_exc: Optional[Exception] = None
        for attempt in range(max_key_tries):
            tried_keys.add(current_key)
            try:
                timeout_ms = int(min(float(self.settings.llm_timeout), 25.0) * 1000)
                client = self._get_gemini_client(current_key, timeout_ms)
                try:
                    response = await asyncio.wait_for(
                        client.aio.models.generate_content(
                            model=route.model,
                            contents=contents,
                            config=config,
                        ),
                        timeout=self._first_chunk_timeout_for(route.model) + 6.0,
                    )
                except Exception as inner_exc:
                    if "thinking" in str(inner_exc).lower() and "thinking_config" in config_kwargs:
                        config_kwargs.pop("thinking_config", None)
                        config = types.GenerateContentConfig(**config_kwargs)
                        response = await asyncio.wait_for(
                            client.aio.models.generate_content(
                                model=route.model,
                                contents=contents,
                                config=config,
                            ),
                            timeout=self._first_chunk_timeout_for(route.model) + 6.0,
                        )
                    else:
                        raise
                break
            except Exception as exc:
                last_exc = exc
                if self._is_gemini_model_failover_error(exc):
                    self._mark_gemini_model_cooldown(route.model, exc)
                    safe_msg = sanitize_error_message(exc, secrets)
                    raise LLMProviderError(f"gemini completion failed ({route.model}): {safe_msg}") from exc
                if use_pool and self._is_gemini_key_failover_error(exc):
                    self._mark_gemini_key_cooldown(current_key, exc)
                    nxt = self._next_gemini_key(exclude=tried_keys)
                    if nxt and attempt + 1 < max_key_tries:
                        current_key = nxt
                        continue
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"gemini completion failed: {safe_msg}") from exc
        if response is None:
            safe_msg = sanitize_error_message(last_exc or RuntimeError("Gemini failed"), secrets)
            raise LLMProviderError(f"gemini completion failed: {safe_msg}")

        usage_meta = getattr(response, "usage_metadata", None)
        usage = {
            "prompt_tokens": int(getattr(usage_meta, "prompt_token_count", 0) or 0),
            "completion_tokens": int(getattr(usage_meta, "candidates_token_count", 0) or 0),
            "total_tokens": int(getattr(usage_meta, "total_token_count", 0) or 0),
        }
        tool_calls = _gemini_tool_calls_from(response)
        raw_parts: list[Any] = []
        raw_finish = "stop"
        candidates = getattr(response, "candidates", None) or []
        if candidates:
            cand_finish = getattr(candidates[0], "finish_reason", None)
            if cand_finish is not None:
                raw_finish = str(getattr(cand_finish, "name", cand_finish) or "stop").lower()
            content = getattr(candidates[0], "content", None)
            if content is not None and getattr(content, "parts", None):
                raw_parts = list(content.parts)
        return _AgentRoundResult(
            content=_extract_gemini_text(response),
            tool_calls=tool_calls,
            finish_reason="tool_calls" if tool_calls else raw_finish,
            usage=usage,
            gemini_raw_parts=raw_parts,
        )

    async def stream_with_tools(
        self,
        messages: Sequence[Mapping[str, Any]],
        *,
        tool_executor: ToolExecutor,
        tools: Optional[Sequence[Mapping[str, Any]]] = None,
        llm: Optional[LLMOverride] = None,
        temperature: Optional[float] = None,
        max_tokens: Optional[int] = None,
        top_p: Optional[float] = None,
        stop: Optional[Union[str, list[str]]] = None,
        max_tool_rounds: int = 4,
        difficulty_override: Optional[str] = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        """Stream a response while the model may call tools between rounds.

        Tool calls are executed between streamed rounds; after each round with
        tool calls a chunk with `tool_event={"type": "tool_result", ...}` is emitted.
        """
        if difficulty_override in ("minimal", "low", "medium", "high"):
            difficulty = difficulty_override
        else:
            q_text, has_bin = _extract_last_user_query(messages)
            profile = await self.decide_query_profile(q_text, has_attachments=has_bin, override=llm)
            difficulty = str(profile.get("thinking_level") or _infer_query_difficulty(messages))
        routes = self._candidate_routes(
            llm, temperature=temperature, max_tokens=max_tokens, difficulty=difficulty
        )
        secrets = self._collect_secrets(llm)
        working_messages = [dict(m) for m in messages]
        tool_specs = [dict(t) for t in tools] if tools else None

        eff_tool_rounds = (
            min(max_tool_rounds, 2)
            if difficulty in ("minimal", "low", "medium")
            else max_tool_rounds
        )
        last_error: Optional[Exception] = None
        for idx, route in enumerate(routes):
            emitted_any = False
            try:
                async for chunk in self._run_stream_agent_route(
                    route,
                    working_messages,
                    tool_executor=tool_executor,
                    tools=tool_specs,
                    secrets=secrets,
                    top_p=top_p,
                    stop=stop,
                    max_tool_rounds=eff_tool_rounds,
                    difficulty=difficulty,
                ):
                    if chunk.delta:
                        emitted_any = True
                    yield chunk
                return
            except (LLMConfigurationError, LLMProviderError) as exc:
                last_error = exc
                if emitted_any or idx == len(routes) - 1:
                    raise
        assert last_error is not None
        raise last_error

    async def _run_stream_agent_route(
        self,
        route: ResolvedLLMRoute,
        messages: list[dict[str, Any]],
        *,
        tool_executor: ToolExecutor,
        tools: Optional[list[dict[str, Any]]],
        secrets: Sequence[Optional[str]],
        top_p: Optional[float],
        stop: Optional[Union[str, list[str]]],
        max_tool_rounds: int,
        difficulty: Optional[str] = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        working = [dict(m) for m in messages]
        total_usage: dict[str, int] = {}
        emitted_text_any = False

        total_rounds = max(1, max_tool_rounds + 1)
        for round_idx in range(total_rounds):
            allow_tools = bool(tools) and round_idx < max_tool_rounds
            state: dict[str, Any] = {
                "tool_calls": [],
                "content_parts": [],
                "finish_reason": "stop",
                "usage": {},
            }
            async for chunk in self._stream_route_agent_round(
                route,
                working,
                tools=tools if allow_tools else None,
                secrets=secrets,
                top_p=top_p,
                stop=stop,
                state=state,
                difficulty=difficulty,
            ):
                if chunk.delta:
                    emitted_text_any = True
                yield chunk

            total_usage = _sum_usage(total_usage, state.get("usage") or {})
            tool_calls: list[ToolCall] = state.get("tool_calls") or []
            finish_reason = str(state.get("finish_reason") or "stop")

            if tool_calls and allow_tools:
                assistant_content = "".join(state.get("content_parts") or [])
                assistant_msg = {
                    "role": "assistant",
                    "content": assistant_content,
                    "tool_calls": [
                        {
                            "id": call.id,
                            "type": "function",
                            "function": {
                                "name": call.name,
                                "arguments": json.dumps(call.arguments, ensure_ascii=False),
                            },
                        }
                        for call in tool_calls
                    ],
                }
                if state.get("gemini_raw_parts"):
                    assistant_msg["_gemini_raw_parts"] = state["gemini_raw_parts"]
                working.append(assistant_msg)
                for call in tool_calls:
                    yield LLMStreamChunk(
                        delta="",
                        provider=route.provider,
                        model=route.model,
                        tool_event={
                            "type": "tool_start",
                            "name": call.name,
                            "call_id": call.id,
                            "arguments": dict(call.arguments or {}),
                        },
                    )
                if len(tool_calls) > 1:
                    tool_results = list(
                        await asyncio.gather(*(_safe_execute_tool(tool_executor, call) for call in tool_calls))
                    )
                else:
                    tool_results = [await _safe_execute_tool(tool_executor, tool_calls[0])]
                for call, tool_result in zip(tool_calls, tool_results):
                    working.append(
                        {
                            "role": "tool",
                            "tool_call_id": call.id,
                            "name": call.name,
                            "content": json.dumps(tool_result, ensure_ascii=False, default=str),
                        }
                    )
                    yield LLMStreamChunk(
                        delta="",
                        provider=route.provider,
                        model=route.model,
                        tool_event={"type": "tool_result", "name": call.name, "call_id": call.id},
                    )
                continue

            if not emitted_text_any and not "".join(state.get("content_parts") or []).strip():
                retry_messages = list(working)
                retry_messages.append(
                    {
                        "role": "user",
                        "content": (
                            "Using only the tool results already provided above, write a "
                            "clear, concise, grounded final answer now with exact inline "
                            "citations. Do not request any more tools."
                        ),
                    }
                )
                retry_route = ResolvedLLMRoute(
                    provider=route.provider,
                    model=route.model,
                    base_url=route.base_url,
                    api_key=route.api_key,
                    temperature=route.temperature,
                    max_tokens=max(route.max_tokens, 4096),
                )
                retry_state: dict[str, Any] = {
                    "tool_calls": [],
                    "content_parts": [],
                    "finish_reason": "stop",
                    "usage": {},
                }
                async for chunk in self._stream_route_agent_round(
                    retry_route,
                    retry_messages,
                    tools=None,
                    secrets=secrets,
                    top_p=top_p,
                    stop=stop,
                    state=retry_state,
                    disable_thinking=True,
                ):
                    yield chunk
                total_usage = _sum_usage(total_usage, retry_state.get("usage") or {})
                finish_reason = str(retry_state.get("finish_reason") or finish_reason)

            yield LLMStreamChunk(
                delta="",
                provider=route.provider,
                model=route.model,
                finish_reason=finish_reason if finish_reason != "tool_calls" else "stop",
                usage=total_usage or None,
            )
            return

    async def _stream_route_agent_round(
        self,
        route: ResolvedLLMRoute,
        messages: list[dict[str, Any]],
        *,
        tools: Optional[list[dict[str, Any]]],
        secrets: Sequence[Optional[str]],
        top_p: Optional[float],
        stop: Optional[Union[str, list[str]]],
        state: dict[str, Any],
        disable_thinking: bool = False,
        difficulty: Optional[str] = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        api_key = self._validate_route_credentials(route)

        if route.provider in ("kilo", "openai_compatible"):
            client = self._get_openai_client(route.base_url, api_key)
            kwargs: dict[str, Any] = {
                "model": route.model,
                "messages": messages,
                "temperature": route.temperature,
                "max_tokens": route.max_tokens,
                "stream": True,
            }
            if top_p is not None:
                kwargs["top_p"] = top_p
            if stop is not None:
                kwargs["stop"] = stop
            if tools:
                kwargs["tools"] = tools
                kwargs["tool_choice"] = "auto"

            pending_calls: dict[int, dict[str, str]] = {}
            try:
                stream_obj = await client.chat.completions.create(**kwargs)
                async for chunk in stream_obj:
                    usage_obj = getattr(chunk, "usage", None)
                    if usage_obj is not None:
                        state["usage"] = {
                            "prompt_tokens": int(getattr(usage_obj, "prompt_tokens", 0) or 0),
                            "completion_tokens": int(getattr(usage_obj, "completion_tokens", 0) or 0),
                            "total_tokens": int(getattr(usage_obj, "total_tokens", 0) or 0),
                        }
                    choices = getattr(chunk, "choices", None) or []
                    if not choices:
                        continue
                    choice = choices[0]
                    delta_obj = getattr(choice, "delta", None)
                    delta_text = str(getattr(delta_obj, "content", "") or "")
                    if delta_text:
                        state["content_parts"].append(delta_text)
                        yield LLMStreamChunk(
                            delta=delta_text,
                            provider=route.provider,
                            model=route.model,
                        )
                    for tc in getattr(delta_obj, "tool_calls", None) or []:
                        idx = int(getattr(tc, "index", 0) or 0)
                        entry = pending_calls.setdefault(idx, {"id": "", "name": "", "arguments": ""})
                        tc_id = getattr(tc, "id", None)
                        if tc_id:
                            entry["id"] = str(tc_id)
                        fn = getattr(tc, "function", None)
                        if fn is not None:
                            name_piece = getattr(fn, "name", None)
                            if name_piece:
                                entry["name"] += str(name_piece)
                            args_piece = getattr(fn, "arguments", None)
                            if args_piece:
                                entry["arguments"] += str(args_piece)
                    finish_reason = getattr(choice, "finish_reason", None)
                    if finish_reason:
                        state["finish_reason"] = str(finish_reason)
            except Exception as exc:
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"{route.provider} streaming failed: {safe_msg}") from exc

            if pending_calls:
                calls: list[ToolCall] = []
                for idx in sorted(pending_calls):
                    entry = pending_calls[idx]
                    name = entry["name"].strip()
                    if not name:
                        continue
                    calls.append(
                        ToolCall(
                            id=entry["id"] or f"call_{uuid.uuid4().hex[:12]}",
                            name=name,
                            arguments=_tool_arguments_dict(entry["arguments"]),
                        )
                    )
                state["tool_calls"] = calls
            return

        # Gemini streaming via google-genai SDK
        eff_messages = (
            _compact_messages_for_low_tpm(messages)
            if "gemma" in route.model.lower()
            else messages
        )
        system_instruction, contents = _build_gemini_agent_contents(eff_messages)
        config_kwargs: dict[str, Any] = {
            "system_instruction": system_instruction,
            "temperature": route.temperature,
            "max_output_tokens": route.max_tokens,
            "top_p": top_p,
        }
        stop_sequences = [stop] if isinstance(stop, str) else list(stop) if stop else None
        if stop_sequences:
            config_kwargs["stop_sequences"] = stop_sequences
        gemini_tools = _gemini_tools_from_openai_specs(tools)
        if gemini_tools:
            config_kwargs["tools"] = gemini_tools
        thinking_cfg = _thinking_config_for(
            route.model,
            difficulty or _infer_query_difficulty(messages),
            include_thoughts=True,
            disable_thinking=disable_thinking,
            is_tool_round=bool(tools),
        )
        if thinking_cfg is not None:
            config_kwargs["thinking_config"] = thinking_cfg
        config = types.GenerateContentConfig(**config_kwargs)
        accumulated_calls: list[ToolCall] = []
        raw_gemini_parts: list[Any] = []
        pool = self._gemini_pool()
        use_pool = api_key in pool
        tried_keys: set[str] = set()
        max_key_tries = min(10, len(pool)) if use_pool else 1
        current_key = api_key
        first_timeout = self._first_chunk_timeout_for(route.model)
        for attempt in range(max_key_tries):
            tried_keys.add(current_key)
            emitted_any = False
            try:
                timeout_ms = int(min(float(self.settings.llm_timeout), 30.0) * 1000)
                client = self._get_gemini_client(current_key, timeout_ms)
                try:
                    stream_call = client.aio.models.generate_content_stream(
                        model=route.model,
                        contents=contents,
                        config=config,
                    )
                    stream_iter = await asyncio.wait_for(
                        stream_call if inspect.isawaitable(stream_call) else asyncio.sleep(0, result=stream_call),
                        timeout=first_timeout,
                    )
                except Exception as exc:
                    if "thinking" in str(exc).lower() and "thinking_config" in config_kwargs:
                        config_kwargs.pop("thinking_config", None)
                        config = types.GenerateContentConfig(**config_kwargs)
                        stream_call = client.aio.models.generate_content_stream(
                            model=route.model,
                            contents=contents,
                            config=config,
                        )
                        stream_iter = await asyncio.wait_for(
                            stream_call if inspect.isawaitable(stream_call) else asyncio.sleep(0, result=stream_call),
                            timeout=first_timeout,
                        )
                    else:
                        raise
                aiter = stream_iter.__aiter__()
                try:
                    first_chunk = await asyncio.wait_for(aiter.__anext__(), timeout=first_timeout)
                except StopAsyncIteration:
                    first_chunk = None
                raw_gemini_parts: list[Any] = []

                async def _iter_chunks():
                    if first_chunk is not None:
                        yield first_chunk
                    async for item in aiter:
                        yield item

                async for chunk in _iter_chunks():
                    for cand in getattr(chunk, "candidates", None) or []:
                        cand_content = getattr(cand, "content", None)
                        for part in getattr(cand_content, "parts", None) or []:
                            # Keep raw parts (including thought_signature) for multi-round tool calls.
                            if getattr(part, "function_call", None) is not None or getattr(part, "thought_signature", None) is not None or getattr(part, "text", None):
                                raw_gemini_parts.append(part)
                    usage_meta = getattr(chunk, "usage_metadata", None)
                    if usage_meta is not None:
                        state["usage"] = {
                            "prompt_tokens": int(getattr(usage_meta, "prompt_token_count", 0) or 0),
                            "completion_tokens": int(getattr(usage_meta, "candidates_token_count", 0) or 0),
                            "total_tokens": int(getattr(usage_meta, "total_token_count", 0) or 0),
                        }
                    thought_delta = _extract_gemini_thoughts(chunk)
                    if thought_delta:
                        emitted_any = True
                        yield LLMStreamChunk(
                            delta="",
                            thought_delta=thought_delta,
                            provider="gemini",
                            model=route.model,
                        )
                    delta_text = _extract_gemini_text(chunk)
                    if delta_text:
                        emitted_any = True
                        state["content_parts"].append(delta_text)
                        yield LLMStreamChunk(
                            delta=delta_text,
                            provider="gemini",
                            model=route.model,
                        )
                    for fc in _gemini_function_calls_from(chunk):
                        name = str(getattr(fc, "name", "") or "").strip()
                        if not name:
                            continue
                        raw_args = getattr(fc, "args", None)
                        args = dict(raw_args) if isinstance(raw_args, Mapping) else _tool_arguments_dict(raw_args)
                        call_id = str(getattr(fc, "id", "") or "")
                        existing = next(
                            (c for c in accumulated_calls if c.id == call_id and call_id),
                            None,
                        )
                        if existing is not None:
                            existing.arguments.update(args)
                        else:
                            accumulated_calls.append(
                                ToolCall(id=call_id or f"call_{uuid.uuid4().hex[:12]}", name=name, arguments=args)
                            )
                break
            except Exception as exc:
                if not emitted_any and not accumulated_calls and self._is_gemini_model_failover_error(exc):
                    self._mark_gemini_model_cooldown(route.model, exc)
                    safe_msg = sanitize_error_message(exc, secrets)
                    raise LLMProviderError(f"gemini streaming failed ({route.model}): {safe_msg}") from exc
                if not emitted_any and not accumulated_calls and use_pool and self._is_gemini_key_failover_error(exc):
                    self._mark_gemini_key_cooldown(current_key, exc)
                    nxt = self._next_gemini_key(exclude=tried_keys)
                    if nxt and attempt + 1 < max_key_tries:
                        current_key = nxt
                        continue
                safe_msg = sanitize_error_message(exc, secrets)
                raise LLMProviderError(f"gemini streaming failed: {safe_msg}") from exc

        if accumulated_calls:
            state["tool_calls"] = accumulated_calls
            state["finish_reason"] = "tool_calls"
            if raw_gemini_parts:
                state["gemini_raw_parts"] = raw_gemini_parts

    async def _list_openai_compatible_models(self) -> list[ModelInfo]:
        """Discover models from configured `OPENAI_BASE_URL` if set, with fallback to default."""
        openai_ready = bool(self.settings.openai_api_key or self.settings.openai_base_url)
        discovered: list[ModelInfo] = []
        if self.settings.openai_base_url:
            url = f"{self.settings.openai_base_url.rstrip('/')}/models"
            headers: dict[str, str] = {}
            if self.settings.openai_api_key:
                headers["Authorization"] = f"Bearer {self.settings.openai_api_key}"
            try:
                from app.http_client import get_shared_http_client

                hc = get_shared_http_client()
                resp = await hc.get(url, headers=headers, timeout=5.0)
                resp.raise_for_status()
                payload = resp.json()
                for entry in payload.get("data", []) if isinstance(payload, Mapping) else []:
                    if not isinstance(entry, Mapping) or not entry.get("id"):
                        continue
                    mid = str(entry["id"])
                    discovered.append(
                        ModelInfo(
                            id=mid,
                            provider="openai_compatible",
                            name=str(entry.get("label") or entry.get("name") or mid),
                            is_free=False,
                            context_length=entry.get("context_length"),
                            description=str(entry.get("blurb") or entry.get("description") or "") or None,
                            supports_streaming=True,
                            available=openai_ready,
                            base_url=self.settings.openai_base_url,
                        )
                    )
            except Exception:
                pass

        if discovered:
            return discovered

        return [
            ModelInfo(
                id=self.settings.default_openai_model,
                provider="openai_compatible",
                name=f"{self.settings.default_openai_model} (OpenAI-Compatible)",
                is_free=False,
                context_length=None,
                description="Configured OpenAI-compatible gateway model (supports custom base_url per request).",
                supports_streaming=True,
                available=openai_ready,
                base_url=self.settings.openai_base_url,
            )
        ]

    async def list_models(
        self,
        *,
        provider: Optional[str] = None,
        free_only: bool = False,
        force_refresh: bool = False,
    ) -> list[ModelInfo]:
        """List available models across KiloAI, Gemini, and configured OpenAI-compatible gateways."""
        target = provider.strip().lower() if provider else None
        if target in ("openai", "custom", "ollama", "openrouter"):
            target = "openai_compatible"

        catalog: list[ModelInfo] = []
        if target in (None, "kilo"):
            catalog.extend(
                await list_kilo_models(
                    free_only=free_only,
                    force_refresh=force_refresh,
                    settings=self.settings,
                )
            )

        if target in (None, "gemini") and not free_only:
            gemini_ready = bool(self._gemini_pool())
            seen_ids: set[str] = set()
            gemini_entries = list(CURATED_GEMINI_MODELS)
            if self.settings.default_gemini_model not in {m["id"] for m in gemini_entries}:
                gemini_entries.insert(
                    0,
                    {
                        "id": self.settings.default_gemini_model,
                        "name": self.settings.default_gemini_model,
                        "is_free": False,
                        "context_length": 1048576,
                        "description": "Configured default Gemini model.",
                    },
                )
            for item in gemini_entries:
                if item["id"] in seen_ids:
                    continue
                seen_ids.add(item["id"])
                catalog.append(
                    ModelInfo(
                        id=item["id"],
                        provider="gemini",
                        name=item["name"],
                        is_free=False,
                        context_length=item.get("context_length"),
                        description=item.get("description"),
                        supports_streaming=True,
                        available=gemini_ready,
                        base_url=None,
                    )
                )

        if target in (None, "openai_compatible") and not free_only:
            catalog.extend(await self._list_openai_compatible_models())

        return catalog

    async def test_connection(self, llm: Optional[LLMOverride] = None) -> dict[str, Any]:
        """Run a minimal latency ping against the selected LLM provider."""
        start = time.perf_counter()
        result = await self.complete(
            [{"role": "user", "content": "Reply with exactly: OK"}],
            llm=llm,
            temperature=0.0,
            max_tokens=128,
        )
        latency_ms = round((time.perf_counter() - start) * 1000, 2)
        return {
            "status": "ok",
            "provider": result.provider,
            "model": result.model,
            "reply": result.content.strip(),
            "latency_ms": latency_ms,
            "usage": result.usage,
        }


def _extract_gemini_thoughts(response: Any) -> str:
    """Extract real reasoning/thought summary text emitted by Gemini thinking models."""
    candidates = getattr(response, "candidates", None) or []
    parts_out: list[str] = []
    for cand in candidates:
        content = getattr(cand, "content", None)
        for part in getattr(content, "parts", None) or []:
            if not getattr(part, "thought", False):
                continue
            part_text = getattr(part, "text", None)
            if isinstance(part_text, str) and part_text:
                parts_out.append(part_text)
    return "".join(parts_out)


def _extract_gemini_text(response: Any) -> str:
    """Safely extract text from a `google-genai` response or chunk.

    Reads candidate parts directly instead of `response.text`, which logs
    warnings when a response also contains function-call parts.
    """
    candidates = getattr(response, "candidates", None) or []
    parts_out: list[str] = []
    for cand in candidates:
        content = getattr(cand, "content", None)
        for part in getattr(content, "parts", None) or []:
            if getattr(part, "thought", False):
                continue
            part_text = getattr(part, "text", None)
            if isinstance(part_text, str):
                parts_out.append(part_text)
    if parts_out:
        return "".join(parts_out)
    if not candidates:
        # Simple/fake responses that expose `.text` directly.
        try:
            text = getattr(response, "text", None)
            if isinstance(text, str):
                return text
        except Exception:
            pass
    return ""
