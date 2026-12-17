"""Unit and FastAPI integration tests for US-33 one-tap verbatim statute copy."""

from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient
from pydantic import ValidationError

from app.api.main import create_app
from app.config import Settings
from app.llm.prompts import format_verbatim_statute_copy
from app.pipeline import WakilRAGPipeline
from app.rag.hybrid_retriever import HybridRetriever
from app.schemas import (
    CategoryEnum,
    RAGSearchResponse,
    RetrievedChunk,
    StatuteCopyRequest,
)

_NEPALI_391 = (
    "दफा ३९१. घरबहाल वृद्धि गर्न सकिने:\n"
    "(१) घरधनीले करार बमोजिम वा दुई वर्ष पूरा भएपछि मात्र बहाल वृद्धि गर्न पाउनेछ।"
)
_ENGLISH_391 = (
    "Section 391. Increase in house rent:\n"
    "(1) The landlord may increase rent only per the agreement or after two years."
)


def _make_chunk(
    *,
    chunk_id: str,
    doc_id: str = "doc-civil-2074",
    act_name: str = "Muluki Civil Code 2074",
    section_num: str | None = "391",
    section_title: str | None = "Section 391. Increase in house rent",
    citation_label: str = "Muluki Civil Code 2074, Sec. 391",
    text: str = _ENGLISH_391,
    language: str = "EN",
    score: float = 0.9,
    metadata: dict[str, Any] | None = None,
) -> RetrievedChunk:
    return RetrievedChunk(
        chunk_id=chunk_id,
        doc_id=doc_id,
        text=text,
        act_name=act_name,
        category=CategoryEnum.CODES,
        language=language,
        section_num=section_num,
        section_title=section_title,
        citation_label=citation_label,
        score=score,
        retrieval_sources=["dense", "bm25"],
        metadata=metadata or {},
    )


def test_statute_copy_request_normalization_and_validation() -> None:
    req = StatuteCopyRequest(
        citation_label="  Muluki Civil Code 2074, Sec. 391  ",
        act_name="  Muluki Civil Code 2074 ",
        section_num=" ३९१ ",
        language="NE",
    )
    assert req.citation_label == "Muluki Civil Code 2074, Sec. 391"
    assert req.act_name == "Muluki Civil Code 2074"
    assert req.section_num == "391"
    assert req.language == "NP"
    assert req.include_attribution is True

    blank_sec = StatuteCopyRequest(citation_label="Constitution Art. 28", section_num="   ")
    assert blank_sec.section_num is None

    with pytest.raises(ValidationError):
        StatuteCopyRequest(citation_label="X", language="FR")  # type: ignore[arg-type]


def test_format_verbatim_statute_copy_bilingual_selection_and_attribution() -> None:
    np_resp = format_verbatim_statute_copy(
        citation_label="Muluki Civil Code 2074, Sec. 391",
        act_name="Muluki Civil Code 2074",
        section_num="३९१",
        section_title="दफा ३९१. घरबहाल वृद्धि",
        language="NP",
        text_np=f"  {_NEPALI_391}  ",
        text_en=_ENGLISH_391,
        include_attribution=True,
    )
    assert np_resp.language == "NP"
    assert np_resp.section_num == "391"
    assert np_resp.verbatim_text == _NEPALI_391
    assert np_resp.attribution == "Muluki Civil Code 2074, Sec. 391"
    assert np_resp.formatted_copy_text == (
        f"{_NEPALI_391}\n— Muluki Civil Code 2074, Sec. 391"
    )
    assert np_resp.has_nepali_text is True
    assert np_resp.has_english_text is True

    en_resp = format_verbatim_statute_copy(
        StatuteCopyRequest(
            citation_label="Muluki Civil Code 2074, Sec. 391",
            act_name="Muluki Civil Code 2074",
            section_num="391",
            language="EN",
            text_np=_NEPALI_391,
            text_en=_ENGLISH_391,
            include_attribution=True,
        )
    )
    assert en_resp.language == "EN"
    assert en_resp.verbatim_text == _ENGLISH_391
    assert en_resp.formatted_copy_text == (
        f"{_ENGLISH_391}\n— Muluki Civil Code 2074, Sec. 391"
    )

    no_attr = format_verbatim_statute_copy(
        citation_label="Muluki Civil Code 2074, Sec. 391",
        language="EN",
        text_en=_ENGLISH_391,
        include_attribution=False,
    )
    assert no_attr.attribution == ""
    assert no_attr.formatted_copy_text == _ENGLISH_391


def test_format_verbatim_statute_copy_raw_fallbacks_and_no_fabrication() -> None:
    # Single-language raw `text` fallback
    raw_np = format_verbatim_statute_copy(
        act_name="Muluki Civil Code 2074",
        section_num="391",
        language="NP",
        text=_NEPALI_391,
    )
    assert raw_np.citation_label == "Muluki Civil Code 2074, Sec. 391"
    assert raw_np.verbatim_text == _NEPALI_391
    assert raw_np.has_nepali_text is True
    assert raw_np.has_english_text is False
    assert raw_np.formatted_copy_text == (
        f"{_NEPALI_391}\n— Muluki Civil Code 2074, Sec. 391"
    )

    # Cross-language authentic fallback when translation is absent (no fabrication)
    np_only_en_tab = format_verbatim_statute_copy(
        citation_label="मुलुकी देवानी संहिता, २०७४, दफा ३९१",
        language="EN",
        text_np=_NEPALI_391,
    )
    assert np_only_en_tab.verbatim_text == _NEPALI_391
    assert np_only_en_tab.has_nepali_text is True
    assert np_only_en_tab.has_english_text is False

    # Missing all texts -> empty verbatim_text and formatted_copy_text (no fabrication)
    empty_resp = format_verbatim_statute_copy(
        StatuteCopyRequest(
            citation_label="Muluki Civil Code 2074, Sec. 391",
            language="NP",
            text_np="   ",
            text_en=None,
            text="",
            include_attribution=True,
        )
    )
    assert empty_resp.verbatim_text == ""
    assert empty_resp.attribution == ""
    assert empty_resp.formatted_copy_text == ""
    assert empty_resp.has_nepali_text is False
    assert empty_resp.has_english_text is False


def test_pipeline_format_statute_copy_uses_supplied_text_without_lookup(
    isolated_settings: Settings,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    pipeline = WakilRAGPipeline(settings=isolated_settings)

    async def _fail_search(*args: Any, **kwargs: Any) -> Any:
        raise AssertionError("rag_search should not run when text is already supplied")

    monkeypatch.setattr(pipeline, "rag_search", _fail_search)

    res = asyncio.run(
        pipeline.format_statute_copy(
            StatuteCopyRequest(
                citation_label="Constitution of Nepal 2072, Art. 28",
                language="EN",
                text_en="Article 28. Right to privacy.",
            )
        )
    )
    assert res.verbatim_text == "Article 28. Right to privacy."
    assert res.formatted_copy_text == (
        "Article 28. Right to privacy.\n— Constitution of Nepal 2072, Art. 28"
    )


def test_pipeline_format_statute_copy_hybrid_lookup_and_non_hallucination(
    isolated_settings: Settings,
    hybrid_retriever: HybridRetriever,
) -> None:
    chunks_to_index = [
        {
            "chunk_id": "11111111-1111-5111-8111-111111111111",
            "doc_id": "doc-civil-en",
            "text": _ENGLISH_391,
            "act_name": "Muluki Civil Code 2074",
            "category": CategoryEnum.CODES.value,
            "language": "EN",
            "section_num": "391",
            "section_title": "Section 391. Increase in house rent",
            "citation_label": "Muluki Civil Code 2074, Sec. 391",
            "chunk_index": 0,
            "metadata": {},
        },
        {
            "chunk_id": "22222222-2222-5222-8222-222222222222",
            "doc_id": "doc-civil-np",
            "text": _NEPALI_391,
            "act_name": "मुलुकी देवानी संहिता, २०७४",
            "category": CategoryEnum.CODES.value,
            "language": "NE",
            "section_num": "391",
            "section_title": "दफा ३९१. घरबहाल वृद्धि",
            "citation_label": "मुलुकी देवानी संहिता, २०७४, दफा ३९१",
            "chunk_index": 0,
            "metadata": {},
        },
        {
            "chunk_id": "33333333-3333-5333-8333-333333333333",
            "doc_id": "doc-labour-106",
            "text": "Section 106. Entitlement to remuneration: Minimum wage rules apply.",
            "act_name": "Labour Act 2074",
            "category": CategoryEnum.CODES.value,
            "language": "EN",
            "section_num": "106",
            "section_title": "Section 106. Entitlement to remuneration",
            "citation_label": "Labour Act 2074, Sec. 106",
            "chunk_index": 0,
            "metadata": {},
        },
        {
            "chunk_id": "44444444-4444-5444-8444-444444444444",
            "doc_id": "doc-nkp-10245",
            "text": "NKP 2078 Decision #10245 (Full Bench): Written notice is mandatory before rent increase.",
            "act_name": "Nepal Kanoon Patrika 2078",
            "category": CategoryEnum.NKP.value,
            "language": "EN",
            "section_num": None,
            "section_title": "Decision #10245",
            "citation_label": "NKP 2078 Decision #10245",
            "chunk_index": 0,
            "metadata": {"decision_number": "10245"},
        },
    ]
    asyncio.run(hybrid_retriever.index_chunks(chunks_to_index))
    pipeline = WakilRAGPipeline(settings=isolated_settings, retriever=hybrid_retriever)

    # Lookup NP verbatim text using English citation label
    np_res = asyncio.run(
        pipeline.format_statute_copy(
            StatuteCopyRequest(
                citation_label="Muluki Civil Code 2074, Sec. 391",
                language="NP",
            )
        )
    )
    assert np_res.verbatim_text == _NEPALI_391
    assert np_res.has_nepali_text is True
    assert np_res.has_english_text is True
    assert np_res.section_num == "391"
    assert np_res.formatted_copy_text == (
        f"{_NEPALI_391}\n— Muluki Civil Code 2074, Sec. 391"
    )

    # Lookup EN verbatim text using act_name + Devanagari section_num only
    en_res = asyncio.run(
        pipeline.format_statute_copy(
            StatuteCopyRequest(
                citation_label="",
                act_name="Muluki Civil Code 2074",
                section_num="३९१",
                language="EN",
            )
        )
    )
    assert en_res.verbatim_text == _ENGLISH_391
    assert en_res.citation_label == "Muluki Civil Code 2074, Sec. 391"
    assert en_res.formatted_copy_text == (
        f"{_ENGLISH_391}\n— Muluki Civil Code 2074, Sec. 391"
    )

    # Wrong act for existing section 391 -> MUST NOT hallucinate Muluki Civil Code text
    wrong_act = asyncio.run(
        pipeline.format_statute_copy(
            StatuteCopyRequest(
                citation_label="Labour Act 2074, Sec. 391",
                language="EN",
            )
        )
    )
    assert wrong_act.verbatim_text == ""
    assert wrong_act.formatted_copy_text == ""

    # Completely missing statute -> zero fabrication
    missing = asyncio.run(
        pipeline.format_statute_copy(
            StatuteCopyRequest(
                citation_label="Nonexistent Act 2099, Sec. 999",
                language="NP",
            )
        )
    )
    assert missing.verbatim_text == ""
    assert missing.formatted_copy_text == ""

    # Empty identifier request -> returns empty without hallucinating
    blank = asyncio.run(pipeline.format_statute_copy(StatuteCopyRequest()))
    assert blank.verbatim_text == ""
    assert blank.formatted_copy_text == ""

    # NKP Supreme Court decision lookup works via decision number matching
    nkp_res = asyncio.run(
        pipeline.format_statute_copy(
            StatuteCopyRequest(
                citation_label="NKP 2078 Decision #10245",
                language="EN",
            )
        )
    )
    assert "Written notice is mandatory before rent increase." in nkp_res.verbatim_text
    assert nkp_res.formatted_copy_text.endswith("\n— NKP 2078 Decision #10245")


def test_pipeline_format_statute_copy_bm25_fallback_on_dense_error(
    isolated_settings: Settings,
) -> None:
    pipeline = WakilRAGPipeline(settings=isolated_settings)
    calls: list[bool] = []

    async def _flaky_rag_search(req: Any) -> RAGSearchResponse:
        calls.append(req.use_dense)
        if req.use_dense:
            raise RuntimeError("Qdrant unavailable")
        return RAGSearchResponse(
            query=req.query,
            results=[
                _make_chunk(
                    chunk_id="bm25-only-391",
                    language="BILINGUAL",
                    text=_NEPALI_391,
                    metadata={"text_np": _NEPALI_391, "text_en": _ENGLISH_391},
                )
            ],
            total_results=1,
        )

    pipeline.rag_search = _flaky_rag_search  # type: ignore[method-assign]

    res = asyncio.run(
        pipeline.format_statute_copy(
            StatuteCopyRequest(
                citation_label="Muluki Civil Code 2074, Sec. 391",
                language="NP",
            )
        )
    )
    assert calls == [True, False]
    assert res.verbatim_text == _NEPALI_391
    assert res.has_nepali_text is True
    assert res.has_english_text is True


def test_fastapi_statute_copy_endpoint_direct_and_rag_lookup(
    isolated_settings: Settings,
    tmp_path: Path,
) -> None:
    app = create_app(settings=isolated_settings)

    with TestClient(app) as client:
        # 1. Direct bilingual formatting via HTTP
        direct_np = client.post(
            "/api/v1/rag/statute-copy",
            json={
                "citation_label": "Muluki Civil Code 2074, Sec. 391",
                "act_name": "Muluki Civil Code 2074",
                "section_num": "३९१",
                "language": "NP",
                "text_np": _NEPALI_391,
                "text_en": _ENGLISH_391,
                "include_attribution": True,
            },
        )
        assert direct_np.status_code == 200
        body_np = direct_np.json()
        assert body_np["language"] == "NP"
        assert body_np["section_num"] == "391"
        assert body_np["verbatim_text"] == _NEPALI_391
        assert body_np["attribution"] == "Muluki Civil Code 2074, Sec. 391"
        assert body_np["formatted_copy_text"] == (
            f"{_NEPALI_391}\n— Muluki Civil Code 2074, Sec. 391"
        )
        assert body_np["has_nepali_text"] is True
        assert body_np["has_english_text"] is True

        # 2. Attribution disabled
        no_attr = client.post(
            "/api/v1/rag/statute-copy",
            json={
                "citation_label": "Muluki Civil Code 2074, Sec. 391",
                "language": "EN",
                "text_en": _ENGLISH_391,
                "include_attribution": False,
            },
        )
        assert no_attr.status_code == 200
        assert no_attr.json()["attribution"] == ""
        assert no_attr.json()["formatted_copy_text"] == _ENGLISH_391

        # 3. Ingest statute text file and verify lookup fallback over HTTP
        statute_file = tmp_path / "muluki_391.txt"
        statute_file.write_text(
            "मुलुकी देवानी संहिता, २०७४\n"
            f"{_NEPALI_391}\n",
            encoding="utf-8",
        )
        ingest_resp = client.post(
            "/api/v1/ingest/path",
            json={
                "path": str(statute_file),
                "category": "CODES",
                "act_name": "Muluki Civil Code 2074",
            },
        )
        assert ingest_resp.status_code == 200

        lookup_resp = client.post(
            "/api/v1/rag/statute-copy",
            json={
                "citation_label": "Muluki Civil Code 2074, Sec. 391",
                "language": "NP",
            },
        )
        assert lookup_resp.status_code == 200
        lookup_body = lookup_resp.json()
        assert "दफा ३९१" in lookup_body["verbatim_text"]
        assert lookup_body["has_nepali_text"] is True
        assert lookup_body["formatted_copy_text"].endswith(
            "\n— Muluki Civil Code 2074, Sec. 391"
        )

        # 4. Nonexistent statute returns empty verbatim_text without hallucination
        missing_resp = client.post(
            "/api/v1/rag/statute-copy",
            json={
                "citation_label": "Unknown Statute 2099, Sec. 999",
                "language": "EN",
            },
        )
        assert missing_resp.status_code == 200
        assert missing_resp.json()["verbatim_text"] == ""
        assert missing_resp.json()["formatted_copy_text"] == ""

        # 5. Invalid language rejected cleanly with 422
        bad_lang = client.post(
            "/api/v1/rag/statute-copy",
            json={
                "citation_label": "Muluki Civil Code 2074, Sec. 391",
                "language": "FR",
            },
        )
        assert bad_lang.status_code == 422
