"""Model-facing tool definitions and per-request tool result tracking for Wakil.

Wakil exposes its Nepal law retrieval (RAG) and live web search (SearXNG with
free fallbacks) as ordinary tools. The LLM itself decides — from its system
prompt and the conversation — whether a message is a greeting, casual chat,
general question, or a legal question that needs a tool call. There is no
keyword/intent classifier in the backend.
"""

from __future__ import annotations

import copy
from dataclasses import dataclass, field
from typing import Any, Mapping, Sequence

from app.schemas import CategoryEnum, RetrievedChunk, WebSearchResult

TOOL_SEARCH_LAW = "search_nepal_law"
TOOL_SEARCH_WEB = "search_web"
TOOL_MEMORY = "memory"
TOOL_SESSION_SEARCH = "session_search"
TOOL_CALCULATOR = "nepal_legal_calculator"
TOOL_NKP_RESEARCH = "search_nkp_precedents"
TOOL_GLOSSARY = "lookup_legal_glossary"
TOOL_COMPANY_CHECK = "validate_company_registration"
TOOL_CASE_TRACKER = "manage_cases"

_CATEGORY_VALUES = [c.value for c in CategoryEnum]

_SEARCH_LAW_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {
            "type": "string",
            "description": (
                "Search query for the Nepalese statutory corpus. Include the legal topic, "
                "the statute name if mentioned, and any section/article number the user gave."
            ),
        },
        "top_k": {
            "type": "integer",
            "description": "Number of statutory passages to return (1-10). Default 6.",
        },
        "act_name": {
            "type": "string",
            "description": "Optional statute/act name filter, e.g. 'Muluki Civil Code 2074'.",
        },
        "section_num": {
            "type": "string",
            "description": "Optional section or article number filter in ASCII digits, e.g. '391'.",
        },
        "category": {
            "type": "string",
            "enum": _CATEGORY_VALUES,
            "description": "Optional corpus category filter.",
        },
    },
    "required": ["query"],
}

_SEARCH_WEB_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {
            "type": "string",
            "description": (
                "Web search query. For Nepalese legal topics include 'Nepal' and the statute "
                "or section; for general topics use a concise search-engine style query."
            ),
        },
        "max_results": {
            "type": "integer",
            "description": "Number of web results to return (1-8). Default 4.",
        },
    },
    "required": ["query"],
}


_MEMORY_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "action": {
            "type": "string",
            "enum": ["add", "replace", "remove"],
            "description": "Whether to add a new fact, replace an outdated one, or remove a fact.",
        },
        "bucket": {
            "type": "string",
            "enum": ["user", "memory"],
            "description": (
                "'user' for identity/preferences (name, language, style, district/province); "
                "'memory' for durable legal context or recurring topics."
            ),
        },
        "content": {
            "type": "string",
            "description": "Short single-sentence fact to save or replacement text. Never store IDs, passwords, OTPs, or bank numbers.",
        },
        "old_text": {
            "type": "string",
            "description": "Short substring matching the existing entry to replace or remove.",
        },
    },
    "required": ["action", "bucket"],
}

_SESSION_SEARCH_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {
            "type": "string",
            "description": "Keywords to search in the user's past non-temporary conversations.",
        },
        "limit": {
            "type": "integer",
            "description": "Max excerpts to return (1-8). Default 5.",
        },
    },
    "required": ["query"],
}

_CALCULATOR_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "operation": {
            "type": "string",
            "enum": [
                "court_fee",
                "land_area",
                "amount_in_words",
                "date_convert",
                "myad_deadline",
                "days_between",
            ],
            "description": "Exact deterministic Nepal legal calculation or conversion to run.",
        },
        "claim_amount": {"type": "number", "description": "NPR claim valuation (bigo) for court_fee or amount_in_words."},
        "mode": {"type": "string", "enum": ["plaint", "appeal", "review", "fixed"], "description": "Court fee mode."},
        "fixed_category": {"type": "string", "description": "Optional fixed-fee category (e.g. writ, habeas corpus, partition)."},
        "ropani": {"type": "number"},
        "aana": {"type": "number"},
        "paisa": {"type": "number"},
        "daam": {"type": "number"},
        "bigha": {"type": "number"},
        "kattha": {"type": "number"},
        "dhur": {"type": "number"},
        "sq_ft": {"type": "number"},
        "sq_m": {"type": "number"},
        "date_str": {"type": "string", "description": "Date in YYYY-MM-DD (BS or AD) for date_convert."},
        "start_date": {"type": "string", "description": "Start date YYYY-MM-DD for myad_deadline or days_between."},
        "end_date": {"type": "string", "description": "End date YYYY-MM-DD for days_between."},
        "days": {"type": "integer", "description": "Number of statutory days to add for myad_deadline (e.g. 15, 21, 35, 70)."},
        "source_calendar": {"type": "string", "enum": ["auto", "bs", "ad"]},
    },
    "required": ["operation"],
}

_NKP_RESEARCH_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {"type": "string", "description": "Topic, keywords, or decision number (e.g. '11383' or 'cheque bounce')."},
        "decision_no": {"type": "string", "description": "Optional single NKP decision number (नि.नं.) lookup."},
        "compare_ids": {
            "type": "array",
            "items": {"type": "string"},
            "description": "Optional pair of NKP decision numbers to compare side by side (e.g. ['11383', '11430']).",
        },
        "limit": {"type": "integer", "description": "Max decisions to return (1-8). Default 4."},
    },
}

_GLOSSARY_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {"type": "string", "description": "Nepali, English, or Romanized legal term (e.g. 'खिचोला', 'firadpatra', 'certiorari')."},
        "limit": {"type": "integer", "description": "Max glossary matches (1-10). Default 5."},
    },
    "required": ["query"],
}

_COMPANY_CHECK_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "company_name": {"type": "string"},
        "shareholders_count": {"type": "integer"},
        "directors_count": {"type": "integer"},
        "authorized_capital_npr": {"type": "number"},
        "issued_capital_npr": {"type": "number"},
        "paid_up_capital_npr": {"type": "number"},
        "share_par_value_npr": {"type": "number"},
        "objectives": {"type": "string"},
    },
}

_CASE_TRACKER_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "action": {
            "type": "string",
            "enum": ["add_case", "list_cases", "today", "log_outcome", "update_status", "delete_case", "check_peshi"],
        },
        "case_ref": {"type": "string", "description": "Case ID, case number (मुद्दा नं.), or title match."},
        "title": {"type": "string", "description": "Short case title for add_case."},
        "case_no": {"type": "string", "description": "Court case number (मुद्दा नं.)."},
        "court": {"type": "string", "description": "Court name (e.g. Kathmandu District Court)."},
        "parties": {"type": "string"},
        "case_type": {"type": "string"},
        "next_date": {"type": "string", "description": "Next peshi/tarekh/myad date (YYYY-MM-DD BS or AD)."},
        "date_kind": {"type": "string", "enum": ["peshi", "tarekh", "myad"]},
        "outcome": {"type": "string", "description": "Hearing outcome for log_outcome."},
        "new_next_date": {"type": "string", "description": "Rescheduled next date for log_outcome."},
        "status": {"type": "string", "enum": ["active", "pending", "closed"]},
        "notes": {"type": "string"},
    },
    "required": ["action"],
}


def gemini_function_declarations(
    *,
    include_rag: bool = True,
    include_web: bool = True,
    include_memory: bool = False,
) -> list[dict[str, Any]]:
    """Return Gemini-style function declarations (`name`, `description`, `parameters`)."""
    declarations: list[dict[str, Any]] = []
    if include_rag:
        declarations.append(
            {
                "name": TOOL_SEARCH_LAW,
                "description": (
                    "Search Wakil's official Nepal law database: Constitution of Nepal 2072, "
                    "Muluki Civil and Criminal Codes 2074, Labour Act, Electronic Transactions Act, "
                    "other indexed Nepalese statutes, rules and Supreme Court precedent notes. "
                    "ALWAYS call this before answering a question about Nepalese law, rights, "
                    "duties, offences, penalties, procedures, deadlines, notices, or any specific "
                    "section or article number."
                ),
                "parameters": copy.deepcopy(_SEARCH_LAW_PARAMETERS),
            }
        )
    if include_web:
        declarations.append(
            {
                "name": TOOL_SEARCH_WEB,
                "description": (
                    "Search the live web for current or external information: "
                    "recent legal amendments, ordinances, bills, gazette notices, news, current "
                    "officeholders, recent Supreme Court judgments, or topics not covered by the "
                    "local law database. For existing Nepal statutes/codes/sections, call "
                    "`search_nepal_law` FIRST instead of `search_web`."
                ),
                "parameters": copy.deepcopy(_SEARCH_WEB_PARAMETERS),
            }
        )
    if include_rag:
        declarations.append(
            {
                "name": TOOL_NKP_RESEARCH,
                "description": (
                    "Search Wakil's structured NKP Supreme Court precedent store (1,074+ real "
                    "decisions spanning BS 2028–2082, plus live nkp.gov.np fallback), look up a "
                    "specific decision number (नि.नं.), or compare two NKP precedents side by side."
                ),
                "parameters": copy.deepcopy(_NKP_RESEARCH_PARAMETERS),
            }
        )
    declarations.append(
        {
            "name": TOOL_CALCULATOR,
            "description": (
                "Exact deterministic Nepal legal calculator and converter: court fee slabs "
                "(CPC 2074 Sec. 69/70/73/74), Hill/Terai/sq ft/sq m land area conversion, "
                "bilingual Nepali & English amount-in-words, BS <-> AD date conversion, "
                "myad deadline calculation, and days between dates. Always use this instead "
                "of doing legal arithmetic or calendar conversion in your head."
            ),
            "parameters": copy.deepcopy(_CALCULATOR_PARAMETERS),
        }
    )
    declarations.append(
        {
            "name": TOOL_GLOSSARY,
            "description": (
                "Look up official Nepali/English/Romanized legal terms (e.g. फिरादपत्र, खिचोला, "
                "तमसुक, उत्प्रेषण, हदम्याद, बिगो) for definitions, translation, and exam study."
            ),
            "parameters": copy.deepcopy(_GLOSSARY_PARAMETERS),
        }
    )
    declarations.append(
        {
            "name": TOOL_COMPANY_CHECK,
            "description": (
                "Validate Private Limited company setup under Companies Act 2063 (shareholder/director "
                "limits, capital hierarchy, share math, Sec. 12 restrictions, and OCR fee estimate) "
                "before drafting MOA/AOA."
            ),
            "parameters": copy.deepcopy(_COMPANY_CHECK_PARAMETERS),
        }
    )
    if include_memory:
        declarations.append(
            {
                "name": TOOL_CASE_TRACKER,
                "description": (
                    "Manage the user's own court cases, hearing dates (peshi/tarekh), deadlines (myad), "
                    "and hearing outcomes with reschedule history."
                ),
                "parameters": copy.deepcopy(_CASE_TRACKER_PARAMETERS),
            }
        )
    if include_memory:
        declarations.append(
            {
                "name": TOOL_MEMORY,
                "description": (
                    "Save, replace, or remove a concise durable fact about this user in their "
                    "bounded personal memory (`user` profile or `memory` facts). Use sparingly "
                    "only for genuinely helpful facts, explicit 'remember this' requests, or "
                    "corrections to outdated info. NEVER store citizenship/passport/license/bank "
                    "numbers, OTPs, or passwords."
                ),
                "parameters": copy.deepcopy(_MEMORY_PARAMETERS),
            }
        )
        declarations.append(
            {
                "name": TOOL_SESSION_SEARCH,
                "description": (
                    "Search the user's own past conversations when they refer to something "
                    "discussed earlier or when prior context would make your answer more accurate."
                ),
                "parameters": copy.deepcopy(_SESSION_SEARCH_PARAMETERS),
            }
        )
    return declarations


def openai_tool_specs(
    *,
    include_rag: bool = True,
    include_web: bool = True,
    include_memory: bool = False,
) -> list[dict[str, Any]]:
    """Return OpenAI-compatible `tools` entries built from the same declarations."""
    specs: list[dict[str, Any]] = []
    for decl in gemini_function_declarations(
        include_rag=include_rag,
        include_web=include_web,
        include_memory=include_memory,
    ):
        specs.append(
            {
                "type": "function",
                "function": {
                    "name": decl["name"],
                    "description": decl["description"],
                    "parameters": decl["parameters"],
                },
            }
        )
    return specs


@dataclass(slots=True)
class ToolCall:
    """A single tool invocation requested by the model."""

    id: str
    name: str
    arguments: dict[str, Any]


@dataclass
class ToolRunState:
    """Collects citations, web results, and tool invocations for one chat turn."""

    citations: list[RetrievedChunk] = field(default_factory=list)
    web_results: list[WebSearchResult] = field(default_factory=list)
    nkp_precedents: list[dict[str, Any]] = field(default_factory=list)
    rag_called: bool = False
    web_called: bool = False
    nkp_called: bool = False
    calls: list[dict[str, Any]] = field(default_factory=list)
    tool_steps: list[str] = field(default_factory=list)
    memory_events: list[dict[str, Any]] = field(default_factory=list)
    tool_evidence: list[str] = field(default_factory=list)

    def add_step(self, label: str) -> None:
        clean = (label or "").strip()
        if clean and (not self.tool_steps or self.tool_steps[-1] != clean):
            self.tool_steps.append(clean)

    def add_nkp_precedents(self, items: Sequence[Mapping[str, Any]]) -> None:
        seen = {(p.get("url") or "").strip().lower() for p in self.nkp_precedents}
        for item in items:
            url = str(item.get("url") or "").strip().lower()
            if not url or url in seen:
                continue
            seen.add(url)
            self.nkp_precedents.append(dict(item))

    def add_citations(self, chunks: Sequence[RetrievedChunk]) -> None:
        seen = {c.chunk_id for c in self.citations}
        for chunk in chunks:
            if chunk.chunk_id in seen:
                continue
            seen.add(chunk.chunk_id)
            self.citations.append(chunk)

    def add_web_results(self, results: Sequence[WebSearchResult]) -> None:
        seen = {r.url for r in self.web_results}
        for result in results:
            if not result.url or result.url in seen:
                continue
            seen.add(result.url)
            self.web_results.append(result)

    def record_call(self, name: str, arguments: Mapping[str, Any]) -> None:
        self.calls.append({"name": name, "arguments": dict(arguments)})
