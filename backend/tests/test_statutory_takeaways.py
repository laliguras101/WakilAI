"""Unit and FastAPI integration tests for US-25 numbered statutory takeaways."""

from __future__ import annotations

import json
import types
from typing import Any, AsyncIterator

import pytest
from fastapi.testclient import TestClient
from pydantic import ValidationError

from app.api.main import create_app
from app.config import Settings
from app.llm import providers as llm_providers
from app.llm.prompts import build_system_prompt, extract_statutory_takeaways
from app.schemas import CategoryEnum, ChatResponse, RetrievedChunk, StatutoryTakeaway


def _make_chunk(
    *,
    chunk_id: str,
    act_name: str,
    section_num: str,
    citation_label: str,
    text: str,
    score: float = 0.85,
) -> RetrievedChunk:
    return RetrievedChunk(
        chunk_id=chunk_id,
        doc_id=f"doc-{section_num}",
        text=text,
        act_name=act_name,
        category=CategoryEnum.CODES,
        language="BILINGUAL",
        section_num=section_num,
        section_title=f"Section {section_num}",
        citation_label=citation_label,
        score=score,
    )


def _parse_sse_events(raw_text: str) -> list[dict[str, str]]:
    events: list[dict[str, str]] = []
    current: dict[str, str] = {}
    for line in raw_text.replace("\r\n", "\n").splitlines():
        if not line.strip():
            if current:
                events.append(current)
                current = {}
            continue
        if ":" in line:
            key, val = line.split(":", 1)
            key = key.strip()
            val = val.lstrip()
            if key == "data" and "data" in current:
                current["data"] = f"{current['data']}\n{val}"
            else:
                current[key] = val
    if current:
        events.append(current)
    return events


def _install_fake_openai_chat(
    monkeypatch: pytest.MonkeyPatch,
    *,
    reply_text: str,
    stream_pieces: list[str],
) -> None:
    class FakeCompletion:
        def __init__(self, text: str, tool_calls: list[Any] | None = None) -> None:
            self.choices = [
                types.SimpleNamespace(
                    message=types.SimpleNamespace(content=text, tool_calls=tool_calls),
                    finish_reason="tool_calls" if tool_calls else "stop",
                )
            ]
            self.usage = types.SimpleNamespace(
                prompt_tokens=24, completion_tokens=18, total_tokens=42
            )

    def _needs_tool_round(kwargs: dict[str, Any]) -> bool:
        if not kwargs.get("tools"):
            return False
        messages = kwargs.get("messages") or []
        return not any(isinstance(m, dict) and m.get("role") == "tool" for m in messages)

    def _tool_calls_for(kwargs: dict[str, Any]) -> list[Any]:
        calls: list[Any] = []
        for idx, spec in enumerate(kwargs.get("tools") or []):
            name = str((spec.get("function") or {}).get("name") or "")
            if not name:
                continue
            calls.append(
                types.SimpleNamespace(
                    id=f"call_{idx}",
                    type="function",
                    function=types.SimpleNamespace(
                        name=name,
                        arguments='{"query": "house rent termination notice Section 392"}',
                    ),
                )
            )
        return calls

    async def _fake_tool_stream(calls: list[Any]) -> AsyncIterator[Any]:
        for idx, call in enumerate(calls):
            yield types.SimpleNamespace(
                choices=[
                    types.SimpleNamespace(
                        delta=types.SimpleNamespace(
                            content=None,
                            tool_calls=[
                                types.SimpleNamespace(
                                    index=idx,
                                    id=call.id,
                                    function=types.SimpleNamespace(
                                        name=call.function.name,
                                        arguments=call.function.arguments,
                                    ),
                                )
                            ],
                        ),
                        finish_reason=None,
                    )
                ]
            )
        yield types.SimpleNamespace(
            choices=[
                types.SimpleNamespace(
                    delta=types.SimpleNamespace(content=None, tool_calls=None),
                    finish_reason="tool_calls",
                )
            ]
        )

    async def _fake_stream(pieces: list[str]) -> AsyncIterator[Any]:
        for piece in pieces:
            yield types.SimpleNamespace(
                choices=[
                    types.SimpleNamespace(
                        delta=types.SimpleNamespace(content=piece),
                        finish_reason=None,
                    )
                ]
            )
        yield types.SimpleNamespace(
            choices=[
                types.SimpleNamespace(
                    delta=types.SimpleNamespace(content=""),
                    finish_reason="stop",
                )
            ]
        )

    class FakeAsyncOpenAI:
        def __init__(self, **kwargs: Any) -> None:
            self.chat = types.SimpleNamespace(
                completions=types.SimpleNamespace(create=self._create)
            )

        async def _create(self, **kwargs: Any) -> Any:
            if _needs_tool_round(kwargs):
                calls = _tool_calls_for(kwargs)
                if kwargs.get("stream"):
                    return _fake_tool_stream(calls)
                return FakeCompletion("", tool_calls=calls)
            if kwargs.get("stream"):
                return _fake_stream(stream_pieces)
            return FakeCompletion(reply_text)

        async def close(self) -> None:
            return None

    monkeypatch.setattr(llm_providers, "AsyncOpenAI", FakeAsyncOpenAI)


def test_statutory_takeaway_validation_and_chat_response_default() -> None:
    auto_coded = StatutoryTakeaway(
        index=1,
        title="Written Notice",
        summary="Landlord must give 35-day notice before termination.",
        citation="Muluki Civil Code 2074, Sec. 392",
        highlight_tag="35-day notice",
    )
    assert auto_coded.code == "01"

    padded = StatutoryTakeaway(
        index=3,
        code="3",
        title="Cure Window",
        summary="Tenant has a 15-day cure window to clear arrears.",
        citation="   ",
        highlight_tag="   ",
    )
    assert padded.code == "03"
    assert padded.citation is None
    assert padded.highlight_tag is None

    devanagari_coded = StatutoryTakeaway(
        index=2,
        code="०२",
        title="लिखित सूचना",
        summary="घरधनीले ३५ दिन अगावै लिखित सूचना दिनुपर्छ।",
        highlight_tag="३५ दिन",
    )
    assert devanagari_coded.code == "02"

    for bad_kwargs in (
        {"index": 0, "title": "Notice", "summary": "Valid summary"},
        {"index": -2, "title": "Notice", "summary": "Valid summary"},
        {"index": 1, "title": "   ", "summary": "Valid summary"},
        {"index": 1, "title": "Notice", "summary": "  "},
        {"index": 1, "code": "abc", "title": "Notice", "summary": "Valid summary"},
    ):
        with pytest.raises(ValidationError):
            StatutoryTakeaway(**bad_kwargs)

    resp = ChatResponse(answer="Plain response.")
    assert resp.takeaways == []


def test_build_system_prompt_bilingual_takeaway_and_anti_fabrication_rules() -> None:
    en_prompt = build_system_prompt("EN", has_rag=True, has_web=False)
    assert "01. **<Headline>**:" in en_prompt
    assert "[Citation]" in en_prompt
    assert "Never invent, guess, or extrapolate" in en_prompt

    en_nepglish = build_system_prompt("EN", has_rag=False, has_web=False, nepglish_detected=True)
    assert "Romanized Nepglish Query Handling" in en_nepglish
    assert "No statutory RAG chunks" in en_nepglish

    np_prompt = build_system_prompt("NP", has_rag=True, has_web=False)
    assert "०१. **<शीर्षक>**:" in np_prompt
    assert "[उद्धरण]" in np_prompt
    assert "१." in np_prompt
    assert "Zero Fabrication" in np_prompt

    np_no_ctx = build_system_prompt("NP", has_rag=False, has_web=False)
    assert "उपलब्ध गराइएको छैन" in np_no_ctx


def test_extract_statutory_takeaways_english_formats_and_highlight_tags() -> None:
    answer = (
        "Under the Muluki Civil Code 2074, termination and default rules apply:\n\n"
        "01. **35-Day Notice**: Either party must serve a 35-day notice in writing "
        "before ending a tenancy [Muluki Civil Code 2074, Sec. 392].\n"
        "02. **15-Day Cure Window**: Tenants receive a 15-day cure window to pay "
        "overdue rent before eviction [Muluki Civil Code 2074, Sec. 394].\n"
        "03. **Written Lease Threshold**: Monthly rent of NPR 20,000 or more requires "
        "a written agreement [Muluki Civil Code 2074, Sec. 386].\n\n"
        "Note: This is general legal information, not formal legal representation."
    )
    takeaways = extract_statutory_takeaways(answer)
    assert [t.code for t in takeaways] == ["01", "02", "03"]
    assert [t.index for t in takeaways] == [1, 2, 3]

    assert takeaways[0].title == "35-Day Notice"
    assert takeaways[0].citation == "Muluki Civil Code 2074, Sec. 392"
    assert takeaways[0].highlight_tag == "35-day notice"
    assert "Muluki Civil Code" not in takeaways[0].summary

    assert takeaways[1].title == "15-Day Cure Window"
    assert takeaways[1].citation == "Muluki Civil Code 2074, Sec. 394"
    assert takeaways[1].highlight_tag == "15-day cure window"

    assert takeaways[2].title == "Written Lease Threshold"
    assert takeaways[2].citation == "Muluki Civil Code 2074, Sec. 386"
    assert takeaways[2].highlight_tag == "NPR 20,000"
    assert "Note:" not in takeaways[2].summary

    # Also test `1.` and `1)` formats with `15-day cure`
    alt_answer = (
        "1) **Advance Termination**: Give a 35-day notice before vacating.\n"
        "2) **Arrears Remedy**: Allow a 15-day cure before eviction action.\n"
    )
    alt = extract_statutory_takeaways(alt_answer)
    assert [t.code for t in alt] == ["01", "02"]
    assert alt[0].highlight_tag == "35-day notice"
    assert alt[1].highlight_tag == "15-day cure"


def test_extract_statutory_takeaways_devanagari_formats() -> None:
    np_zero_padded = (
        "नेपालको कानून अनुसार प्रमुख व्यवस्थाहरू:\n\n"
        "०१. **लिखित सूचना अवधि**: घरधनीले बहाल अन्त्य गर्नुअघि कम्तीमा ३५ दिन अगावै लिखित सूचना दिनुपर्छ [मुलुकी देवानी संहिता २०७४, दफा ३९२]।\n"
        "०२. **सुधार म्याद**: भाडा बक्यौता बुझाउन १५ दिनको म्याद उपलब्ध हुन्छ [मुलुकी देवानी संहिता २०७४, दफा ३९४]।\n"
        "०३. **लिखित सम्झौता सीमा**: मासिक रु. २०,००० भन्दा बढी बहालमा लिखित सम्झौता अनिवार्य हुन्छ [मुलुकी देवानी संहिता २०७४, दफा ३८६]।\n\n"
        "नोट: यो सामान्य कानूनी जानकारी मात्र हो।"
    )
    takeaways = extract_statutory_takeaways(np_zero_padded)
    assert [t.code for t in takeaways] == ["01", "02", "03"]
    assert takeaways[0].title == "लिखित सूचना अवधि"
    assert takeaways[0].citation == "मुलुकी देवानी संहिता २०७४, दफा ३९२"
    assert takeaways[0].highlight_tag == "३५ दिन"
    assert takeaways[1].highlight_tag == "१५ दिन"
    assert takeaways[2].highlight_tag == "रु. २०,०००"
    assert "नोट:" not in takeaways[2].summary

    np_single_digits = (
        "१. **बहाल वृद्धि सीमा**: घरधनीले २ वर्ष पूरा भएपछि मात्र बहाल वृद्धि गर्न पाउनेछ [दफा ३९१]।\n"
        "२. **पूर्व सूचना**: खाली गराउनुअघि ३५ दिनको सूचना आवश्यक हुन्छ [दफा ३९२]।"
    )
    dev_items = extract_statutory_takeaways(np_single_digits)
    assert [t.code for t in dev_items] == ["01", "02"]
    assert dev_items[0].highlight_tag == "२ वर्ष"
    assert dev_items[1].highlight_tag == "३५ दिन"


def test_extract_statutory_takeaways_inline_clauses_en_and_np() -> None:
    en_inline = (
        "Under the Muluki Civil Code 2074, key rules include: "
        "(1) **Written Contract**: Mandatory above NPR 20,000 per month [Muluki Civil Code 2074, Sec. 386]; "
        "(2) **Notice Period**: Landlord must provide a 35-day notice prior to eviction [Muluki Civil Code 2074, Sec. 392]; and "
        "(3) **Cure Window**: Tenant gets a 15-day cure window to pay overdue rent [Muluki Civil Code 2074, Sec. 394]."
    )
    en_items = extract_statutory_takeaways(en_inline)
    assert [t.code for t in en_items] == ["01", "02", "03"]
    assert en_items[0].highlight_tag == "NPR 20,000"
    assert en_items[1].highlight_tag == "35-day notice"
    assert en_items[2].highlight_tag == "15-day cure window"

    np_inline = (
        "प्रमुख प्रावधानहरू: "
        "(१) **सूचना म्याद**: घरधनीले ३५ दिनको लिखित सूचना दिनुपर्छ [दफा ३९२]; र "
        "(२) **सुधार अवसर**: भाडावाललाई १५ दिनको म्याद दिनुपर्छ [दफा ३९४]।"
    )
    np_items = extract_statutory_takeaways(np_inline)
    assert [t.code for t in np_items] == ["01", "02"]
    assert np_items[0].citation == "दफा ३९२"
    assert np_items[0].highlight_tag == "३५ दिन"
    assert np_items[1].citation == "दफा ३९४"
    assert np_items[1].highlight_tag == "१५ दिन"


def test_extract_statutory_takeaways_citation_matching_and_no_fabrication() -> None:
    chunks = [
        _make_chunk(
            chunk_id="c-386",
            act_name="Muluki Civil Code 2074",
            section_num="386",
            citation_label="Muluki Civil Code 2074, Sec. 386",
            text="Section 386. Written house rent contract is required for rent exceeding NPR 20,000.",
        ),
        _make_chunk(
            chunk_id="c-392",
            act_name="Muluki Civil Code 2074",
            section_num="392",
            citation_label="Muluki Civil Code 2074, Sec. 392",
            text="Section 392. Termination of tenancy requires a 35-day written notice.",
        ),
    ]

    answer = (
        "01. **Written Lease**: Under Section 386, monthly rent over NPR 20,000 requires a written lease.\n"
        "02. **Termination Notice**: Termination of tenancy requires a 35-day notice in writing.\n"
        "03. **Practical Advice**: Retain signed payment receipts for personal records."
    )
    takeaways = extract_statutory_takeaways(answer, chunks)
    assert len(takeaways) == 3
    assert takeaways[0].citation == "Muluki Civil Code 2074, Sec. 386"
    assert takeaways[1].citation == "Muluki Civil Code 2074, Sec. 392"
    # Unrelated practical advice must NOT fabricate or misattribute a citation
    assert takeaways[2].citation is None

    # No-fabrication checks on empty, refusal, unnumbered prose, and sub-section parentheticals
    assert extract_statutory_takeaways("", chunks) == []
    assert extract_statutory_takeaways("   \n\t  ", chunks) == []
    assert (
        extract_statutory_takeaways(
            "Insufficient statutory context was found in the provided sources.",
            chunks,
        )
        == []
    )
    assert (
        extract_statutory_takeaways(
            "Under Section 391(1) and Section 391(2), rent increases follow written notice.",
            chunks,
        )
        == []
    )
    assert (
        extract_statutory_takeaways(
            "See Section 391 (1) and (2) for statutory exceptions.",
            chunks,
        )
        == []
    )


def test_fastapi_chat_and_sse_stream_emit_structured_takeaways(
    isolated_settings: Settings,
    sample_nepal_law_pdf_bytes: bytes,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    isolated_settings.kilocode_api_key = "kilo-test-key"

    structured_reply = (
        "Based on the retrieved Nepalese statutes:\n\n"
        "01. **35-Day Notice**: Either party may terminate tenancy with a 35-day notice "
        "[Nepal Sample Statutes, Sec. 392].\n"
        "02. **15-Day Cure Window**: Tenants have a 15-day cure window to pay overdue rent "
        "before eviction.\n\n"
        "Note: Informational summary only, not formal legal advice."
    )
    stream_pieces = [
        "Based on the retrieved Nepalese statutes:\n\n",
        "01. **35-Day Notice**: Either party may terminate tenancy with a 35-day notice ",
        "[Nepal Sample Statutes, Sec. 392].\n",
        "02. **15-Day Cure Window**: Tenants have a 15-day cure window to pay overdue rent ",
        "before eviction.",
    ]
    _install_fake_openai_chat(
        monkeypatch,
        reply_text=structured_reply,
        stream_pieces=stream_pieces,
    )

    app = create_app(settings=isolated_settings)
    with TestClient(app) as client:
        ingest_resp = client.post(
            "/api/v1/ingest/file",
            files={"file": ("nepal_sample.pdf", sample_nepal_law_pdf_bytes, "application/pdf")},
            data={"category": "CODES", "act_name": "Nepal Sample Statutes"},
        )
        assert ingest_resp.status_code == 200

        # 1. Non-streaming POST /api/v1/chat
        chat_resp = client.post(
            "/api/v1/chat",
            json={
                "query": "What are the notice and cure rules for house rent termination?",
                "use_rag": True,
                "web_search": "off",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
            },
        )
        assert chat_resp.status_code == 200
        chat_json = chat_resp.json()
        assert "takeaways" in chat_json
        takeaways = chat_json["takeaways"]
        assert len(takeaways) == 2
        assert takeaways[0]["code"] == "01"
        assert takeaways[0]["title"] == "35-Day Notice"
        assert takeaways[0]["citation"] == "Nepal Sample Statutes, Sec. 392"
        assert takeaways[0]["highlight_tag"] == "35-day notice"
        assert takeaways[1]["code"] == "02"
        assert takeaways[1]["title"] == "15-Day Cure Window"
        assert takeaways[1]["highlight_tag"] == "15-day cure window"

        # 2. Streaming POST /api/v1/chat/stream (`done` SSE event includes `takeaways`)
        with client.stream(
            "POST",
            "/api/v1/chat/stream",
            json={
                "query": "Explain termination notice and cure rules under Section 392",
                "use_rag": True,
                "web_search": "off",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
                "stream": True,
            },
        ) as sse_resp:
            assert sse_resp.status_code == 200
            raw_sse = "".join(sse_resp.iter_text())

        events = _parse_sse_events(raw_sse)
        done_data = json.loads(next(e["data"] for e in events if e.get("event") == "done"))
        assert "takeaways" in done_data
        sse_takeaways = done_data["takeaways"]
        assert len(sse_takeaways) == 2
        assert sse_takeaways[0]["code"] == "01"
        assert sse_takeaways[0]["citation"] == "Nepal Sample Statutes, Sec. 392"
        assert sse_takeaways[0]["highlight_tag"] == "35-day notice"
        assert sse_takeaways[1]["code"] == "02"
        assert sse_takeaways[1]["highlight_tag"] == "15-day cure window"


def test_fastapi_chat_emits_empty_takeaways_for_unnumbered_response(
    isolated_settings: Settings,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    isolated_settings.kilocode_api_key = "kilo-test-key"
    _install_fake_openai_chat(
        monkeypatch,
        reply_text="Insufficient statutory context was found in the provided sources.",
        stream_pieces=["Insufficient statutory context was found in the provided sources."],
    )

    app = create_app(settings=isolated_settings)
    with TestClient(app) as client:
        chat_resp = client.post(
            "/api/v1/chat",
            json={
                "query": "What is the unindexed regulation?",
                "use_rag": False,
                "web_search": "off",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
            },
        )
        assert chat_resp.status_code == 200
        assert chat_resp.json()["takeaways"] == []

        with client.stream(
            "POST",
            "/api/v1/chat/stream",
            json={
                "query": "What is the unindexed regulation?",
                "use_rag": False,
                "web_search": "off",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
                "stream": True,
            },
        ) as sse_resp:
            assert sse_resp.status_code == 200
            raw_sse = "".join(sse_resp.iter_text())

        events = _parse_sse_events(raw_sse)
        done_data = json.loads(next(e["data"] for e in events if e.get("event") == "done"))
        assert done_data["takeaways"] == []
