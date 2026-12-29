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
TOOL_CANVAS_DRAFT = "draft_canvas_document"

_CATEGORY_VALUES = [c.value for c in CategoryEnum]

_SEARCH_LAW_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {"type": "string", "description": "Topic, act name, and section/article."},
        "top_k": {"type": "integer", "description": "Passages (1-10, default 6)."},
        "act_name": {"type": "string", "description": "Act filter, e.g. 'Muluki Civil Code 2074'."},
        "section_num": {"type": "string", "description": "ASCII section/article number, e.g. '391'."},
        "category": {"type": "string", "enum": _CATEGORY_VALUES},
    },
    "required": ["query"],
}

_SEARCH_WEB_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {"type": "string", "description": "Concise search query (include 'Nepal' for law)."},
        "max_results": {"type": "integer", "description": "Results (1-8, default 4)."},
    },
    "required": ["query"],
}


_MEMORY_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "action": {"type": "string", "enum": ["add", "replace", "remove"]},
        "bucket": {"type": "string", "enum": ["user", "memory"], "description": "user=profile/prefs, memory=legal context."},
        "content": {"type": "string", "description": "One-sentence fact. No IDs/OTPs/passwords/bank nos."},
        "old_text": {"type": "string", "description": "Substring to replace/remove."},
    },
    "required": ["action", "bucket"],
}

_SESSION_SEARCH_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {"type": "string", "description": "Keywords from past chats."},
        "limit": {"type": "integer", "description": "1-8, default 5."},
    },
    "required": ["query"],
}

_CALCULATOR_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "operation": {
            "type": "string",
            "enum": ["court_fee", "land_area", "amount_in_words", "date_convert", "myad_deadline", "days_between"],
        },
        "claim_amount": {"type": "number", "description": "NPR bigo."},
        "mode": {"type": "string", "enum": ["plaint", "appeal", "review", "fixed"]},
        "fixed_category": {"type": "string", "description": "e.g. writ, habeas corpus, partition."},
        "ropani": {"type": "number"},
        "aana": {"type": "number"},
        "paisa": {"type": "number"},
        "daam": {"type": "number"},
        "bigha": {"type": "number"},
        "kattha": {"type": "number"},
        "dhur": {"type": "number"},
        "sq_ft": {"type": "number"},
        "sq_m": {"type": "number"},
        "date_str": {"type": "string", "description": "YYYY-MM-DD BS/AD."},
        "start_date": {"type": "string", "description": "YYYY-MM-DD."},
        "end_date": {"type": "string", "description": "YYYY-MM-DD."},
        "days": {"type": "integer", "description": "Statutory days to add."},
        "source_calendar": {"type": "string", "enum": ["auto", "bs", "ad"]},
    },
    "required": ["operation"],
}

_NKP_RESEARCH_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {"type": "string", "description": "Topic or नि.नं."},
        "decision_no": {"type": "string", "description": "Single नि.नं."},
        "compare_ids": {"type": "array", "items": {"type": "string"}, "description": "Two नि.नं. to compare."},
        "limit": {"type": "integer", "description": "1-8, default 4."},
    },
}

_GLOSSARY_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "query": {"type": "string", "description": "NP/EN/Romanized term."},
        "limit": {"type": "integer", "description": "1-10, default 5."},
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
        "case_ref": {"type": "string", "description": "ID, मुद्दा नं., or title."},
        "title": {"type": "string"},
        "case_no": {"type": "string"},
        "court": {"type": "string"},
        "parties": {"type": "string"},
        "case_type": {"type": "string"},
        "next_date": {"type": "string", "description": "YYYY-MM-DD BS/AD."},
        "date_kind": {"type": "string", "enum": ["peshi", "tarekh", "myad"]},
        "outcome": {"type": "string"},
        "new_next_date": {"type": "string"},
        "status": {"type": "string", "enum": ["active", "pending", "closed"]},
        "notes": {"type": "string"},
    },
    "required": ["action"],
}


_CANVAS_DRAFT_PARAMETERS: dict[str, Any] = {
    "type": "object",
    "properties": {
        "prompt": {
            "type": "string",
            "description": "What to draft, including party details, dates, amounts, and key terms mentioned.",
        },
        "doc_type": {
            "type": "string",
            "enum": ["agreement", "notice", "letter", "petition", "contract", "policy", "document"],
            "description": "Legal document type.",
        },
        "language": {
            "type": "string",
            "enum": ["auto", "EN", "NP"],
            "description": "Draft language (auto matches the user's language).",
        },
    },
    "required": ["prompt"],
}


def gemini_function_declarations(
    *,
    include_rag: bool = True,
    include_web: bool = True,
    include_memory: bool = False,
    include_canvas: bool = True,
) -> list[dict[str, Any]]:
    """Return Gemini-style function declarations (`name`, `description`, `parameters`)."""
    declarations: list[dict[str, Any]] = []
    if include_rag:
        declarations.append(
            {
                "name": TOOL_SEARCH_LAW,
                "description": "Search indexed Nepal statutes/codes/Constitution/precedent notes. Call FIRST for Nepal law questions.",
                "parameters": copy.deepcopy(_SEARCH_LAW_PARAMETERS),
            }
        )
    if include_web:
        declarations.append(
            {
                "name": TOOL_SEARCH_WEB,
                "description": "Live web search for current officeholders, news, amendments, ordinances, or gaps.",
                "parameters": copy.deepcopy(_SEARCH_WEB_PARAMETERS),
            }
        )
    if include_rag:
        declarations.append(
            {
                "name": TOOL_NKP_RESEARCH,
                "description": "Search/lookup/compare NKP Supreme Court decisions (BS 2028–2082 + live nkp.gov.np).",
                "parameters": copy.deepcopy(_NKP_RESEARCH_PARAMETERS),
            }
        )
    declarations.append(
        {
            "name": TOOL_CALCULATOR,
            "description": "Deterministic Nepal legal calculator: CPC 2074 court fees, land area, amount-in-words, BS↔AD, myad.",
            "parameters": copy.deepcopy(_CALCULATOR_PARAMETERS),
        }
    )
    declarations.append(
        {
            "name": TOOL_GLOSSARY,
            "description": "Look up Nepali/English/Romanized legal terms.",
            "parameters": copy.deepcopy(_GLOSSARY_PARAMETERS),
        }
    )
    declarations.append(
        {
            "name": TOOL_COMPANY_CHECK,
            "description": "Validate Pvt. Ltd. setup under Companies Act 2063 (limits, capital, Sec. 12, OCR fee).",
            "parameters": copy.deepcopy(_COMPANY_CHECK_PARAMETERS),
        }
    )
    if include_memory:
        declarations.append(
            {
                "name": TOOL_CASE_TRACKER,
                "description": "Manage user's court cases, peshi/tarekh/myad dates, and outcomes.",
                "parameters": copy.deepcopy(_CASE_TRACKER_PARAMETERS),
            }
        )
    if include_memory:
        declarations.append(
            {
                "name": TOOL_MEMORY,
                "description": "Save/replace/remove durable user facts (never store IDs/OTPs/passwords/bank nos).",
                "parameters": copy.deepcopy(_MEMORY_PARAMETERS),
            }
        )
        declarations.append(
            {
                "name": TOOL_SESSION_SEARCH,
                "description": "Search user's past non-temporary conversations.",
                "parameters": copy.deepcopy(_SESSION_SEARCH_PARAMETERS),
            }
        )
    if include_canvas:
        declarations.append(
            {
                "name": TOOL_CANVAS_DRAFT,
                "description": "Draft a formatted Nepal legal document (agreement, notice, letter, petition, contract, policy) directly into Wakil Canvas on the user's screen. Use when the user asks to draft, write, create, or prepare a full document.",
                "parameters": copy.deepcopy(_CANVAS_DRAFT_PARAMETERS),
            }
        )
    return declarations


def openai_tool_specs(
    *,
    include_rag: bool = True,
    include_web: bool = True,
    include_memory: bool = False,
    include_canvas: bool = True,
) -> list[dict[str, Any]]:
    """Return OpenAI-compatible `tools` entries built from the same declarations."""
    specs: list[dict[str, Any]] = []
    for decl in gemini_function_declarations(
        include_rag=include_rag,
        include_web=include_web,
        include_memory=include_memory,
        include_canvas=include_canvas,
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
    canvas_documents: list[dict[str, Any]] = field(default_factory=list)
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
