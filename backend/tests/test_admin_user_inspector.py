"""Tests for admin 360° user inspection endpoints (`/api/v1/admin/users/{uid}/detail` & `/chats/{chat_id}`)."""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any

from fastapi.testclient import TestClient

from app.agent_tools import CaseTrackerStore
from app.api.main import create_app
from app.config import Settings
from app.firebase_admin_sync import FirebaseAdminDirectory
from app.memory.store import HermesMemoryStore
from app.nkp.store import NKPStore
from app.pipeline import WakilRAGPipeline
from app.templates.store import TemplateStore


class _FakeDocRef:
    def __init__(self, path: str, data_store: dict[str, Any]) -> None:
        self.path = path
        self._store = data_store

    def collection(self, name: str) -> "_FakeCollection":
        return _FakeCollection(f"{self.path}/{name}", self._store)

    def document(self, doc_id: str) -> "_FakeDocRef":
        return _FakeDocRef(f"{self.path}/{doc_id}", self._store)

    def get(self) -> "_FakeSnapshot":
        data = self._store.get("docs", {}).get(self.path)
        return _FakeSnapshot(self.path.rsplit("/", 1)[-1], data, self)


class _FakeSnapshot:
    def __init__(self, doc_id: str, data: dict[str, Any] | None, ref: _FakeDocRef) -> None:
        self.id = doc_id
        self._data = data
        self.exists = data is not None
        self.reference = ref

    def to_dict(self) -> dict[str, Any]:
        return dict(self._data or {})


class _FakeQuery:
    def __init__(
        self,
        col_path: str,
        store: dict[str, Any],
        *,
        order_field: str | None = None,
        descending: bool = False,
        max_items: int | None = None,
    ) -> None:
        self._col_path = col_path
        self._store = store
        self._order_field = order_field
        self._descending = descending
        self._max_items = max_items

    def order_by(self, field: str, direction: str = "ASCENDING") -> "_FakeQuery":
        return _FakeQuery(
            self._col_path,
            self._store,
            order_field=field,
            descending=(str(direction).upper() == "DESCENDING"),
            max_items=self._max_items,
        )

    def limit(self, n: int) -> "_FakeQuery":
        return _FakeQuery(
            self._col_path,
            self._store,
            order_field=self._order_field,
            descending=self._descending,
            max_items=n,
        )

    def stream(self) -> list[_FakeSnapshot]:
        prefix = f"{self._col_path}/"
        snaps: list[_FakeSnapshot] = []
        for path, data in self._store.get("docs", {}).items():
            if not path.startswith(prefix):
                continue
            rest = path[len(prefix):]
            if "/" in rest:
                continue
            snaps.append(_FakeSnapshot(rest, data, _FakeDocRef(path, self._store)))
        if self._order_field:
            snaps.sort(
                key=lambda s: str((s.to_dict().get(self._order_field) or "")),
                reverse=self._descending,
            )
        if self._max_items is not None:
            snaps = snaps[: self._max_items]
        return snaps


class _FakeCollection(_FakeQuery):
    def __init__(self, col_path: str, store: dict[str, Any]) -> None:
        super().__init__(col_path, store)

    def document(self, doc_id: str) -> _FakeDocRef:
        return _FakeDocRef(f"{self._col_path}/{doc_id}", self._store)


class _FakeFirestoreClient:
    def __init__(self, docs: dict[str, dict[str, Any]]) -> None:
        self._store = {"docs": docs}

    def collection(self, name: str) -> _FakeCollection:
        return _FakeCollection(name, self._store)


class _FakeFirebaseAdminDir:
    def __init__(self, fs_client: _FakeFirestoreClient | None, auth_users: dict[str, dict[str, Any]] | None = None):
        self.is_configured = fs_client is not None
        self.status_note = "Fake Firebase Admin SDK"
        self._fs_client = fs_client
        self._auth_users = auth_users or {}

    def get_firestore_client(self) -> _FakeFirestoreClient | None:
        return self._fs_client

    def get_auth_user(self, uid: str) -> dict[str, Any] | None:
        return self._auth_users.get(uid)

    def list_auth_users(self, max_users: int = 500) -> list[dict[str, Any]]:
        return list(self._auth_users.values())[:max_users]


def test_get_auth_user_graceful_when_unconfigured() -> None:
    fb_dir = FirebaseAdminDirectory(service_account_path="", project_id="wakil-test")
    assert fb_dir.is_configured is False
    assert fb_dir.get_auth_user("uid-123") is None


def test_get_auth_user_returns_expected_fields() -> None:
    fb_dir = FirebaseAdminDirectory(service_account_path="", project_id="wakil-test")

    class _Provider:
        provider_id = "google.com"

    class _Meta:
        creation_timestamp = 1700000000000
        last_sign_in_timestamp = 1700001000000
        last_refresh_timestamp = 1700002000000

    class _User:
        uid = "uid-42"
        email = "Advocate@Example.COM "
        display_name = "Sita Sharma"
        email_verified = True
        disabled = False
        phone_number = "+9779800000000"
        photo_url = "https://example.com/photo.png"
        provider_data = [_Provider()]
        custom_claims = {"tier": "pro"}
        user_metadata = _Meta()
        tokens_valid_after_timestamp = 1700000500000

    class _FakeAuth:
        def get_user(self, uid: str, app: Any = None) -> _User:
            assert uid == "uid-42"
            return _User()

    fb_dir._auth = _FakeAuth()
    fb_dir._available = True
    fb_dir._app = object()

    record = fb_dir.get_auth_user("uid-42")
    assert record == {
        "uid": "uid-42",
        "email": "advocate@example.com",
        "display_name": "Sita Sharma",
        "email_verified": True,
        "disabled": False,
        "phone_number": "+9779800000000",
        "photo_url": "https://example.com/photo.png",
        "providers": ["google.com"],
        "custom_claims": {"tier": "pro"},
        "creation_ms": 1700000000000,
        "last_sign_in_ms": 1700001000000,
        "last_refresh_ms": 1700002000000,
        "tokens_valid_after_ms": 1700000500000,
    }


def test_admin_user_detail_and_chat_endpoints(monkeypatch, tmp_path) -> None:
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
    isolated_pipeline = WakilRAGPipeline(
        settings=settings,
        memory_store=HermesMemoryStore(db_path=tmp_path / "user_memory.db"),
        case_store=CaseTrackerStore(db_path=tmp_path / "user_cases.db"),
        nkp_store=NKPStore(db_path=tmp_path / "nkp_cache.db"),
        template_store=TemplateStore(
            db_path=tmp_path / "templates.db",
            files_dir=tmp_path / "templates_files",
        ),
    )
    owner_hdr = {"Authorization": "Bearer owner"}
    citizen_hdr = {"Authorization": "Bearer citizen"}

    t1 = datetime(2026, 12, 20, 10, 0, tzinfo=timezone.utc)
    t2 = datetime(2026, 12, 21, 11, 30, tzinfo=timezone.utc)
    ref_doc = _FakeDocRef("refs/statutes/muluki_civil_402", {"docs": {}})

    fake_docs: dict[str, dict[str, Any]] = {
        "users/uid-citizen/chats/chat_1": {
            "title": "Tenant Deposit Dispute",
            "lastMessage": "Notice period is 35 days.",
            "pinned": True,
            "language": "EN",
            "createdAt": t1,
            "updatedAt": t2,
        },
        "users/uid-citizen/chats/chat_1/messages/msg_1": {
            "userId": "uid-citizen",
            "chatId": "chat_1",
            "sender": "USER",
            "content": "My landlord kept my security deposit in Lalitpur.",
            "citations": [],
            "hasCanvasDoc": False,
            "canvasDocId": "",
            "flagged": False,
            "createdAt": t1,
            "clientDevice": "android",
            "api_key": "SHOULD_BE_REDACTED",
        },
        "users/uid-citizen/chats/chat_1/messages/msg_2": {
            "userId": "uid-citizen",
            "chatId": "chat_1",
            "sender": "ASSISTANT",
            "content": "Under Muluki Civil Code 2074, review the lease terms.",
            "citations": ["Muluki Civil Code 2074 s.390"],
            "citationDetails": [{"label": "s.390", "text": "Rent agreement terms"}],
            "nkpPrecedents": [{"nirnaya_no": "10452", "title": "Lease Dispute"}],
            "toolSteps": ["search_nepal_law"],
            "takeaways": [{"num": 1, "text": "Keep written receipts"}],
            "thinking": "Checked Muluki Civil Code chapter on house rent.",
            "usedRag": True,
            "usedNkp": True,
            "hasCanvasDoc": True,
            "canvasDocId": "doc_1",
            "feedback": "down",
            "flagged": True,
            "createdAt": t2,
            "extraTimestamp": t2,
            "statuteRef": ref_doc,
            "rawBlob": b"abc123",
            "traceId": "trace-xyz",
        },
        "users/uid-citizen/canvas_docs/doc_1": {
            "title": "Demand Notice Draft",
            "docType": "notice",
            "language": "EN",
            "summary": "Formal notice demanding security deposit refund.",
            "citations": ["Muluki Civil Code 2074 s.390"],
            "chatId": "chat_1",
            "updatedAt": t2,
            "contentMarkdown": "# Demand Notice\nPlease refund NPR 50,000 within 15 days.",
        },
    }
    fake_auth = {
        "uid-citizen": {
            "uid": "uid-citizen",
            "email": "citizen@example.com",
            "display_name": "Test Citizen",
            "email_verified": True,
            "disabled": False,
            "phone_number": "+9779811111111",
            "photo_url": "https://example.com/avatar.png",
            "providers": ["google.com"],
            "custom_claims": {"role": "citizen", "api_key": "SECRET_CLAIM"},
            "creation_ms": 1700000000000,
            "last_sign_in_ms": 1700005000000,
            "last_refresh_ms": 1700006000000,
            "tokens_valid_after_ms": 1700000100000,
        }
    }

    try:
        with TestClient(create_app(settings=settings, pipeline=isolated_pipeline)) as client:
            # Unauthenticated & non-admin access denied
            assert client.get("/api/v1/admin/users/uid-citizen/detail").status_code == 401
            assert client.get("/api/v1/admin/users/uid-citizen/detail", headers=citizen_hdr).status_code == 403
            assert client.get("/api/v1/admin/users/uid-citizen/chats/chat_1").status_code == 401
            assert (
                client.get("/api/v1/admin/users/uid-citizen/chats/chat_1", headers=citizen_hdr).status_code == 403
            )

            # Attach fake Firestore & Auth directory
            client.app.state.firebase_admin_dir = _FakeFirebaseAdminDir(
                _FakeFirestoreClient(fake_docs),
                fake_auth,
            )

            # Seed SQLite telemetry, STT, feedback
            admin_store = client.app.state.admin_store
            admin_store.record_user_seen(
                uid="uid-citizen",
                email="citizen@example.com",
                display_name="Test Citizen",
                email_verified=True,
                is_chat=True,
            )
            admin_store.record_api_event(
                method="POST",
                path="/api/v1/chat",
                status_code=200,
                latency_ms=420,
                user_uid="uid-citizen",
                user_email="citizen@example.com",
                app_version="2.4.0",
                platform="android",
                language="EN",
                model_used="gemini-2.5-flash",
                prompt_tokens=120,
                completion_tokens=200,
                total_tokens=320,
                used_rag=True,
                used_nkp=True,
            )
            admin_store.record_api_event(
                method="POST",
                path="/api/v1/chat",
                status_code=500,
                latency_ms=980,
                user_uid="uid-citizen",
                user_email="citizen@example.com",
                app_version="2.4.0",
                platform="android",
                language="NP",
                model_used="gemini-2.5-pro",
                error_code="HTTP_500",
            )
            admin_store.record_stt_event(
                user_uid="uid-citizen",
                model_used="gemini-2.5-flash",
                mode="dictate",
                locale="ne-NP",
                latency_ms=310,
                used_fallback=False,
                ok=True,
            )
            admin_store.record_stt_event(
                user_uid="uid-citizen",
                model_used="device-stt",
                mode="dictate",
                locale="en-US",
                latency_ms=150,
                used_fallback=True,
                ok=True,
            )
            admin_store.record_feedback(
                rating="flag",
                user_uid="uid-citizen",
                user_email="citizen@example.com",
                chat_id="chat_1",
                message_id="msg_2",
                reason="Citation mismatch",
                model_used="gemini-2.5-flash",
                query_excerpt="My landlord kept my security deposit.",
                response_excerpt="Check section 390.",
                citations=["Muluki Civil Code 2074 s.390"],
            )
            admin_store.record_feedback(
                rating="up",
                user_uid="uid-citizen",
                user_email="citizen@example.com",
                chat_id="chat_1",
                message_id="msg_4",
                model_used="gemini-2.5-flash",
            )

            # Seed memory snapshot + recent turns + case + event
            pipeline = client.app.state.pipeline
            pipeline.memory_store.add_entry("uid-citizen", "user", "My name is Hari and I live in Lalitpur.", source="manual")
            pipeline.memory_store.add_entry("uid-citizen", "memory", "Has hearing on 2027-01-15 at Patan High Court.", source="auto")
            pipeline.memory_store.index_turn("uid-citizen", "chat_1", "user", "My landlord kept my security deposit in Lalitpur.")
            pipeline.memory_store.index_turn("uid-citizen", "chat_1", "assistant", "Review the lease agreement and deposit receipt.")
            created_case = pipeline.case_store.add_case(
                "uid-citizen",
                title="Hari vs Landlord",
                case_no="082-CI-101",
                court="Lalitpur District Court",
                next_date="2027-01-15",
                date_kind="peshi",
            )
            pipeline.case_store.log_outcome(
                "uid-citizen",
                created_case["id"],
                outcome="Adjourned for mediation",
                new_next_date="2027-02-01",
            )
            pipeline.case_store.update_status("uid-citizen", created_case["id"], "closed")

            # Full 360 detail check
            resp = client.get("/api/v1/admin/users/uid-citizen/detail", headers=owner_hdr)
            assert resp.status_code == 200
            body = resp.json()

            assert body["uid"] == "uid-citizen"
            assert body["firestore_connected"] is True

            # Profile & auth record
            assert body["profile"]["email"] == "citizen@example.com"
            assert body["profile"]["providers"] == ["google.com"]
            assert body["profile"]["phone_number"] == "+9779811111111"
            assert body["auth_record"]["custom_claims"]["role"] == "citizen"
            assert body["auth_record"]["custom_claims"]["api_key"] == "[REDACTED]"

            # Usage & breakdowns
            usage = body["usage"]
            assert usage["total_requests"] >= 2
            assert usage["total_chats"] >= 2
            assert usage["total_tokens"] == 320
            assert usage["error_count"] == 1
            assert usage["avg_latency_ms"] == 700
            assert usage["p95_latency_ms"] == 980
            assert usage["stt_total"] == 2
            assert usage["stt_gemini_hits"] == 1
            assert usage["stt_fallback_hits"] == 1
            assert usage["model_breakdown"]["gemini-2.5-flash"] == 1
            assert usage["model_breakdown"]["gemini-2.5-pro"] == 1
            assert usage["language_breakdown"]["EN"] == 1
            assert usage["language_breakdown"]["NP"] == 1
            assert usage["platform_breakdown"]["android"] == 2
            assert usage["app_version_breakdown"]["2.4.0"] == 2
            assert usage["error_code_breakdown"]["HTTP_500"] == 1

            # SQLite event lists
            assert len(body["api_events"]) == 2
            assert len(body["stt_events"]) == 2
            assert {f["rating"] for f in body["feedback"]} == {"flag", "up"}

            # Memory snapshot & recent_turns
            mem = body["memory"]
            assert len(mem["user_entries"]) == 1
            assert len(mem["memory_entries"]) == 1
            assert len(mem["recent_turns"]) == 2
            assert {t["role"] for t in mem["recent_turns"]} == {"user", "assistant"}
            assert all("priority_pct" in t and "event_date" in t for t in mem["recent_turns"])

            # Cases including closed + enriched events
            assert len(body["cases"]) == 1
            assert body["cases"][0]["status"] == "closed"
            assert len(body["cases"][0]["events"]) == 1
            assert body["cases"][0]["events"][0]["outcome"] == "Adjourned for mediation"

            # Firestore chats & messages metadata serialization
            assert len(body["chats"]) == 1
            chat = body["chats"][0]
            assert chat["id"] == "chat_1"
            assert chat["title"] == "Tenant Deposit Dispute"
            assert chat["pinned"] is True
            assert chat["message_count"] == 2
            assert len(chat["messages"]) == 2
            m1, m2 = chat["messages"]
            assert m1["raw_meta"]["clientDevice"] == "android"
            assert m1["raw_meta"]["api_key"] == "[REDACTED]"
            assert m2["usedRag"] is True
            assert m2["usedNkp"] is True
            assert m2["hasCanvasDoc"] is True
            assert m2["canvasDocId"] == "doc_1"
            assert m2["feedback"] == "down"
            assert m2["flagged"] is True
            assert m2["thinking"] == "Checked Muluki Civil Code chapter on house rent."
            assert m2["raw_meta"]["extraTimestamp"] == t2.isoformat()
            assert m2["raw_meta"]["statuteRef"] == "refs/statutes/muluki_civil_402"
            assert m2["raw_meta"]["rawBlob"] == "<bytes:6>"
            assert m2["raw_meta"]["traceId"] == "trace-xyz"

            # Canvas docs
            assert len(body["canvas_docs"]) == 1
            cd = body["canvas_docs"][0]
            assert cd["id"] == "doc_1"
            assert cd["docType"] == "notice"
            assert cd["wordCount"] > 0
            assert cd["chatId"] == "chat_1"
            assert cd["updatedAt"] == t2.isoformat()

            # Optional chat messages endpoint
            chat_resp = client.get("/api/v1/admin/users/uid-citizen/chats/chat_1", headers=owner_hdr)
            assert chat_resp.status_code == 200
            chat_body = chat_resp.json()
            assert chat_body["uid"] == "uid-citizen"
            assert chat_body["chat_id"] == "chat_1"
            assert chat_body["message_count"] == 2
            assert len(chat_body["messages"]) == 2

            assert client.get("/api/v1/admin/users/uid-citizen/chats/missing", headers=owner_hdr).status_code == 404

            # Graceful degradation when Firestore unconfigured
            client.app.state.firebase_admin_dir = _FakeFirebaseAdminDir(None, {})
            degraded = client.get("/api/v1/admin/users/uid-citizen/detail", headers=owner_hdr)
            assert degraded.status_code == 200
            assert degraded.json()["firestore_connected"] is False
            assert degraded.json()["auth_record"] is None
            assert degraded.json()["chats"] == []
            assert degraded.json()["canvas_docs"] == []
            assert client.get("/api/v1/admin/users/uid-citizen/chats/chat_1", headers=owner_hdr).status_code == 503
    finally:
        isolated_pipeline.memory_store.close()
        isolated_pipeline.case_store.close()
        isolated_pipeline.nkp_store.close()
        isolated_pipeline.template_store.close()
