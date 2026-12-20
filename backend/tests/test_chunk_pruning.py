"""Tests for chunk pruning (duplicates and heading-only fragments)."""

from __future__ import annotations

from app.ingestion.chunker import StatutoryChunk, _prune_redundant_chunks


def _chunk(text: str, *, section: str | None = None, idx: int = 0) -> StatutoryChunk:
    return StatutoryChunk(
        chunk_id=f"chunk-{idx}-{hash(text) & 0xFFFF}",
        doc_id="doc-test",
        text=text,
        act_name="Test Act",
        section_num=section,
        chunk_index=idx,
    )


def test_exact_duplicate_text_is_dropped() -> None:
    body = "दफा ५: यो दफाको पूरा व्यवस्था यहाँ दोहोरिएको छ र यो लामो पाठ हो।"
    chunks = [_chunk(body, section="5", idx=0), _chunk(body, section="5", idx=1)]
    pruned = _prune_redundant_chunks(chunks)
    assert len(pruned) == 1


def test_heading_only_fragment_dropped_when_body_sibling_exists() -> None:
    heading = _chunk("७. इजाजतपत्र िमल्ने अिनध :", section="7", idx=0)
    body = _chunk(
        "७. इजाजतपत्र िमल्ने अिनध : इजाजतपत्र पाउनका लागि देहायका कागजात पेस गर्नुपर्नेछ।",
        section="7",
        idx=1,
    )
    pruned = _prune_redundant_chunks([heading, body])
    assert pruned == [body]


def test_short_section_without_sibling_is_kept() -> None:
    heading = _chunk("१. संक्षिप्त नाम र प्रारम्भ :", section="1", idx=0)
    other = _chunk(
        "दफा ९: यो अर्को दफाको पूर्ण पाठ हो र पर्याप्त लामो छ ताकि सीमा नाघोस्।",
        section="9",
        idx=1,
    )
    pruned = _prune_redundant_chunks([heading, other])
    assert heading in pruned


def test_multi_page_block_chunks_get_estimated_pages() -> None:
    from app.ingestion.chunker import chunk_document
    from app.ingestion.extractors import ExtractedDocument, ExtractedPage

    pages = [
        ExtractedPage(page_number=i, text=(
            f"पृष्ठ {i} को पाठ। " * 60
        ).strip())
        for i in range(1, 4)
    ]
    doc = ExtractedDocument(
        text="\n".join(p.text for p in pages),
        pages=pages,
        page_count=3,
        format="pdf",
        language="NE",
    )
    chunks = chunk_document(
        doc,
        doc_id="doc-pages",
        act_name="कुनै ऐन",
        category="CODES",
        language="NE",
        max_chars=500,
        chunk_overlap=80,
    )
    assert len(chunks) >= 3
    assert chunks[0].page_start == 1
    assert chunks[-1].page_start >= 2, [c.page_start for c in chunks]


def test_chunks_without_section_number_are_only_deduplicated() -> None:
    tiny = _chunk("छोटो पाठ", section=None, idx=0)
    pruned = _prune_redundant_chunks([tiny])
    assert pruned == [tiny]