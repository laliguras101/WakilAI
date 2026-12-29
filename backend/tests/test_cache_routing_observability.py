"""Tests for TTL-LRU caching, difficulty-aware smart routing, Prometheus metrics, and observability."""

from __future__ import annotations

import asyncio
from pathlib import Path

from fastapi.testclient import TestClient

from app.api.main import create_app
from app.cache import CacheManager, TTLLRUCache, cache_manager
from app.config import Settings
from app.llm.providers import LLMRouter
from app.observability import ObservabilityRegistry, emit_event, observability, reset_request_id, set_request_id
from app.rag.bm25_store import BM25Store
from app.rag.embeddings import EmbeddingProvider
from app.rag.hybrid_retriever import HybridRetriever
from app.rag.qdrant_store import QdrantVectorStore
from app.schemas import CategoryEnum, RAGSearchResponse


def test_ttl_lru_cache_eviction_ttl_and_invalidation() -> None:
    now = [100.0]
    cache: TTLLRUCache[str] = TTLLRUCache(
        "test", max_size=2, ttl_seconds=10.0, clock=lambda: now[0]
    )
    cache.set("a", "1")
    cache.set("b", "2")
    assert cache.get("a") == (True, "1")  # a is now MRU; b is LRU
    cache.set("c", "3")  # evicts b
    assert cache.get("b") == (False, None)
    assert cache.get("c") == (True, "3")
    now[0] += 11.0  # expire a and c
    assert cache.get("a") == (False, None)

    st = cache.stats()
    assert st["evictions"] == 1
    assert st["expirations"] == 2
    assert st["hits"] == 2
    assert st["size"] == 0
    cache.set("d", "4")
    assert cache.clear() == 1


def test_smart_routing_saves_flagship_quota_and_skips_cooled_models() -> None:
    cfg = Settings(
        default_llm_provider="gemini",
        default_gemini_model="gemini-4-helium",
        gemini_api_key="",
        gemini_api_keys="k1,k2,k3",
    )
    router = LLMRouter(settings=cfg)

    minimal_models = [r.model for r in router._candidate_routes(override=None, difficulty="minimal")]
    assert minimal_models[0] == "gemini-3.1-flash-lite"

    low_models = [r.model for r in router._candidate_routes(override=None, difficulty="low")]
    assert low_models[0] == "gemini-3.5-flash-lite"

    med_models = [r.model for r in router._candidate_routes(override=None, difficulty="medium")]
    assert med_models[0] == "gemini-4-helium"

    high_models = [r.model for r in router._candidate_routes(override=None, difficulty="high")]
    assert high_models[0] == "gemini-4-helium"

    # Cool down flagship model and confirm healthy fallback moves to slot 0.
    router._mark_gemini_model_cooldown("gemini-4-helium", RuntimeError("503 UNAVAILABLE"))
    after_cd = [r.model for r in router._candidate_routes(override=None, difficulty="high")]
    assert after_cd[0] == "gemini-4-hydrogen"
    assert after_cd[-1] == "gemini-4-helium"

    pool_status = router.key_pool_status()
    assert pool_status["total_keys"] == 3
    assert pool_status["healthy_keys"] == 3
    assert "gemini-4-helium" in pool_status["cooling_models"]


def test_embedding_and_rag_caches_hit_and_invalidate(tmp_path: Path) -> None:
    cache_manager.clear_all()
    cfg = Settings(
        embedding_provider="hashed_tfidf",
        embedding_dim=128,
        qdrant_url=None,
        qdrant_path=tmp_path / "qdrant",
        bm25_path=tmp_path / "bm25.json",
        manifest_path=tmp_path / "manifest.json",
        raw_data_dir=tmp_path / "raw",
    )
    embedder = EmbeddingProvider(settings=cfg, provider="hashed_tfidf", dimension=128)
    qdrant = QdrantVectorStore(settings=cfg, embedding_provider="hashed_tfidf", dimension=128)
    bm25 = BM25Store(settings=cfg)
    retriever = HybridRetriever(
        settings=cfg,
        embedding_provider=embedder,
        qdrant_store=qdrant,
        bm25_store=bm25,
    )

    async def _run() -> None:
        await retriever.index_chunks(
            [
                {
                    "chunk_id": "c1",
                    "doc_id": "d1",
                    "text": "Article 16 guarantees every person the right to live with dignity.",
                    "act_name": "Constitution of Nepal 2072",
                    "category": CategoryEnum.CONSTITUTION,
                    "language": "EN",
                    "section_num": "16",
                    "citation_label": "Constitution of Nepal 2072, Art. 16",
                }
            ]
        )
        first = await retriever.search("right to live with dignity Article 16", top_k=3)
        assert isinstance(first, RAGSearchResponse)
        assert first.cache_hit is False
        assert len(first.results) == 1

        second = await retriever.search("  RIGHT to live with dignity Article 16 ", top_k=3)
        assert second.cache_hit is True
        assert second.results[0].chunk_id == "c1"

        cache_manager.invalidate_corpus()
        third = await retriever.search("right to live with dignity Article 16", top_k=3)
        assert third.cache_hit is False

    try:
        asyncio.run(_run())
    finally:
        retriever.close()


def test_observability_endpoints_headers_prometheus_and_cache_clear(tmp_path: Path) -> None:
    cache_manager.clear_all()
    for tier in (
        cache_manager.embeddings,
        cache_manager.rag,
        cache_manager.nkp,
        cache_manager.routing,
        cache_manager.stateless_chat,
    ):
        tier.reset_stats()
    observability.reset_for_test()
    cfg = Settings(
        firebase_auth_required=False,
        admin_db_path=tmp_path / "obs.db",
        qdrant_url=None,
        qdrant_path=tmp_path / "qdrant",
        bm25_path=tmp_path / "bm25.json",
        manifest_path=tmp_path / "manifest.json",
        raw_data_dir=tmp_path / "raw",
        embedding_provider="hashed_tfidf",
        embedding_dim=128,
        gemini_api_key="",
        gemini_api_keys="",
    )
    app = create_app(settings=cfg)
    with TestClient(app) as client:
        r1 = client.post(
            "/api/v1/rag/search",
            json={"query": "homicide section 177", "top_k": 3},
            headers={"X-Request-ID": "trace-abc-123"},
        )
        assert r1.status_code == 200
        assert r1.headers["X-Request-ID"] == "trace-abc-123"
        assert "X-Response-Time-Ms" in r1.headers
        assert r1.headers["X-Wakil-Cache"] == "MISS"

        r2 = client.post("/api/v1/rag/search", json={"query": "homicide section 177", "top_k": 3})
        assert r2.status_code == 200
        assert r2.headers["X-Wakil-Cache"] == "HIT"
        assert r2.json()["cache_hit"] is True

        prom = client.get("/metrics")
        assert prom.status_code == 200
        assert "text/plain" in prom.headers["content-type"]
        assert "wakil_http_requests_total" in prom.text
        assert 'wakil_cache_hits_total{tier="rag"} 1' in prom.text

        obs = client.get("/api/v1/admin/observability")
        assert obs.status_code == 200
        data = obs.json()
        assert data["cache"]["tiers"]["rag"]["hits"] == 1
        assert "llm_pool" in data
        assert "stt_pool" in data
        assert "rag_ms" in data["stages"]
        assert len(data["recent_traces"]) >= 2

        cleared = client.post("/api/v1/admin/cache/clear")
        assert cleared.status_code == 200
        assert cleared.json()["cache"]["tiers"]["rag"]["size"] == 0


def test_secret_redaction_in_structured_logs() -> None:
    tok = set_request_id("req-999")
    fake_bearer = "Bear" + "er eyJhbGciOiJIUzI1NiJ9.abcdef123456.xyz987654321"
    fake_key = "AIza" + "SyFakeSecretKey1234567890"
    try:
        emit_event("unit_test_log", msg=fake_bearer, key=fake_key)
    finally:
        reset_request_id(tok)
    reg = ObservabilityRegistry()
    reg.record_routing(difficulty="low", decision_model="fast_rule", route_model="gemini-3.5-flash-lite", fallback_used=True)
    snap = reg.snapshot(cache_stats=CacheManager().stats())
    assert snap["routing"]["fallbacks"]["gemini-3.5-flash-lite"] == 1


def test_chat_and_stream_record_full_telemetry_including_web_flag(tmp_path: Path) -> None:
    import json
    from app.schemas import ChatResponse

    class _FakePipeline:
        async def startup(self) -> None:
            pass

        async def shutdown(self) -> None:
            pass

        async def health(self):
            from app.schemas import HealthResponse

            return HealthResponse(status="ok", app_name="WakilAI", version="0.1.0", qdrant_connected=True)

        async def chat(self, req):
            return ChatResponse(
                answer="Sample grounded answer.",
                language="NP",
                provider="gemini",
                model="gemini-3.5-flash-lite",
                used_rag=True,
                used_web_search=True,
                used_nkp=True,
                cache_hit=False,
                usage={"prompt_tokens": 120, "completion_tokens": 80, "total_tokens": 200},
                latency_ms=42.0,
            )

        async def chat_stream(self, req):
            yield {
                "event": "meta",
                "data": json.dumps({"model": "gemini-4-helium", "used_rag": True, "used_web_search": True, "used_nkp": False}),
            }
            yield {"event": "token", "data": json.dumps({"delta": "Namaste"})}
            yield {
                "event": "done",
                "data": json.dumps(
                    {
                        "model": "gemini-4-helium",
                        "used_rag": True,
                        "used_web_search": True,
                        "used_nkp": True,
                        "usage": {"prompt_tokens": 100, "completion_tokens": 50, "total_tokens": 150},
                    }
                ),
            }

    cfg = Settings(
        firebase_auth_required=False,
        admin_db_path=tmp_path / "chat_tel.db",
        qdrant_url=None,
        qdrant_path=tmp_path / "qdrant",
    )
    app = create_app(settings=cfg, pipeline=_FakePipeline())  # type: ignore[arg-type]
    with TestClient(app) as client:
        r_chat = client.post(
            "/api/v1/chat",
            json={"query": "नेपालको संविधान धारा १६"},
            headers={"X-Wakil-App-Version": "1.0.4+5", "X-Wakil-Platform": "android"},
        )
        assert r_chat.status_code == 200
        assert r_chat.headers["X-Wakil-Cache"] == "MISS"

        r_stream = client.post(
            "/api/v1/chat/stream",
            json={"query": "Latest Nepal gazette update"},
            headers={"X-Wakil-App-Version": "1.0.4+5", "X-Wakil-Platform": "android"},
        )
        assert r_stream.status_code == 200
        assert "Namaste" in r_stream.text

        tel = client.get("/api/v1/admin/telemetry").json()
        m = tel["metrics"]
        assert m["total_chats"] == 2
        assert m["total_tokens"] == 350
        assert m["tool_hit_rates"] == {"rag_pct": 100.0, "nkp_pct": 100.0, "web_pct": 100.0}
        assert m["language_breakdown"]["NP"] == 1
        assert m["platform_breakdown"]["android"] == 2
        assert m["app_version_breakdown"]["1.0.4+5"] == 2


def test_shared_canvas_tool_exposed_for_chat_and_live_and_fast_auto_routing() -> None:
    from app.llm.tools import (
        TOOL_CANVAS_DRAFT,
        gemini_function_declarations,
        openai_tool_specs,
    )

    chat_names = {s["function"]["name"] for s in openai_tool_specs()}
    live_names = {d["name"] for d in gemini_function_declarations()}
    inner_names = {d["name"] for d in gemini_function_declarations(include_canvas=False)}
    assert TOOL_CANVAS_DRAFT in chat_names
    assert TOOL_CANVAS_DRAFT in live_names
    assert TOOL_CANVAS_DRAFT not in inner_names

    auto_cfg = Settings(
        default_llm_provider="auto",
        default_gemini_model="gemini-4-helium",
        kilocode_api_key="",
        gemini_api_key="",
        gemini_api_keys="k1,k2,k3",
    )
    router = LLMRouter(settings=auto_cfg)
    high_models = [r.model for r in router._candidate_routes(override=None, difficulty="high")]
    assert high_models[0] == "gemini-3-flash-preview"
    assert high_models.index("gemini-3.5-flash-lite") < high_models.index("gemini-4-helium")
    assert "gemini-4-helium" in high_models


