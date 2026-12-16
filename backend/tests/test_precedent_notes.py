"""Unit tests for US-32 Supreme Court precedent note linking (`app.precedent_notes`)."""

from __future__ import annotations

import pytest
from pydantic import ValidationError

from app.precedent_notes import (
    attach_precedent_notes,
    build_precedent_note,
    chunk_links_to_precedent,
    is_precedent_chunk,
    notes_for_target,
)
from app.schemas import (
    CategoryEnum,
    ChatResponse,
    RetrievedChunk,
    SupremeCourtPrecedentNote,
)


def _code_chunk(
    *,
    chunk_id: str = "code-391",
    act_name: str = "Muluki Civil Code 2074",
    section_num: str = "391",
    text: str = "Section 391. Increase in house rent with prior written notice.",
    metadata: dict | None = None,
) -> RetrievedChunk:
    return RetrievedChunk(
        chunk_id=chunk_id,
        doc_id="doc-civil-code",
        text=text,
        act_name=act_name,
        category=CategoryEnum.CODES,
        language="EN",
        section_num=section_num,
        section_title=f"Section {section_num}",
        citation_label=f"{act_name}, Sec. {section_num}",
        metadata=metadata or {},
    )


def _nkp_chunk(
    *,
    chunk_id: str = "nkp-391",
    text: str = (
        "NKP 2078 Decision #10245 (Full Bench): interpreting Sec. 391 of the "
        "Muluki Civil Code 2074, the Supreme Court held rent may be increased "
        "only after written notice."
    ),
    metadata: dict | None = None,
    section_num: str | None = None,
) -> RetrievedChunk:
    return RetrievedChunk(
        chunk_id=chunk_id,
        doc_id="doc-nkp-2078",
        text=text,
        act_name="Nepal Kanoon Patrika 2078",
        category=CategoryEnum.NKP,
        language="EN",
        section_num=section_num,
        citation_label="NKP 2078 Decision #10245",
        metadata=metadata or {},
    )


def test_schema_requires_decision_number_and_strips_text() -> None:
    note = SupremeCourtPrecedentNote(
        decision_number="  NKP 2078 Decision #10245  ",
        bench_type=" Full Bench ",
        summary_np="  सारांश  ",
    )
    assert note.decision_number == "NKP 2078 Decision #10245"
    assert note.bench_type == "Full Bench"
    assert note.summary_np == "सारांश"
    with pytest.raises(ValidationError):
        SupremeCourtPrecedentNote(decision_number="   ")


def test_retrieved_chunk_defaults_to_no_precedent_notes() -> None:
    chunk = _code_chunk()
    assert chunk.precedent_notes == []
    dumped = chunk.model_dump(mode="json")
    assert dumped["precedent_notes"] == []


def test_is_precedent_chunk_detects_nkp_category_and_metadata_flag() -> None:
    assert is_precedent_chunk(_nkp_chunk()) is True
    assert is_precedent_chunk(_code_chunk()) is False
    flagged = _code_chunk(metadata={"is_precedent": True})
    assert is_precedent_chunk(flagged) is True


def test_links_nkp_chunk_mentioning_section_and_act() -> None:
    target = _code_chunk()
    nkp = _nkp_chunk()
    assert chunk_links_to_precedent(nkp, target) is True

    notes = notes_for_target(target, [nkp])
    assert len(notes) == 1
    assert notes[0].decision_number == "NKP 2078 Decision #10245"
    assert notes[0].bench_type == "Full Bench"
    assert notes[0].linked_act_name == "Muluki Civil Code 2074"
    assert notes[0].linked_section_num == "391"
    assert "rent may be increased" in notes[0].summary_en


def test_links_via_explicit_metadata_decision_bench_and_summaries() -> None:
    target = _code_chunk()
    nkp = _nkp_chunk(
        chunk_id="nkp-meta",
        text="Precedent text without explicit section mention.",
        metadata={
            "decision_number": "NKP 2080 Decision #555",
            "bench_type": "Division Bench",
            "linked_section_num": "391",
            "linked_act_name": "Muluki Civil Code 2074",
            "summary_en": "English holding summary.",
            "summary_np": "नेपाली सारांश।",
        },
    )
    note = build_precedent_note(nkp, target)
    assert note.decision_number == "NKP 2080 Decision #555"
    assert note.bench_type == "Division Bench"
    assert note.summary_en == "English holding summary."
    assert note.summary_np == "नेपाली सारांश।"


def test_does_not_link_nkp_for_a_different_section() -> None:
    target = _code_chunk(section_num="391")
    other = _nkp_chunk(
        chunk_id="nkp-392",
        text=(
            "NKP 2079 Decision #9 (Single Bench): Sec. 392 of the Muluki "
            "Civil Code 2074 deals with termination of tenancy."
        ),
    )
    assert chunk_links_to_precedent(other, target) is False
    assert notes_for_target(target, [other]) == []


def test_does_not_link_nkp_for_a_different_act() -> None:
    target = _code_chunk(act_name="Muluki Civil Code 2074", section_num="391")
    other = _nkp_chunk(
        chunk_id="nkp-labour-391",
        text=(
            "NKP 2077 Decision #3: Sec. 391 of the Labour Act 2074 on "
            "remuneration disputes."
        ),
    )
    assert chunk_links_to_precedent(other, target) is False


def test_non_nkp_chunks_are_never_precedent_sources() -> None:
    target = _code_chunk()
    lookalike = _code_chunk(
        chunk_id="code-391b",
        text="NKP 2078 Decision #10245 discusses Sec. 391 Muluki Civil Code 2074.",
    )
    assert notes_for_target(target, [lookalike]) == []


def test_embedded_target_metadata_notes_take_precedence() -> None:
    target = _code_chunk(
        metadata={
            "precedent_notes": [
                {
                    "decision_number": "NKP 2081 Decision #42",
                    "bench_type": "Full Bench",
                    "summary_en": "Embedded holding.",
                }
            ]
        }
    )
    notes = notes_for_target(target, [_nkp_chunk()])
    assert [n.decision_number for n in notes] == ["NKP 2081 Decision #42"]


def test_notes_deduplicated_by_decision_and_capped() -> None:
    target = _code_chunk()
    first = _nkp_chunk()
    duplicate = _nkp_chunk(chunk_id="nkp-391-dup")
    extras = [
        _nkp_chunk(
            chunk_id=f"nkp-extra-{i}",
            text=(
                f"NKP 2078 Decision #200{i} (Division Bench): Sec. 391 of "
                "the Muluki Civil Code 2074 interpreted again."
            ),
            metadata={"decision_number": f"NKP 2078 Decision #200{i}"},
        )
        for i in range(4)
    ]
    notes = notes_for_target(target, [first, duplicate, *extras])
    decisions = [n.decision_number for n in notes]
    assert decisions[0] == "NKP 2078 Decision #10245"
    assert len(decisions) == len(set(decisions))
    assert len(notes) <= 3


def test_attach_precedent_notes_copies_without_mutating_originals() -> None:
    target = _code_chunk()
    nkp = _nkp_chunk()
    attached = attach_precedent_notes([target], supplementary=[nkp])
    assert target.precedent_notes == []
    assert len(attached) == 1
    assert attached[0].precedent_notes[0].decision_number == "NKP 2078 Decision #10245"

    unlinked = attach_precedent_notes([target])
    assert unlinked[0].precedent_notes == []


def test_attach_leaves_nkp_chunks_untouched() -> None:
    nkp = _nkp_chunk()
    attached = attach_precedent_notes([_code_chunk(), nkp])
    assert attached[1] is nkp
    assert attached[1].precedent_notes == []


def test_chat_response_serializes_attached_precedent_notes() -> None:
    attached = attach_precedent_notes([_code_chunk()], [_nkp_chunk()])
    response = ChatResponse(
        answer="Rent rules.",
        citations=attached,
    )
    dumped = response.model_dump(mode="json")
    notes = dumped["citations"][0]["precedent_notes"]
    assert notes[0]["decision_number"] == "NKP 2078 Decision #10245"
    assert notes[0]["linked_section_num"] == "391"