"""Shared Canvas legal document generator used by HTTP `/canvas/generate`, LLM chat tool, and Live Voice tool."""

from __future__ import annotations

import json
import re
import uuid
from typing import Any, Literal, Optional

from app.schemas import LLMOverride


def extract_json_object(raw: str) -> dict[str, Any]:
    """Extract the first valid JSON object from an LLM reply (handles fenced code blocks)."""
    text = (raw or "").strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*", "", text, flags=re.IGNORECASE)
        text = re.sub(r"\s*```$", "", text)
    start = text.find("{")
    end = text.rfind("}")
    if start >= 0 and end > start:
        try:
            parsed = json.loads(text[start : end + 1])
            if isinstance(parsed, dict):
                return parsed
        except Exception:
            pass
    return {}


async def generate_canvas_document(
    pipeline: Any,
    *,
    prompt: str,
    doc_type: str = "document",
    language: Literal["auto", "EN", "NP"] = "auto",
    llm: Optional[LLMOverride] = None,
) -> dict[str, Any]:
    """Draft a grounded, standalone Nepalese legal document for the Canvas editor.

    Single shared backend function invoked by:
      - `POST /api/v1/canvas/generate`
      - `draft_canvas_document` tool in text LLM chat (`/api/v1/chat`, `/api/v1/chat/stream`)
      - `draft_canvas_document` tool in Gemini Live Voice (`/api/v1/live/ws`)
    """
    from app.llm.tools import ToolRunState, openai_tool_specs
    from app.templates.fetcher import search_official_templates

    clean_prompt = (prompt or "").strip()
    if not clean_prompt:
        raise ValueError("Canvas document prompt cannot be empty.")

    state = ToolRunState()
    executor = pipeline._make_tool_executor(
        state=state,
        top_k=6,
        filters=None,
        web_max_results=4,
        nepal_legal_web_only=True,
        rag_enabled=True,
        web_enabled=False,
        user_query=clean_prompt,
    )
    lang_hint = (
        "Write in Nepali (Devanagari)."
        if language == "NP"
        else ("Write in English." if language == "EN" else "Match the user's language.")
    )

    template_meta: Optional[dict[str, Any]] = None
    template_context = ""
    try:
        tpl_search = await search_official_templates(
            pipeline.template_store,
            clean_prompt,
            doc_type=doc_type,
            language=language,
            web_search=pipeline.web_search,
            max_local=2,
            max_web=3,
            auto_download_top=True,
        )
        chosen = (
            tpl_search["auto_downloaded"][0]
            if tpl_search.get("auto_downloaded")
            else (tpl_search["local_templates"][0] if tpl_search.get("local_templates") else None)
        )
        if chosen:
            template_meta = {
                "id": str(chosen.get("id") or ""),
                "title": str(chosen.get("title") or ""),
                "authority": str(chosen.get("authority") or ""),
                "source_url": str(chosen.get("source_url") or ""),
                "is_official_download": bool(chosen.get("is_official_download")),
            }
            template_context = (
                f"\n\nOfficial reference template selected automatically:\n"
                f"Title: {template_meta['title']}\n"
                f"Authority: {template_meta['authority']}\n"
                f"Source: {template_meta['source_url']}\n"
                f"Structure:\n{str(chosen.get('content_markdown') or '')[:6000]}\n"
                "Follow this official Nepal structure/clauses closely while customizing all details to the user's request."
            )
    except Exception:
        pass

    messages = [
        {
            "role": "system",
            "content": (
                "You are Wakil Canvas, a Nepalese legal document drafting engine. "
                "Use `search_nepal_law` to ground applicable governing law, notice periods, "
                "and statutory requirements before drafting. Never invent section numbers. "
                "Return ONLY a JSON object with keys: "
                "`title` (string), `doc_type` (agreement|notice|letter|petition|contract|policy|document), "
                "`language` (EN|NP), `summary` (1 short sentence), and `content_markdown` "
                "(complete, publication-ready Markdown document with `[PLACEHOLDER]` markers for "
                "unknown party/date/ID details and signature blocks where appropriate). "
                f"{lang_hint}{template_context}"
            ),
        },
        {
            "role": "user",
            "content": f"Draft a {doc_type}: {clean_prompt}",
        },
    ]
    res = await pipeline.llm_router.complete_with_tools(
        messages,
        tool_executor=executor,
        tools=openai_tool_specs(
            include_rag=True,
            include_web=False,
            include_memory=False,
            include_canvas=False,  # Prevent recursive self-calls.
        ),
        llm=llm,
        max_tokens=4096,
    )
    parsed = extract_json_object(res.content)
    content_md = str(parsed.get("content_markdown") or res.content or "").strip()
    if not content_md:
        raise ValueError("Document generator returned empty content.")
    title = str(parsed.get("title") or clean_prompt[:60]).strip() or "Untitled Document"
    resolved_doc_type = str(parsed.get("doc_type") or doc_type or "document").strip().lower()
    resolved_language = "NP" if str(parsed.get("language") or "").upper() == "NP" else "EN"
    summary = str(parsed.get("summary") or f"Drafted {title}.").strip()
    citations = [
        c.citation_label or c.act_name
        for c in state.citations
        if (c.citation_label or c.act_name)
    ]
    return {
        "doc_id": f"doc_{uuid.uuid4().hex[:12]}",
        "title": title[:160],
        "doc_type": resolved_doc_type[:48],
        "language": resolved_language,
        "content_markdown": content_md,
        "summary": summary[:300],
        "citations": list(dict.fromkeys(citations))[:10],
        "template_used": template_meta,
    }
