"""Offline verified Nepal Law Commission statute lookup store (`US-30`, `US-34`)."""

from __future__ import annotations

import re
from typing import Optional

from app.schemas import (
    CanvasInsertCitationRequest,
    CanvasInsertCitationResponse,
    StatuteDetailResponse,
    StatutePrecedentSchema,
)

_DEVANAGARI_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")
_SECTION_REGEX = re.compile(
    r"(?:sec\.?|section|art\.?|article|dafa|dhara|दफा|धारा)\s*([0-9०-९]+)",
    re.IGNORECASE,
)
_NKP_DECISION_REGEX = re.compile(
    r"(?:decision|dec\.?|निर्णय)\s*#?\s*([0-9०-९]+)",
    re.IGNORECASE,
)


def normalize_citation_key(raw: str) -> str:
    """Normalize a citation string into a lowercase ASCII lookup key."""
    ascii_text = raw.strip().translate(_DEVANAGARI_DIGITS).lower()
    cleaned = re.sub(r"[\[\](),.#]+", " ", ascii_text)
    return re.sub(r"\s+", " ", cleaned).strip()


def _detect_act_key(raw: str) -> tuple[str, Optional[str]]:
    normalized = raw.strip().translate(_DEVANAGARI_DIGITS)
    lower = normalized.lower()

    if "nkp" in lower or "नेकाप" in raw:
        m = _NKP_DECISION_REGEX.search(normalized)
        return "nkp", m.group(1) if m else None

    sec_match = _SECTION_REGEX.search(normalized)
    number = sec_match.group(1) if sec_match else None

    if "dewani" in lower or "civil code" in lower or "देवानी" in raw:
        return "muluki civil code 2074", number
    if "faujdari" in lower or "penal" in lower or "criminal" in lower or "फौजदारी" in raw:
        return "muluki penal code 2074", number
    if "constitution" in lower or "samvidhan" in lower or "संविधान" in raw:
        return "constitution of nepal 2072", number
    if "labour" in lower or "labor" in lower or "श्रम" in raw:
        return "labour act 2074", number
    return normalize_citation_key(raw), number


STATUTE_CATALOG: list[StatuteDetailResponse] = [
    StatuteDetailResponse(
        id="muluki_civil_2074_383",
        citation_label="Muluki Dewani 2074, Sec. 383",
        kind="STATUTE",
        provenance_source="Nepal Law Commission",
        act_name="Muluki Civil Code, 2074",
        act_name_nepali="मुलुकी देवानी संहिता, २०७४",
        act_no="Act No. 32 of 2074 BS",
        chapter="Part 5, Chapter 9 (House Rent)",
        section_number="383",
        section_title="Residential Lease Agreement Requirement",
        verbatim_nepali=(
            "दफा ३८३ — घरबहाल सम्झौता गर्नुपर्ने: (१) कुनै व्यक्तिले आफ्नो घर वा घरको कुनै भाग "
            "अर्को व्यक्तिलाई बहालमा दिँदा यस परिच्छेदको अधीनमा रही लिखित सम्झौता गर्नुपर्नेछ। "
            "(२) मासिक बीस हजार रुपैयाँभन्दा बढी बहाल हुने घरबहाल सम्झौता सम्बन्धित स्थानीय तहमा अभिलेख राख्नुपर्नेछ।"
        ),
        authorized_english=(
            "Section 383 — Requirement of House Rent Agreement: (1) Where any person rents out "
            "his or her house or any portion thereof to another person, a written agreement shall "
            "be executed subject to this Chapter. (2) Any residential lease exceeding NPR 20,000 "
            "per month shall be registered with the concerned Local Level."
        ),
        precedent_note=StatutePrecedentSchema(
            decision_id="NKP 2078, Vol. 63, Decision #10245",
            bench_type="Division Bench",
            year_bs="2078",
            summary=(
                "Held that landlords remain bound to refund verified security deposits and provide "
                "statutory notice even where the parties delayed formal local-level registration."
            ),
            nepali_summary=(
                "सम्झौता स्थानीय तहमा अभिलेख नराखिए तापनि प्रमाणित धरौटी फिर्ता तथा कानुनी "
                "पूर्वसूचनाको दायित्वबाट घरधनी मुक्त नहुने ठहर।"
            ),
        ),
        source_url="https://lawcommission.gov.np/en/?cat=89",
    ),
    StatuteDetailResponse(
        id="muluki_civil_2074_386",
        citation_label="Muluki Dewani 2074, Sec. 386",
        kind="STATUTE",
        provenance_source="Nepal Law Commission",
        act_name="Muluki Civil Code, 2074",
        act_name_nepali="मुलुकी देवानी संहिता, २०७४",
        act_no="Act No. 32 of 2074 BS",
        chapter="Part 5, Chapter 9 (House Rent)",
        section_number="386",
        section_title="Written Notice & Termination of Tenancy",
        verbatim_nepali=(
            "दफा ३८६ — बहाल सम्झौता अन्त्य र सूचना: (१) घरधनीले बहालवालालाई घर खाली गराउनुपर्दा "
            "कम्तीमा पैंतीस दिनको लिखित पूर्वसूचना दिनुपर्नेछ। (२) बहाल रकम समयमा नबुझाएमा लिखित "
            "सूचना दिई पन्ध्र दिनको सुध्रिने अवसर प्रदान गर्नुपर्नेछ।"
        ),
        authorized_english=(
            "Section 386 — Termination of Lease & Written Notice: (1) A landlord seeking to vacate "
            "leased premises must provide at least 35 days prior written notice to the tenant. "
            "(2) Where rent is in arrears, the landlord shall issue written notice providing a "
            "15-day cure window before initiating termination."
        ),
        precedent_note=StatutePrecedentSchema(
            decision_id="NKP 2077, Vol. 62, Decision #10112",
            bench_type="Division Bench",
            year_bs="2077",
            summary=(
                "Unlawful utility shutoff or forcible eviction without fulfilling the mandatory "
                "35-day written notice renders the landlord liable for compensation."
            ),
        ),
        source_url="https://lawcommission.gov.np/en/?cat=89",
    ),
    StatuteDetailResponse(
        id="muluki_civil_2074_391",
        citation_label="Muluki Dewani 2074, Sec. 391",
        kind="STATUTE",
        provenance_source="Nepal Law Commission",
        act_name="Muluki Civil Code, 2074",
        act_name_nepali="मुलुकी देवानी संहिता, २०७४",
        act_no="Act No. 32 of 2074 BS",
        chapter="Part 5, Chapter 9 (House Rent)",
        section_number="391",
        section_title="Security Deposit Return & Deductions",
        verbatim_nepali=(
            "दफा ३९१ — धरौटी रकम फिर्ता: बहाल सम्झौता समाप्त भई बहालवालाले घर खाली गरी हस्तान्तरण "
            "गरेपछि घरधनीले बहाल, बिजुली, पानी वा प्रमाणित क्षतिको रकम कट्टी गरी बाँकी धरौटी रकम "
            "अविलम्ब फिर्ता गर्नुपर्नेछ।"
        ),
        authorized_english=(
            "Section 391 — Refund of Security Deposit: Upon termination of the lease and peaceful "
            "handover of the premises, the landlord shall promptly refund the security deposit "
            "after deducting only verified arrears of rent, utilities, or documented structural "
            "damage beyond ordinary wear and tear."
        ),
        precedent_note=StatutePrecedentSchema(
            decision_id="NKP 2078, Vol. 63, Decision #10245",
            bench_type="Division Bench",
            year_bs="2078",
            summary=(
                "Ordinary wear and tear cannot be deducted from the refundable security deposit; "
                "itemized proof of actual damage is required."
            ),
        ),
        source_url="https://lawcommission.gov.np/en/?cat=89",
    ),
    StatuteDetailResponse(
        id="constitution_2072_18",
        citation_label="Constitution of Nepal 2072, Art. 18",
        kind="STATUTE",
        provenance_source="Nepal Law Commission",
        act_name="Constitution of Nepal, 2072",
        act_name_nepali="नेपालको संविधान, २०७२",
        act_no="Promulgated 3 Ashwin 2072 BS",
        chapter="Part 3 (Fundamental Rights and Duties)",
        section_number="18",
        section_title="Right to Equality",
        verbatim_nepali=(
            "धारा १८ — समानताको हक: (१) सबै नागरिक कानुनको दृष्टिमा समान हुनेछन्। "
            "कसैलाई पनि कानुनको समान संरक्षणबाट वञ्चित गरिने छैन।"
        ),
        authorized_english=(
            "Article 18 — Right to Equality: (1) All citizens shall be equal before the law. "
            "No person shall be denied the equal protection of the law."
        ),
        source_url="https://lawcommission.gov.np/en/?cat=89",
    ),
    StatuteDetailResponse(
        id="nkp_2078_10245",
        citation_label="NKP 2078 Decision #10245",
        kind="NKP",
        provenance_source="Supreme Court of Nepal (NKP)",
        act_name="Nepal Kanoon Patrika (NKP), 2078",
        act_name_nepali="नेपाल कानुन पत्रिका (नेकाप), २०७८",
        act_no="Vol. 63, Decision No. 10245",
        chapter="Civil Appeal — Tenancy & Security Deposit",
        section_number="10245",
        section_title="Decision #10245 — Security Deposit & Notice",
        verbatim_nepali=(
            "नेकाप २०७८, अंक ६३, निर्णय नं. १०२४५ (संयुक्त इजलास): लिखित सम्झौताको अभिलेख "
            "स्थानीय तहमा नराखिएकै आधारमा बहालवालाले बुझाएको धरौटी रकम फिर्ता नगर्ने कार्य कानुन विपरीत हुने ठहर।"
        ),
        authorized_english=(
            "NKP 2078, Vol. 63, Decision #10245 (Division Bench): Withholding a verified tenant "
            "security deposit or attempting eviction without the mandatory 35-day written notice "
            "is unlawful, notwithstanding delayed local-level registration."
        ),
        precedent_note=StatutePrecedentSchema(
            decision_id="NKP 2078, Vol. 63, Decision #10245",
            bench_type="Division Bench",
            year_bs="2078",
            summary="Binding precedent protecting residential tenant deposits under Sec. 383–391.",
        ),
        source_url="https://nkp.gov.np/",
    ),
]


def lookup_statute(citation: str) -> StatuteDetailResponse:
    """Resolve an inline legal citation badge to a verified statute record."""
    clean = citation.strip()
    if not clean:
        return _unverified_stub("Unknown Citation")

    target_key = normalize_citation_key(clean)
    for entry in STATUTE_CATALOG:
        if normalize_citation_key(entry.citation_label) == target_key:
            return entry

    act_key, number = _detect_act_key(clean)
    if number:
        for entry in STATUTE_CATALOG:
            if entry.section_number != number:
                continue
            entry_act_key, _ = _detect_act_key(entry.citation_label)
            if act_key == "nkp" and entry.kind == "NKP":
                return entry
            if entry_act_key == act_key:
                return entry

    for entry in STATUTE_CATALOG:
        entry_key = normalize_citation_key(entry.citation_label)
        if entry_key in target_key or target_key in entry_key:
            return entry

    return _unverified_stub(clean)


def format_canvas_quote(request: CanvasInsertCitationRequest) -> CanvasInsertCitationResponse:
    """Format a verified statute quote block ready for Drafting Canvas insertion."""
    statute = lookup_statute(request.citation)
    text = (
        statute.verbatim_nepali
        if request.language == "NP" and statute.verbatim_nepali.strip()
        else statute.authorized_english
    ).strip()

    if statute.kind == "NKP":
        header = f"[{statute.citation_label} — {statute.provenance_source}]"
    else:
        header = f"[{statute.citation_label} | {statute.act_no} | {statute.chapter}]"

    quote_block = f'{header}\n"{text}"'
    existing = request.existing_text.strip()
    if quote_block in existing:
        return CanvasInsertCitationResponse(
            doc_id=request.doc_id or "active_canvas_doc",
            citation_label=statute.citation_label,
            language=request.language,
            quote_block=quote_block,
            appended_text=existing,
            inserted=False,
            statute=statute,
        )

    appended = f"{existing}\n\n{quote_block}" if existing else quote_block
    return CanvasInsertCitationResponse(
        doc_id=request.doc_id or "active_canvas_doc",
        citation_label=statute.citation_label,
        language=request.language,
        quote_block=quote_block,
        appended_text=appended,
        inserted=True,
        statute=statute,
    )


def _unverified_stub(raw: str) -> StatuteDetailResponse:
    slug = re.sub(r"[^a-z0-9]+", "_", raw.lower()).strip("_") or "unknown"
    is_nkp = "nkp" in raw.lower() or "नेकाप" in raw
    return StatuteDetailResponse(
        id=f"unverified_{slug}",
        citation_label=raw,
        kind="NKP" if is_nkp else "STATUTE",
        provenance_source="Nepal Law Commission",
        act_name=raw,
        act_no="Pending Corpus Verification",
        chapter="Reference Metadata",
        section_number="",
        section_title=raw,
        verbatim_nepali=(
            f'यो उद्धरण ("{raw}") को आधिकारिक मूल पाठ स्थानीय भण्डारमा उपलब्ध छैन।'
        ),
        authorized_english=(
            f'The verbatim text for "{raw}" is not currently cached in the offline corpus. '
            "Verify directly against the Nepal Law Commission portal."
        ),
        is_verified=False,
    )
