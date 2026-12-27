"""Unit tests for cross-lingual embedding grounding verifier and NKP hybrid RRF fusion."""

from __future__ import annotations

import asyncio
from typing import Any

from app.rag.grounding_verifier import (
    verify_answer_grounding,
    verify_answer_grounding_with_embeddings,
)


class _FakeEmbedder:
    """Deterministic unit-vector embedder mimicking cross-lingual similarity."""

    async def embed_documents(self, texts: list[str]) -> list[list[float]]:
        out: list[list[float]] = []
        for t in texts:
            low = t.lower()
            if "evict" in low or "vacate" in low or "निष्कासन" in t or "घर खाली" in t:
                out.append([0.95, 0.25, 0.0, 0.0])
            elif "mars" in low or "spaceship" in low:
                out.append([0.0, 0.0, 0.99, 0.05])
            else:
                out.append([0.5, 0.5, 0.5, 0.5])
        return out


def test_crosslingual_embedding_verifier_rescues_faithful_en_claim_on_np_source() -> None:
    report = asyncio.run(
        verify_answer_grounding_with_embeddings(
            "A landlord must give statutory advance notice before requesting eviction of a tenant [Muluki Civil Code 2074, Sec. 404].",
            citations=[
                {
                    "citation_label": "Muluki Civil Code 2074, Sec. 404",
                    "act_name": "Muluki Civil Code 2074",
                    "section_num": "404",
                    "text": "भाडावालाले घर खाली गर्नुअघि सूचना जारी गरी प्रक्रिया पूरा गर्नुपर्नेछ।",
                }
            ],
            embedding_provider=_FakeEmbedder(),
        )
    )
    assert report["entailment_method"] == "embedding_crosslingual"
    assert report["semantic_support_score"] == 1.0
    assert report["status"] == "verified"


def test_crosslingual_embedding_verifier_flags_unrelated_hallucinated_claim() -> None:
    report = asyncio.run(
        verify_answer_grounding_with_embeddings(
            "A landlord must give notice before eviction [Muluki Civil Code 2074, Sec. 404]. "
            "Citizens must also register every spaceship landing on Mars with the ward office [Muluki Civil Code 2074, Sec. 404].",
            citations=[
                {
                    "citation_label": "Muluki Civil Code 2074, Sec. 404",
                    "act_name": "Muluki Civil Code 2074",
                    "section_num": "404",
                    "text": "भाडावालाले घर खाली गर्नुअघि सूचना जारी गरी प्रक्रिया पूरा गर्नुपर्नेछ।",
                }
            ],
            embedding_provider=_FakeEmbedder(),
        )
    )
    assert report["entailment_method"] == "embedding_crosslingual"
    assert report["semantic_support_score"] < 1.0
    assert any("sim=" in s for s in report["unsupported_sentences"])


def test_lexical_verifier_still_works_without_embedder() -> None:
    report = verify_answer_grounding(
        "Under Section 9999, the fine is NPR 50,000.",
        citations=[{"citation_label": "Muluki Civil Code 2074, Sec. 404", "text": "Notice period is 15 days."}],
    )
    assert report["status"] == "ungrounded"
    assert "Sec/Art 9999" in report["unverified_claims"]
    assert "NPR 50,000" in report["unverified_claims"]


def test_repealed_statute_map_expands_to_prevailing_nepal_acts() -> None:
    from app.rag.query_enhancer import detect_query_concepts

    _, acts_contract = detect_query_concepts("Under Contract Act 2056, what is the breach remedy?")
    assert any("Muluki Civil Code 2074" in a for a in acts_contract)

    _, acts_labour = detect_query_concepts("श्रम ऐन २०४८ अनुसार उपदान कति पाइन्छ?")
    assert any("2074" in a for a in acts_labour)

    _, acts_state = detect_query_concepts("Which code replaced the State Cases Act 2049?")
    assert any("Muluki Criminal Procedure Code 2074" in a for a in acts_state)

    _, acts_insurance = detect_query_concepts("बिमा ऐन २०४९ खारेज भएर कुन ऐन लागू भयो?")
    assert any("Insurance Act 2079" in a for a in acts_insurance)
