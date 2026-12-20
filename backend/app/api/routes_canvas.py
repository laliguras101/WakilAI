"""Canvas `<inline-preview>` header auto-save, revision step, and export endpoints (`US-37`)."""

from __future__ import annotations

import json
import re
from datetime import datetime, timezone

from fastapi import APIRouter, HTTPException, status

from app.schemas import (
    CanvasExportRequest,
    CanvasExportResponse,
    CanvasRevisionStepRequest,
    CanvasRevisionStepResponse,
    CanvasSaveRequest,
    CanvasSaveResponse,
)

router = APIRouter(prefix="/api/v1/canvas", tags=["Canvas"])

_SAFE_FILENAME_RE = re.compile(r"[^A-Za-z0-9._-]+")
_WHITESPACE_RE = re.compile(r"\s+")


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _sanitize_title(raw: str) -> str:
    cleaned = _WHITESPACE_RE.sub(" ", raw).strip()
    return cleaned if cleaned else "Untitled Draft"


def _sanitize_filename(title: str, extension: str) -> str:
    slug = _SAFE_FILENAME_RE.sub("_", title.strip()).strip("._-")
    if not slug:
        slug = "wakil_draft"
    return f"{slug[:64]}.{extension}"


@router.post("/autosave", response_model=CanvasSaveResponse)
async def autosave_canvas_document(body: CanvasSaveRequest) -> CanvasSaveResponse:
    """Validate and acknowledge an auto-save snapshot for the `cloud_done` indicator."""
    doc_id = body.doc_id.strip()
    if not doc_id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="doc_id cannot be empty.",
        )

    title = _sanitize_title(body.title)
    words = [w for w in body.content.split() if w]
    return CanvasSaveResponse(
        doc_id=doc_id,
        title=title,
        nepali_title=body.nepali_title.strip(),
        statute_badge=body.statute_badge.strip(),
        version=body.version,
        save_status="saved",
        updated_at=_utc_now_iso(),
        word_count=len(words),
        char_count=len(body.content),
    )


@router.post("/revisions/step", response_model=CanvasRevisionStepResponse)
async def step_canvas_revision(
    body: CanvasRevisionStepRequest,
) -> CanvasRevisionStepResponse:
    """Compute bounded undo/redo cursor positions for the Canvas Header buttons."""
    max_index = body.total_revisions - 1
    if body.current_index > max_index:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="current_index cannot exceed total_revisions - 1.",
        )

    if body.action == "undo":
        new_index = max(0, body.current_index - 1)
    else:
        new_index = min(max_index, body.current_index + 1)

    return CanvasRevisionStepResponse(
        doc_id=body.doc_id.strip(),
        action=body.action,
        new_index=new_index,
        version=new_index + 1,
        can_undo=new_index > 0,
        can_redo=new_index < max_index,
        save_status="saved",
    )


@router.post("/export", response_model=CanvasExportResponse)
async def export_canvas_document(body: CanvasExportRequest) -> CanvasExportResponse:
    """Format a Canvas draft into a safe downloadable export payload."""
    doc_id = body.doc_id.strip()
    if not doc_id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="doc_id cannot be empty.",
        )

    title = _sanitize_title(body.title)
    exported_at = _utc_now_iso()

    if body.format == "plain_text":
        filename = _sanitize_filename(title, "txt")
        mime_type = "text/plain; charset=utf-8"
        content = f"{title}\n{'=' * len(title)}\n\n{body.content}".strip()
    elif body.format == "json":
        filename = _sanitize_filename(title, "json")
        mime_type = "application/json; charset=utf-8"
        content = json.dumps(
            {
                "doc_id": doc_id,
                "title": title,
                "version": body.version,
                "exported_at": exported_at,
                "content": body.content,
            },
            ensure_ascii=False,
            indent=2,
        )
    else:
        filename = _sanitize_filename(title, "md")
        mime_type = "text/markdown; charset=utf-8"
        content = f"# {title}\n\n{body.content}".strip()

    return CanvasExportResponse(
        doc_id=doc_id,
        title=title,
        format=body.format,
        filename=filename,
        mime_type=mime_type,
        content=content,
        version=body.version,
        exported_at=exported_at,
    )
