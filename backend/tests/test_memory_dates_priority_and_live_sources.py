"""Tests for Nepal AD+BS datetime, priority/decay memory engine, Firestore sync, and Live sources."""

from __future__ import annotations

from datetime import date, datetime, timedelta, timezone
from typing import Any

from app.api.routes_live import _serialize_live_sources
from app.firebase_state_sync import FirebaseStateSync
from app.llm.tools import ToolRunState
from app.memory.store import (
    HermesMemoryStore,
    effective_priority_pct,
    score_text_priority,
)
from app.nepal_time import (
    ad_to_bs_str,
    extract_event_date_ad,
    format_date_badge,
    nepal_date_context,
)
from app.schemas import RetrievedChunk, WebSearchResult


def test_nepal_date_context_and_event_extraction():
    ctx = nepal_date_context(datetime(2026, 12, 29, 9, 45, tzinfo=timezone.utc))
    assert ctx.ad_date == "2026-12-29"
    assert ctx.time_24h == "15:30"
    assert "Current Nepal date & time" in ctx.prompt_line
    assert "AD" in ctx.prompt_line

    bs = ad_to_bs_str(date(2026, 12, 29))
    assert bs == "" or bs.startswith("2083-")

    ref = date(2026, 12, 29)
    assert extract_event_date_ad("My peshi is tomorrow", reference_ad=ref) == "2026-12-30"
    assert extract_event_date_ad("Hearing on 2027-01-15", reference_ad=ref) == "2027-01-15"
    assert extract_event_date_ad("मेरो पेशी भोलि छ", reference_ad=ref) == "2026-12-30"

    badge_past = format_date_badge("2026-12-01T00:00:00+00:00", event_date="2026-12-10", today_ad="2026-12-29")
    assert "PAST" in badge_past
    badge_up = format_date_badge("2026-12-29T00:00:00+00:00", event_date="2027-01-10", today_ad="2026-12-29")
    assert "UPCOMING" in badge_up


def test_priority_scoring_decay_and_compression(tmp_path):
    ref = date(2026, 12, 29)
    p_cas, k_cas, _ = score_text_priority("thanks!", "memory", reference_ad=ref)
    assert p_cas < 30 and k_cas == "episodic"

    p_name, k_name, _ = score_text_priority("My name is Bhugol Gautam", "user", reference_ad=ref)
    assert p_name >= 85 and k_name == "durable"

    p_peshi, k_peshi, ev = score_text_priority("My court peshi is on 2027-01-10", "memory", reference_ad=ref)
    assert p_peshi >= 85 and k_peshi == "episodic" and ev == "2027-01-10"

    old_ts = (datetime(2026, 10, 1, tzinfo=timezone.utc)).isoformat()
    durable_old = {"bucket": "user", "kind": "durable", "priority_pct": 82, "updated_at": old_ts, "pinned": False, "access_count": 0}
    episodic_old = {"bucket": "memory", "kind": "episodic", "priority_pct": 82, "updated_at": old_ts, "event_date": "2026-11-01", "pinned": False, "access_count": 0}
    assert effective_priority_pct(durable_old, today_ad=ref) == 82
    assert effective_priority_pct(episodic_old, today_ad=ref) < 30

    store = HermesMemoryStore(tmp_path / "mem.db")
    try:
        # Promote high-priority facts, ignore casual chatter, supersede city slot
        events1 = store.compress_session_to_memory(
            "u1",
            [
                {"role": "user", "text": "hi"},
                {"role": "user", "text": "I live in Pokhara"},
                {"role": "user", "text": "My court hearing is on 2026-12-01"},
            ],
        )
        assert len(events1) == 2

        events2 = store.compress_session_to_memory(
            "u1",
            [{"role": "user", "text": "I live in Lalitpur"}],
        )
        assert len(events2) == 1
        assert events2[0]["action"] == "replace"

        snapshot = store.render_frozen_snapshot("u1", query="court hearing", today_ad=ref)
        assert "Lalitpur" in snapshot
        assert "Pokhara" not in snapshot
        assert "updated " in snapshot
        assert "PAST" in snapshot

        # Episodic session search returns dated priority-ranked results
        store.index_turn("u1", "c1", "user", "Question about landlord rent notice in Lalitpur")
        store.index_turn("u1", "c2", "user", "My peshi for rent notice is tomorrow in Lalitpur")
        hits = store.search_sessions("u1", "rent notice Lalitpur", limit=5)
        assert len(hits) == 2
        assert hits[0]["priority_pct"] >= hits[1]["priority_pct"]
        assert "created_at" in hits[0]
    finally:
        store.close()


def test_live_sources_serializer_and_memory_firestore_sync(tmp_path):
    state = ToolRunState()
    state.rag_called = True
    state.web_called = True
    state.nkp_called = True
    state.add_citations(
        [
            RetrievedChunk(
                chunk_id="c1",
                doc_id="d1",
                title="Muluki Civil Code",
                act_name="Muluki Civil Code 2074",
                section_number="391",
                citation_label="Muluki Civil Code 2074, Sec. 391",
                text="Rule text",
                score=0.9,
            )
        ]
    )
    state.add_web_results(
        [
            WebSearchResult(
                title="Supreme Court Update",
                url="https://supremecourt.gov.np/news",
                snippet="Update snippet",
            )
        ]
    )
    state.add_nkp_precedents([{"url": "https://nkp.gov.np/full_detail/10076", "title": "NKP 2075 #10076"}])
    state.canvas_documents.append({"doc_id": "doc_1", "title": "Legal Notice", "content_markdown": "# Notice"})
    state.add_step("Searched Nepal statutes")

    payload = _serialize_live_sources(state)
    assert payload["citations"] == ["Muluki Civil Code 2074, Sec. 391"]
    assert len(payload["citation_details"]) == 1
    assert len(payload["web_results"]) == 1
    assert len(payload["nkp_precedents"]) == 1
    assert len(payload["canvas_docs"]) == 1
    assert payload["used_rag"] is True
    assert payload["used_nkp"] is True
    assert payload["used_web"] is True

    # Firestore memory mirror test
    docs: dict[str, dict[str, Any]] = {}

    class _Snap:
        def __init__(self, doc_id: str, data: dict[str, Any] | None) -> None:
            self.id = doc_id
            self.exists = data is not None
            self._data = dict(data) if data is not None else None

        def to_dict(self) -> dict[str, Any] | None:
            return dict(self._data) if self._data is not None else None

    class _Doc:
        def __init__(self, path: str) -> None:
            self._path = path
            self._id = path.rsplit("/", 1)[-1]

        def collection(self, name: str) -> _Col:
            return _Col(f"{self._path}/{name}")

        def get(self) -> _Snap:
            return _Snap(self._id, docs.get(self._path))

        def set(self, data: dict[str, Any], merge: bool = False) -> None:
            base = dict(docs.get(self._path, {})) if merge else {}
            base.update(data)
            docs[self._path] = base

        def delete(self) -> None:
            docs.pop(self._path, None)

    class _Col:
        def __init__(self, prefix: str) -> None:
            self._prefix = prefix

        def document(self, doc_id: str) -> _Doc:
            return _Doc(f"{self._prefix}/{doc_id}")

        def limit(self, n: int) -> _Col:
            return self

        def stream(self) -> list[_Snap]:
            p = self._prefix + "/"
            return [_Snap(k[len(p):], v) for k, v in docs.items() if k.startswith(p) and "/" not in k[len(p):]]

    class _DB:
        def collection(self, name: str) -> _Col:
            return _Col(name)

    sync = FirebaseStateSync(firestore_client=_DB(), node_id="node-a", enabled=True)
    sync._submit = lambda fn, *a, **kw: sync._run_safe(fn, *a, **kw)  # type: ignore[method-assign]
    mem = HermesMemoryStore(tmp_path / "sync_mem.db", state_sync=sync)
    try:
        res = mem.add_entry("u2", "user", "I am an advocate in Kathmandu", source="manual")
        eid = res["entry"]["id"]
        assert f"server_state/memory/u2/{eid}" in docs
        assert docs[f"server_state/memory/u2/{eid}"]["kind"] == "durable"
        mem.update_prefs("u2", response_style="concise")
        assert docs["server_state/memory_prefs/items/u2"]["response_style"] == "concise"
        mem.remove_entry("u2", eid)
        assert f"server_state/memory/u2/{eid}" not in docs
    finally:
        mem.close()


def test_creator_prompt_only_on_explicit_ask():
    from app.api.routes_live import LIVE_SYSTEM_INSTRUCTION
    from app.llm.prompts import build_system_prompt, build_wakil_system_prompt

    wakil_prompt = build_wakil_system_prompt()
    classic_prompt = build_system_prompt("EN")
    for text in (wakil_prompt, classic_prompt, LIVE_SYSTEM_INSTRUCTION):
        assert "theWrongBrothers" in text
        low = text.lower()
        assert "unless explicitly asked" in low or "only if the user explicitly asks" in low
        assert "created by thewrongbrothers" not in low
        assert "built by thewrongbrothers" not in low


def test_corrupt_fts_shadow_does_not_crash_memory_store(tmp_path):
    import sqlite3

    db_path = tmp_path / "corrupt_fts.db"
    store = HermesMemoryStore(db_path)
    try:
        store.index_turn("u_safe", "c1", "user", "Valid turn before corruption")
        # Break all FTS5 shadow data segments intentionally to trigger a genuine SQLite DatabaseError.
        with store._lock, store._conn:
            store._conn.execute("DELETE FROM memory_sessions_fts_data WHERE id > 1")
            store._conn.execute("INSERT INTO memory_sessions_fts_data(id, block) VALUES (10, X'FFFFFFFFFFFFFFFF')")
            store._conn.execute("UPDATE memory_sessions_fts_data SET block = X'FF00FF' WHERE id = 1")
        # Confirm underlying FTS5 query truly fails, proving our guards swallow DatabaseError.
        raised = False
        try:
            store._conn.execute(
                "SELECT rowid FROM memory_sessions_fts WHERE memory_sessions_fts MATCH 'Valid'"
            ).fetchall()
        except sqlite3.DatabaseError:
            raised = True
        assert raised
        # None of these should raise sqlite3.DatabaseError to callers.
        store.index_turn("u_safe", "c1", "user", "Turn after corruption should not crash")
        assert store.search_sessions("u_safe", "Valid") == []
        assert isinstance(store.generate_suggested_topics("u_safe"), list)
    except sqlite3.DatabaseError as exc:
        raise AssertionError(f"Memory store leaked DatabaseError: {exc}") from exc
    finally:
        store.close()
