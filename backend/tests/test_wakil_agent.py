"""Tests for Wakil's identity prompt and model-driven agentic tool calls (RAG + web + Live)."""

from __future__ import annotations

import asyncio
import json
import types
from typing import Any, AsyncIterator

import pytest

from app.config import Settings
from app.llm import providers as llm_providers
from app.llm.prompts import build_wakil_system_prompt
from app.llm.tools import (
    TOOL_SEARCH_LAW,
    TOOL_SEARCH_WEB,
    ToolCall,
    ToolRunState,
    openai_tool_specs,
)
from app.pipeline import WakilRAGPipeline
from app.schemas import (
    CategoryEnum,
    ChatRequest,
    LLMOverride,
    RAGSearchResponse,
    RetrievedChunk,
    WebSearchResponse,
    WebSearchResult,
)


def _chunk() -> RetrievedChunk:
    return RetrievedChunk(
        chunk_id="chunk-391",
        doc_id="doc-civil",
        text="Section 391. House rent may be increased after two years as prescribed.",
        act_name="Muluki Civil Code 2074",
        category=CategoryEnum.CODES,
        language="EN",
        section_num="391",
        section_title="Section 391. House rent increase",
        citation_label="Muluki Civil Code 2074, Sec. 391",
        score=0.03,
    )


def _scripted_openai(
    monkeypatch: pytest.MonkeyPatch,
    script: list[tuple[str, Any]],
) -> list[dict[str, Any]]:
    """Install a fake AsyncOpenAI that replays `script` entries: ("tool", [calls]) or ("text", str)."""
    recorded: list[dict[str, Any]] = []
    cursor = {"i": 0}

    def _next_entry() -> tuple[str, Any]:
        idx = min(cursor["i"], len(script) - 1)
        cursor["i"] += 1
        return script[idx]

    async def _stream_tool(calls: list[dict[str, Any]]) -> AsyncIterator[Any]:
        for idx, call in enumerate(calls):
            args = json.dumps(call.get("arguments") or {})
            yield types.SimpleNamespace(
                choices=[
                    types.SimpleNamespace(
                        delta=types.SimpleNamespace(
                            content=None,
                            tool_calls=[
                                types.SimpleNamespace(
                                    index=idx,
                                    id=call.get("id") or f"call_{idx}",
                                    function=types.SimpleNamespace(
                                        name=call["name"],
                                        arguments=args,
                                    ),
                                )
                            ],
                        ),
                        finish_reason=None,
                    )
                ]
            )
        yield types.SimpleNamespace(
            choices=[
                types.SimpleNamespace(
                    delta=types.SimpleNamespace(content=None, tool_calls=None),
                    finish_reason="tool_calls",
                )
            ]
        )

    async def _stream_text(text: str) -> AsyncIterator[Any]:
        for piece in (text[: len(text) // 2], text[len(text) // 2 :]):
            if piece:
                yield types.SimpleNamespace(
                    choices=[
                        types.SimpleNamespace(
                            delta=types.SimpleNamespace(content=piece),
                            finish_reason=None,
                        )
                    ]
                )
        yield types.SimpleNamespace(
            choices=[
                types.SimpleNamespace(
                    delta=types.SimpleNamespace(content=""),
                    finish_reason="stop",
                )
            ],
            usage=types.SimpleNamespace(prompt_tokens=11, completion_tokens=7, total_tokens=18),
        )

    class FakeAsyncOpenAI:
        def __init__(self, **kwargs: Any) -> None:
            self.chat = types.SimpleNamespace(
                completions=types.SimpleNamespace(create=self._create)
            )

        async def _create(self, **kwargs: Any) -> Any:
            recorded.append(kwargs)
            kind, value = _next_entry()
            if kwargs.get("stream"):
                if kind == "tool":
                    return _stream_tool(value)
                return _stream_text(str(value))
            if kind == "tool":
                tool_calls = [
                    types.SimpleNamespace(
                        id=call.get("id") or f"call_{idx}",
                        type="function",
                        function=types.SimpleNamespace(
                            name=call["name"],
                            arguments=json.dumps(call.get("arguments") or {}),
                        ),
                    )
                    for idx, call in enumerate(value)
                ]
                return types.SimpleNamespace(
                    choices=[
                        types.SimpleNamespace(
                            message=types.SimpleNamespace(content="", tool_calls=tool_calls),
                            finish_reason="tool_calls",
                        )
                    ],
                    usage=types.SimpleNamespace(
                        prompt_tokens=10, completion_tokens=5, total_tokens=15
                    ),
                )
            return types.SimpleNamespace(
                choices=[
                    types.SimpleNamespace(
                        message=types.SimpleNamespace(content=str(value), tool_calls=None),
                        finish_reason="stop",
                    )
                ],
                usage=types.SimpleNamespace(prompt_tokens=12, completion_tokens=8, total_tokens=20),
            )

        async def close(self) -> None:
            return None

    monkeypatch.setattr(llm_providers, "AsyncOpenAI", FakeAsyncOpenAI)
    return recorded


def _kilo_llm() -> LLMOverride:
    return LLMOverride(provider="kilo", model="kilo-auto/free")


def test_wakil_system_prompt_identity_and_tool_guidance() -> None:
    prompt = build_wakil_system_prompt("EN", today="2026-12-21")
    assert "You are Wakil" in prompt
    assert "Nepalese legal companion" in prompt
    assert "Greetings" in prompt
    assert "Do NOT call tools" in prompt
    assert TOOL_SEARCH_LAW in prompt
    assert TOOL_SEARCH_WEB in prompt
    assert "Never mention tool names" in prompt
    assert "Today's date: 2026-12-21" in prompt

    no_web = build_wakil_system_prompt("EN", has_web_tool=False)
    assert "Live web search is disabled" in no_web
    no_rag = build_wakil_system_prompt("NP", has_rag_tool=False, has_web_tool=False)
    assert "disabled for this turn" in no_rag
    assert "Nepali" in no_rag


def test_agent_greeting_answers_without_tool_calls(
    isolated_settings: Settings,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    isolated_settings.kilocode_api_key = "kilo-test-key"
    pipeline = WakilRAGPipeline(settings=isolated_settings)
    calls = _scripted_openai(
        monkeypatch,
        [("text", "Namaste! I am Wakil, Nepal's legal companion. How can I help you today?")],
    )

    async def _should_not_search(*args: Any, **kwargs: Any) -> Any:
        raise AssertionError("RAG tool should not be called for a greeting")

    async def _should_not_web(*args: Any, **kwargs: Any) -> Any:
        raise AssertionError("Web tool should not be called for a greeting")

    pipeline.rag_search = _should_not_search  # type: ignore[method-assign]
    pipeline.search_web = _should_not_web  # type: ignore[method-assign]

    resp = asyncio.run(pipeline.chat(ChatRequest(query="hi", llm=_kilo_llm())))
    assert resp.answer.startswith("Namaste!")
    assert resp.used_rag is False
    assert resp.used_web_search is False
    assert resp.citations == []
    assert resp.web_results == []

    sent = calls[0]
    assert [t["function"]["name"] for t in sent["tools"]] == [
        TOOL_SEARCH_LAW,
        TOOL_SEARCH_WEB,
    ]
    messages = sent["messages"]
    assert messages[0]["role"] == "system"
    assert "You are Wakil" in messages[0]["content"]
    # Raw user query, no pre-injected context block
    assert messages[-1] == {"role": "user", "content": "hi"}


def test_agent_calls_law_tool_and_returns_citations(
    isolated_settings: Settings,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    isolated_settings.kilocode_api_key = "kilo-test-key"
    pipeline = WakilRAGPipeline(settings=isolated_settings)
    rag_queries: list[str] = []

    async def _fake_rag(req: Any) -> RAGSearchResponse:
        rag_queries.append(req.query)
        return RAGSearchResponse(query=req.query, results=[_chunk()], total_results=1)

    async def _fake_notes(chunks: list[RetrievedChunk]) -> list[RetrievedChunk]:
        return chunks

    async def _should_not_web(*args: Any, **kwargs: Any) -> Any:
        raise AssertionError("Web tool should not be called")

    pipeline.rag_search = _fake_rag  # type: ignore[method-assign]
    pipeline._with_precedent_notes = _fake_notes  # type: ignore[method-assign]
    pipeline.search_web = _should_not_web  # type: ignore[method-assign]

    answer = "Rent can be raised after 2 years [Muluki Civil Code 2074, Sec. 391]."
    calls = _scripted_openai(
        monkeypatch,
        [
            (
                "tool",
                [
                    {
                        "id": "call_rag",
                        "name": TOOL_SEARCH_LAW,
                        "arguments": {"query": "house rent increase section 391"},
                    }
                ],
            ),
            ("text", answer),
        ],
    )

    resp = asyncio.run(
        pipeline.chat(
            ChatRequest(
                query="Can my landlord raise rent?",
                web_search="auto",
                llm=_kilo_llm(),
            )
        )
    )
    assert len(calls) == 2
    assert resp.answer == answer
    assert resp.used_rag is True
    assert resp.used_web_search is False
    assert len(resp.citations) == 1
    assert resp.citations[0].citation_label == "Muluki Civil Code 2074, Sec. 391"
    assert rag_queries == ["house rent increase section 391"]

    second_call_messages = calls[1]["messages"]
    roles = [m["role"] for m in second_call_messages]
    assert roles[-2:] == ["assistant", "tool"]
    assert second_call_messages[-2]["tool_calls"][0]["function"]["name"] == TOOL_SEARCH_LAW
    tool_payload = json.loads(second_call_messages[-1]["content"])
    assert tool_payload["results"][0]["citation"] == "Muluki Civil Code 2074, Sec. 391"
    assert "Section 391" in tool_payload["results"][0]["text"]


def test_agent_calls_web_tool_for_current_events(
    isolated_settings: Settings,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    isolated_settings.kilocode_api_key = "kilo-test-key"
    pipeline = WakilRAGPipeline(settings=isolated_settings)
    web_queries: list[str] = []

    async def _should_not_rag(*args: Any, **kwargs: Any) -> Any:
        raise AssertionError("RAG tool should not be called for a pure web query")

    async def _fake_web(req: Any) -> WebSearchResponse:
        web_queries.append(req.query)
        return WebSearchResponse(
            query=req.query,
            provider="searxng",
            results=[
                WebSearchResult(
                    title="Nepal Gazette 2082 Rent Notice",
                    url="https://rajpatra.dop.gov.np/notice/2082",
                    snippet="Recent gazette notice on rent.",
                    source="searxng",
                    domain="rajpatra.dop.gov.np",
                )
            ],
            total_results=1,
        )

    pipeline.rag_search = _should_not_rag  # type: ignore[method-assign]
    pipeline.search_web = _fake_web  # type: ignore[method-assign]

    calls = _scripted_openai(
        monkeypatch,
        [
            (
                "tool",
                [
                    {
                        "id": "call_web",
                        "name": TOOL_SEARCH_WEB,
                        "arguments": {"query": "latest Nepal rent amendment 2082", "max_results": 3},
                    }
                ],
            ),
            (
                "text",
                "A recent notice exists [Web: Nepal Gazette 2082 Rent Notice](https://rajpatra.dop.gov.np/notice/2082).",
            ),
        ],
    )

    resp = asyncio.run(
        pipeline.chat(
            ChatRequest(
                query="Any latest news on Nepal rent law?",
                web_search="auto",
                llm=_kilo_llm(),
            )
        )
    )
    assert resp.used_rag is False
    assert resp.used_web_search is True
    assert len(resp.web_results) == 1
    assert resp.web_results[0].url == "https://rajpatra.dop.gov.np/notice/2082"
    assert web_queries == ["latest Nepal rent amendment 2082"]
    tool_msg = calls[1]["messages"][-1]
    assert tool_msg["role"] == "tool"
    assert tool_msg["tool_call_id"] == "call_web"
    payload = json.loads(tool_msg["content"])
    assert payload["results"][0]["citation"].startswith("[Web: Nepal Gazette 2082")


def test_agent_stream_emits_meta_after_tool_and_done_with_citations(
    isolated_settings: Settings,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    isolated_settings.kilocode_api_key = "kilo-test-key"
    pipeline = WakilRAGPipeline(settings=isolated_settings)

    async def _fake_rag(req: Any) -> RAGSearchResponse:
        return RAGSearchResponse(query=req.query, results=[_chunk()], total_results=1)

    async def _fake_notes(chunks: list[RetrievedChunk]) -> list[RetrievedChunk]:
        return chunks

    pipeline.rag_search = _fake_rag  # type: ignore[method-assign]
    pipeline._with_precedent_notes = _fake_notes  # type: ignore[method-assign]

    _scripted_openai(
        monkeypatch,
        [
            (
                "tool",
                [
                    {
                        "id": "call_rag",
                        "name": TOOL_SEARCH_LAW,
                        "arguments": {"query": "house rent increase"},
                    }
                ],
            ),
            ("text", "Rent may be raised after 2 years [Muluki Civil Code 2074, Sec. 391]."),
        ],
    )

    async def _collect() -> list[dict[str, str]]:
        events: list[dict[str, str]] = []
        async for event in pipeline.chat_stream(
            ChatRequest(
                query="Section 391 house rent increase",
                web_search="off",
                llm=_kilo_llm(),
            )
        ):
            events.append(event)
        return events

    events = asyncio.run(_collect())
    metas = [json.loads(e["data"]) for e in events if e["event"] == "meta"]
    tokens = [json.loads(e["data"])["delta"] for e in events if e["event"] == "token"]
    done = json.loads(next(e["data"] for e in events if e["event"] == "done"))

    assert len(metas) >= 2
    assert metas[0]["used_rag"] is False
    assert metas[0]["citations"] == []
    assert metas[-1]["used_rag"] is True
    assert len(metas[-1]["citations"]) == 1
    assert "".join(tokens) == done["answer"]
    assert done["used_rag"] is True
    assert len(done["citations"]) == 1
    assert done["citations"][0]["citation_label"] == "Muluki Civil Code 2074, Sec. 391"


def test_live_setup_includes_function_declarations() -> None:
    from app.api.routes_live import _build_setup_message

    settings = Settings(
        _env_file=None,
        gemini_api_key="AIzaFakeKey123456789012345678901234",
        gemini_live_model="gemini-4-live",
        gemini_live_voice="Aoede",
    )
    setup = _build_setup_message(settings, "EN")["setup"]
    assert setup["model"] == "models/gemini-4-live"
    assert "You are Wakil" in setup["systemInstruction"]["parts"][0]["text"]
    declarations = setup["tools"][0]["functionDeclarations"]
    by_name = {d["name"]: d for d in declarations}
    assert set(by_name) == {TOOL_SEARCH_LAW, TOOL_SEARCH_WEB}
    law_params = by_name[TOOL_SEARCH_LAW]["parameters"]
    assert law_params["type"] == "OBJECT"
    assert law_params["properties"]["query"]["type"] == "STRING"
    assert law_params["required"] == ["query"]


def test_live_tool_call_executes_and_returns_tool_response() -> None:
    from app.api.routes_live import _handle_live_tool_call

    executed: list[tuple[str, dict[str, Any]]] = []

    class FakePipeline:
        async def run_agent_tool(
            self, name: str, arguments: Any, state: ToolRunState, **kwargs: Any
        ) -> dict[str, Any]:
            executed.append((name, dict(arguments)))
            return {"results": [{"citation": "Muluki Civil Code 2074, Sec. 391"}]}

    class FakeUpstream:
        def __init__(self) -> None:
            self.sent: list[str] = []

        async def send(self, raw: str) -> None:
            self.sent.append(raw)

    upstream = FakeUpstream()
    payload = {
        "toolCall": {
            "functionCalls": [
                {
                    "id": "fc-1",
                    "name": TOOL_SEARCH_LAW,
                    "args": {"query": "house rent increase"},
                }
            ]
        }
    }
    asyncio.run(
        _handle_live_tool_call(
            upstream,
            payload["toolCall"],
            pipeline=FakePipeline(),
            tool_state=ToolRunState(),
        )
    )
    assert executed == [(TOOL_SEARCH_LAW, {"query": "house rent increase"})]
    assert len(upstream.sent) == 1
    response = json.loads(upstream.sent[0])
    function_responses = response["toolResponse"]["functionResponses"]
    assert function_responses == [
        {
            "name": TOOL_SEARCH_LAW,
            "response": {"results": [{"citation": "Muluki Civil Code 2074, Sec. 391"}]},
            "id": "fc-1",
        }
    ]


def test_gemini_agent_contents_convert_tool_calls_and_responses() -> None:
    from app.llm.providers import (
        _build_gemini_agent_contents,
        _gemini_tool_calls_from,
        _gemini_tools_from_openai_specs,
    )

    messages = [
        {"role": "system", "content": "You are Wakil."},
        {"role": "user", "content": "Section 391?"},
        {
            "role": "assistant",
            "content": "",
            "tool_calls": [
                {
                    "id": "call_1",
                    "type": "function",
                    "function": {
                        "name": TOOL_SEARCH_LAW,
                        "arguments": json.dumps({"query": "section 391 rent"}),
                    },
                }
            ],
        },
        {
            "role": "tool",
            "tool_call_id": "call_1",
            "name": TOOL_SEARCH_LAW,
            "content": json.dumps({"results": [{"citation": "Muluki Civil Code 2074, Sec. 391"}]}),
        },
    ]
    system_instruction, contents = _build_gemini_agent_contents(messages)
    assert system_instruction == "You are Wakil."
    assert [c.role for c in contents] == ["user", "model", "user"]
    fc_part = contents[1].parts[0]
    assert fc_part.function_call.name == TOOL_SEARCH_LAW
    assert fc_part.function_call.args == {"query": "section 391 rent"}
    fr_part = contents[2].parts[0]
    assert fr_part.function_response.name == TOOL_SEARCH_LAW
    assert fr_part.function_response.response == {
        "results": [{"citation": "Muluki Civil Code 2074, Sec. 391"}]
    }

    tools = _gemini_tools_from_openai_specs(openai_tool_specs())
    assert tools is not None
    assert [d.name for d in tools[0].function_declarations] == [
        TOOL_SEARCH_LAW,
        TOOL_SEARCH_WEB,
    ]

    fake_response = types.SimpleNamespace(
        function_calls=[
            types.SimpleNamespace(
                id="fc-9",
                name=TOOL_SEARCH_WEB,
                args={"query": "latest amendment"},
            )
        ]
    )
    calls = _gemini_tool_calls_from(fake_response)
    assert calls == [
        ToolCall(id="fc-9", name=TOOL_SEARCH_WEB, arguments={"query": "latest amendment"})
    ]
