"""End-to-end tests for real SQLite-backed Admin Console endpoints (`/api/v1/admin/*`)."""

from __future__ import annotations

from fastapi.testclient import TestClient

from app.api.main import create_app
from app.api.routes_chat import _apply_admin_config
from app.config import Settings
from app.schemas import ChatRequest, LLMOverride


def test_admin_telemetry_users_config_and_maintenance(monkeypatch, tmp_path):
    token_claims = {
        "owner": {
            "sub": "uid-owner",
            "email": "bhugol.gautam1@gmail.com",
            "name": "Bhugol Gautam",
            "email_verified": True,
        },
        "citizen": {
            "sub": "uid-citizen",
            "email": "citizen@example.com",
            "name": "Test Citizen",
            "email_verified": True,
        },
    }
    monkeypatch.setattr(
        "app.firebase_auth.verify_firebase_id_token",
        lambda token, project_id: token_claims[token],
    )
    settings = Settings(
        qdrant_path=tmp_path / "qdrant",
        bm25_path=tmp_path / "bm25.json",
        manifest_path=tmp_path / "manifest.json",
        raw_data_dir=tmp_path / "raw",
        admin_db_path=tmp_path / "admin_telemetry.db",
        embedding_provider="hashed_tfidf",
        firebase_project_id="wakil-3a91d",
        firebase_auth_required=True,
        admin_emails="bhugol.gautam1@gmail.com",
    )
    owner_hdr = {"Authorization": "Bearer owner"}
    citizen_hdr = {"Authorization": "Bearer citizen"}

    with TestClient(create_app(settings=settings)) as client:
        # Strict access gates
        assert client.get("/api/v1/admin/telemetry").status_code == 401
        assert client.get("/api/v1/admin/telemetry", headers=citizen_hdr).status_code == 403

        # Real citizen API traffic gets recorded
        assert client.get("/api/v1/models", headers=citizen_hdr).status_code == 200

        tel = client.get("/api/v1/admin/telemetry", headers=owner_hdr)
        assert tel.status_code == 200
        body = tel.json()
        assert body["metrics"]["total_requests"] >= 1
        assert body["metrics"]["daily_requests"] >= 1
        assert len(body["metrics"]["weekly_volume"]) == 7
        assert body["metrics"]["total_users"] >= 1

        # Users directory reflects observed citizen + owner
        users_resp = client.get("/api/v1/admin/users", headers=owner_hdr)
        assert users_resp.status_code == 200
        uids = {u["uid"] for u in users_resp.json()["users"]}
        assert "uid-citizen" in uids
        assert "uid-owner" in uids

        # Cannot suspend allowlisted admin
        assert (
            client.patch(
                "/api/v1/admin/users/uid-owner",
                json={"suspended": True},
                headers=owner_hdr,
            ).status_code
            == 400
        )

        # Suspend citizen -> immediately returns 403 on protected API
        susp = client.patch(
            "/api/v1/admin/users/uid-citizen",
            json={"suspended": True, "note": "abuse review"},
            headers=owner_hdr,
        )
        assert susp.status_code == 200
        assert susp.json()["suspended"] is True
        assert client.get("/api/v1/models", headers=citizen_hdr).status_code == 403

        # Reactivate citizen -> 200 again
        react = client.patch(
            "/api/v1/admin/users/uid-citizen",
            json={"suspended": False},
            headers=owner_hdr,
        )
        assert react.status_code == 200
        assert client.get("/api/v1/models", headers=citizen_hdr).status_code == 200

        # Maintenance mode blocks non-admin API routes with 503 while /health & admin stay open
        cfg = client.patch(
            "/api/v1/admin/config",
            json={"maintenance_mode": True, "strict_grounding": True, "default_max_tokens": 1024},
            headers=owner_hdr,
        )
        assert cfg.status_code == 200
        assert cfg.json()["maintenance_mode"] is True
        assert client.get("/health").status_code == 200
        assert client.get("/api/v1/models", headers=citizen_hdr).status_code == 503
        assert client.get("/api/v1/admin/config", headers=owner_hdr).status_code == 200

        # Verify strict_grounding clamps ChatRequest
        class _Req:
            app = client.app

        clamped = _apply_admin_config(
            _Req(),
            ChatRequest(query="hello", use_rag=False, llm=LLMOverride(temperature=0.9)),
        )
        assert clamped.use_rag is True
        assert clamped.llm is not None and clamped.llm.temperature == 0.2
        assert clamped.llm.max_tokens == 1024

        # Disable maintenance mode and prune logs
        assert (
            client.patch(
                "/api/v1/admin/config",
                json={"maintenance_mode": False},
                headers=owner_hdr,
            ).status_code
            == 200
        )
        prune = client.post("/api/v1/admin/logs/prune", headers=owner_hdr)
        assert prune.status_code == 200
        logs = client.get("/api/v1/admin/logs", headers=owner_hdr)
        assert logs.status_code == 200
        assert logs.json()["total"] >= 3
