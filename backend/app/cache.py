"""Thread-safe bounded TTL-LRU caches for embeddings, RAG retrieval, NKP, routing, and stateless lookups."""

from __future__ import annotations

import copy
import hashlib
import json
import re
import threading
import time
from collections import OrderedDict
from typing import Any, Callable, Generic, Optional, TypeVar

T = TypeVar("T")

_WS_RE = re.compile(r"\s+")


def normalize_cache_text(text: str) -> str:
    """Normalize query text for deterministic cache keys without losing Unicode/Devanagari."""
    return _WS_RE.sub(" ", (text or "").strip()).lower()


def stable_cache_key(*parts: Any) -> str:
    """Build a compact SHA-256 cache key from JSON-serializable parts."""
    payload = json.dumps(parts, ensure_ascii=False, sort_keys=True, default=str)
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


class TTLLRUCache(Generic[T]):
    """Bounded LRU cache with per-entry TTL and atomic hit/miss/eviction metrics."""

    def __init__(
        self,
        name: str,
        *,
        max_size: int = 512,
        ttl_seconds: float = 300.0,
        clock: Callable[[], float] = time.monotonic,
        clone_values: bool = False,
    ) -> None:
        self.name = name
        self.max_size = max(1, int(max_size))
        self.ttl_seconds = max(0.0, float(ttl_seconds))
        self._clock = clock
        self._clone_values = clone_values
        self._lock = threading.Lock()
        self._entries: OrderedDict[str, tuple[float, T]] = OrderedDict()
        self._hits = 0
        self._misses = 0
        self._evictions = 0
        self._expirations = 0
        self._invalidations = 0

    def _clone(self, value: T) -> T:
        if not self._clone_values:
            return value
        return copy.deepcopy(value)

    def get(self, key: str) -> tuple[bool, Optional[T]]:
        """Look up `key`, returning `(hit, value)` and refreshing LRU order on hit."""
        now = self._clock()
        with self._lock:
            entry = self._entries.get(key)
            if entry is None:
                self._misses += 1
                return False, None
            expires_at, value = entry
            if expires_at <= now:
                del self._entries[key]
                self._expirations += 1
                self._misses += 1
                return False, None
            self._entries.move_to_end(key)
            self._hits += 1
            return True, self._clone(value)

    def set(self, key: str, value: T, *, ttl_seconds: Optional[float] = None) -> None:
        """Insert or update `key` with the configured (or overridden) TTL."""
        ttl = self.ttl_seconds if ttl_seconds is None else max(0.0, float(ttl_seconds))
        if ttl <= 0.0:
            return
        expires_at = self._clock() + ttl
        stored = self._clone(value)
        with self._lock:
            if key in self._entries:
                self._entries[key] = (expires_at, stored)
                self._entries.move_to_end(key)
                return
            while len(self._entries) >= self.max_size:
                self._entries.popitem(last=False)
                self._evictions += 1
            self._entries[key] = (expires_at, stored)

    def clear(self) -> int:
        """Remove all entries and count the invalidation."""
        with self._lock:
            removed = len(self._entries)
            self._entries.clear()
            self._invalidations += 1
            return removed

    def stats(self) -> dict[str, Any]:
        """Return live hit-rate, occupancy, and eviction counters."""
        now = self._clock()
        with self._lock:
            expired_now = [k for k, (exp, _) in self._entries.items() if exp <= now]
            for k in expired_now:
                del self._entries[k]
                self._expirations += 1
            total = self._hits + self._misses
            return {
                "name": self.name,
                "size": len(self._entries),
                "max_size": self.max_size,
                "ttl_seconds": self.ttl_seconds,
                "hits": self._hits,
                "misses": self._misses,
                "hit_rate_pct": round((self._hits / total) * 100.0, 2) if total > 0 else 0.0,
                "evictions": self._evictions,
                "expirations": self._expirations,
                "invalidations": self._invalidations,
            }

    def reset_stats(self) -> None:
        with self._lock:
            self._hits = 0
            self._misses = 0
            self._evictions = 0
            self._expirations = 0
            self._invalidations = 0


class CacheManager:
    """Central registry of all WakilAI caches with corpus- and config-aware invalidation."""

    def __init__(
        self,
        *,
        embedding_max_size: int = 2048,
        embedding_ttl: float = 3600.0,
        rag_max_size: int = 1024,
        rag_ttl: float = 600.0,
        nkp_max_size: int = 512,
        nkp_ttl: float = 900.0,
        routing_max_size: int = 1024,
        routing_ttl: float = 1800.0,
        chat_max_size: int = 256,
        chat_ttl: float = 300.0,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.embeddings: TTLLRUCache[list[float]] = TTLLRUCache(
            "embeddings",
            max_size=embedding_max_size,
            ttl_seconds=embedding_ttl,
            clock=clock,
            clone_values=False,
        )
        self.rag: TTLLRUCache[Any] = TTLLRUCache(
            "rag",
            max_size=rag_max_size,
            ttl_seconds=rag_ttl,
            clock=clock,
            clone_values=True,
        )
        self.nkp: TTLLRUCache[list[dict[str, Any]]] = TTLLRUCache(
            "nkp",
            max_size=nkp_max_size,
            ttl_seconds=nkp_ttl,
            clock=clock,
            clone_values=True,
        )
        self.routing: TTLLRUCache[dict[str, Any]] = TTLLRUCache(
            "routing",
            max_size=routing_max_size,
            ttl_seconds=routing_ttl,
            clock=clock,
            clone_values=True,
        )
        self.stateless_chat: TTLLRUCache[dict[str, Any]] = TTLLRUCache(
            "stateless_chat",
            max_size=chat_max_size,
            ttl_seconds=chat_ttl,
            clock=clock,
            clone_values=True,
        )
        self._lock = threading.Lock()
        self.corpus_version: int = 0
        self.config_version: int = 0

    def _tiers(self) -> tuple[TTLLRUCache[Any], ...]:
        return (
            self.embeddings,
            self.rag,
            self.nkp,
            self.routing,
            self.stateless_chat,
        )

    def invalidate_corpus(self) -> dict[str, int]:
        """Flush retrieval and answer caches after ingestion, reindex, or deletion."""
        with self._lock:
            self.corpus_version += 1
        return {
            "rag_cleared": self.rag.clear(),
            "stateless_chat_cleared": self.stateless_chat.clear(),
            "nkp_cleared": self.nkp.clear(),
            "corpus_version": self.corpus_version,
        }

    def invalidate_config(self) -> dict[str, int]:
        """Flush stateless chat cache after runtime prompt/grounding config changes."""
        with self._lock:
            self.config_version += 1
        return {
            "stateless_chat_cleared": self.stateless_chat.clear(),
            "config_version": self.config_version,
        }

    def clear_all(self) -> dict[str, int]:
        """Flush every cache tier (admin endpoint & test isolation)."""
        with self._lock:
            self.corpus_version += 1
            self.config_version += 1
        return {tier.name: tier.clear() for tier in self._tiers()}

    def stats(self) -> dict[str, Any]:
        """Aggregate per-tier and overall cache efficiency metrics."""
        tiers = {tier.name: tier.stats() for tier in self._tiers()}
        total_hits = sum(t["hits"] for t in tiers.values())
        total_misses = sum(t["misses"] for t in tiers.values())
        total_ops = total_hits + total_misses
        return {
            "corpus_version": self.corpus_version,
            "config_version": self.config_version,
            "total_hits": total_hits,
            "total_misses": total_misses,
            "overall_hit_rate_pct": round((total_hits / total_ops) * 100.0, 2) if total_ops > 0 else 0.0,
            "tiers": tiers,
        }


cache_manager = CacheManager()
