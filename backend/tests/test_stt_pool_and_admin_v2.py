"""Tests for independent Gemini STT rotation pool, enriched admin telemetry, and feedback queue."""

from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from app.admin_store import AdminTelemetryStore, estimate_cost_usd
from app.api.main import create_app
from app.config import Settings
from app.stt_pool import NEPAL_LEGAL_CUSTOM_VOCABULARY, GeminiSTTPool


def test_stt_pool_isolates_cooldowns_per_model_and_key() -> None:
    pool = GeminiSTTPool()
    settings = Settings(
        gemini_api_key="",
        gemini_api_keys="key-a,key-b",
        gemini_stt_live_models="gemini-transcribe-live-1,gemini-3.5-transcribe-live",
        gemini_stt_batch_models="gemini-transcribe-1,gemini-3.5-transcribe",
    )
    first = pool.iter_candidates(settings, ["gemini-transcribe-live-1", "gemini-3.5-transcribe-live"])
    assert first[0] == ("gemini-transcribe-live-1", "key-a")

    # Rate-limit key-a ONLY on gemini-transcribe-live-1.
    pool.mark_cooldown("gemini-transcribe-live-1", "key-a", RuntimeError("429 RESOURCE_EXHAUSTED"))

    nxt = pool.iter_candidates(settings, ["gemini-transcribe-live-1", "gemini-3.5-transcribe-live"])
    assert ("gemini-transcribe-live-1", "key-a") not in nxt
    assert ("gemini-transcribe-live-1", "key-b") in nxt
    # key-a MUST still be healthy on gemini-3.5-transcribe-live!
    assert ("gemini-3.5-transcribe-live", "key-a") in nxt

    snap = pool.status(settings)
    assert snap["total_keys"] == 2
    assert snap["models"]["gemini-transcribe-live-1"]["healthy_keys"] == 1
    assert snap["models"]["gemini-3.5-transcribe-live"]["healthy_keys"] == 2
    assert "Wakil" in NEPAL_LEGAL_CUSTOM_VOCABULARY


def test_admin_store_enriched_metrics_feedback_and_stt(tmp_path: Path) -> None:
    store = AdminTelemetryStore(tmp_path / "admin_v2.db")
    try:
        store.record_user_seen(uid="u1", email="user1@example.com", display_name="User One", is_chat=True)
        store.record_api_event(
            method="POST",
            path="/api/v1/chat/stream",
            status_code=200,
            latency_ms=850,
            user_uid="u1",
            user_email="user1@example.com",
            app_version="1.0.3+4",
            platform="android",
            language="NP",
            model_used="gemini-4-helium",
            prompt_tokens=1000,
            completion_tokens=500,
            total_tokens=1500,
            used_rag=True,
            used_nkp=True,
            used_web=False,
        )
        store.record_stt_event(user_uid="u1", model_used="gemini-transcribe-live-1", mode="smart", locale="ne-NP", latency_ms=420, used_fallback=False, ok=True)
        store.record_stt_event(user_uid="u1", model_used="android_fallback", mode="smart", locale="ne-NP", latency_ms=10, used_fallback=True, ok=False)

        up = store.record_feedback(rating="up", user_uid="u1", user_email="user1@example.com", query_excerpt="secret query")
        flag = store.record_feedback(
            rating="flag",
            user_uid="u1",
            user_email="user1@example.com",
            reason="Wrong section number",
            model_used="gemini-4-helium",
            query_excerpt="Eviction notice period?",
            response_excerpt="Under Sec 999...",
            citations=["Muluki Civil Code 2074, Sec. 404"],
        )
        assert up["rating"] == "up"
        # Thumbs-up must NOT retain prompt/response excerpts.
        assert store.list_feedback(only_open=True)[0]["id"] == flag["id"]

        metrics = store.get_metrics(admin_emails=frozenset({"admin@example.com"}))
        assert metrics["total_tokens"] == 1500
        assert metrics["total_est_cost_usd"] == estimate_cost_usd("gemini-4-helium", 1000, 500)
        assert metrics["tool_hit_rates"]["rag_pct"] == 100.0
        assert metrics["tool_hit_rates"]["nkp_pct"] == 100.0
        assert metrics["language_breakdown"]["NP"] == 1
        assert metrics["platform_breakdown"]["android"] == 1
        assert metrics["app_version_breakdown"]["1.0.3+4"] == 1
        assert metrics["feedback_totals"] == {"up": 1, "down": 0, "flagged": 1, "open_review": 1}
        assert metrics["stt_usage"] == {"total": 2, "gemini_hits": 1, "fallback_hits": 1}

        resolved = store.resolve_feedback(flag["id"], resolved=True, resolution_note="Fixed citation", actor_email="admin@example.com")
        assert resolved is not None and resolved["resolved"] is True
        assert store.list_feedback(only_open=True) == []
    finally:
        store.close()


def test_dictation_ws_and_feedback_routes_exist(tmp_path: Path) -> None:
    cfg = Settings(
        firebase_auth_required=False,
        admin_db_path=tmp_path / "app.db",
        qdrant_url="http://127.0.0.1:65530",
        qdrant_path=tmp_path / "qdrant",
        gemini_api_key="",
        gemini_api_keys="",
    )
    app = create_app(settings=cfg)
    with TestClient(app) as client:
        # Without Gemini keys, WS signals clean fallback to Android SpeechRecognizer.
        with client.websocket_connect("/api/v1/dictation/live?locale=ne-NP") as ws:
            msg = ws.receive_json()
            assert msg["type"] == "fallback"
            assert msg["reason"] == "no_healthy_stt_keys"

        fb = client.post("/api/v1/chat/feedback", json={"rating": "flag", "reason": "test flag", "query_excerpt": "q", "response_excerpt": "a"})
        assert fb.status_code == 200
        items = client.get("/api/v1/admin/feedback?only_open=true").json()["items"]
        assert len(items) == 1

        tel = client.get("/api/v1/admin/telemetry").json()
        assert "stt_pool" in tel
        assert "firebase_admin_status_note" in tel
        assert tel["metrics"]["feedback_totals"]["open_review"] == 1


def test_gemini_503_failover_and_fallback_models() -> None:
    from app.llm.providers import LLMRouter

    cfg = Settings(
        default_llm_provider="gemini",
        default_gemini_model="gemini-4-helium",
        gemini_api_key="",
        gemini_api_keys="k1,k2,k3",
    )
    router = LLMRouter(settings=cfg)
    assert router._is_gemini_key_failover_error(
        RuntimeError("503 UNAVAILABLE: This model is currently experiencing high demand.")
    )
    routes = router._candidate_routes(override=None)
    models = [r.model for r in routes]
    assert models[0] == "gemini-4-helium"
    assert "gemini-4-hydrogen" in models
    assert "gemini-3.5-flash-lite" in models
