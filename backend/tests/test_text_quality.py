"""Unit tests for Devanagari repair, quality scoring, and chunk filtering."""

from __future__ import annotations

from types import SimpleNamespace

from app.ingestion.chunker import chunk_document
from app.ingestion.extractors import ExtractedDocument, ExtractedPage
from app.ingestion.text_quality import (
    chunk_text_quality,
    filter_low_quality_chunks,
    repair_devanagari_text,
    score_text_quality,
)

CLEAN_NE = "मुलुकी देवानी संहिता, २०७४ को दफा ३९१ अनुसार भाडा बढाउन सकिन्छ।"


def test_repair_fixes_space_between_signs() -> None:
    assert repair_devanagari_text("नपे ालको") == "नेपालको"
    # matra-space-matra merges; matra-space-consonant is ambiguous
    # (could be a legitimate word gap) and must be left untouched.
    assert repair_devanagari_text("लागू हनु ेछ") == "लागू हुनेछ"
    assert repair_devanagari_text("गर्नु नै") == "गर्नु नै"


def test_repair_moves_leading_i_after_consonant() -> None:
    assert repair_devanagari_text("िवकास") == "विकास"
    assert repair_devanagari_text("िस्थिति") == "स्थिति"


def test_repair_collapses_repeated_glyph_runs() -> None:
    assert repair_devanagari_text("अअअअन्न") == "अन्न"
    assert repair_devanagari_text("कानुननन") == "कानुन"
    # valid conjuncts and doubled consonants (virama-separated) are untouched
    assert repair_devanagari_text("उत्तम सत्ता") == "उत्तम सत्ता"


def test_repair_removes_control_characters() -> None:
    assert repair_devanagari_text("ऐन\u00ad२०४८\ufeff") == "ऐन२०४८"


def test_repair_never_collapses_digits_or_amounts() -> None:
    for amount in ("रु. १०००।–", "रु. २०००।–", "रु. ५०००।-", "सन् २००० मा", "Section 111 of the Act"):
        assert repair_devanagari_text(amount) == amount


def test_repair_does_not_glue_separate_words() -> None:
    # `ि` starts a new word: never merged, so the matra swap stays word-local.
    assert repair_devanagari_text("नपे ालको िनयम") == "नेपालको नियम"
    assert repair_devanagari_text("नेपालको नियम") == "नेपालको नियम"


def test_repair_is_a_fixed_point_on_awkward_inputs() -> None:
    for sample in ("ििछे", "ििि", "नपे ालको", "हनु ेछ", "अअअअ", "कानुननन"):
        once = repair_devanagari_text(sample)
        assert repair_devanagari_text(once) == once, sample


def test_score_penalizes_private_use_and_latin_legacy_garbage() -> None:
    assert score_text_quality("\ue001\ue002\ue003") < 1.0
    assert score_text_quality(CLEAN_NE) >= 0.99
    # one bad Devanagari word in a mostly-English chunk must not zero it out
    mixed = "Section 391 िनयम of the Muluki Civil Code applies to tenants"
    assert 0.5 < score_text_quality(mixed) <= 1.0


def test_repair_leaves_valid_text_unchanged() -> None:
    assert repair_devanagari_text(CLEAN_NE) == CLEAN_NE
    english = "Section 391. Increase in house rent: written notice required."
    assert repair_devanagari_text(english) == english
    assert repair_devanagari_text("") == ""


def test_repair_is_idempotent() -> None:
    once = repair_devanagari_text("नपे ालको िनयम हनु ेछ व्व्व")
    assert repair_devanagari_text(once) == once


def test_score_clean_text_is_high_and_mangled_lower() -> None:
    clean = score_text_quality(CLEAN_NE)
    mangled = score_text_quality("नपे ाल िनयम िनयम िनयम हनु े छ िह िह िह")
    assert clean >= 0.99
    assert mangled < clean


def test_score_catastrophic_text_near_zero() -> None:
    garbage = "ी व्व्व्व्ययययववववस्स्स्थथथापपननन िविववककासस ससिमिमतितत"
    assert score_text_quality(garbage) < 0.5


def test_score_english_is_one_and_empty_is_zero() -> None:
    assert score_text_quality("Section 391 house rent") == 1.0
    assert score_text_quality("") == 0.0


def test_chunk_document_repairs_text_and_stamps_quality() -> None:
    doc = ExtractedDocument(
        text="नपे ालको संविधान\nदफा १: नेपालको संविधान बमोजिम हनु ेछ।",
        pages=[
            ExtractedPage(
                page_number=1,
                text="नपे ालको संविधान\nदफा १: नेपालको संविधान बमोजिम हनु ेछ।",
            )
        ],
        page_count=1,
        format="pdf",
        language="NE",
        title="नेपालको संविधान",
    )
    chunks = chunk_document(
        doc,
        doc_id="doc-test",
        act_name="नेपालको संविधान",
        category="CONSTITUTION",
        language="NE",
        max_chars=1200,
        chunk_overlap=0,
    )
    assert chunks
    joined = "\n".join(c.text for c in chunks)
    assert "नपे ालको" not in joined
    assert "हनु ेछ" not in joined
    for chunk in chunks:
        assert 0.0 <= chunk.metadata["text_quality"] <= 1.0


def test_filter_low_quality_chunks() -> None:
    good = SimpleNamespace(metadata={"text_quality": 0.9}, name="good")
    borderline = SimpleNamespace(metadata={"text_quality": 0.3}, name="borderline")
    bad = SimpleNamespace(metadata={"text_quality": 0.1}, name="bad")
    legacy = SimpleNamespace(metadata={}, name="legacy")

    kept = filter_low_quality_chunks([good, borderline, bad, legacy], 0.25)
    assert [c.name for c in kept] == ["good", "borderline", "legacy"]
    everything = filter_low_quality_chunks([good, bad], 0.0)
    assert len(everything) == 2
    assert chunk_text_quality(good) == 0.9
    assert chunk_text_quality(SimpleNamespace(metadata={"text_quality": "x"})) == 1.0