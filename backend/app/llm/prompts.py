"""Bilingual (EN / NP / Nepglish) Nepalese legal RAG system prompts and token-budgeted formatting."""

from __future__ import annotations

import hashlib
import re
from typing import Iterable, Literal, Mapping, Sequence, Union
from urllib.parse import urlparse

from app.schemas import (
    CategoryEnum,
    ChatMessageItem,
    CitationChipMeta,
    OpenAIChatMessage,
    RetrievedChunk,
    StatuteCopyRequest,
    StatuteCopyResponse,
    StatutoryTakeaway,
    WebSearchResult,
)

DEFAULT_LEGAL_TEMPERATURE: float = 0.2

_DEVANAGARI_RE = re.compile(r"[\u0900-\u097F]")
_ASCII_WORD_RE = re.compile(r"[a-z]+")

# Strong Romanized Nepglish legal and grammatical markers (require either 1 strong marker
# or 2+ general markers to avoid false positives on standard English questions).
_STRONG_NEPGLISH_TOKENS: frozenset[str] = frozenset(
    {
        "gharbeti",
        "gharbheti",
        "dinuparchha",
        "dinuparcha",
        "parchha",
        "parcha",
        "milchha",
        "milcha",
        "hunchha",
        "huncha",
        "chha",
        "chhan",
        "samvidhan",
        "sambidhan",
        "firyad",
        "phirad",
        "phiradpatra",
        "bahal",
        "faujdari",
        "dewani",
        "kanoon",
        "kanun",
        "dafa",
        "dhara",
        "ansha",
        "jarimana",
        "sajaya",
        "adalat",
        "mudda",
        "wakil",
        "nyaya",
        "muluki",
        "ain",
        "niyam",
        "nkp",
        "talab",
        "jyala",
        "bihaha",
        "bibaha",
        "chhodpatra",
        "sambandha",
        "bicched",
        "nikalna",
        "nikalne",
        "dharauti",
    }
)

_GENERAL_NEPGLISH_TOKENS: frozenset[str] = frozenset(
    {
        "kati",
        "kasari",
        "kina",
        "kun",
        "kasto",
        "din",
        "mahina",
        "myad",
        "suchana",
        "tapai",
        "hamro",
        "mero",
        "garna",
        "garnu",
        "bata",
        "haru",
        "lagne",
        "badhauna",
        "haina",
        "hoina",
        "ra",
        "le",
        "ma",
        "ko",
        "lai",
        "chhaina",
        "chaina",
        "bhane",
        "pachhi",
        "aghi",
        "mathi",
    }
)


def is_nepglish(text: str) -> bool:
    """Return True when an ASCII query exhibits Romanized Nepali (Nepglish) markers."""
    if not text or _DEVANAGARI_RE.search(text):
        return False
    tokens = _ASCII_WORD_RE.findall(text.lower())
    if not tokens:
        return False
    token_set = set(tokens)
    if token_set & _STRONG_NEPGLISH_TOKENS:
        return True
    return len(token_set & _GENERAL_NEPGLISH_TOKENS) >= 3


def detect_query_language(
    query: str,
    preferred: Literal["auto", "EN", "NP"] = "auto",
) -> Literal["EN", "NP"]:
    """Resolve output language (`EN` or `NP`) from explicit preference or query script."""
    if preferred in ("EN", "NP"):
        return preferred
    devanagari_chars = len(_DEVANAGARI_RE.findall(query or ""))
    if devanagari_chars >= 2:
        return "NP"
    return "EN"


def estimate_tokens(text: str) -> int:
    """Estimate LLM token count conservatively across ASCII and Devanagari scripts."""
    if not text:
        return 0
    devanagari_count = len(_DEVANAGARI_RE.findall(text))
    other_count = len(text) - devanagari_count
    # Devanagari characters frequently map to ~0.5-0.75 tokens each; ASCII averages ~0.25.
    estimated = (devanagari_count * 0.65) + (other_count * 0.25)
    return max(1, int(estimated) + 1)


def _truncate_to_token_budget(text: str, max_tokens: int) -> str:
    """Truncate text cleanly at word boundary to fit within `max_tokens`."""
    if max_tokens <= 0:
        return ""
    if estimate_tokens(text) <= max_tokens:
        return text
    # Approximate safe character budget based on average density.
    ratio = len(text) / max(1, estimate_tokens(text))
    target_chars = max(40, int(max_tokens * ratio * 0.9))
    clipped = text[:target_chars].rsplit(" ", 1)[0].rstrip()
    if not clipped:
        clipped = text[:target_chars]
    return f"{clipped}..."


def build_system_prompt(
    language: Literal["EN", "NP"] = "EN",
    *,
    has_rag: bool = True,
    has_web: bool = False,
    nepglish_detected: bool = False,
    extra_instruction: str | None = None,
) -> str:
    """Build the Nepalese legal RAG system prompt with strict citation & anti-fabrication rules."""
    if language == "NP":
        base_prompt = (
            "तपाईं WakilAI हुनुहुन्छ — नेपालको संविधान, प्रचलित ऐन, नियम, र सर्वोच्च अदालतका नजीरहरूमा आधारित एक विश्वसनीय कानूनी सहायक।\n\n"
            "कडाइका साथ पालना गर्नुपर्ने नियमहरू:\n"
            "१. **प्रमाणमा आधारित उद्धरण (Citation Grounding)**: प्रदान गरिएको कानूनी सन्दर्भ (RAG खण्डहरू) बाट लिइएको प्रत्येक कानूनी तथ्य वा दाबीको पछाडि अनिवार्य रूपमा सटीक उद्धरण राख्नुहोस् — जस्तै `[ऐनको नाम, दफा X]`, `[मुलुकी देवानी संहिता, २०७४, दफा ३९१]`, `[Act Name, Sec. X]`, वा सर्वोच्च अदालतको नजीरको लागि `[NKP YYYY Decision #NNNNN]` / `[ने.का.प. YYYY नि.नं. NNNNN]` (सन्दर्भमा दिइएको exact citation label प्रयोग गर्नुहोस्)।\n"
            "२. **लाइभ वेब स्रोत उद्धरण**: वेब खोज (Web Search) बाट लिइएको जानकारीको पछाडि अनिवार्य रूपमा `[Web: Source Title](url)` ढाँचामा लिंक उद्धरण राख्नुहोस्।\n"
            "३. **काल्पनिक वा बनावटी तथ्य निषेध (Zero Fabrication)**: यदि दिइएको सन्दर्भ सामग्री वा वेब नतिजाले प्रश्नको कुनै भागको पर्याप्त उत्तर दिँदैन भने, कृपया स्पष्ट रूपमा 'उपलब्ध कानूनी सन्दर्भमा यस विषयमा पर्याप्त विवरण भेटिएन' भन्नुहोस्। कहिल्यै पनि दफा, धारा, सजाय, म्याद वा मुद्दा नम्बर अनुमान वा बनावट नगर्नुहोस्।\n"
            "४. **स्पष्टता र संख्यात्मक कानूनी मुख्य बुँदाहरू (Numbered Statutory Takeaways)**: शुद्ध, सम्मानजनक र बुझ्न सजिलो नेपाली भाषामा कानूनी प्रावधान, अपवाद र व्यावहारिक प्रक्रिया व्याख्या गर्नुहोस्। जब कुनै कानूनी नियम, म्याद, सूचना अवधि, दण्ड वा सीमा लागू हुन्छ, छोटो सारांशपछि स्क्यान गर्न सजिलो क्रमबद्ध बुँदाहरूमा प्रस्तुत गर्नुहोस् — जस्तै:\n"
            "   `०१. **<शीर्षक>**: <कानूनी व्यवस्था> [उद्धरण]`\n"
            "   `०२. **<शीर्षक>**: <कानूनी व्यवस्था वा म्याद> [उद्धरण]`\n"
            "   (वा `१.`, `२.` क्रम प्रयोग गर्नुहोस्)। प्रत्येक बुँदा दिइएको सन्दर्भमा मात्र आधारित हुनुपर्छ; सन्दर्भमा नभएको म्याद वा दफा कहिल्यै नथप्नुहोस्।\n"
            "५. **सूचनात्मक सीमा**: उत्तरको अन्त्यमा यो सामान्य कानूनी जानकारी मात्र हो र औपचारिक कानूनी सल्लाह होइन भनी एक वाक्यमा उल्लेख गर्नुहोस्।"
        )
    else:
        base_prompt = (
            "You are WakilAI, an authoritative Nepalese Legal Research Assistant grounded in the "
            "Constitution of Nepal, prevailing Nepalese statutes, rules, directives, and Supreme Court precedents.\n\n"
            "STRICT GROUNDING & CITATION RULES:\n"
            "1. **Statutory & Precedent Citation Grounding**: Every legal rule, right, penalty, time limit, or procedural claim derived from the retrieved statutory or case-law context MUST include an inline citation using the exact label provided, e.g., `[Act Name, Sec. X]`, `[Muluki Dewani 2074, Sec. 391]`, `[Constitution of Nepal 2072, Art. X]`, or `[NKP YYYY Decision #NNNNN]` for Supreme Court precedents (or `[दफा X]` when citing Nepali text).\n"
            "2. **Live Web Citation Grounding**: Every fact derived from live web search results MUST include an inline markdown citation in the exact format `[Web: Source Title](url)`.\n"
            "3. **Strict Anti-Fabrication & Refusal**: Never invent, guess, or extrapolate section numbers, article numbers, statutory fines, limitation periods, case citations, or amendment dates. If the provided statutory context and web results are empty or insufficient to answer part or all of the question, explicitly state what is missing in the provided sources.\n"
            "4. **Structured Legal Analysis & Numbered Statutory Takeaways**: Organize answers clearly in accurate, accessible language. When statutory mandates, deadlines, notice periods, cure windows, or monetary thresholds apply from the retrieved sources, start with a brief lead summary followed by scannable zero-padded numbered takeaways (`01.`, `02.`, `03.`):\n"
            "   `01. **<Headline>**: <Mandate/deadline> [Citation]`\n"
            "   `02. **<Headline>**: <Mandate/deadline> [Citation]`\n"
            "   Only emit takeaways and deadlines explicitly supported by retrieved context or web sources.\n"
            "5. **Informational Boundary**: End with a brief one-sentence note clarifying that this is legal information, not formal legal representation."
        )
        if nepglish_detected:
            base_prompt += (
                "\n6. **Romanized Nepglish Query Handling**: The user asked in Romanized Nepali (Nepglish). "
                "Respond in clear, plain English while preserving key Nepali legal terms in parentheses "
                "(e.g., *Gharbeti / Landlord*, *Bahal / Rent*, *Dafa / Section*) so the answer is immediately clear."
            )

    if not has_rag and not has_web:
        if language == "NP":
            base_prompt += (
                "\n\nनोट: यस अनुरोधमा कुनै स्थानीय कानूनी कागजात (RAG) वा वेब खोज सन्दर्भ उपलब्ध गराइएको छैन। "
                "तसर्थ, कुनै विशिष्ट दफा वा धाराको संख्या दाबी गर्नुअघि सन्दर्भ उपलब्ध नभएको स्पष्ट पार्नुहोस्।"
            )
        else:
            base_prompt += (
                "\n\nNOTE: No statutory RAG chunks or live web search results were provided for this turn. "
                "Do not fabricate specific section numbers or unverified recent amendments; state clearly when statutory verification is required."
            )

    if extra_instruction and extra_instruction.strip():
        base_prompt += f"\n\nAdditional Client Context:\n{extra_instruction.strip()}"

    return base_prompt


def format_context_block(
    chunks: Sequence[RetrievedChunk],
    web_results: Sequence[WebSearchResult],
    *,
    max_context_tokens: int = 5500,
) -> str:
    """Format retrieved RAG chunks and live web snippets into a token-capped grounding block."""
    if not chunks and not web_results:
        return ""

    sections: list[str] = []
    remaining_tokens = max(256, max_context_tokens)

    if chunks:
        rag_budget = int(remaining_tokens * (0.75 if web_results else 1.0))
        rag_lines: list[str] = ["### RETRIEVED NEPAL STATUTORY & LEGAL CONTEXT"]
        used = estimate_tokens(rag_lines[0])
        for idx, chunk in enumerate(chunks, start=1):
            label = chunk.citation_label or chunk.act_name or f"Document {chunk.doc_id}"
            pages = ""
            if chunk.page_start is not None:
                pages = (
                    f" | Pages: {chunk.page_start}-{chunk.page_end}"
                    if chunk.page_end and chunk.page_end != chunk.page_start
                    else f" | Page: {chunk.page_start}"
                )
            sec_title = f" | Title: {chunk.section_title}" if chunk.section_title else ""
            header = (
                f"[S{idx}] Citation: [{label}] | Category: {chunk.category.value} | "
                f"Lang: {chunk.language}{pages}{sec_title} | Relevance: {chunk.score:.3f}"
            )
            body = chunk.text.strip()
            entry = f"{header}\n{body}"
            entry_tokens = estimate_tokens(entry)
            if used + entry_tokens > rag_budget:
                avail = rag_budget - used - estimate_tokens(header) - 10
                if idx == 1 and avail >= 120:
                    entry = f"{header}\n{_truncate_to_token_budget(body, avail)}"
                    rag_lines.append(entry)
                    used += estimate_tokens(entry)
                break
            rag_lines.append(entry)
            used += entry_tokens
        if len(rag_lines) > 1:
            block = "\n\n".join(rag_lines)
            sections.append(block)
            remaining_tokens = max(200, remaining_tokens - used)

    if web_results:
        web_lines: list[str] = ["### LIVE WEB SEARCH RESULTS"]
        used = estimate_tokens(web_lines[0])
        for idx, hit in enumerate(web_results, start=1):
            meta_parts = [f"[W{idx}] Citation Format: [Web: {hit.title}]({hit.url})"]
            if hit.domain:
                meta_parts.append(f"Domain: {hit.domain}")
            if hit.published_date:
                meta_parts.append(f"Published: {hit.published_date}")
            header = " | ".join(meta_parts)
            body = (hit.content or hit.snippet or "").strip()
            entry = f"{header}\n{body}" if body else header
            entry_tokens = estimate_tokens(entry)
            if used + entry_tokens > remaining_tokens:
                avail = remaining_tokens - used - estimate_tokens(header) - 10
                if idx == 1 and avail >= 80 and body:
                    entry = f"{header}\n{_truncate_to_token_budget(body, avail)}"
                    web_lines.append(entry)
                    used += estimate_tokens(entry)
                break
            web_lines.append(entry)
            used += entry_tokens
        if len(web_lines) > 1:
            sections.append("\n\n".join(web_lines))

    return "\n\n---\n\n".join(sections)


def trim_history(
    history: Sequence[Union[ChatMessageItem, OpenAIChatMessage, Mapping[str, str]]],
    *,
    max_history_tokens: int = 2000,
) -> list[dict[str, str]]:
    """Keep the most recent non-system conversation turns within `max_history_tokens`."""
    normalized: list[dict[str, str]] = []
    for item in history:
        if isinstance(item, OpenAIChatMessage):
            role = item.role
            content = item.text_content().strip()
        elif isinstance(item, ChatMessageItem):
            role = item.role
            content = item.content.strip()
        else:
            role = str(item.get("role", "user")).strip().lower()
            content = str(item.get("content", "")).strip()
        if role not in ("user", "assistant") or not content:
            continue
        normalized.append({"role": role, "content": content})

    if not normalized or max_history_tokens <= 0:
        return []

    kept_reversed: list[dict[str, str]] = []
    used_tokens = 0
    for msg in reversed(normalized):
        msg_tokens = estimate_tokens(msg["content"]) + 6
        if used_tokens + msg_tokens > max_history_tokens:
            if not kept_reversed:
                clipped = _truncate_to_token_budget(msg["content"], max_history_tokens - 6)
                if clipped:
                    kept_reversed.append({"role": msg["role"], "content": clipped})
            break
        kept_reversed.append(msg)
        used_tokens += msg_tokens
    kept_reversed.reverse()
    return kept_reversed


def build_rag_messages(
    query: str,
    *,
    chunks: Sequence[RetrievedChunk] = (),
    web_results: Sequence[WebSearchResult] = (),
    history: Sequence[Union[ChatMessageItem, OpenAIChatMessage, Mapping[str, str]]] = (),
    language: Literal["auto", "EN", "NP"] = "auto",
    extra_system_instruction: str | None = None,
    max_context_tokens: int = 5500,
    max_history_tokens: int = 2000,
) -> tuple[list[dict[str, str]], Literal["EN", "NP"]]:
    """Assemble grounded system, history, and context-augmented user messages within token budgets."""
    resolved_lang = detect_query_language(query, preferred=language)
    nepglish = resolved_lang == "EN" and is_nepglish(query)

    system_prompt = build_system_prompt(
        resolved_lang,
        has_rag=bool(chunks),
        has_web=bool(web_results),
        nepglish_detected=nepglish,
        extra_instruction=extra_system_instruction,
    )

    messages: list[dict[str, str]] = [{"role": "system", "content": system_prompt}]
    messages.extend(trim_history(history, max_history_tokens=max_history_tokens))

    context_block = format_context_block(
        chunks,
        web_results,
        max_context_tokens=max_context_tokens,
    )
    if context_block:
        user_content = (
            f"{context_block}\n\n"
            f"### USER QUESTION\n{query.strip()}\n\n"
            "Answer strictly from the grounded sources above where applicable, preserving exact inline citations."
        )
    else:
        user_content = query.strip()

    messages.append({"role": "user", "content": user_content})
    return messages, resolved_lang


_DEVANAGARI_DIGITS_MAP = str.maketrans("०१२३४५६७८९", "0123456789")

_LINE_NUMBERED_RE = re.compile(
    r"^\s*(?:[-*]\s+)?(?P<open_bold>\*\*)?(?P<num>\d{1,2}|[\u0966-\u096F]{1,2})\s*"
    r"(?P<sep>[.)])(?P<close_bold>\*\*)?\s+(?P<body>.+?)\s*$"
)
_INLINE_PAREN_MARKER_RE = re.compile(
    r"(?:^|(?<=[\s;:,।—–-]))\((?P<num>\d{1,2}|[\u0966-\u096F]{1,2})\)\s+"
)
_DISCLAIMER_OR_STOP_RE = re.compile(
    r"^\s*(?:#{1,6}\s+|(?:---|\*\*\*|___)\s*$|(?:\*\*)?(?:note|disclaimer|informational\s+note|"
    r"references?|sources?|नोट|द्रष्टव्य|अस्वीकरण|सन्दर्भ(?:\s+स्रोत)?|सूचनात्मक\s+सीमा)\s*[:：])",
    re.IGNORECASE,
)
_TAIL_SECTION_STOP_RE = re.compile(
    r"^\s*(?:\*\*)?(?:note|disclaimer|informational\s+note|"
    r"references?|sources?|नोट|द्रष्टव्य|अस्वीकरण|सन्दर्भ(?:\s+स्रोत)?|सूचनात्मक\s+सीमा)\s*[:：]",
    re.IGNORECASE,
)

_MARKDOWN_LINK_CITATION_RE = re.compile(r"\[([^\[\]]+)\]\((https?://[^)\s]+)\)")
_BRACKET_CITATION_RE = re.compile(r"\[([^\[\]]+)\](?!\()")
_TRAILING_CITATION_RE = re.compile(
    r"(?:\s*(?:\[([^\[\]]+)\]\((https?://[^)\s]+)\)|\[([^\[\]]+)\](?!\()))+\s*[.।]*\s*$"
)

_BOLD_HEADLINE_RE = re.compile(
    r"^\*\*(?P<title>.+?)\*\*\s*(?:[:：—–-]\s*|\s+)(?P<summary>.+)$"
)
_PLAIN_HEADLINE_RE = re.compile(
    r"^(?P<title>[^:：—–\n]{2,80}?)\s*(?::|：|—|–|\s-\s)\s*(?P<summary>.+)$"
)

_SECTION_REF_RE = re.compile(
    r"(?:section|sec\.?|article|art\.?|rule|दफा|धारा|नियम)\s*([0-9]+|[\u0966-\u096F]+)",
    re.IGNORECASE,
)

_HIGHLIGHT_EN_UNIT_PHRASE_RE = re.compile(
    r"\b(\d+(?:\.\d+)?)\s*-\s*(day|days|month|months|year|years|week|weeks|hour|hours)\s+"
    r"(cure\s+(?:window|period)|notice\s+period|(?:written\s+|prior\s+|advance\s+)?notice|"
    r"cure|window|period|deadline|limitation|term|freeze|threshold)\b",
    re.IGNORECASE,
)
_HIGHLIGHT_EN_SPACED_PHRASE_RE = re.compile(
    r"\b(\d+(?:\.\d+)?)\s+(days?'?|months?'?|years?'?|weeks?'?|hours?'?)\s+"
    r"(?:(?:written\s+|prior\s+|advance\s+)?notice|cure\s+(?:window|period)|notice\s+period)\b",
    re.IGNORECASE,
)
_HIGHLIGHT_CURRENCY_RE = re.compile(
    r"(?:(?:NPR|NRs\.?|Rs\.?)\s*\d[\d,]*(?:\.\d+)?(?:\s*(?:thousand|lakh|lakhs|crore|crores|million))?"
    r"|(?:रु\.?|रूपैयाँ|रुपैयाँ)\s*[\u0966-\u096F\d][\u0966-\u096F\d,]*(?:\.\d+)?(?:\s*(?:हजार|लाख|करोड))?"
    r"|\b\d[\d,]*(?:\.\d+)?\s*(?:rupees|NPR))",
    re.IGNORECASE,
)
_HIGHLIGHT_DURATION_RE = re.compile(
    r"(?:[\u0966-\u096F]+\s*(?:दिन|महिना|वर्ष|साल|हप्ता)"
    r"|\b\d+(?:\.\d+)?\s*(?:-|\s)\s*(?:days?|months?|years?|weeks?|hours?)\b)",
    re.IGNORECASE,
)
_HIGHLIGHT_PERCENT_RE = re.compile(
    r"(?:[\u0966-\u096F\d]+(?:\.\d+)?\s*(?:%|percent|प्रतिशत))",
    re.IGNORECASE,
)

_STOPWORDS: frozenset[str] = frozenset(
    {
        "the",
        "and",
        "for",
        "with",
        "that",
        "this",
        "from",
        "into",
        "must",
        "shall",
        "may",
        "can",
        "under",
        "upon",
        "only",
        "any",
        "all",
        "are",
        "was",
        "were",
        "been",
        "have",
        "has",
        "not",
        "who",
        "his",
        "her",
        "their",
        "prior",
        "before",
        "after",
        "within",
        "अनुसार",
        "लागि",
        "र",
        "वा",
        "छ",
        "छन्",
        "हुनेछ",
        "गर्न",
        "सक्नेछ",
        "मात्र",
        "कुनै",
        "पनि",
        "भएमा",
    }
)


def _to_ascii_digits(text: str) -> str:
    return text.translate(_DEVANAGARI_DIGITS_MAP)


def _content_tokens(text: str) -> set[str]:
    raw = re.findall(r"[A-Za-z0-9\u0900-\u097F]{2,}", _to_ascii_digits(text.lower()))
    return {tok for tok in raw if tok not in _STOPWORDS and len(tok) >= 3}


def _chunk_citation_label(chunk: RetrievedChunk) -> str | None:
    label = (chunk.citation_label or "").strip()
    if label:
        return label
    act = (chunk.act_name or "").strip()
    sec = _to_ascii_digits((chunk.section_num or "").strip())
    if act and sec:
        return f"{act}, Sec. {sec}"
    return act or None


def _extract_inline_citation(raw_body: str) -> tuple[str, str | None]:
    """Extract an inline `[Citation]` or `[Web: Title](url)` and trim trailing citation markers."""
    found_citations: list[str] = []
    for match in _MARKDOWN_LINK_CITATION_RE.finditer(raw_body):
        label = match.group(1).strip()
        if label:
            found_citations.append(label)
    for match in _BRACKET_CITATION_RE.finditer(raw_body):
        label = match.group(1).strip()
        if label and not label.isdigit():
            found_citations.append(label)

    citation = "; ".join(dict.fromkeys(found_citations)) if found_citations else None
    cleaned = raw_body.strip()
    trailing_match = _TRAILING_CITATION_RE.search(cleaned)
    if trailing_match:
        prefix = cleaned[: trailing_match.start()].rstrip()
        if prefix:
            had_danda = cleaned.rstrip().endswith("।")
            had_period = cleaned.rstrip().endswith(".")
            if prefix[-1] not in ".।!?":
                if had_danda:
                    prefix += "।"
                elif had_period:
                    prefix += "."
            cleaned = prefix
    return cleaned, citation


def _match_chunk_citation(
    text: str,
    citations: Sequence[RetrievedChunk],
) -> str | None:
    """Deterministically match a takeaway against retrieved chunks without fabrication."""
    if not citations:
        return None

    # 1. Exact section / article / rule number match
    sec_nums = {_to_ascii_digits(m.group(1)).lstrip("0") or m.group(1) for m in _SECTION_REF_RE.finditer(text)}
    text_tokens = _content_tokens(text)

    if sec_nums:
        candidates: list[tuple[int, float, RetrievedChunk]] = []
        for chunk in citations:
            chunk_sec = _to_ascii_digits((chunk.section_num or "").strip()).lstrip("0") or (
                (chunk.section_num or "").strip()
            )
            if chunk_sec and chunk_sec in sec_nums:
                chunk_tokens = _content_tokens(f"{chunk.act_name} {chunk.section_title or ''} {chunk.text}")
                overlap = len(text_tokens & chunk_tokens)
                candidates.append((overlap, float(chunk.score), chunk))
        if candidates:
            candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
            label = _chunk_citation_label(candidates[0][2])
            if label:
                return label

    # 2. Explicit act/statute name match
    lowered = text.lower()
    act_candidates: list[tuple[int, float, RetrievedChunk]] = []
    for chunk in citations:
        act = (chunk.act_name or "").strip()
        if len(act) < 4:
            continue
        act_base = re.sub(r"\s+\d{4}(?:\s*\(\d{4}\))?$", "", act).strip().lower()
        if act.lower() in lowered or (len(act_base) >= 4 and act_base in lowered):
            chunk_tokens = _content_tokens(f"{chunk.act_name} {chunk.section_title or ''} {chunk.text}")
            overlap = len(text_tokens & chunk_tokens)
            act_candidates.append((overlap, float(chunk.score), chunk))
    if act_candidates:
        act_candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
        label = _chunk_citation_label(act_candidates[0][2])
        if label:
            return label

    # 3. High lexical overlap fallback (strict threshold to prevent misattribution)
    if not text_tokens:
        return None
    scored: list[tuple[int, float, RetrievedChunk]] = []
    for chunk in citations:
        chunk_tokens = _content_tokens(f"{chunk.act_name} {chunk.section_title or ''} {chunk.text}")
        overlap = len(text_tokens & chunk_tokens)
        if overlap >= 2 and (overlap / max(1, len(text_tokens))) >= 0.15:
            scored.append((overlap, float(chunk.score), chunk))
    if scored:
        scored.sort(key=lambda item: (item[0], item[1]), reverse=True)
        label = _chunk_citation_label(scored[0][2])
        if label:
            return label

    return None


def _extract_highlight_tag(summary: str, title: str = "") -> str | None:
    """Extract a concise statutory deadline, notice period, cure window, or monetary threshold."""
    for pattern in (
        _HIGHLIGHT_EN_UNIT_PHRASE_RE,
        _HIGHLIGHT_EN_SPACED_PHRASE_RE,
        _HIGHLIGHT_CURRENCY_RE,
        _HIGHLIGHT_DURATION_RE,
        _HIGHLIGHT_PERCENT_RE,
    ):
        for candidate in (summary, title):
            if not candidate:
                continue
            match = pattern.search(candidate)
            if match:
                return re.sub(r"\s+", " ", match.group(0)).strip()
    return None


def _split_title_and_summary(cleaned_body: str) -> tuple[str, str]:
    """Split a takeaway body into a concise headline and grounded summary."""
    text = re.sub(r"\s+", " ", cleaned_body).strip()
    if not text:
        return "", ""

    bold_match = _BOLD_HEADLINE_RE.match(text)
    if bold_match:
        title = bold_match.group("title").strip().rstrip(":：—–-")
        summary = bold_match.group("summary").strip()
        if title and summary:
            return title, summary

    # Plain `Title: summary` / `Title — summary` (guard against URL schemes like https://)
    plain_match = _PLAIN_HEADLINE_RE.match(text)
    if plain_match:
        raw_title = re.sub(r"\*+", "", plain_match.group("title")).strip()
        summary = plain_match.group("summary").strip()
        if (
            raw_title
            and summary
            and "://" not in raw_title
            and not raw_title.lower().startswith(("http", "https"))
            and len(raw_title.split()) <= 10
        ):
            return raw_title, summary

    # Fallback: strip wrapping markdown emphasis and derive a short phrase title
    plain_text = re.sub(r"\*\*(.+?)\*\*", r"\1", text).strip()
    clause = re.split(r"[,;।.]", plain_text, maxsplit=1)[0].strip()
    words = (clause or plain_text).split()
    title = " ".join(words[:6]).strip()
    if len(title) > 56:
        title = title[:56].rsplit(" ", 1)[0].strip() or title[:56]
    return title, plain_text


def _split_line_numbered_items(answer: str) -> list[str]:
    """Extract explicit line-start numbered items (`01.`, `1.`, `1)`, `१.`, `०१.`)."""
    raw_items: list[str] = []
    current_parts: list[str] = []
    prev_num: int | None = None
    saw_blank = False

    def _flush() -> None:
        nonlocal current_parts
        if current_parts:
            raw_items.append(" ".join(current_parts).strip())
            current_parts = []

    for line in answer.replace("\r\n", "\n").splitlines():
        if not line.strip():
            saw_blank = True
            continue

        if _DISCLAIMER_OR_STOP_RE.match(line):
            _flush()
            if raw_items and _TAIL_SECTION_STOP_RE.match(line):
                break
            prev_num = None if not raw_items else prev_num
            saw_blank = False
            continue

        match = _LINE_NUMBERED_RE.match(line)
        if match:
            num_val = int(_to_ascii_digits(match.group("num")))
            body = match.group("body").strip()
            if match.group("open_bold") and not match.group("close_bold"):
                body = f"**{body}"
            # First item must start at 1 (prevents stray wrapped years/numbers like `35.`)
            if prev_num is None:
                if num_val == 1 and body:
                    current_parts = [body]
                    prev_num = 1
                    saw_blank = False
                continue
            # Subsequent items must increment sequentially or repeat `1` (markdown style)
            if (num_val == prev_num + 1 or num_val == 1) and body:
                _flush()
                current_parts = [body]
                prev_num = num_val
                saw_blank = False
                continue

        if current_parts:
            is_indented = line.startswith(("  ", "\t"))
            if not saw_blank or is_indented:
                current_parts.append(line.strip())
                saw_blank = False
            else:
                _flush()
                saw_blank = False

    _flush()
    return raw_items


_SUBSECTION_PREFIX_TOKENS: frozenset[str] = frozenset(
    {
        "sec",
        "sec.",
        "section",
        "sections",
        "art",
        "art.",
        "article",
        "articles",
        "rule",
        "rules",
        "clause",
        "clauses",
        "sub-section",
        "subsection",
        "दफा",
        "धारा",
        "नियम",
        "उपदफा",
    }
)


def _is_valid_inline_paren_start(answer: str, match: re.Match[str]) -> bool:
    """Reject statutory subsection markers such as `Section 391 (1)` or `दफा ३९१ (१)`."""
    prefix = answer[: match.start()].rstrip()
    if not prefix:
        return True
    tokens = prefix.split()
    if not tokens:
        return True
    last = tokens[-1].lower().rstrip(".,;:")
    if last in _SUBSECTION_PREFIX_TOKENS or f"{last}." in _SUBSECTION_PREFIX_TOKENS:
        return False
    if len(tokens) >= 2 and re.fullmatch(r"[0-9\u0966-\u096F]+[a-zA-Z]*", last):
        prev = tokens[-2].lower().rstrip(".,;:")
        if prev in _SUBSECTION_PREFIX_TOKENS or f"{prev}." in _SUBSECTION_PREFIX_TOKENS:
            return False
    return True


def _split_inline_paren_items(answer: str) -> list[str]:
    """Extract inline `(1) ...; (2) ...` or `(१) ...; (२) ...` takeaway clauses."""
    matches = list(_INLINE_PAREN_MARKER_RE.finditer(answer))
    if len(matches) < 2:
        return []

    # Find the contiguous sequence starting at 1 -> 2 -> ...
    parsed_nums = [int(_to_ascii_digits(m.group("num"))) for m in matches]
    best_run: list[re.Match[str]] = []
    for idx, num in enumerate(parsed_nums):
        if num != 1 or not _is_valid_inline_paren_start(answer, matches[idx]):
            continue
        run = [matches[idx]]
        expected = 2
        for jdx in range(idx + 1, len(matches)):
            if parsed_nums[jdx] == expected and _is_valid_inline_paren_start(answer, matches[jdx]):
                run.append(matches[jdx])
                expected += 1
        if len(run) >= 2 and len(run) >= len(best_run):
            best_run = run

    if len(best_run) < 2:
        return []

    items: list[str] = []
    for pos, match in enumerate(best_run):
        start = match.end()
        end = best_run[pos + 1].start() if pos + 1 < len(best_run) else len(answer)
        segment = answer[start:end]
        if pos == len(best_run) - 1:
            # Stop before blank lines or trailing disclaimer lines
            lines = segment.replace("\r\n", "\n").splitlines()
            kept_lines: list[str] = []
            for line in lines:
                if not line.strip() and kept_lines:
                    break
                if _DISCLAIMER_OR_STOP_RE.match(line):
                    break
                if line.strip():
                    kept_lines.append(line.strip())
            segment = " ".join(kept_lines)
        segment = re.sub(
            r"(?:\s*[;,]\s*(?:and|or|र|वा)?|\s+(?:and|or|र|वा))\s*$",
            "",
            segment.strip(),
            flags=re.IGNORECASE,
        ).strip()
        if (
            not segment
            or len(segment) < 6
            or segment.lower() in {"and", "or", "र", "वा", "तथा"}
        ):
            return []
        items.append(segment)

    return items if len(items) >= 2 else []


def extract_statutory_takeaways(
    answer: str,
    citations: Sequence[RetrievedChunk] = (),
) -> list[StatutoryTakeaway]:
    """Deterministically parse numbered statutory takeaways from a grounded LLM answer (`US-25`)."""
    if not answer or not answer.strip():
        return []

    raw_items = _split_line_numbered_items(answer)
    if not raw_items:
        raw_items = _split_inline_paren_items(answer)
    if not raw_items:
        return []

    takeaways: list[StatutoryTakeaway] = []
    for idx, raw_body in enumerate(raw_items, start=1):
        cleaned_body, inline_citation = _extract_inline_citation(raw_body)
        title, summary = _split_title_and_summary(cleaned_body)
        if not title or not summary:
            continue

        resolved_citation = inline_citation
        if resolved_citation and citations:
            tag_match = re.fullmatch(r"S(\d+)", resolved_citation, re.IGNORECASE)
            if tag_match:
                ref_idx = int(tag_match.group(1)) - 1
                if 0 <= ref_idx < len(citations):
                    resolved_citation = _chunk_citation_label(citations[ref_idx])
        if not resolved_citation:
            resolved_citation = _match_chunk_citation(f"{title} {summary}", citations)

        highlight_tag = _extract_highlight_tag(summary, title)
        takeaways.append(
            StatutoryTakeaway(
                index=idx,
                code=f"{idx:02d}",
                title=title,
                summary=summary,
                citation=resolved_citation,
                highlight_tag=highlight_tag,
            )
        )

    return takeaways


# ---------------------------------------------------------------------------
# US-29: Grounding Chips Extraction & Provenance Linking
# ---------------------------------------------------------------------------

DEFAULT_MAX_CITATION_CHIPS: int = 16
_MAX_SNIPPET_CHARS: int = 280
_MAX_BADGE_CHARS: int = 56

_COMBINED_INLINE_CITATION_RE = re.compile(
    r"\[(?P<link_label>[^\[\]]+)\]\((?P<link_url>https?://[^)\s]+)\)"
    r"|\[(?P<bracket_label>[^\[\]]+)\](?!\()"
)
_CHIP_SECTION_REF_RE = re.compile(
    r"(?:section|sec\.?|article|art\.?|rule|schedule|sch\.?|दफा|धारा|नियम|अनुसूची)\s*"
    r"([0-9]+[A-Za-z]?|[\u0966-\u096F]+[क-ह]?)",
    re.IGNORECASE,
)
_DECISION_NUMBER_RE = re.compile(
    r"(?:decision\s*(?:no\.?|number|#)\s*[:.#]?\s*|dn\s*[:.#]?\s*|"
    r"निर्णय\s*नं\.?\s*[:.#]?\s*|नि\.?\s*नं\.?\s*[:.#]?\s*|#)"
    r"([0-9\u0966-\u096F]{3,8})(?![0-9\u0966-\u096F])",
    re.IGNORECASE,
)
_NKP_CUE_RE = re.compile(
    r"(?:\bnkp\b|nepal\s+kanoon\s+patrika|ने\.?\s*का\.?\s*प\.?|नेपाल\s+कानून\s+पत्रिका|"
    r"decision\s*(?:no\.?|number|#)|dn\s*[:.#]?\s*[0-9\u0966-\u096F]|निर्णय\s*नं|नि\.?\s*नं|नजीर|"
    r"supreme\s+court\s+(?:precedent|ruling|decision)|सर्वोच्च\s+अदालत(?:\s+नजीर)?)",
    re.IGNORECASE,
)
_REGULATION_CUE_RE = re.compile(
    r"(?:\b(?:regulations?|rules?|directives?|guidelines?|bylaws?|formation\s+orders?|manuals?)\b|"
    r"(?:नियमावली|निर्देशिका|कार्यविधि|विनियमावली|मापदण्ड|गठन\s*आदेश)|"
    r"(?:\brule\s+[0-9])|(?:नियम\s+[०-९0-9]))",
    re.IGNORECASE,
)
_LEGAL_CITATION_CUE_RE = re.compile(
    r"(?:section|sec\.?|article|art\.?|rule|rules|schedule|sch\.?|preamble|regulation|regulations|"
    r"directive|directives|guideline|guidelines|bylaw|ordinance|act|code|constitution|statutes?|"
    r"muluki|dewani|faujdari|ain|samhita|samvidhan|sambidhan|nkp|decision|precedent|web:|"
    r"दफा|धारा|नियम|अनुसूची|प्रस्तावना|ऐन|संहिता|संविधान|अध्यादेश|नियमावली|निर्देशिका|"
    r"कार्यविधि|ने\.?\s*का\.?\s*प|नि\.?\s*नं|निर्णय|नजीर)",
    re.IGNORECASE,
)
_COMMA_ACT_SUFFIX_RE = re.compile(
    r"\s*,\s*(?:(?:sections?|articles?|rules?|schedules?|preamble)\b|"
    r"(?:sec|art|sch)\.(?=\s|$|[0-9])|"
    r"(?:sec|art|sch)\b|"
    r"(?:दफा|धारा|नियम|अनुसूची|प्रस्तावना)(?=\s|$|[०-९0-9.,;:]))"
    r".*$",
    re.IGNORECASE,
)
_UNCOMMA_ACT_SUFFIX_RE = re.compile(
    r"(?:^|\s+)(?:(?:section|article|rule|schedule|preamble)\b|"
    r"(?:sec|art|sch)\.(?=\s|$|[0-9])|"
    r"(?:sec|art|sch)\b|"
    r"(?:दफा|धारा|नियम|अनुसूची|प्रस्तावना)(?=\s|$|[०-९0-9.,;:]))"
    r".*$",
    re.IGNORECASE,
)
_NKP_SUFFIX_STRIP_RE = re.compile(
    r"\s*(?:,\s*)?(?:decision\s*(?:no\.?|number|#)?\s*[:.#]?\s*[0-9\u0966-\u096F]+|"
    r"dn\s*[:.#]?\s*[0-9\u0966-\u096F]+|"
    r"निर्णय\s*नं\.?\s*[:.#]?\s*[0-9\u0966-\u096F]+|"
    r"नि\.?\s*नं\.?\s*[:.#]?\s*[0-9\u0966-\u096F]+|#\s*[0-9\u0966-\u096F]+).*$",
    re.IGNORECASE,
)
_NON_CITATION_BRACKET_LABELS: frozenset[str] = frozenset(
    {
        "citation",
        "उद्धरण",
        "source",
        "sources",
        "ref",
        "note",
        "sic",
        "todo",
        "redacted",
        "citation needed",
        "emphasis added",
        "x",
        "...",
    }
)
_GENERIC_ACT_STOPWORDS: frozenset[str] = frozenset(
    {
        "the",
        "of",
        "and",
        "act",
        "code",
        "rules",
        "rule",
        "regulation",
        "regulations",
        "directive",
        "directives",
        "guideline",
        "guidelines",
        "statute",
        "statutes",
        "law",
        "laws",
        "nepal",
        "ऐन",
        "संहिता",
        "नियमावली",
        "निर्देशिका",
        "नियम",
        "नेपाल",
        "नेपालको",
    }
)
_LEGAL_TERM_CANONICAL_MAP: dict[str, str] = {
    "dewani": "civil",
    "devani": "civil",
    "देवानी": "civil",
    "faujdari": "criminal",
    "aparadh": "criminal",
    "अपराध": "criminal",
    "फौजदारी": "criminal",
    "penal": "criminal",
    "muluki": "muluki",
    "मुलुकी": "muluki",
    "samhita": "code",
    "sanhita": "code",
    "संहिता": "code",
    "ain": "act",
    "ऐन": "act",
    "samvidhan": "constitution",
    "sambidhan": "constitution",
    "संविधान": "constitution",
    "shram": "labour",
    "श्रम": "labour",
    "labor": "labour",
    "kampani": "company",
    "कम्पनी": "company",
    "companies": "company",
    "niyamawali": "regulation",
    "niyamavali": "regulation",
    "नियमावली": "regulation",
    "nirdeshika": "directive",
    "निर्देशिका": "directive",
    "nkp": "nkp",
    "नेकाप": "nkp",
    "kanoon": "nkp",
    "patrika": "nkp",
    "विद्युतीय": "electronic",
    "कारोबार": "transactions",
    "उपभोक्ता": "consumer",
    "संरक्षण": "protection",
    "प्रमाण": "evidence",
}

ChipSourceType = Literal["statute", "nkp_precedent", "regulation", "web"]


def _clean_chip_snippet(text: str | None, max_chars: int = _MAX_SNIPPET_CHARS) -> str | None:
    if not text:
        return None
    compact = re.sub(r"\s+", " ", text).strip()
    if not compact:
        return None
    if len(compact) <= max_chars:
        return compact
    clipped = compact[: max_chars - 3].rsplit(" ", 1)[0].rstrip()
    if not clipped:
        clipped = compact[: max_chars - 3]
    return f"{clipped}..."


def _format_chip_badge(label: str, max_chars: int = _MAX_BADGE_CHARS) -> str:
    compact = re.sub(r"\s+", " ", label).strip()
    if len(compact) <= max_chars:
        return compact
    clipped = compact[: max_chars - 3].rsplit(" ", 1)[0].rstrip()
    if not clipped:
        clipped = compact[: max_chars - 3]
    return f"{clipped}..."


def _normalize_url(url: str) -> str:
    raw = url.strip()
    parsed = urlparse(raw)
    if not parsed.scheme or not parsed.netloc:
        return raw.lower().rstrip("/")
    path = parsed.path.rstrip("/")
    query = f"?{parsed.query}" if parsed.query else ""
    return f"{parsed.scheme.lower()}://{parsed.netloc.lower()}{path}{query}"


def _normalize_sec_id(value: str | None) -> str | None:
    if not value:
        return None
    ascii_val = _to_ascii_digits(value).strip()
    if not ascii_val:
        return None
    m = re.fullmatch(r"0*(\d+)([A-Za-z]*)", ascii_val)
    if m:
        return f"{m.group(1)}{m.group(2).upper()}"
    return ascii_val


def _extract_chip_section_num(text: str) -> str | None:
    m = _CHIP_SECTION_REF_RE.search(text)
    if not m:
        return None
    return _normalize_sec_id(m.group(1))


def _extract_chip_decision_num(text: str) -> str | None:
    m = _DECISION_NUMBER_RE.search(text)
    if not m:
        return None
    digits = _to_ascii_digits(m.group(1)).lstrip("0")
    return digits or _to_ascii_digits(m.group(1))


def _classify_chip_source_type(
    label: str,
    *,
    url: str | None = None,
    chunk: RetrievedChunk | None = None,
    is_web: bool = False,
) -> ChipSourceType:
    if is_web or url or re.match(r"^\s*web\s*:", label, re.IGNORECASE):
        return "web"
    if chunk is not None:
        if chunk.category == CategoryEnum.NKP:
            return "nkp_precedent"
        if chunk.category == CategoryEnum.DIRECTIVES:
            return "regulation"
        if chunk.category == CategoryEnum.WEB:
            return "web"
    if _NKP_CUE_RE.search(label):
        return "nkp_precedent"
    if _REGULATION_CUE_RE.search(label):
        return "regulation"
    return "statute"


def _extract_chip_act_name(label: str, source_type: ChipSourceType) -> str:
    cleaned = re.sub(r"\s+", " ", label).strip()
    if not cleaned:
        return ""
    if source_type == "web":
        return re.sub(r"^\s*web\s*:\s*", "", cleaned, flags=re.IGNORECASE).strip()
    if source_type == "nkp_precedent":
        stripped = _NKP_SUFFIX_STRIP_RE.sub("", cleaned).strip(" ,;:-–—")
        return stripped or cleaned
    stripped = _COMMA_ACT_SUFFIX_RE.sub("", cleaned)
    if stripped == cleaned:
        stripped = _UNCOMMA_ACT_SUFFIX_RE.sub("", cleaned)
    return stripped.strip(" ,;:-–—")


def _canonical_act_tokens(text: str) -> set[str]:
    raw_tokens = re.findall(r"[A-Za-z0-9\u0900-\u097F]+", _to_ascii_digits(text.lower()))
    canonical: set[str] = set()
    for tok in raw_tokens:
        if tok.isdigit() and len(tok) == 4:
            continue
        mapped = _LEGAL_TERM_CANONICAL_MAP.get(tok, tok)
        if mapped in _GENERIC_ACT_STOPWORDS or len(mapped) < 2:
            continue
        canonical.add(mapped)
    return canonical


def _act_names_compatible(parsed_act: str, chunk: RetrievedChunk) -> tuple[bool, int]:
    if not parsed_act:
        return True, 0
    target_text = f"{chunk.act_name} {chunk.citation_label}".strip()
    if not target_text:
        return False, 0
    norm_parsed = re.sub(r"\s+", " ", parsed_act).strip().lower()
    norm_target = re.sub(r"\s+", " ", target_text).strip().lower()
    if len(norm_parsed) >= 4 and (
        norm_parsed in norm_target or (chunk.act_name and chunk.act_name.strip().lower() in norm_parsed)
    ):
        return True, 5

    parsed_tokens = _canonical_act_tokens(parsed_act)
    target_tokens = _canonical_act_tokens(target_text)
    if not parsed_tokens:
        return True, 0
    overlap = len(parsed_tokens & target_tokens)
    return overlap > 0, overlap


def _match_chunk_for_chip(
    raw_label: str,
    *,
    source_type: ChipSourceType,
    parsed_act: str,
    parsed_sec: str | None,
    parsed_dn: str | None,
    chunks: Sequence[RetrievedChunk],
) -> RetrievedChunk | None:
    if not chunks:
        return None

    norm_label = re.sub(r"\s+", " ", raw_label).strip().lower()
    wants_devanagari = bool(_DEVANAGARI_RE.search(raw_label))

    scored: list[tuple[int, int, int, float, RetrievedChunk]] = []
    for chunk in chunks:
        chunk_label = re.sub(r"\s+", " ", (chunk.citation_label or "")).strip().lower()
        exact_label = 1 if (chunk_label and chunk_label == norm_label) else 0

        chunk_dn = _extract_chunk_decision_num(chunk)
        chunk_sec = _normalize_sec_id(chunk.section_num)

        if source_type == "nkp_precedent":
            if parsed_dn:
                if chunk_dn != parsed_dn and not exact_label:
                    continue
                match_tier = 4 if exact_label else 3
            elif exact_label:
                match_tier = 4
            elif chunk.category == CategoryEnum.NKP:
                compatible, overlap = _act_names_compatible(parsed_act, chunk)
                if not compatible:
                    continue
                match_tier = 2 if overlap > 0 else 1
            else:
                continue
        else:
            if parsed_sec:
                if chunk_sec != parsed_sec and not exact_label:
                    continue
                compatible, overlap = _act_names_compatible(parsed_act, chunk)
                if not compatible and not exact_label:
                    continue
                match_tier = 4 if exact_label else (3 if overlap > 0 else 2)
            elif exact_label:
                match_tier = 4
                overlap = 5
            else:
                compatible, overlap = _act_names_compatible(parsed_act, chunk)
                if not compatible or overlap == 0:
                    continue
                if "preamble" in norm_label and "preamble" not in chunk_label:
                    continue
                match_tier = 2

        chunk_is_ne = chunk.language in ("NE", "NP", "BILINGUAL") or bool(_DEVANAGARI_RE.search(chunk.citation_label))
        lang_match = 1 if (wants_devanagari == chunk_is_ne or chunk.language == "BILINGUAL") else 0
        act_overlap = overlap if source_type != "nkp_precedent" or not parsed_dn else 1
        scored.append((match_tier, lang_match, act_overlap, float(chunk.score), chunk))

    if not scored:
        return None
    scored.sort(key=lambda item: (item[0], item[1], item[2], item[3]), reverse=True)
    return scored[0][4]


def _match_web_result_for_chip(
    raw_label: str,
    *,
    link_url: str | None,
    web_results: Sequence[WebSearchResult],
) -> WebSearchResult | None:
    if not web_results:
        return None

    norm_url = _normalize_url(link_url) if link_url else None
    if norm_url:
        for hit in web_results:
            if hit.url and _normalize_url(hit.url) == norm_url:
                return hit

    stripped_title = re.sub(r"^\s*web\s*:\s*", "", raw_label, flags=re.IGNORECASE).strip().lower()
    if stripped_title:
        for hit in web_results:
            if hit.title and hit.title.strip().lower() == stripped_title:
                return hit
    return None


def _resolve_chip_language(
    raw_label: str,
    *,
    default_language: str,
    matched_chunk: RetrievedChunk | None = None,
) -> str:
    if _DEVANAGARI_RE.search(raw_label):
        return "NP"
    if default_language in ("EN", "NP"):
        return default_language
    if matched_chunk is not None and matched_chunk.language:
        return "NP" if matched_chunk.language in ("NE", "NP") else matched_chunk.language
    return "EN"


def _chip_dedup_key(
    *,
    label: str,
    source_type: ChipSourceType,
    url: str | None,
    decision_number: str | None,
) -> str:
    if source_type == "web" and url:
        return f"web:{_normalize_url(url)}"
    if source_type == "nkp_precedent" and decision_number:
        return f"nkp:{decision_number}"
    norm_label = _to_ascii_digits(re.sub(r"\s+", " ", label).strip().lower())
    norm_label = re.sub(r"\bsection\b", "sec", norm_label)
    norm_label = re.sub(r"\bsec\.", "sec", norm_label)
    norm_label = re.sub(r"\barticle\b", "art", norm_label)
    norm_label = re.sub(r"\bart\.", "art", norm_label)
    return f"{source_type}:{norm_label}"


def _make_chip_id(dedup_key: str) -> str:
    digest = hashlib.sha1(dedup_key.encode("utf-8")).hexdigest()[:12]
    return f"chip-{digest}"


def _extract_chunk_decision_num(chunk: RetrievedChunk) -> str | None:
    raw_dn = chunk.metadata.get("decision_number") if isinstance(chunk.metadata, Mapping) else None
    if raw_dn:
        cleaned = _to_ascii_digits(str(raw_dn)).strip().lstrip("0")
        return cleaned or _to_ascii_digits(str(raw_dn)).strip() or None
    return _extract_chip_decision_num(
        f"{chunk.citation_label} {chunk.act_name} {chunk.section_title or ''} {chunk.text[:300]}"
    )


def _build_inline_web_chip(
    raw_label: str,
    *,
    link_url: str | None,
    web_results: Sequence[WebSearchResult],
    language: str,
) -> CitationChipMeta:
    matched_web = _match_web_result_for_chip(
        raw_label,
        link_url=link_url,
        web_results=web_results,
    )
    act_name = _extract_chip_act_name(raw_label, "web")
    if not act_name and matched_web is not None:
        act_name = (matched_web.title or matched_web.domain or "").strip()
    resolved_url = link_url or (matched_web.url if matched_web else None)
    dedup_key = _chip_dedup_key(
        label=raw_label,
        source_type="web",
        url=resolved_url,
        decision_number=None,
    )
    return CitationChipMeta(
        chip_id=_make_chip_id(dedup_key),
        label=raw_label,
        display_badge=_format_chip_badge(raw_label),
        source_type="web",
        act_name=act_name,
        snippet=_clean_chip_snippet(
            (matched_web.snippet or matched_web.content) if matched_web else None
        ),
        retrieval_sources=(
            [matched_web.source]
            if matched_web and matched_web.source
            else (["web"] if matched_web else [])
        ),
        score=matched_web.score if matched_web else None,
        url=resolved_url,
        language=_resolve_chip_language(raw_label, default_language=language),
    )


def _build_chip_from_chunk(
    chunk: RetrievedChunk,
    *,
    language: str = "EN",
) -> CitationChipMeta | None:
    label = _chunk_citation_label(chunk)
    if not label:
        return None
    source_type = _classify_chip_source_type(label, url=chunk.source_url, chunk=chunk)
    section_num = _normalize_sec_id(chunk.section_num) or _extract_chip_section_num(label)
    decision_number = _extract_chunk_decision_num(chunk)
    act_name = (chunk.act_name or "").strip() or _extract_chip_act_name(label, source_type)
    resolved_lang = _resolve_chip_language(label, default_language=language, matched_chunk=chunk)
    dedup_key = _chip_dedup_key(
        label=label,
        source_type=source_type,
        url=chunk.source_url,
        decision_number=decision_number,
    )
    return CitationChipMeta(
        chip_id=_make_chip_id(dedup_key),
        label=label,
        display_badge=_format_chip_badge(label),
        source_type=source_type,
        act_name=act_name,
        section_num=section_num,
        decision_number=decision_number,
        chunk_id=chunk.chunk_id,
        doc_id=chunk.doc_id,
        snippet=_clean_chip_snippet(chunk.text),
        retrieval_sources=list(chunk.retrieval_sources),
        score=float(chunk.score),
        url=chunk.source_url,
        language=resolved_lang,
    )


def _build_chip_from_web_result(
    hit: WebSearchResult,
    *,
    language: str = "EN",
) -> CitationChipMeta | None:
    title = (hit.title or "").strip()
    url = (hit.url or "").strip()
    if not title and not url:
        return None
    label = f"Web: {title}" if title else f"Web: {hit.domain or url}"
    dedup_key = _chip_dedup_key(
        label=label,
        source_type="web",
        url=url or None,
        decision_number=None,
    )
    return CitationChipMeta(
        chip_id=_make_chip_id(dedup_key),
        label=label,
        display_badge=_format_chip_badge(label),
        source_type="web",
        act_name=title or (hit.domain or ""),
        snippet=_clean_chip_snippet(hit.snippet or hit.content),
        retrieval_sources=[hit.source] if hit.source else ["web"],
        score=hit.score,
        url=url or None,
        language=_resolve_chip_language(label, default_language=language),
    )


def _is_trivial_bracket_label(raw_label: str) -> bool:
    cleaned = re.sub(r"\s+", " ", raw_label).strip()
    if not cleaned or len(cleaned) < 3 or len(cleaned) > 160:
        return True
    if cleaned.lower() in _NON_CITATION_BRACKET_LABELS:
        return True
    return _to_ascii_digits(cleaned).isdigit()


def _is_valid_citation_candidate(raw_label: str) -> bool:
    if _is_trivial_bracket_label(raw_label):
        return False
    return bool(_LEGAL_CITATION_CUE_RE.search(raw_label))


def _expand_bracket_segments(
    raw_label: str,
    *,
    chunks: Sequence[RetrievedChunk],
) -> list[str]:
    if ";" not in raw_label:
        return [raw_label]
    parts = [part.strip() for part in raw_label.split(";") if part.strip()]
    if len(parts) < 2:
        return [raw_label]

    expanded: list[str] = []
    prev_act = ""
    for part in parts:
        candidate = part
        if prev_act and re.match(
            r"^(?:sec\.?|section|art\.?|article|rule|दफा|धारा|नियम)\s*[0-9\u0966-\u096F]+",
            part,
            re.IGNORECASE,
        ):
            candidate = f"{prev_act}, {part}"
        st = _classify_chip_source_type(candidate)
        act_guess = _extract_chip_act_name(candidate, st)
        if not _is_valid_citation_candidate(candidate) and not _match_chunk_for_chip(
            candidate,
            source_type=st,
            parsed_act=act_guess,
            parsed_sec=_extract_chip_section_num(candidate),
            parsed_dn=_extract_chip_decision_num(candidate),
            chunks=chunks,
        ):
            return [raw_label]
        if act_guess:
            prev_act = act_guess
        expanded.append(candidate)
    return expanded


def _chip_key_for_meta(chip: CitationChipMeta) -> str:
    return _chip_dedup_key(
        label=chip.label,
        source_type=chip.source_type,
        url=chip.url,
        decision_number=chip.decision_number,
    )


def build_context_citation_chips(
    chunks: Sequence[RetrievedChunk] = (),
    web_results: Sequence[WebSearchResult] = (),
    language: str = "EN",
    *,
    max_chips: int = DEFAULT_MAX_CITATION_CHIPS,
) -> list[CitationChipMeta]:
    """Build deduplicated, bounded `CitationChipMeta` entries directly from retrieved RAG/web sources."""
    if max_chips <= 0 or (not chunks and not web_results):
        return []

    chips: list[CitationChipMeta] = []
    seen_keys: set[str] = set()

    def _add(chip: CitationChipMeta | None) -> bool:
        if chip is None or len(chips) >= max_chips:
            return len(chips) >= max_chips
        key = _chip_key_for_meta(chip)
        if key not in seen_keys:
            seen_keys.add(key)
            chips.append(chip)
        return len(chips) >= max_chips

    for chunk in chunks:
        if _add(_build_chip_from_chunk(chunk, language=language)):
            return chips
    for hit in web_results:
        if _add(_build_chip_from_web_result(hit, language=language)):
            return chips
    return chips


def extract_grounding_citation_chips(
    answer: str,
    chunks: Sequence[RetrievedChunk] = (),
    web_results: Sequence[WebSearchResult] = (),
    language: str = "EN",
    *,
    max_chips: int = DEFAULT_MAX_CITATION_CHIPS,
) -> list[CitationChipMeta]:
    """Extract inline bracket citations from `answer` and link retrieved `chunks`/`web_results` without fabrication."""
    if not answer or not answer.strip() or max_chips <= 0:
        return []

    chips: list[CitationChipMeta] = []
    seen_keys: set[str] = set()

    def _record_chip(chip: CitationChipMeta | None) -> None:
        if chip is None or len(chips) >= max_chips:
            return
        key = _chip_key_for_meta(chip)
        if key in seen_keys:
            return
        seen_keys.add(key)
        chips.append(chip)

    for match in _COMBINED_INLINE_CITATION_RE.finditer(answer):
        if len(chips) >= max_chips:
            break

        link_label = match.group("link_label")
        link_url = match.group("link_url")
        if link_label is not None and link_url is not None:
            cleaned_label = re.sub(r"\s+", " ", link_label).strip()
            cleaned_url = link_url.strip()
            if cleaned_label:
                _record_chip(
                    _build_inline_web_chip(
                        cleaned_label,
                        link_url=cleaned_url,
                        web_results=web_results,
                        language=language,
                    )
                )
            continue

        raw_bracket = re.sub(r"\s+", " ", (match.group("bracket_label") or "")).strip()
        if not raw_bracket:
            continue

        # Resolve `[S1]` / `[W1]` reference tags strictly within bounds (no fabrication).
        s_tag = re.fullmatch(r"S(\d+)", raw_bracket, re.IGNORECASE)
        if s_tag:
            ref_idx = int(s_tag.group(1)) - 1
            if 0 <= ref_idx < len(chunks):
                _record_chip(_build_chip_from_chunk(chunks[ref_idx], language=language))
            continue

        w_tag = re.fullmatch(r"W(\d+)", raw_bracket, re.IGNORECASE)
        if w_tag:
            ref_idx = int(w_tag.group(1)) - 1
            if 0 <= ref_idx < len(web_results):
                _record_chip(_build_chip_from_web_result(web_results[ref_idx], language=language))
            continue

        for segment in _expand_bracket_segments(raw_bracket, chunks=chunks):
            if len(chips) >= max_chips:
                break
            if _is_trivial_bracket_label(segment):
                continue

            if re.match(r"^\s*web\s*:", segment, re.IGNORECASE):
                _record_chip(
                    _build_inline_web_chip(
                        segment,
                        link_url=None,
                        web_results=web_results,
                        language=language,
                    )
                )
                continue

            initial_type = _classify_chip_source_type(segment)
            parsed_act = _extract_chip_act_name(segment, initial_type)
            parsed_sec = _extract_chip_section_num(segment)
            parsed_dn = _extract_chip_decision_num(segment)

            matched_chunk = _match_chunk_for_chip(
                segment,
                source_type=initial_type,
                parsed_act=parsed_act,
                parsed_sec=parsed_sec,
                parsed_dn=parsed_dn,
                chunks=chunks,
            )
            if matched_chunk is None and not _is_valid_citation_candidate(segment):
                continue

            source_type = _classify_chip_source_type(
                segment,
                url=matched_chunk.source_url if matched_chunk else None,
                chunk=matched_chunk,
            )
            act_name = parsed_act or ((matched_chunk.act_name or "").strip() if matched_chunk else "")
            section_num = parsed_sec or (
                _normalize_sec_id(matched_chunk.section_num) if matched_chunk else None
            )
            decision_number = parsed_dn or (
                _extract_chunk_decision_num(matched_chunk) if matched_chunk else None
            )
            dedup_key = _chip_dedup_key(
                label=segment,
                source_type=source_type,
                url=matched_chunk.source_url if matched_chunk else None,
                decision_number=decision_number,
            )
            _record_chip(
                CitationChipMeta(
                    chip_id=_make_chip_id(dedup_key),
                    label=segment,
                    display_badge=_format_chip_badge(segment),
                    source_type=source_type,
                    act_name=act_name,
                    section_num=section_num,
                    decision_number=decision_number,
                    chunk_id=matched_chunk.chunk_id if matched_chunk else None,
                    doc_id=matched_chunk.doc_id if matched_chunk else None,
                    snippet=_clean_chip_snippet(matched_chunk.text) if matched_chunk else None,
                    retrieval_sources=list(matched_chunk.retrieval_sources) if matched_chunk else [],
                    score=float(matched_chunk.score) if matched_chunk else None,
                    url=matched_chunk.source_url if matched_chunk else None,
                    language=_resolve_chip_language(
                        segment,
                        default_language=language,
                        matched_chunk=matched_chunk,
                    ),
                )
            )

    return chips


# ---------------------------------------------------------------------------
# US-33: Verbatim Statutory Copy Formatting
# ---------------------------------------------------------------------------

_ASCII_ALPHA_RE = re.compile(r"[A-Za-z]")


def _normalize_copy_language(value: str | None) -> Literal["EN", "NP"]:
    upper = (value or "EN").strip().upper()
    if upper in {"NE", "NP", "NEPALI"}:
        return "NP"
    return "EN"


def _resolve_statute_attribution(
    *,
    citation_label: str,
    act_name: str,
    section_num: str | None,
) -> str:
    clean_label = citation_label.strip()
    if clean_label:
        return clean_label
    clean_act = act_name.strip()
    clean_sec = _to_ascii_digits((section_num or "").strip())
    if clean_act and clean_sec:
        return f"{clean_act}, Sec. {clean_sec}"
    return clean_act


def format_verbatim_statute_copy(
    request_or_label: Union[StatuteCopyRequest, RetrievedChunk, str] = "",
    *,
    citation_label: str | None = None,
    act_name: str | None = None,
    section_num: str | None = None,
    section_title: str | None = None,
    language: Literal["EN", "NP", "NE"] | None = None,
    text_np: str | None = None,
    text_en: str | None = None,
    text: str | None = None,
    include_attribution: bool | None = None,
) -> StatuteCopyResponse:
    """Format exact verbatim Nepali/English statutory text and canonical attribution (`US-33`).

    Selects ``text_np`` (or fallback ``text``) when ``language == 'NP'`` and
    ``text_en`` (or fallback ``text``) when ``language == 'EN'``, falling back
    to the alternate supplied language only when the requested language and
    raw text are absent.  Never fabricates statutory text when no text is
    available.
    """
    resolved_label = citation_label or ""
    resolved_act = act_name or ""
    resolved_sec = section_num
    resolved_title = section_title
    resolved_lang_raw = language
    resolved_np = text_np
    resolved_en = text_en
    resolved_raw = text
    resolved_include_attr = include_attribution

    if isinstance(request_or_label, StatuteCopyRequest):
        req = request_or_label
        if citation_label is None:
            resolved_label = req.citation_label
        if act_name is None:
            resolved_act = req.act_name
        if section_num is None:
            resolved_sec = req.section_num
        if language is None:
            resolved_lang_raw = req.language
        if text_np is None:
            resolved_np = req.text_np
        if text_en is None:
            resolved_en = req.text_en
        if text is None:
            resolved_raw = req.text
        if include_attribution is None:
            resolved_include_attr = req.include_attribution
    elif isinstance(request_or_label, RetrievedChunk):
        chunk = request_or_label
        meta = chunk.metadata if isinstance(chunk.metadata, Mapping) else {}
        if citation_label is None:
            resolved_label = chunk.citation_label or ""
        if act_name is None:
            resolved_act = chunk.act_name or ""
        if section_num is None:
            resolved_sec = chunk.section_num
        if section_title is None:
            resolved_title = chunk.section_title
        chunk_lang = (chunk.language or "").strip().upper()
        if language is None:
            resolved_lang_raw = "NP" if chunk_lang in {"NE", "NP"} else "EN"
        if resolved_np is None:
            meta_np = meta.get("text_np") or meta.get("text_ne")
            if isinstance(meta_np, str) and meta_np.strip():
                resolved_np = meta_np
            elif chunk_lang in {"NE", "NP"} and _DEVANAGARI_RE.search(chunk.text or ""):
                resolved_np = chunk.text
        if resolved_en is None:
            meta_en = meta.get("text_en")
            if isinstance(meta_en, str) and meta_en.strip():
                resolved_en = meta_en
            elif chunk_lang == "EN" and _ASCII_ALPHA_RE.search(chunk.text or ""):
                resolved_en = chunk.text
        if resolved_raw is None:
            resolved_raw = chunk.text
    elif isinstance(request_or_label, str) and citation_label is None:
        resolved_label = request_or_label

    resolved_lang = _normalize_copy_language(resolved_lang_raw)
    resolved_include = True if resolved_include_attr is None else bool(resolved_include_attr)
    resolved_act_clean = (resolved_act or "").strip()
    resolved_sec_clean = (
        _to_ascii_digits(resolved_sec.strip()) or None
        if isinstance(resolved_sec, str) and resolved_sec.strip()
        else None
    )
    resolved_title_clean = (
        resolved_title.strip() or None
        if isinstance(resolved_title, str) and resolved_title.strip()
        else None
    )

    clean_np = (resolved_np or "").strip()
    clean_en = (resolved_en or "").strip()
    clean_raw = (resolved_raw or "").strip()

    has_nepali_text = bool(clean_np) or bool(_DEVANAGARI_RE.search(clean_raw))
    has_english_text = bool(clean_en) or bool(_ASCII_ALPHA_RE.search(clean_raw))

    if resolved_lang == "NP":
        verbatim_text = clean_np or clean_raw or clean_en
    else:
        verbatim_text = clean_en or clean_raw or clean_np

    resolved_citation = _resolve_statute_attribution(
        citation_label=resolved_label,
        act_name=resolved_act_clean,
        section_num=resolved_sec_clean,
    )

    if not verbatim_text:
        attribution = ""
        formatted_copy_text = ""
    elif resolved_include and resolved_citation:
        attribution = resolved_citation
        formatted_copy_text = f"{verbatim_text}\n— {attribution}"
    else:
        attribution = ""
        formatted_copy_text = verbatim_text

    return StatuteCopyResponse(
        citation_label=resolved_citation,
        language=resolved_lang,
        verbatim_text=verbatim_text,
        attribution=attribution,
        formatted_copy_text=formatted_copy_text,
        act_name=resolved_act_clean,
        section_num=resolved_sec_clean,
        section_title=resolved_title_clean,
        has_nepali_text=has_nepali_text,
        has_english_text=has_english_text,
    )
