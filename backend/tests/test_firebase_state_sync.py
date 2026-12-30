"""Unit and API tests for FirebaseStateSync cluster mirroring and corpus parity endpoints."""

from __future__ import annotations

import json
import time
from typing import Any

from fastapi.testclient import TestClient

from app.admin_store import AdminTelemetryStore
from app.agent_tools.cases_store import CaseTrackerStore
from app.api.main import create_app
from app.config import Settings
from app.firebase_state_sync import FirebaseStateSync, _DefaultIncrement


class _FakeSnapshot:
    def __init__(self, doc_id: str, data: dict[str, Any] | None) -> None:
        self.id = doc_id
        self.exists = data is not None
        self._data = dict(data) if data is not None else None

    def to_dict(self) -> dict[str, Any] | None:
        return dict(self._data) if self._data is not None else None


class _FakeDocRef:
    def __init__(self, root: dict[str, dict[str, Any]], path: str) -> None:
        self._root = root
        self._path = path
        self._id = path.rsplit("/", 1)[-1]

    def collection(self, name: str) -> _FakeCollectionRef:
        return _FakeCollectionRef(self._root, f"{self._path}/{name}")

    def get(self) -> _FakeSnapshot:
        return _FakeSnapshot(self._id, self._root.get(self._path))

    def set(self, data: dict[str, Any], merge: bool = False) -> None:
        target = dict(self._root.get(self._path, {})) if merge else {}
        for k, v in data.items():
            if "." in k:
                head, tail = k.split(".", 1)
                sub = dict(target.get(head, {}))
                if isinstance(v, _DefaultIncrement):
                    sub[tail] = sub.get(tail, 0) + v.value
                else:
                    sub[tail] = v
                target[head] = sub
            elif isinstance(v, _DefaultIncrement):
                target[k] = target.get(k, 0) + v.value
            else:
                target[k] = v
        self._root[self._path] = target

    def delete(self) -> None:
        self._root.pop(self._path, None)


class _FakeCollectionRef:
    def __init__(self, root: dict[str, dict[str, Any]], prefix: str) -> None:
        self._root = root
        self._prefix = prefix
        self._limit: int | None = None

    def document(self, doc_id: str) -> _FakeDocRef:
        return _FakeDocRef(self._root, f"{self._prefix}/{doc_id}")

    def limit(self, n: int) -> _FakeCollectionRef:
        clone = _FakeCollectionRef(self._root, self._prefix)
        clone._limit = n
        return clone

    def stream(self) -> list[_FakeSnapshot]:
        prefix = self._prefix + "/"
        out: list[_FakeSnapshot] = []
        for path, val in sorted(self._root.items()):
            if not path.startswith(prefix):
                continue
            rest = path[len(prefix) :]
            if "/" in rest:
                continue
            out.append(_FakeSnapshot(rest, val))
            if self._limit is not None and len(out) >= self._limit:
                break
        return out


class _FakeFirestore:
    def __init__(self) -> None:
        self.docs: dict[str, dict[str, Any]] = {}

    def collection(self, name: str) -> _FakeCollectionRef:
        return _FakeCollectionRef(self.docs, name)


def _flush(sync: FirebaseStateSync) -> None:
    sync._pool.shutdown(wait=True)


def test_firebase_state_sync_mirrors_admin_metrics_users_feedback_audit_and_cases(tmp_path):
    db = _FakeFirestore()
    sync = FirebaseStateSync(
        firestore_client=db,
        node_id="desktop-node",
        public_url="https://desktop.example.ts.net/",
        enabled=True,
        cache_ttl_seconds=60.0,
    )
    # Run background writes synchronously for deterministic assertions in unit tests.
    sync._submit = lambda fn, *a, **kw: sync._run_safe(fn, *a, **kw)  # type: ignore[method-assign]
    store = AdminTelemetryStore(tmp_path / "admin.db", state_sync=sync)
    cases = CaseTrackerStore(tmp_path / "cases.db", state_sync=sync)

    try:
        # Config push + pull across nodes
        store.update_config({"strict_grounding": True, "default_max_tokens": 1024}, actor_email="owner@test.np")
        db.docs["server_state/config"]["maintenance_mode"] = True
        sync._config_cache = None
        pulled = store.get_config()
        assert pulled["strict_grounding"] is True
        assert pulled["maintenance_mode"] is True

        # User observation + moderation sync
        store.record_user_seen(uid="u1", email="u1@example.com", display_name="User One", email_verified=True, is_chat=True)
        store.update_user_moderation(uid="u1", admin_emails=frozenset(), actor_email="owner@test.np", suspended=True, note="check")

        # API + STT events
        store.record_api_event(
            method="POST",
            path="/api/v1/chat",
            status_code=200,
            latency_ms=420,
            user_uid="u1",
            user_email="u1@example.com",
            app_version="1.0.7",
            platform="android",
            language="NP",
            model_used="gemini-3-flash-preview",
            prompt_tokens=100,
            completion_tokens=50,
            total_tokens=150,
            used_rag=True,
        )
        store.record_stt_event(user_uid="u1", model_used="gemini-transcribe-1", mode="upload", locale="ne-NP", latency_ms=250, used_fallback=False, ok=True)

        # Feedback: `up` excludes excerpts, `flag` keeps excerpts
        store.record_feedback(
            rating="up",
            user_uid="u1",
            user_email="u1@example.com",
            query_excerpt="secret up query",
            response_excerpt="secret up resp",
        )
        fb = store.record_feedback(
            rating="flag",
            user_uid="u1",
            user_email="u1@example.com",
            reason="wrong section",
            query_excerpt="murder penalty?",
            response_excerpt="Section 177...",
            citations=["Muluki Criminal Code 2074, Sec. 177"],
        )
        store.resolve_feedback(fb["id"], resolved=True, resolution_note="verified", actor_email="owner@test.np")

        # Case CRUD sync
        created = cases.add_case("u1", title="State vs Ram", case_no="081-CR-001", next_date="2027-02-01")
        cases.log_outcome("u1", created["id"], outcome="adjourned", new_next_date="2027-02-15")
        cases.update_status("u1", created["id"], "pending")
        _flush(sync)

        # Verify Firestore documents
        assert db.docs["server_state/users/items/u1"]["suspended"] is True
        assert db.docs["server_state/users/items/u1"]["note"] == "check"
        assert db.docs["server_state/users/items/u1"]["total_tokens"] == 150

        metric_keys = [k for k in db.docs if k.startswith("server_state/daily_metrics/items/")]
        assert len(metric_keys) == 1
        m_doc = db.docs[metric_keys[0]]
        assert m_doc["total_requests"] == 1
        assert m_doc["total_chats"] == 1
        assert m_doc["rag_chats"] == 1
        assert m_doc["stt_gemini_hits"] == 1
        assert m_doc["nodes"]["desktop-node"] == 1

        fb_up = db.docs["server_state/feedback/items/desktop-node_1"]
        assert fb_up["query_excerpt"] == ""
        assert fb_up["response_excerpt"] == ""
        fb_flag = db.docs[f"server_state/feedback/items/desktop-node_{fb['id']}"]
        assert fb_flag["query_excerpt"] == "murder penalty?"
        assert fb_flag["resolved"] is True
        assert fb_flag["resolution_note"] == "verified"

        audit_keys = [k for k in db.docs if k.startswith("server_state/audit_events/items/")]
        assert len(audit_keys) >= 2

        case_doc = db.docs[f"server_state/cases/u1/{created['id']}"]
        assert case_doc["status"] == "pending"
        assert case_doc["next_date"] == "2027-02-15"

        # Remote-only user appears in merged list_users()
        db.docs["server_state/users/items/u-remote"] = {
            "uid": "u-remote",
            "email": "remote@example.com",
            "display_name": "Remote User",
            "request_count": 7,
            "chat_count": 3,
            "last_node_id": "homelab-node",
        }
        merged_users = store.list_users(admin_emails=frozenset())
        by_uid = {u["uid"]: u for u in merged_users}
        assert "u-remote" in by_uid
        assert by_uid["u-remote"]["last_node_id"] == "homelab-node"

        # Merged daily metrics show node_breakdown and cluster_synced=True
        metrics = store.get_metrics(admin_emails=frozenset())
        assert metrics["cluster_synced"] is True
        assert metrics["node_breakdown"]["desktop-node"] == 1

        # Delete case mirrors deletion
        sync2 = FirebaseStateSync(firestore_client=db, node_id="desktop-node", enabled=True)
        sync2._submit = lambda fn, *a, **kw: sync2._run_safe(fn, *a, **kw)  # type: ignore[method-assign]
        cases.attach_state_sync(sync2)
        cases.delete_case("u1", created["id"])
        assert f"server_state/cases/u1/{created['id']}" not in db.docs

        # Public registry sync publishes only fresh HTTPS nodes
        sync3 = FirebaseStateSync(
            firestore_client=db,
            node_id="desktop-node",
            public_url="https://desktop.example.ts.net",
            enabled=True,
        )
        sync3._submit = lambda fn, *a, **kw: sync3._run_safe(fn, *a, **kw)  # type: ignore[method-assign]
        sync3.push_node_heartbeat({"corpus_version": "abc123def456"})
        db.docs["server_state/nodes/items/stale-node"] = {
            "node_id": "stale-node",
            "public_url": "https://stale.example.ts.net",
            "last_heartbeat_at": "2020-01-01T00:00:00+00:00",
        }
        db.docs["server_state/nodes/items/http-node"] = {
            "node_id": "http-node",
            "public_url": "http://insecure.example.com",
            "last_heartbeat_at": "2099-01-01T00:00:00+00:00",
        }
        reg = sync3.sync_public_registry(max_age_minutes=10)
        assert reg["synced"] is True
        assert reg["urls"] == ["https://desktop.example.ts.net"]
        assert db.docs["app_config/backend_nodes"]["urls"] == ["https://desktop.example.ts.net"]
        # Activeness poll published immediately and offline poll disables node synchronously
        pub_node = db.docs["app_config/backend_nodes"]["nodes"]["desktop-node"]
        assert pub_node["active"] is True
        assert pub_node["status"] == "ok"
        assert pub_node["last_poll_at"]
        sync3.mark_node_offline(reason="test_shutdown")
        off_node = db.docs["app_config/backend_nodes"]["nodes"]["desktop-node"]
        assert off_node["active"] is False
        assert off_node["status"] == "offline"
        assert db.docs["server_state/nodes/items/desktop-node"]["active"] is False
    finally:
        store.close()
        cases.close()


def test_health_corpus_version_and_admin_nodes_endpoint(monkeypatch, tmp_path):
    manifest = tmp_path / "manifest.json"
    manifest.write_text(
        json.dumps(
            {
                "documents": {
                    "doc-1": {"doc_id": "doc-1", "sha256": "deadbeef", "chunks_count": 42}
                }
            }
        ),
        encoding="utf-8",
    )
    monkeypatch.setattr(
        "app.firebase_auth.verify_firebase_id_token",
        lambda token, project_id: {
            "sub": "uid-owner",
            "email": "bhugol.gautam1@gmail.com",
            "email_verified": True,
        },
    )
    settings = Settings(
        qdrant_path=tmp_path / "qdrant",
        bm25_path=tmp_path / "bm25.json",
        manifest_path=manifest,
        raw_data_dir=tmp_path / "raw",
        admin_db_path=tmp_path / "admin.db",
        embedding_provider="hashed_tfidf",
        firebase_project_id="wakil-3a91d",
        firebase_auth_required=True,
        admin_emails="bhugol.gautam1@gmail.com",
        node_id="test-node-1",
    )
    hdr = {"Authorization": "Bearer owner"}
    with TestClient(create_app(settings=settings)) as client:
        h = client.get("/health")
        assert h.status_code == 200
        h_data = h.json()
        assert h_data["node_id"] == "test-node-1"
        assert len(h_data["corpus_version"]) == 12

        nodes_resp = client.get("/api/v1/admin/nodes", headers=hdr)
        assert nodes_resp.status_code == 200
        n_data = nodes_resp.json()
        assert n_data["node_id"] == "test-node-1"
        assert n_data["local_corpus_version"] == h_data["corpus_version"]
        assert n_data["firebase_state_sync_enabled"] is False
        assert n_data["corpus_drift"] is False

        # Sync-registry returns 503 cleanly when Admin SDK isn't mounted
        sync_resp = client.post("/api/v1/admin/nodes/sync-registry", headers=hdr)
        assert sync_resp.status_code == 503

        # Verify telemetry surfaces cluster sync fields
        tel = client.get("/api/v1/admin/telemetry", headers=hdr)
        assert tel.status_code == 200
        t_data = tel.json()
        assert t_data["node_id"] == "test-node-1"
        assert t_data["corpus_version"] == h_data["corpus_version"]
        assert t_data["firebase_state_sync_enabled"] is False
        assert "Local SQLite only" in t_data["firebase_state_sync_note"]

        # Changing manifest changes corpus_version after cache invalidation
        old_ver = h_data["corpus_version"]
        time.sleep(0.01)
        manifest.write_text(
            json.dumps(
                {
                    "documents": {
                        "doc-1": {"doc_id": "doc-1", "sha256": "deadbeef", "chunks_count": 42},
                        "doc-2": {"doc_id": "doc-2", "sha256": "cafebabe", "chunks_count": 10},
                    }
                }
            ),
            encoding="utf-8",
        )
        h2 = client.get("/health").json()
        assert h2["corpus_version"] != old_ver


def test_corpus_version_matches_cuda_and_gguf_embedding_names(tmp_path):
    from types import SimpleNamespace
    from app.pipeline import WakilRAGPipeline

    manifest = tmp_path / "manifest.json"
    manifest.write_text(
        json.dumps({"documents": {"d1": {"doc_id": "d1", "sha256": "abc", "chunks_count": 5}}}),
        encoding="utf-8",
    )
    stub = SimpleNamespace(
        settings=SimpleNamespace(manifest_path=manifest, embedding_model="Qwen/Qwen3-Embedding-0.6B", embedding_dim=1024),
        _corpus_version_cache=None,
        _canonical_embedding_model=WakilRAGPipeline._canonical_embedding_model,
    )
    cuda_ver = WakilRAGPipeline.compute_corpus_version(
        stub,  # type: ignore[arg-type]
        qdrant_points=53775,
        bm25_docs=53775,
        embedding_model="Qwen/Qwen3-Embedding-0.6B",
        embedding_dim=1024,
    )
    gguf_ver = WakilRAGPipeline.compute_corpus_version(
        stub,  # type: ignore[arg-type]
        qdrant_points=53775,
        bm25_docs=53775,
        embedding_model="Qwen3-Embedding-0.6B-GGUF",
        embedding_dim=1024,
    )
    q8_ver = WakilRAGPipeline.compute_corpus_version(
        stub,  # type: ignore[arg-type]
        qdrant_points=53775,
        bm25_docs=53775,
        embedding_model="Qwen3-Embedding-0.6B-Q8_0.gguf",
        embedding_dim=1024,
    )
    other_ver = WakilRAGPipeline.compute_corpus_version(
        stub,  # type: ignore[arg-type]
        qdrant_points=53775,
        bm25_docs=53775,
        embedding_model="text-embedding-3-small",
        embedding_dim=1024,
    )
    assert cuda_ver == gguf_ver == q8_ver
    assert other_ver != cuda_ver
