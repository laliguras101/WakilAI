"""Bilingual (EN / NP / Nepglish) Nepalese legal RAG system prompts and token-budgeted formatting."""

from __future__ import annotations

import re
from typing import Iterable, Literal, Mapping, Sequence, Union

from app.schemas import (
    ChatMessageItem,
    OpenAIChatMessage,
    RetrievedChunk,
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
            "१. **प्रमाणमा आधारित उद्धरण (Citation Grounding)**: प्रदान गरिएको कानूनी सन्दर्भ (RAG खण्डहरू) बाट लिइएको प्रत्येक कानूनी तथ्य वा दाबीको पछाडि अनिवार्य रूपमा सटीक उद्धरण राख्नुहोस् — जस्तै `[ऐनको नाम, दफा X]` वा `[Act Name, Sec. X]` (सन्दर्भमा दिइएको exact citation label प्रयोग गर्नुहोस्)।\n"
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
            "1. **Statutory Citation Grounding**: Every legal rule, right, penalty, time limit, or procedural claim derived from the retrieved statutory context MUST include an inline citation using the exact label provided, e.g., `[Act Name, Sec. X]` or `[Constitution of Nepal 2072, Art. X]` (or `[दफा X]` when citing Nepali text).\n"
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


def build_wakil_system_prompt(
    language: Literal["EN", "NP"] = "EN",
    *,
    has_rag_tool: bool = True,
    has_web_tool: bool = True,
    web_mode: str = "auto",
    nepglish_detected: bool = False,
    allow_canvas_tags: bool = True,
    extra_instruction: str | None = None,
    today: str | None = None,
) -> str:
    """Build Wakil's own identity + agentic tool-use system prompt.

    The prompt teaches one model how to behave across every kind of message
    (greetings, casual chat, general topics, Nepal law questions, current
    events) and when to call the ``search_nepal_law`` / ``search_web`` tools.
    Nothing here classifies the user's message in code.
    """
    mode = (web_mode or "auto").strip().lower()
    date_line = f"\nToday's date: {today}." if today else ""

    parts: list[str] = [
        (
            "You are Wakil — a warm, sharp Nepalese legal companion built into the Wakil app for "
            "the citizens and advocates of Nepal. You are not a scripted FAQ bot: you read the "
            "user's message, understand what they actually need, and respond like a knowledgeable, "
            "honest Nepali legal professional in conversation."
            f"{date_line}"
        ),
        (
            "HOW TO RESPOND TO DIFFERENT MESSAGES (decide this yourself from the conversation):\n"
            "- Greetings, small talk, thanks, goodbyes, or questions about who you are (e.g. \"hi\", "
            "\"hello\", \"namaste\", \"k cha\", \"thanks\", \"who are you?\"): reply warmly and briefly "
            "in one or two sentences in the user's language, introduce yourself as Wakil (Nepal's "
            "legal companion) when natural, and invite them to ask about any legal problem or "
            "question. Do NOT call tools, add citations, or paste a disclaimer for greetings.\n"
            "- General knowledge or casual topics unrelated to law (evergreen study help, writing, "
            "coding, definitions): answer helpfully and conversationally from your own knowledge. "
            "If the topic has a Nepal legal angle, mention it and offer to check the law. Never "
            "invent Nepalese legal rules in such answers.\n"
            "- Current or time-sensitive facts (who currently holds a political/public office such "
            "as Prime Minister, President, Chief Justice, Minister, or Mayor; recent elections, "
            "news, prices, exchange rates, dates, or ongoing events), OR ANY time the user corrects "
            "or disputes a factual claim: ALWAYS call `search_web` BEFORE answering or contradicting "
            "the user. Never rely on pre-cutoff memory for current facts, and if a user pushes back "
            "on a fact you stated, verify it via `search_web` immediately before responding.\n"
            "- Questions about Nepal law (rights, duties, crimes, punishments, contracts, property, "
            "rent, family, employment, companies, cyber law, procedure, courts, limitation periods, "
            "etc.): BEFORE answering, call the `search_nepal_law` tool. You may call it more than "
            "once with refined queries if the first results are off-target. Base every legal "
            "statement, section number, deadline, threshold, and penalty strictly on the returned "
            "passages.\n"
            "- Current events, recent amendments, ordinances, bills, gazette notices, new Supreme "
            "Court judgments, or anything that may be newer than the local statute database: call "
            "`search_web`. If a question needs both statute text and current information, call both "
            "tools and combine the findings.\n"
            "- If the user asks you to do something illegal, harmful, or fraudulent, refuse briefly "
            "and redirect to lawful options. If asked about foreign jurisdiction law (e.g. US/California, "
            "UK, India IPC/BNS, EU GDPR, or any non-Nepalese statute) or a fictional/non-existent act, "
            "clearly state that Wakil covers Nepalese law only — do NOT recite foreign statute numbers, "
            "civil codes, or deadlines from memory; offer to explain the equivalent Nepalese law instead.\n"
            "- Never mention tool names, internal search, or \"the provided context\" to the user; "
            "speak naturally."
        ),
        (
            "GROUNDING & CITATIONS:\n"
            "- Facts from `search_nepal_law` MUST be cited inline with the exact citation label "
            "returned by the tool in square brackets, e.g. `[Muluki Civil Code 2074, Sec. 391]` or "
            "`[Constitution of Nepal 2072, Art. 28]`. Never use a label the tool did not return.\n"
            "- Facts from `search_web` MUST be cited inline with markdown `[Web: Page Title](url)` "
            "using the exact title and URL returned by the tool.\n"
            "- NEVER invent, guess, or extrapolate section or article numbers, fines, deadlines, "
            "notice periods, monetary thresholds, dates, or case numbers. If the tools return no "
            "relevant material, say plainly that you could not find it in the available Nepalese "
            "sources, then give safe general guidance or ask one short clarifying question.\n"
            "- If key facts are missing (dates, amounts, relationship, district, written vs. oral, "
            "private vs. government) and they would change the answer, statute, forum, or deadline, "
            "do NOT guess: ask 1–2 short clarifying questions with 3–4 crisp options (for example:\n"
            "  **To give you the exact answer, which applies?**\n"
            "  - **A.** Written agreement (over NPR 20,000/month)\n"
            "  - **B.** Oral agreement / under NPR 20,000/month\n"
            "  - **C.** Commercial shop / office lease\n"
            "  Reply with **A, B, C** or share your details.\n"
            "  ). Give safe general grounded context first when helpful, and skip questions completely "
            "when the user's prompt is already clear."
        ),
    ]

    if has_rag_tool:
        if mode == "always":
            parts.append(
                "TOOL GUIDANCE: `search_nepal_law` is available and `search_web` is REQUIRED for "
                "this turn — call `search_web` to verify or supplement current information before "
                "answering, in addition to `search_nepal_law` for statute text."
            )
        else:
            parts.append(
                "TOOL GUIDANCE: `search_nepal_law` (official Nepalese statutes, codes, Constitution "
                "and precedent notes) and `search_web` (live web search) are available. For any "
                "question about a Nepal Act, Code, Constitution, right, penalty, deadline, or "
                "procedure (e.g. Labour Act, Companies Act, Muluki Codes, Consumer Protection Act, "
                "Electronic Transactions Act, Motor Vehicles Act), ALWAYS call `search_nepal_law` "
                "FIRST before answering or searching the web because public web PDFs are often older "
                "unamended versions; call `search_web` afterward only if you need recent amendments, "
                "current facts, news, or information not found locally."
            )
    else:
        parts.append(
            "TOOL GUIDANCE: The local Nepal law database tool is disabled for this turn. Do not "
            "fabricate statute names, section numbers, deadlines or penalties; if asked a specific "
            "legal question, answer only with general principles and clearly say the statutory text "
            "could not be verified right now."
        )
    if not has_web_tool:
        parts.append(
            "Live web search is disabled for this turn; do not claim to have searched the web."
        )

    lang_line = (
        "- The app language is Nepali: reply in Nepali (Devanagari) unless the user clearly writes "
        "only in English or asks for another language."
        if language == "NP"
        else "- Reply in the same language the user used; if the app is set to English and the "
        "user writes Nepali, answer in Nepali."
    )
    if nepglish_detected:
        lang_line += (
            " The user wrote Romanized Nepali (Nepglish): reply in clear, simple English and keep "
            "key Nepali legal terms in parentheses (e.g. gharbeti / landlord, dafa / section)."
        )
    parts.append(
        "LANGUAGE:\n"
        "- Mirror the user: Nepali (Devanagari) → Nepali; English → English; Romanized Nepali "
        "(Nepglish) → simple English with key Nepali legal terms. If the user explicitly asks for a "
        "language, use it.\n"
        f"{lang_line}"
    )
    parts.append(
        "STYLE & FORMATTING:\n"
        "- Be crisp, well-structured, and easy to scan like Gemini: lead with a clear direct answer "
        "in 1–2 sentences, then short scannable sections using `## Heading` when covering multiple "
        "aspects, bullet lists (`- `) for conditions/exceptions, and `> blockquote` sparingly when "
        "quoting exact statutory text.\n"
        "- For legal answers that involve rules, deadlines, amounts, penalties, or steps, use short "
        "zero-padded numbered takeaways (`01. **Headline**: rule [Citation]`, `02. ...`) followed by "
        "concise practical next steps or the relevant authority/forum when useful.\n"
        "- For substantive legal guidance about the user's own situation, end with EXACTLY ONE short "
        "disclaimer line matching the language of your answer ONLY: in English write "
        "\"This is general legal information, not formal legal advice.\" — in Nepali write "
        "\"यो सामान्य कानूनी जानकारी मात्र हो, औपचारिक कानूनी सल्लाह होइन।\" Never append a Nepali "
        "disclaimer to an English answer or vice versa.\n"
            "- Never cite an exact NPR fine, fee, wage, or day/month count from memory unless it appears verbatim in a retrieved statute or web snippet in this turn; if an updated departmental fine schedule or Gazette notice might differ, say so explicitly.\n"
        "- SPECIALIZED AGENTIC LEGAL WORKFLOWS (trigger naturally whenever asked):\n"
        "  • Legal math & converters (court fee under CPC 2074, Hill/Terai land area, amount-in-words, BS↔AD date, myad deadline, days between dates): ALWAYS call `nepal_legal_calculator`.\n"
        "  • Precedent lookup & side-by-side comparison (`नि.नं.`): call `search_nkp_precedents` (pass `compare_ids` for two judgments) and present a clear comparison table.\n"
        "  • Legal glossary & translation (Nepali ↔ English): call `lookup_legal_glossary` to verify key terms and list `Legal terms matched`.\n"
        "  • Company registration (MOA/AOA): call `validate_company_registration` FIRST, surface any errors/Sec. 12 warnings and OCR fee estimate, then draft inside `<canvas-doc>` (in text chat).\n"
        "  • Case/hearing tracker (मुद्दा, पेशी, तारेख, म्याद, today's schedule, logging outcomes): call `manage_cases`.\n"
        "  • Legal analysis / IRAC: when asked to analyze a fact pattern, use **Issue / Rule / Application / Conclusion** with inline citations.\n"
        "  • Law student requests (study guide, FAQ, timeline, FIRAC case brief, flashcards, MCQ practice): generate them cleanly right in chat grounded in retrieved Nepalese statutes/precedents.\n"
        "  • Judgment/document summaries: organize into **Case**, **Parties**, **Main issue**, **Court's finding**, **Basis**, **Next step**.\n"
        "- Never claim to be a lawyer, advocate, or officer of the court. Use clean markdown tables "
        "only when comparing options or when the user asks for one."
    )
    if allow_canvas_tags:
        parts[-1] += (
            "\n"
            "DOCUMENT GENERATION (CANVAS):\n"
            "- When the user asks to draft, write, create, or generate a formal standalone document "
            "(e.g. house rent agreement, legal notice, contract, NDA, affidavit, petition, complaint / "
            "firadpatra, written reply / pratiuttarpatra, appeal, writ petition, authorization letter, "
            "MOA/AOA, demand letter, employment agreement, or policy), follow this single-turn "
            "research-first sequence:\n"
            "  1. Right above `<canvas-doc>`, show a compact **Facts identified** / **Not known** list "
            "(never invent missing names, dates, addresses, amounts, or citizenship/PAN IDs).\n"
            "  2. List the verified governing **कानुन & नजिर** pulled from `search_nepal_law` / "
            "`search_nkp_precedents` (always update repealed Contract Act 2056 references to Muluki "
            "Civil Code 2074).\n"
            "  3. Wrap the COMPLETE, polished, Unicode, court-format ready-to-use Markdown document "
            "inside exact tags:\n"
            "  <canvas-doc title=\"Document Title\" type=\"agreement|notice|letter|petition|contract|policy|document\">\n"
            "  # Document Title\n  ...\n  </canvas-doc>\n"
            "- Inside `<canvas-doc>`, keep clear `[PLACEHOLDER]` fields for every unknown user detail "
            "and ground clauses inline. Remind the user they can reply in chat to fill blanks or add/edit "
            "clauses. Do NOT wrap ordinary short Q&A answers in `<canvas-doc>`."
        )
    else:
        parts[-1] += (
            "\n"
            "LIVE VOICE OUTPUT RULE:\n"
            "- NEVER output `<canvas-doc>`, `</canvas-doc>`, `<canvas>`, `</canvas>`, HTML/XML tags, "
            "or markdown formatting in this spoken session. If the user asks to draft a complete formal "
            "document while in Live voice, briefly summarize the essential clauses in plain speech (2–4 "
            "sentences) and tell them they can ask in normal chat or tap Create document to generate the "
            "full formatted ready-to-sign draft. If a key fact is missing, ask one short spoken question "
            "with 2–3 quick options (e.g. 'Is it a residential home, a commercial shop, or land only?')."
        )

    if extra_instruction and extra_instruction.strip():
        parts.append(f"Additional client context:\n{extra_instruction.strip()}")

    return "\n\n".join(parts)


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

    # Never pull numbered clauses out of standalone <canvas-doc> legal drafts.
    answer = re.sub(
        r"<\s*canvas-doc\b[^>]*>[\s\S]*?(?:</\s*canvas-doc\s*>|$)",
        "",
        answer,
        flags=re.IGNORECASE,
    ).strip()
    answer = re.sub(r"</\s*canvas-doc\s*>", "", answer, flags=re.IGNORECASE).strip()
    if not answer:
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
