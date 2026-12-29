"""Unit tests for FCM push token registration and detached chat reply persistence."""

from __future__ import annotations

from typing import Any

from fastapi import FastAPI, Request
from fastapi.testclient import TestClient

from app.api.routes_notifications import router as notifications_router
from app.firebase_state_sync import FirebaseStateSync


class _FakeSnap:
    def __init__(self, doc_id: str, data: dict[str, Any] | None) -> None:
        self.id = doc_id
        self.exists = data is not None
        self._data = dict(data) if data is not None else None

    def to_dict(self) -> dict[str, Any] | None:
        return dict(self._data) if self._data is not None else None


class _FakeDoc:
    def __init__(self, root: dict[str, dict[str, Any]], path: str) -> None:
        self._root = root
        self._path = path
        self._id = path.rsplit("/", 1)[-1]

    def collection(self, name: str) -> _FakeCol:
        return _FakeCol(self._root, f"{self._path}/{name}")

    def get(self) -> _FakeSnap:
        return _FakeSnap(self._id, self._root.get(self._path))

    def set(self, data: dict[str, Any], merge: bool = False) -> None:
        cur = dict(self._root.get(self._path, {})) if merge else {}
        cur.update(data)
        self._root[self._path] = cur

    def delete(self) -> None:
        self._root.pop(self._path, None)


class _FakeCol:
    def __init__(self, root: dict[str, dict[str, Any]], prefix: str) -> None:
        self._root = root
        self._prefix = prefix

    def document(self, doc_id: str) -> _FakeDoc:
        return _FakeDoc(self._root, f"{self._prefix}/{doc_id}")


class _FakeDB:
    def __init__(self) -> None:
        self.docs: dict[str, dict[str, Any]] = {}

    def collection(self, name: str) -> _FakeCol:
        return _FakeCol(self.docs, name)


def test_push_token_routes_and_detached_reply_save():
    db = _FakeDB()
    sync = FirebaseStateSync(firestore_client=db, node_id="node-a", enabled=True)
    sync._submit = lambda fn, *a, **kw: sync._run_safe(fn, *a, **kw)  # type: ignore[method-assign]

    app = FastAPI()
    app.state.state_sync = sync

    @app.middleware("http")
    async def inject_claims(request: Request, call_next):
        request.state.firebase_claims = {"sub": "uid-1"}
        return await call_next(request)

    app.include_router(notifications_router)
    client = TestClient(app)

    tok = "fcm_test_token_1234567890_abcdef"
    r1 = client.post("/api/v1/notifications/token", json={"token": tok, "platform": "android"})
    assert r1.status_code == 200 and r1.json()["ok"] is True
    assert any(k.startswith("server_state/push_tokens/uid-1/") for k in db.docs)

    # Seed existing chat session and verify detached reply saves matching schema.
    db.docs["users/uid-1/chats/chat-42"] = {"userId": "uid-1", "title": "Rent query"}
    sync.save_detached_chat_reply(
        "uid-1",
        chat_id="chat-42",
        reply_text="Under Sec. 391, notice is required.",
        citations=["Muluki Civil Code 2074, Sec. 391"],
    )
    msg_keys = [k for k in db.docs if k.startswith("users/uid-1/chats/chat-42/messages/")]
    assert len(msg_keys) == 1
    msg = db.docs[msg_keys[0]]
    assert msg["sender"] == "ASSISTANT"
    assert msg["userId"] == "uid-1"
    assert msg["chatId"] == "chat-42"
    assert msg["flagged"] is False
    assert db.docs["users/uid-1/chats/chat-42"]["lastMessage"].startswith("Under Sec. 391")

    r2 = client.request("DELETE", "/api/v1/notifications/token", json={"token": tok, "platform": "android"})
    assert r2.status_code == 200 and r2.json()["ok"] is True
    assert not any(k.startswith("server_state/push_tokens/uid-1/") for k in db.docs)
