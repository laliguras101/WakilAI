"""Tests for `scripts/prepare_law_corpus.py` quality gates, Constitution structuring, and slice merging."""

from __future__ import annotations

from pathlib import Path

import pytest

from scripts.prepare_law_corpus import (
    _GEMINI_SYSTEM_PROMPT,
    _merge_converted_slices,
    _structure_constitution_en,
    find_script_leaks,
    is_corrupt_nepali_text,
    normalize_devanagari_text,
    validate_markdown,
)


def _make_section_block(sec_num: str, body: str, *, heading: str | None = None) -> str:
    head = heading or f"## Section {sec_num}: Provision {sec_num}"
    return (
        f"{head}\n\n"
        "- @act: Sample Nepal Act, 2079\n"
        "- @act_ne: नमूना नेपाल ऐन, २०७९\n"
        f"- @section: Section {sec_num}\n"
        f"- @section_ne: दफा {sec_num}\n"
        f"- @title: Provision {sec_num}\n"
        "- @part: General\n"
        "- @source_language: ne\n\n"
        f"{body}\n"
    )


@pytest.mark.parametrize(
    "sample",
    [
        "तोकिएιδए बमोजिम हुनेछ।",        # Greek
        "नپर्ने गरी व्यवस्था गरिएको छ।",   # Arabic
        "खטाइएको कर्मचारीले काम गर्नेछ।",   # Hebrew
        "संस्थासँग าส समन्वय गर्नेछ।",      # Thai
        "(ख) ྈ ........................",   # Tibetan
        "सम्पत्ति리의 विवरण पेश गर्नेछ।",    # Korean Hangul
        "आर्थिक वर्ष ելի मा लागू हुनेछ।",   # Armenian
        "बृहत्तर क्षेत्र ọ विकास समिति।",   # Latin Extended Additional
        "जम्मा रकम चलाun पाइने छैन।",       # Glued ASCII inside Devanagari
        "प्रस्तावना M नेपाल कानून आयोग",    # Preeti colon M artifact
    ],
)
def test_cross_script_and_preeti_leak_detection(sample: str) -> None:
    assert find_script_leaks(sample) or is_corrupt_nepali_text(sample)


def test_clean_nepali_and_nlc_symbols_not_flagged() -> None:
    clean_text = (
        "प्रमाणीकरण र प्रकाशन मिति: २०७९।०६।०३\n"
        "जम्मा सेवा अवधि X मासिक पारिश्रमिक / ५०\n"
        "⊕ दोस्रो संशोधनद्वारा थप ।\n"
        "(3) Other provisions vis-à-vis the meetings shall be as prescribed.\n"
    )
    assert find_script_leaks(clean_text) == []
    assert is_corrupt_nepali_text(clean_text) is False


@pytest.mark.parametrize(
    "corrupt_sample",
    [
        "विमानस्थल दस्तुर ननयमािली, २०६७ को नमनत र प्रारम्ि सम्बन्धी व्यवस्था।",
        "यस ऐनले ददएको अनिकार प्रयोग गरी गररएको काम।",
        "किधव्य र अमधकार सम्बन्धी यवषयमा सवधसामान्य नीति सयकनेछ।",
        "प्रस्र् : नेपालको आर्थिक विकासका लागि।",
        "परिच्छेद १ मात्र त्रुटिपूर्ण पररच्छेद हो।",  # Single isolated hit must still fail (>=1)
        "प्रस्तावना M नेपाल = .............. निर सरकारी लगानी।",
        "पु¥क आवश्यक व्यवस्था गर्नेछ।",
    ],
)
def test_corrupt_nepali_single_hit_rejected(corrupt_sample: str) -> None:
    assert is_corrupt_nepali_text(corrupt_sample) is True


def test_normalize_devanagari_repairs_preeti_yen_reph() -> None:
    repaired = normalize_devanagari_text("पु¥याउन र ¥याफ्टिङ् तथा ठह¥याएको")
    assert repaired == "पुर्\u200dयाउन र र्\u200dयाफ्टिङ् तथा ठहर्\u200dयाएको"
    assert is_corrupt_nepali_text("सहयोग पु¥याउन आवश्यक छ।") is False


def test_structure_constitution_en_parses_wrapped_and_uncoloned_articles() -> None:
    raw = (
        "Date of Publication in Nepal Gazette\n"
        "September 20, 2015\n"
        "Amendments:\n"
        "**1. The Constitution of Nepal (First Amendment), 2016 February 28, 2016**\n"
        "Preamble:\n"
        "WE, THE SOVEREIGN PEOPLE OF NEPAL;\n"
        "## Part-1\n"
        "Preliminary\n"
        "**1. Constitution as the Fundamental Law: (1) This Constitution is the fundamental law.**\n"
        "## Part-8\n"
        "Federal Executive\n"
        "**96. Deputy Prime Minister, Minister, Minister of State and Assistant Minister entitled to**\n"
        "take part in both Houses: They shall be entitled to attend both Houses.\n"
        "## Part-23\n"
        "Public Service Commission\n"
        "**242. Public Service Commission (1) There shall be a Public Service Commission of Nepal,**\n"
        "consisting of the Chairperson and four other Members.\n"
        "## Part-24\n"
        "Election Commission\n"
        "**245. Election Commission (1) There shall be an Election Commission of Nepal, consisting**\n"
        "of a Chief Commissioner and four other Commissioners.\n"
        "## Schedule-4\n"
        "**1. Taplejung 1. Saptari**\n"
    )
    structured = _structure_constitution_en(raw)
    assert "## Article 1: Constitution as the Fundamental Law" in structured
    assert "## Article 96: Deputy Prime Minister, Minister, Minister of State and Assistant Minister entitled to take part in both Houses" in structured
    assert "## Article 242: Public Service Commission" in structured
    assert "## Article 245: Election Commission" in structured
    assert "## Schedule-4" in structured
    assert "## Article 1: The Constitution of Nepal" not in structured
    assert "## Article 1: Taplejung" not in structured


def test_structure_constitution_en_full_corpus_if_present() -> None:
    src = Path(r"D:\DATA For WAkil\law_commission_md\Constitution\Constitution-of-Nepal.md")
    if not src.is_file():
        pytest.skip("Local corpus Constitution-of-Nepal.md not present")
    structured = _structure_constitution_en(src.read_text(encoding="utf-8"))
    for expected in (96, 129, 143, 149, 150, 189, 215, 224, 239, 242, 245, 268, 271):
        assert f"- @section: Article {expected}\n" in structured
    for n in range(1, 309):
        assert f"- @section: Article {n}\n" in structured
    for s in range(1, 10):
        assert f"- @section: Schedule-{s}\n" in structured


def test_merge_converted_slices_stitches_continued_and_adds_separators() -> None:
    slice1 = (
        _make_section_block("1", "(1) यस ऐनको नाम नमूना ऐन हुनेछ र तुरुन्त प्रारम्भ हुनेछ।")
        + "\n"  # Missing `---` before Section 2!
        + _make_section_block("2", "(क) 'समिति' भन्नाले दफा ३ बमोजिमको समिति सम्झनु पर्छ।")
    )
    slice2 = (
        "## Section cont: Continued\n\n"
        "- @act: Sample Nepal Act, 2079\n"
        "- @section: Continued\n"
        "- @part: General\n\n"
        "(ख) 'अध्यक्ष' भन्नाले समितिको अध्यक्ष सम्झनु पर्छ।\n\n"
        "---\n\n"
        + _make_section_block("3", "(१) समितिको गठन तोकिए बमोजिम हुनेछ।")
        + "\n---\n\n"
        "## Section 3 (2): Continued\n\n"
        "- @act: Sample Nepal Act, 2079\n"
        "- @section: Section 3\n"
        "- @part: General\n\n"
        "(२) समितिको बैठक अध्यक्षले बोलाउनेछ।\n"
    )
    merged = _merge_converted_slices([slice1, slice2])
    assert "Continued" not in merged
    assert "- @section: Continued" not in merged
    assert "(ख) 'अध्यक्ष' भन्नाले" in merged
    assert "(२) समितिको बैठक अध्यक्षले बोलाउनेछ।" in merged
    assert merged.count("\n---\n") == 2
    ok, chunks_n, reason = validate_markdown(merged, "Acts/sample.md")
    assert ok, reason
    assert chunks_n == 3


@pytest.mark.parametrize(
    "bad_body,expected_prefix",
    [
        (
            _make_section_block("1", "*(Note: Due to the length of the Act, the remaining sections 2-20 are omitted for brevity.)*"),
            "llm_truncation:",
        ),
        (
            _make_section_block("1", "यो दफाको पूर्ण पाठ यहाँ छ।")
            + "\n---\n\n"
            + "## Section 2: Empty Section\n\n- @act: Sample\n- @section: Section 2\n",
            "empty_section:",
        ),
        (
            _make_section_block("1", "यो दफाको पूर्ण पाठ कम्तीमा साठी अक्षरभन्दा बढी लामो छ र कानूनी व्यवस्था समेट्दछ।")
            + "\n---\n\n"
            + _make_section_block("1", "यो दफाको पूर्ण पाठ कम्तीमा साठी अक्षरभन्दा बढी लामो छ र कानूनी व्यवस्था समेट्दछ।"),
            "duplicate_block:",
        ),
        (
            _make_section_block("1", "छोटो पाठ।")
            + "\n---\n\n"
            + "## Section cont: Continued\n\n- @section: Continued\n\nजारी पाठ।",
            "unmerged_continued_block",
        ),
    ],
)
def test_validate_markdown_rejects_truncation_empty_duplicate_and_continued(
    bad_body: str, expected_prefix: str
) -> None:
    ok, _, reason = validate_markdown(bad_body, "Acts/sample.md")
    assert ok is False
    assert reason.startswith(expected_prefix)


def test_validate_markdown_rejects_low_density_and_prompt_has_p1_and_schedule_mandates() -> None:
    short_for_20p = _make_section_block("1", "यो बीस पृष्ठको ऐनको अत्यन्तै छोटो र अपूर्ण पाठ मात्र हो जसमा बाँकी दफाहरू छुटेका छन्।")
    ok, _, reason = validate_markdown(short_for_20p, "Acts/sample.md", page_count=20)
    assert ok is False
    assert reason.startswith("low_density:")

    assert "सालको ऐन नं." in _GEMINI_SYSTEM_PROMPT
    assert "लालमोहर र प्रकाशन मिति" in _GEMINI_SYSTEM_PROMPT
    assert "Schedule-4" in _GEMINI_SYSTEM_PROMPT
