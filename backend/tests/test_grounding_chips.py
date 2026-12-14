"""Unit and FastAPI integration tests for US-29 grounding citation chips."""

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
from app.llm.prompts import (
    build_context_citation_chips,
    build_system_prompt,
    extract_grounding_citation_chips,
)
from app.pipeline import WakilRAGPipeline
from app.schemas import (
    CategoryEnum,
    ChatResponse,
    CitationChipMeta,
    RetrievedChunk,
    WebSearchResponse,
    WebSearchResult,
)


def _make_chunk(
    *,
    chunk_id: str,
    act_name: str,
    section_num: str | None,
    citation_label: str,
    text: str,
    category: CategoryEnum = CategoryEnum.CODES,
    language: str = "BILINGUAL",
    score: float = 0.88,
    retrieval_sources: list[str] | None = None,
    metadata: dict[str, Any] | None = None,
    source_url: str | None = None,
) -> RetrievedChunk:
    return RetrievedChunk(
        chunk_id=chunk_id,
        doc_id=f"doc-{chunk_id}",
        text=text,
        act_name=act_name,
        category=category,
        language=language,
        section_num=section_num,
        section_title=f"Section {section_num}" if section_num else None,
        citation_label=citation_label,
        score=score,
        retrieval_sources=retrieval_sources if retrieval_sources is not None else ["dense", "bm25"],
        metadata=metadata or {},
        source_url=source_url,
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
        def __init__(self, text: str) -> None:
            self.choices = [
                types.SimpleNamespace(
                    message=types.SimpleNamespace(content=text),
                    finish_reason="stop",
                )
            ]
            self.usage = types.SimpleNamespace(
                prompt_tokens=24, completion_tokens=18, total_tokens=42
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
            if kwargs.get("stream"):
                return _fake_stream(stream_pieces)
            return FakeCompletion(reply_text)

        async def close(self) -> None:
            return None

    monkeypatch.setattr(llm_providers, "AsyncOpenAI", FakeAsyncOpenAI)


def test_citation_chip_meta_validation_and_chat_response_default() -> None:
    statute_chip = CitationChipMeta(
        chip_id="chip-statute-391",
        label="Muluki Dewani 2074, Sec. 391",
        source_type="statute",
        act_name="Muluki Dewani 2074",
        section_num="३९१",
        retrieval_sources=[" dense ", "bm25", "dense", ""],
        score=0.91,
    )
    assert statute_chip.display_badge == "Muluki Dewani 2074, Sec. 391"
    assert statute_chip.section_num == "391"
    assert statute_chip.retrieval_sources == ["dense", "bm25"]
    assert statute_chip.language == "EN"

    nkp_chip = CitationChipMeta(
        chip_id="chip-nkp-10245",
        label="NKP 2078 Decision #10245",
        display_badge="NKP 2078 Decision #10245",
        source_type="nkp_precedent",
        act_name="NKP 2078",
        decision_number="१०२४५",
        snippet="   ",
        url="   ",
    )
    assert nkp_chip.decision_number == "10245"
    assert nkp_chip.snippet is None
    assert nkp_chip.url is None

    for bad_kwargs in (
        {"chip_id": "   ", "label": "Valid", "source_type": "statute"},
        {"chip_id": "chip-1", "label": "   ", "source_type": "statute"},
        {"chip_id": "chip-1", "label": "Valid", "source_type": "unknown"},
    ):
        with pytest.raises(ValidationError):
            CitationChipMeta(**bad_kwargs)

    plain = ChatResponse(answer="Plain legal summary.")
    assert plain.citation_chips == []


def test_build_system_prompt_includes_nkp_and_statute_citation_rules() -> None:
    en_prompt = build_system_prompt("EN", has_rag=True, has_web=True)
    assert "[Muluki Dewani 2074, Sec. 391]" in en_prompt
    assert "[NKP YYYY Decision #NNNNN]" in en_prompt
    assert "[Web: Source Title](url)" in en_prompt
    assert "01. **<Headline>**:" in en_prompt

    np_prompt = build_system_prompt("NP", has_rag=True, has_web=True)
    assert "[NKP YYYY Decision #NNNNN]" in np_prompt
    assert "[मुलुकी देवानी संहिता, २०७४, दफा ३९१]" in np_prompt
    assert "०१. **<शीर्षक>**:" in np_prompt


def test_extract_grounding_chips_classifies_statute_nkp_regulation_and_web() -> None:
    answer = (
        "Under [Muluki Dewani 2074, Sec. 391] and [Constitution of Nepal 2072, Art. 28], "
        "procedural safeguards apply as reaffirmed in [NKP 2078 Decision #10245]. "
        "Workplace compliance follows [Labour Rules 2075, Rule 12] and "
        "[Supreme Court Regulation 2074, Rule 15], alongside "
        "[Web: Nepal Gazette Rent Notice](https://rajpatra.dop.gov.np/notice/391)."
    )

    chips = extract_grounding_citation_chips(answer)
    assert [c.source_type for c in chips] == [
        "statute",
        "statute",
        "nkp_precedent",
        "regulation",
        "regulation",
        "web",
    ]

    assert chips[0].label == "Muluki Dewani 2074, Sec. 391"
    assert chips[0].display_badge == "Muluki Dewani 2074, Sec. 391"
    assert chips[0].act_name == "Muluki Dewani 2074"
    assert chips[0].section_num == "391"

    assert chips[1].act_name == "Constitution of Nepal 2072"
    assert chips[1].section_num == "28"

    assert chips[2].label == "NKP 2078 Decision #10245"
    assert chips[2].act_name == "NKP 2078"
    assert chips[2].decision_number == "10245"
    assert chips[2].section_num is None

    assert chips[3].act_name == "Labour Rules 2075"
    assert chips[3].section_num == "12"

    assert chips[4].source_type == "regulation"
    assert chips[4].act_name == "Supreme Court Regulation 2074"
    assert chips[4].section_num == "15"

    assert chips[5].label == "Web: Nepal Gazette Rent Notice"
    assert chips[5].act_name == "Nepal Gazette Rent Notice"
    assert chips[5].url == "https://rajpatra.dop.gov.np/notice/391"


def test_extract_grounding_chips_devanagari_and_nkp_nepali() -> None:
    chunk_391 = _make_chunk(
        chunk_id="chunk-np-391",
        act_name="मुलुकी देवानी संहिता, २०७४",
        section_num="391",
        citation_label="मुलुकी देवानी संहिता, २०७४, दफा ३९१",
        text="दफा ३९१. घरधनीले दुई वर्ष पूरा भएपछि मात्र बहाल वृद्धि गर्न पाउनेछ।",
        language="NE",
        score=0.93,
        retrieval_sources=["dense", "section_exact"],
    )

    answer = (
        "०१. **बहाल वृद्धि**: घरधनीले दुई वर्षपछि मात्र बहाल वृद्धि गर्न पाउनेछ [मुलुकी देवानी संहिता, २०७४, दफा ३९१]।\n"
        "०२. **मौलिक हक**: गोपनीयताको हक सुनिश्चित छ [नेपालको संविधान, २०७२, धारा २८]।\n"
        "०३. **नियमावली**: श्रम शर्त लागू हुन्छ [श्रम नियमावली, २०७५, नियम १२]।\n"
        "०४. **सर्वोच्च अदालत नजीर**: पूर्व सूचना अनिवार्य छ [ने.का.प. २०७८, नि.नं. १०२४५]।"
    )
    chips = extract_grounding_citation_chips(answer, chunks=[chunk_391], language="NP")
    assert len(chips) == 4

    assert chips[0].source_type == "statute"
    assert chips[0].language == "NP"
    assert chips[0].act_name == "मुलुकी देवानी संहिता, २०७४"
    assert chips[0].section_num == "391"
    assert chips[0].chunk_id == "chunk-np-391"
    assert chips[0].doc_id == "doc-chunk-np-391"
    assert chips[0].score == pytest.approx(0.93)
    assert chips[0].retrieval_sources == ["dense", "section_exact"]
    assert "दफा ३९१" in (chips[0].snippet or "")

    assert chips[1].source_type == "statute"
    assert chips[1].act_name == "नेपालको संविधान, २०७२"
    assert chips[1].section_num == "28"
    assert chips[1].chunk_id is None

    assert chips[2].source_type == "regulation"
    assert chips[2].act_name == "श्रम नियमावली, २०७५"
    assert chips[2].section_num == "12"

    assert chips[3].source_type == "nkp_precedent"
    assert chips[3].decision_number == "10245"
    assert chips[3].language == "NP"

    # Short Devanagari section citation `[दफा ३९१]` inherits act_name & provenance from matched chunk
    short_chips = extract_grounding_citation_chips("बहाल नियम हेर्नुहोस् [दफा ३९१]।", chunks=[chunk_391], language="NP")
    assert len(short_chips) == 1
    assert short_chips[0].act_name == "मुलुकी देवानी संहिता, २०७४"
    assert short_chips[0].section_num == "391"
    assert short_chips[0].chunk_id == "chunk-np-391"


def test_extract_grounding_chips_linking_dedup_bounds_and_no_fabrication() -> None:
    long_statute_text = (
        "Section 391. Increase in house rent: The landlord may increase rent only after "
        "completion of two years with prior written notice to the tenant. " * 6
    ).strip()
    chunks = [
        _make_chunk(
            chunk_id="chunk-civil-391",
            act_name="Muluki Civil Code 2074",
            section_num="391",
            citation_label="Muluki Civil Code 2074, Sec. 391",
            text=long_statute_text,
            score=0.94,
            retrieval_sources=["dense", "bm25", "section_exact"],
        ),
        _make_chunk(
            chunk_id="chunk-nkp-10245",
            act_name="NKP 2078",
            section_num=None,
            citation_label="NKP 2078 Decision #10245",
            text="Decision #10245 (Full Bench): Written landlord notice must specify clear arrears cure dates.",
            category=CategoryEnum.NKP,
            language="EN",
            score=0.89,
            retrieval_sources=["bm25"],
            metadata={"decision_number": "10245", "bench": "Full Bench"},
        ),
        _make_chunk(
            chunk_id="chunk-dir-15",
            act_name="NRB Unified Directives 2080",
            section_num="15",
            citation_label="NRB Unified Directives 2080, Rule 15",
            text="Rule 15. Mandatory notice before penalty fee imposition.",
            category=CategoryEnum.DIRECTIVES,
            language="EN",
            score=0.77,
            retrieval_sources=["dense"],
        ),
    ]
    web_hits = [
        WebSearchResult(
            title="Nepal Gazette Rent Amendment Notice",
            url="https://rajpatra.dop.gov.np/notice/391/",
            snippet="Official gazette notice summarizing house rent notice procedures.",
            source="tavily",
            domain="rajpatra.dop.gov.np",
            score=0.86,
        )
    ]

    # Tests alias linking (`Muluki Dewani 2074` -> `Muluki Civil Code 2074`),
    # deduplication (`Sec. 391` repeated + `Section 391`, NKP English + Devanagari, duplicate web URL),
    # `[S3]` tag resolution, out-of-range `[S99]`/`[W99]` rejection, non-citation bracket filtering,
    # and strict non-misattribution (`Labour Act 2074, Sec. 391` must NOT link to `chunk-civil-391`).
    answer = (
        "Rent increases follow [Muluki Dewani 2074, Sec. 391] and again "
        "[Muluki Dewani 2074, Section 391] [1] [sic] [Citation]. "
        "Precedent [NKP 2078 Decision #10245] (same as [ने.का.प. २०७८, नि.नं. १०२४५]) applies, "
        "alongside [S3], [S99], [W99], [Labour Act 2074, Sec. 391], "
        "[Web: Nepal Gazette Rent Amendment Notice](https://rajpatra.dop.gov.np/notice/391), "
        "and duplicate [Web: Duplicate](https://rajpatra.dop.gov.np/notice/391)."
    )

    chips = extract_grounding_citation_chips(answer, chunks=chunks, web_results=web_hits)
    assert len(chips) == 5

    # 1. Alias-linked statute with bounded snippet & retrieval metadata
    assert chips[0].label == "Muluki Dewani 2074, Sec. 391"
    assert chips[0].chunk_id == "chunk-civil-391"
    assert chips[0].doc_id == "doc-chunk-civil-391"
    assert chips[0].score == pytest.approx(0.94)
    assert chips[0].retrieval_sources == ["dense", "bm25", "section_exact"]
    assert chips[0].snippet is not None and len(chips[0].snippet) <= 280
    assert chips[0].snippet.endswith("...")

    # 2. NKP precedent linked & deduplicated with Nepali NKP #10245
    assert chips[1].source_type == "nkp_precedent"
    assert chips[1].decision_number == "10245"
    assert chips[1].chunk_id == "chunk-nkp-10245"
    assert chips[1].retrieval_sources == ["bm25"]

    # 3. `[S3]` resolved to chunk 3 (`NRB Unified Directives 2080, Rule 15`)
    assert chips[2].source_type == "regulation"
    assert chips[2].chunk_id == "chunk-dir-15"
    assert chips[2].section_num == "15"

    # 4. Unrelated act sharing Sec. 391 must NOT fabricate chunk provenance
    assert chips[3].label == "Labour Act 2074, Sec. 391"
    assert chips[3].chunk_id is None
    assert chips[3].doc_id is None
    assert chips[3].snippet is None
    assert chips[3].retrieval_sources == []
    assert chips[3].score is None

    # 5. Web hit linked via normalized URL and deduplicated
    assert chips[4].source_type == "web"
    assert chips[4].url == "https://rajpatra.dop.gov.np/notice/391"
    assert chips[4].retrieval_sources == ["tavily"]
    assert chips[4].score == pytest.approx(0.86)
    assert "gazette" in (chips[4].snippet or "").lower()

    # Bounding enforcement
    bounded = extract_grounding_citation_chips(answer, chunks=chunks, web_results=web_hits, max_chips=2)
    assert len(bounded) == 2

    # No-fabrication on empty / refusal / non-citation prose
    assert extract_grounding_citation_chips("", chunks=chunks, web_results=web_hits) == []
    assert extract_grounding_citation_chips("   \n\t ", chunks=chunks, web_results=web_hits) == []
    assert (
        extract_grounding_citation_chips(
            "Insufficient statutory context was found in the provided sources.",
            chunks=chunks,
            web_results=web_hits,
        )
        == []
    )

    # Pre-stream context chips deduplicate & preserve chunk + web metadata
    ctx_chips = build_context_citation_chips(chunks=chunks, web_results=web_hits, max_chips=3)
    assert len(ctx_chips) == 3
    assert [c.source_type for c in ctx_chips] == ["statute", "nkp_precedent", "regulation"]


def test_fastapi_chat_and_sse_stream_emit_citation_chips_with_rag_and_web(
    isolated_settings: Settings,
    sample_nepal_law_pdf_bytes: bytes,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    isolated_settings.kilocode_api_key = "kilo-test-key"
    isolated_settings.tavily_api_key = "tvly-test-key"

    grounded_reply = (
        "Under [Nepal Sample Statutes, Sec. 391], rent increases follow a two-year interval, "
        "as reinforced by [NKP 2078 Decision #10245] and "
        "[Web: Nepal Gazette Rent Amendment Notice](https://rajpatra.dop.gov.np/notice/391)."
    )
    stream_pieces = [
        "Under [Nepal Sample Statutes, Sec. 391], rent increases follow a two-year interval, ",
        "as reinforced by [NKP 2078 Decision #10245] and ",
        "[Web: Nepal Gazette Rent Amendment Notice](https://rajpatra.dop.gov.np/notice/391).",
    ]
    _install_fake_openai_chat(
        monkeypatch,
        reply_text=grounded_reply,
        stream_pieces=stream_pieces,
    )

    async def _fake_web_search(self: Any, req: Any) -> WebSearchResponse:
        return WebSearchResponse(
            query=req.query,
            provider="tavily",
            results=[
                WebSearchResult(
                    title="Nepal Gazette Rent Amendment Notice",
                    url="https://rajpatra.dop.gov.np/notice/391",
                    snippet="Official gazette summary on Section 391 house rent notice.",
                    source="tavily",
                    domain="rajpatra.dop.gov.np",
                    score=0.84,
                )
            ],
            total_results=1,
            latency_ms=10.0,
        )

    monkeypatch.setattr(WakilRAGPipeline, "search_web", _fake_web_search)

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
                "query": "Explain Section 391 house rent increase notice rules",
                "use_rag": True,
                "web_search": "always",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
            },
        )
        assert chat_resp.status_code == 200
        chat_json = chat_resp.json()
        assert "citation_chips" in chat_json
        chips = chat_json["citation_chips"]
        assert [c["source_type"] for c in chips] == ["statute", "nkp_precedent", "web"]

        statute_chip = chips[0]
        assert statute_chip["label"] == "Nepal Sample Statutes, Sec. 391"
        assert statute_chip["section_num"] == "391"
        assert statute_chip["chunk_id"]
        assert statute_chip["doc_id"]
        assert statute_chip["snippet"]
        assert len(statute_chip["retrieval_sources"]) >= 1
        assert statute_chip["score"] > 0

        nkp_chip = chips[1]
        assert nkp_chip["decision_number"] == "10245"
        assert nkp_chip["chunk_id"] is None

        web_chip = chips[2]
        assert web_chip["url"] == "https://rajpatra.dop.gov.np/notice/391"
        assert web_chip["retrieval_sources"] == ["tavily"]
        assert web_chip["score"] == pytest.approx(0.84)
        assert "Section 391" in web_chip["snippet"]

        # 2. Streaming POST /api/v1/chat/stream (`meta` + `done` SSE events)
        with client.stream(
            "POST",
            "/api/v1/chat/stream",
            json={
                "query": "Explain Section 391 house rent increase notice rules",
                "use_rag": True,
                "web_search": "always",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
                "stream": True,
            },
        ) as sse_resp:
            assert sse_resp.status_code == 200
            raw_sse = "".join(sse_resp.iter_text())

        events = _parse_sse_events(raw_sse)
        meta_data = json.loads(next(e["data"] for e in events if e.get("event") == "meta"))
        assert "citation_chips" in meta_data
        assert len(meta_data["citation_chips"]) >= 2
        assert any(c.get("section_num") == "391" for c in meta_data["citation_chips"])
        assert any(c.get("source_type") == "web" for c in meta_data["citation_chips"])

        done_data = json.loads(next(e["data"] for e in events if e.get("event") == "done"))
        assert "citation_chips" in done_data
        done_chips = done_data["citation_chips"]
        assert [c["source_type"] for c in done_chips] == ["statute", "nkp_precedent", "web"]
        assert done_chips[0]["chunk_id"]
        assert done_chips[2]["url"] == "https://rajpatra.dop.gov.np/notice/391"


def test_fastapi_chat_and_stream_emit_empty_citation_chips_when_no_rag_refusal(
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
        empty_chat = client.post(
            "/api/v1/chat",
            json={
                "query": "What is the unindexed directive?",
                "use_rag": False,
                "web_search": "off",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
            },
        )
        assert empty_chat.status_code == 200
        assert empty_chat.json()["citation_chips"] == []

        with client.stream(
            "POST",
            "/api/v1/chat/stream",
            json={
                "query": "What is the unindexed directive?",
                "use_rag": False,
                "web_search": "off",
                "llm": {"provider": "kilo", "model": "kilo-auto/free"},
                "stream": True,
            },
        ) as empty_sse:
            assert empty_sse.status_code == 200
            empty_raw = "".join(empty_sse.iter_text())

        empty_events = _parse_sse_events(empty_raw)
        empty_meta = json.loads(next(e["data"] for e in empty_events if e.get("event") == "meta"))
        empty_done = json.loads(next(e["data"] for e in empty_events if e.get("event") == "done"))
        assert empty_meta["citation_chips"] == []
        assert empty_done["citation_chips"] == []
