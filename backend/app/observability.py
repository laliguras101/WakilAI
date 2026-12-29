"""Structured JSON logging, request-ID tracing, stage latency metrics, and Prometheus exposition."""

from __future__ import annotations

import contextvars
import json
import logging
import math
import re
import sys
import threading
import time
import uuid
from collections import Counter, deque
from datetime import datetime, timezone
from typing import Any, Mapping, Optional

_REQUEST_ID_VAR: contextvars.ContextVar[str] = contextvars.ContextVar("wakil_request_id", default="")

_SECRET_REDACT_RE = re.compile(
    r"(AIza[0-9A-Za-z_\-]{20,}|sk-[0-9A-Za-z_\-]{12,}|"
    r"eyJ[0-9A-Za-z_\-]{10,}\.[0-9A-Za-z_\-]{10,}\.[0-9A-Za-z_\-]{10,}|"
    r"Bearer\s+[0-9A-Za-z._\-+/=]{8,})",
    re.IGNORECASE,
)

TRACKED_STAGES: tuple[str, ...] = (
    "decision_ms",
    "embedding_ms",
    "rag_ms",
    "nkp_ms",
    "llm_ttft_ms",
    "llm_total_ms",
    "grounding_ms",
    "chat_total_ms",
)


def new_request_id(incoming: Optional[str] = None) -> str:
    """Reuse a safe caller-provided `X-Request-ID` or mint a compact 12-char trace ID."""
    if incoming:
        cleaned = re.sub(r"[^a-zA-Z0-9_\-:.]", "", incoming.strip())
        if 4 <= len(cleaned) <= 64:
            return cleaned
    return uuid.uuid4().hex[:12]


def get_request_id() -> str:
    return _REQUEST_ID_VAR.get()


def set_request_id(request_id: str) -> contextvars.Token[str]:
    return _REQUEST_ID_VAR.set(request_id)


def reset_request_id(token: contextvars.Token[str]) -> None:
    _REQUEST_ID_VAR.reset(token)


def _redact_value(value: Any) -> Any:
    if isinstance(value, str):
        return _SECRET_REDACT_RE.sub("***REDACTED***", value)[:400]
    if isinstance(value, dict):
        return {str(k): _redact_value(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_redact_value(v) for v in value[:20]]
    return value


def _get_json_logger() -> logging.Logger:
    logger = logging.getLogger("wakil.observability")
    if not logger.handlers:
        handler = logging.StreamHandler(sys.stdout)
        handler.setFormatter(logging.Formatter("%(message)s"))
        logger.addHandler(handler)
        logger.setLevel(logging.INFO)
        logger.propagate = False
    return logger


def emit_event(event: str, *, level: str = "INFO", **fields: Any) -> None:
    """Emit a single-line secret-safe structured JSON log record (never logs prompt text)."""
    payload: dict[str, Any] = {
        "ts": datetime.now(timezone.utc).isoformat(),
        "level": level.upper(),
        "event": event,
        "request_id": get_request_id() or None,
    }
    for key, val in fields.items():
        if val is not None:
            payload[key] = _redact_value(val)
    line = json.dumps(payload, ensure_ascii=False, separators=(",", ":"), default=str)
    logger = _get_json_logger()
    log_fn = getattr(logger, level.lower(), logger.info)
    log_fn(line)


def _percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, math.ceil(pct * len(ordered)) - 1))
    return round(ordered[idx], 2)


def _prom_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")


class ObservabilityRegistry:
    """In-process ring-buffered metrics registry backing `/metrics` and `/api/v1/admin/observability`."""

    def __init__(self, *, window_size: int = 1000) -> None:
        self._lock = threading.Lock()
        self._started_at = time.monotonic()
        self._window_size = max(50, int(window_size))
        self._stages: dict[str, deque[float]] = {
            stage: deque(maxlen=self._window_size) for stage in TRACKED_STAGES
        }
        self._http_requests: Counter[tuple[str, str, str]] = Counter()
        self._http_latency_ms: deque[float] = deque(maxlen=self._window_size)
        self._routing_decisions: Counter[tuple[str, str, str]] = Counter()
        self._llm_routes_used: Counter[tuple[str, str]] = Counter()
        self._llm_fallbacks: Counter[str] = Counter()
        self._cache_events: Counter[tuple[str, str]] = Counter()
        self._recent_traces: deque[dict[str, Any]] = deque(maxlen=80)

    def record_http(
        self,
        *,
        method: str,
        path: str,
        status_code: int,
        latency_ms: float,
        cache_status: str = "BYPASS",
    ) -> None:
        norm_path = re.sub(r"/[0-9a-fA-F\-]{12,}", "/:id", path)
        norm_path = re.sub(r"/users/[^/]+", "/users/:uid", norm_path)
        norm_path = re.sub(r"/feedback/\d+", "/feedback/:id", norm_path)
        with self._lock:
            self._http_requests[(method.upper(), norm_path, str(int(status_code)))] += 1
            self._http_latency_ms.append(max(0.0, float(latency_ms)))
            self._recent_traces.append(
                {
                    "ts": datetime.now(timezone.utc).isoformat(),
                    "request_id": get_request_id(),
                    "method": method.upper(),
                    "path": norm_path,
                    "status": int(status_code),
                    "latency_ms": round(float(latency_ms), 2),
                    "cache": cache_status,
                }
            )

    def record_stage(self, stage: str, latency_ms: float) -> None:
        if latency_ms < 0:
            return
        with self._lock:
            bucket = self._stages.get(stage)
            if bucket is None:
                bucket = deque(maxlen=self._window_size)
                self._stages[stage] = bucket
            bucket.append(round(float(latency_ms), 2))

    def record_routing(
        self,
        *,
        difficulty: str,
        decision_model: str,
        route_model: str,
        provider: str = "gemini",
        fallback_used: bool = False,
    ) -> None:
        with self._lock:
            self._routing_decisions[(difficulty or "unknown", decision_model or "unknown", route_model or "unknown")] += 1
            self._llm_routes_used[(provider or "unknown", route_model or "unknown")] += 1
            if fallback_used:
                self._llm_fallbacks[route_model or "unknown"] += 1

    def record_fallback(self, reason: str) -> None:
        with self._lock:
            self._llm_fallbacks[(reason or "unknown")[:48]] += 1

    def record_cache(self, tier: str, outcome: str) -> None:
        with self._lock:
            self._cache_events[(tier, outcome.upper())] += 1

    def snapshot(
        self,
        *,
        cache_stats: Optional[Mapping[str, Any]] = None,
        extra: Optional[Mapping[str, Any]] = None,
    ) -> dict[str, Any]:
        """Return structured JSON telemetry across HTTP, stages, routing, caches, and traces."""
        with self._lock:
            stage_summary: dict[str, dict[str, Any]] = {}
            for stage, dq in self._stages.items():
                vals = list(dq)
                stage_summary[stage] = {
                    "count": len(vals),
                    "avg_ms": round(sum(vals) / len(vals), 2) if vals else 0.0,
                    "p50_ms": _percentile(vals, 0.50),
                    "p95_ms": _percentile(vals, 0.95),
                    "p99_ms": _percentile(vals, 0.99),
                }
            http_vals = list(self._http_latency_ms)
            total_http = sum(self._http_requests.values())
            total_5xx = sum(cnt for (_, _, code), cnt in self._http_requests.items() if code.startswith("5"))
            total_4xx = sum(cnt for (_, _, code), cnt in self._http_requests.items() if code.startswith("4"))
            routing_rows = [
                {"difficulty": d, "decision_model": dm, "route_model": rm, "count": cnt}
                for (d, dm, rm), cnt in self._routing_decisions.most_common(25)
            ]
            routes_used = {f"{prov}:{mod}": cnt for (prov, mod), cnt in self._llm_routes_used.most_common(20)}
            fallbacks = dict(self._llm_fallbacks.most_common(20))
            traces = list(reversed(self._recent_traces))[:30]

        payload: dict[str, Any] = {
            "uptime_seconds": max(0, int(time.monotonic() - self._started_at)),
            "http": {
                "total_requests": total_http,
                "total_4xx": total_4xx,
                "total_5xx": total_5xx,
                "error_rate_pct": round((total_5xx / total_http) * 100.0, 2) if total_http else 0.0,
                "p50_ms": _percentile(http_vals, 0.50),
                "p95_ms": _percentile(http_vals, 0.95),
                "p99_ms": _percentile(http_vals, 0.99),
            },
            "stages": stage_summary,
            "routing": {
                "decisions": routing_rows,
                "routes_used": routes_used,
                "fallbacks": fallbacks,
            },
            "cache": dict(cache_stats or {}),
            "recent_traces": traces,
        }
        if extra:
            payload.update(dict(extra))
        return payload

    def render_prometheus(
        self,
        *,
        cache_stats: Optional[Mapping[str, Any]] = None,
        health_gauges: Optional[Mapping[str, Any]] = None,
    ) -> str:
        """Render Prometheus text exposition format (`text/plain; version=0.0.4`) with zero PII."""
        lines: list[str] = [
            "# HELP wakil_uptime_seconds Process uptime in seconds.",
            "# TYPE wakil_uptime_seconds gauge",
            f"wakil_uptime_seconds {max(0, int(time.monotonic() - self._started_at))}",
            "# HELP wakil_http_requests_total Total HTTP requests by method, path, and status code.",
            "# TYPE wakil_http_requests_total counter",
        ]
        with self._lock:
            for (method, path, code), cnt in sorted(self._http_requests.items()):
                lines.append(
                    f'wakil_http_requests_total{{method="{_prom_label(method)}",'
                    f'path="{_prom_label(path)}",status="{_prom_label(code)}"}} {cnt}'
                )
            lines.append("# HELP wakil_stage_latency_ms Stage latency quantiles over recent window.")
            lines.append("# TYPE wakil_stage_latency_ms gauge")
            for stage, dq in sorted(self._stages.items()):
                vals = list(dq)
                if not vals:
                    continue
                for q_label, q_val in (("0.5", 0.5), ("0.95", 0.95), ("0.99", 0.99)):
                    lines.append(
                        f'wakil_stage_latency_ms{{stage="{_prom_label(stage)}",quantile="{q_label}"}} {_percentile(vals, q_val)}'
                    )
            lines.append("# HELP wakil_routing_decisions_total Routing decisions by difficulty and model.")
            lines.append("# TYPE wakil_routing_decisions_total counter")
            for (diff, dm, rm), cnt in sorted(self._routing_decisions.items()):
                lines.append(
                    f'wakil_routing_decisions_total{{difficulty="{_prom_label(diff)}",'
                    f'decision_model="{_prom_label(dm)}",route_model="{_prom_label(rm)}"}} {cnt}'
                )
            lines.append("# HELP wakil_llm_fallbacks_total Failover/fallback events by target or reason.")
            lines.append("# TYPE wakil_llm_fallbacks_total counter")
            for reason, cnt in sorted(self._llm_fallbacks.items()):
                lines.append(f'wakil_llm_fallbacks_total{{reason="{_prom_label(reason)}"}} {cnt}')

        if cache_stats:
            lines.append("# HELP wakil_cache_entries Current live entries in each cache tier.")
            lines.append("# TYPE wakil_cache_entries gauge")
            lines.append("# HELP wakil_cache_hits_total Cumulative cache hits per tier.")
            lines.append("# TYPE wakil_cache_hits_total counter")
            lines.append("# HELP wakil_cache_misses_total Cumulative cache misses per tier.")
            lines.append("# TYPE wakil_cache_misses_total counter")
            tiers = cache_stats.get("tiers") or {}
            if isinstance(tiers, Mapping):
                for tier_name, st in sorted(tiers.items()):
                    if not isinstance(st, Mapping):
                        continue
                    lines.append(f'wakil_cache_entries{{tier="{_prom_label(str(tier_name))}"}} {int(st.get("size") or 0)}')
                    lines.append(f'wakil_cache_hits_total{{tier="{_prom_label(str(tier_name))}"}} {int(st.get("hits") or 0)}')
                    lines.append(f'wakil_cache_misses_total{{tier="{_prom_label(str(tier_name))}"}} {int(st.get("misses") or 0)}')

        if health_gauges:
            for g_name, g_val in sorted(health_gauges.items()):
                if isinstance(g_val, bool):
                    num = 1 if g_val else 0
                elif isinstance(g_val, (int, float)):
                    num = g_val
                else:
                    continue
                lines.append(f"# TYPE wakil_{g_name} gauge")
                lines.append(f"wakil_{g_name} {num}")

        return "\n".join(lines) + "\n"

    def reset_for_test(self) -> None:
        with self._lock:
            for dq in self._stages.values():
                dq.clear()
            self._http_requests.clear()
            self._http_latency_ms.clear()
            self._routing_decisions.clear()
            self._llm_routes_used.clear()
            self._llm_fallbacks.clear()
            self._cache_events.clear()
            self._recent_traces.clear()


observability = ObservabilityRegistry()
