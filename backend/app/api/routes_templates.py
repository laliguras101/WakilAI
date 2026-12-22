"""Official Nepal legal template search, download, cache, and browse API routes."""

from __future__ import annotations

import asyncio
from typing import Any, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field

from app.api.dependencies import get_pipeline
from app.pipeline import WakilRAGPipeline
from app.templates.fetcher import (
    download_and_cache_template,
    search_official_templates,
    seed_official_gov_templates,
)

router = APIRouter(prefix="/api/v1/templates", tags=["Official Templates"])


class TemplateSearchRequest(BaseModel):
    query: str = Field(..., min_length=1, max_length=400)
    doc_type: Optional[str] = Field(default=None, max_length=48)
    language: Literal["auto", "EN", "NP"] = "auto"
    include_web: bool = True
    auto_download_top: bool = False


class TemplateDownloadRequest(BaseModel):
    url: str = Field(..., min_length=8, max_length=1000)
    title: str = Field(default="", max_length=220)
    doc_type: str = Field(default="document", max_length=48)
    language: Literal["auto", "EN", "NP"] = "auto"
    authority: str = Field(default="", max_length=220)


@router.get("")
async def list_templates(
    doc_type: Optional[str] = Query(default=None),
    language: Optional[str] = Query(default=None),
    limit: int = Query(default=40, ge=1, le=100),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """List cached authoritative Nepal legal templates (curated + downloaded `.gov.np`)."""
    items = pipeline.template_store.list_templates(
        doc_type=doc_type, language=language, limit=limit
    )
    return {"count": len(items), "total": pipeline.template_store.count(), "templates": items}


@router.post("/search")
async def search_templates(
    body: TemplateSearchRequest,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Search local FTS5 template store + live `.gov.np` portals via SearXNG."""
    return await search_official_templates(
        pipeline.template_store,
        body.query,
        doc_type=body.doc_type,
        language=body.language,
        web_search=pipeline.web_search if body.include_web else None,
        auto_download_top=body.auto_download_top,
    )


@router.post("/download")
async def download_template(
    body: TemplateDownloadRequest,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Safely download, extract Markdown, and permanently cache an official `.gov.np` template."""
    try:
        tpl = await asyncio.to_thread(
            download_and_cache_template,
            pipeline.template_store,
            body.url,
            title=body.title,
            doc_type=body.doc_type,
            language=body.language,
            authority=body.authority,
        )
        return {"template": tpl}
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail=f"Could not download official template: {type(exc).__name__}",
        ) from exc


@router.post("/seed")
async def seed_templates(
    max_downloads: int = Query(default=12, ge=1, le=30),
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Download official forms directly from Supreme Court / District Court portals."""
    return await asyncio.to_thread(
        seed_official_gov_templates,
        pipeline.template_store,
        max_downloads=max_downloads,
    )


@router.get("/{template_id}")
async def get_template(
    template_id: str,
    pipeline: WakilRAGPipeline = Depends(get_pipeline),
) -> dict[str, Any]:
    """Fetch full Markdown content for a cached template by ID or slug."""
    tpl = pipeline.template_store.get_by_id(template_id) or pipeline.template_store.get_by_slug(template_id)
    if tpl is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Template not found.")
    return {"template": tpl}
