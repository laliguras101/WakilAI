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


def gemini_function_declarations(
    *,
    include_rag: bool = True,
    include_web: bool = True,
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
                    "Search the live web through SearXNG for current or external information: "
                    "recent legal amendments, ordinances, bills, gazette notices, news, recent "
                    "Supreme Court judgments, or any general topic not covered by the local "
                    "law database."
                ),
                "parameters": copy.deepcopy(_SEARCH_WEB_PARAMETERS),
            }
        )
    return declarations


def openai_tool_specs(
    *,
    include_rag: bool = True,
    include_web: bool = True,
) -> list[dict[str, Any]]:
    """Return OpenAI-compatible `tools` entries built from the same declarations."""
    specs: list[dict[str, Any]] = []
    for decl in gemini_function_declarations(include_rag=include_rag, include_web=include_web):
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
    rag_called: bool = False
    web_called: bool = False
    calls: list[dict[str, Any]] = field(default_factory=list)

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
