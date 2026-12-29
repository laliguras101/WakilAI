"""Hybrid RAG, citation/NKP lookup, and Live Web Search endpoints."""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Depends, Query, Response

from app.api.dependencies import get_pipeline
from app.pipeline import WakilRAGPipeline
from app.schemas import RAGSearchRequest, RAGSearchResponse, WebSearchRequest, WebSearchResponse

router = APIRouter(prefix="/api/v1", tags=["Search & RAG"])


@router.post("/rag/search", response_model=RAGSearchResponse)
async def rag_search(
    body: RAGSearchRequest,
    response: Response,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> RAGSearchResponse:
    """Execute hybrid Qdrant + BM25 + Nepglish RRF statutory retrieval."""
    result = await pipeline.rag_search(body)
    response.headers["X-Wakil-Cache"] = "HIT" if result.cache_hit else "MISS"
    return result


@router.post("/search/web", response_model=WebSearchResponse)
async def web_search(
    body: WebSearchRequest,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> WebSearchResponse:
    """Execute live Nepal legal web search (Tavily primary with DuckDuckGo fallback)."""
    return await pipeline.search_web(body)


@router.get("/citations/lookup")
async def lookup_citation(
    label: str = Query(..., min_length=2, max_length=240),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Return verbatim statutory text for a tapped citation pill/chip."""
    chunks = pipeline.bm25_store.lookup_by_citation(label, limit=4)
    if not chunks:
        return {"found": False, "citation": None}
    primary = chunks[0]
    en_parts: list[str] = []
    np_parts: list[str] = []
    all_parts: list[str] = []
    for c in chunks:
        body = str(c.get("text") or "").strip()
        if not body:
            continue
        if body not in all_parts:
            all_parts.append(body)
        lang = str(c.get("language") or "").strip().upper()
        if lang == "NP":
            if body not in np_parts:
                np_parts.append(body)
        else:
            if body not in en_parts:
                en_parts.append(body)
    merged_text = "\n\n".join(all_parts)
    metadata = primary.get("metadata") if isinstance(primary.get("metadata"), dict) else {}
    return {
        "found": True,
        "citation": {
            "citation_label": str(primary.get("citation_label") or label).strip(),
            "act_name": str(primary.get("act_name") or "").strip(),
            "section_num": str(primary.get("section_num") or "").strip(),
            "section_title": str(primary.get("section_title") or "").strip(),
            "chapter": str(metadata.get("chapter") or "").strip(),
            "category": str(primary.get("category") or "").strip(),
            "text": merged_text,
            "text_en": "\n\n".join(en_parts),
            "text_np": "\n\n".join(np_parts),
            "source_url": str(primary.get("source_url") or "").strip(),
            "metadata": metadata,
        },
    }


@router.get("/nkp/lookup")
async def lookup_nkp(
    decision_no: str = Query(..., min_length=2, max_length=240),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Return full cached NKP Supreme Court precedent details by decision number or query."""
    hit = pipeline.nkp_store.get_by_decision_number(decision_no)
    if not hit:
        matches = pipeline.nkp_store.search_cached(decision_no, limit=1)
        hit = matches[0] if matches else None
    if not hit:
        return {"found": False, "precedent": None}
    return {"found": True, "precedent": hit}
