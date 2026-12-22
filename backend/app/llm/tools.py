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
