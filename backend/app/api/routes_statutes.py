"""Statute provenance lookup and Drafting Canvas citation endpoints (`US-30`, `US-34`)."""

from __future__ import annotations

from fastapi import APIRouter, Query

from app.rag.statute_store import STATUTE_CATALOG, format_canvas_quote, lookup_statute
from app.schemas import (
    CanvasInsertCitationRequest,
    CanvasInsertCitationResponse,
    StatuteDetailResponse,
)

router = APIRouter(prefix="/api/v1", tags=["Statutes & Canvas"])


@router.get("/statutes/lookup", response_model=StatuteDetailResponse)
async def get_statute_by_citation(
    citation: str = Query(..., min_length=1, description="Inline legal citation label to resolve."),
) -> StatuteDetailResponse:
    """Return official Nepal Law Commission metadata and verbatim text for a citation badge."""
    return lookup_statute(citation)


@router.get("/statutes", response_model=list[StatuteDetailResponse])
async def list_statutes() -> list[StatuteDetailResponse]:
    """List verified statutes available in the offline provenance store."""
    return STATUTE_CATALOG


@router.post("/canvas/insert-citation", response_model=CanvasInsertCitationResponse)
async def insert_citation_to_canvas(
    body: CanvasInsertCitationRequest,
) -> CanvasInsertCitationResponse:
    """Format a verified verbatim statute quote for appending to an active Canvas document."""
    return format_canvas_quote(body)
