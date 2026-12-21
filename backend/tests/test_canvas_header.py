"""Tests for `US-37` FastAPI Canvas Header autosave, revision step, and export endpoints."""

from __future__ import annotations

import importlib.util
import json
import sys
from pathlib import Path

from fastapi import FastAPI
from fastapi.testclient import TestClient

BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))

# Load routes_canvas directly without triggering unrelated routes_chat imports.
_SPEC = importlib.util.spec_from_file_location(
    "routes_canvas_isolated",
    BACKEND_ROOT / "app" / "api" / "routes_canvas.py",
)
assert _SPEC is not None and _SPEC.loader is not None
_ROUTES_CANVAS = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(_ROUTES_CANVAS)
canvas_router = _ROUTES_CANVAS.router


def _make_client() -> TestClient:
    app = FastAPI()
    app.include_router(canvas_router)
    return TestClient(app)


def test_canvas_autosave_returns_saved_status_and_counts() -> None:
    client = _make_client()
    resp = client.post(
        "/api/v1/canvas/autosave",
        json={
            "doc_id": "doc_rent_001",
            "title": "  House   Rent Agreement  ",
            "nepali_title": "घरभाडा सम्झौता",
            "statute_badge": "Muluki Civil Code 2074",
            "content": "Clause 1: Rent is NPR 35000 per month.",
            "version": 2,
        },
    )
    assert resp.status_code == 200
    data = resp.json()
    assert data["doc_id"] == "doc_rent_001"
    assert data["title"] == "House Rent Agreement"
    assert data["save_status"] == "saved"
    assert data["version"] == 2
    assert data["word_count"] == 8
    assert data["char_count"] == len("Clause 1: Rent is NPR 35000 per month.")


def test_canvas_revision_step_bounds() -> None:
    client = _make_client()
    undo_resp = client.post(
        "/api/v1/canvas/revisions/step",
        json={
            "doc_id": "doc_rent_001",
            "action": "undo",
            "current_index": 2,
            "total_revisions": 3,
        },
    )
    assert undo_resp.status_code == 200
    undo_data = undo_resp.json()
    assert undo_data["new_index"] == 1
    assert undo_data["version"] == 2
    assert undo_data["can_undo"] is True
    assert undo_data["can_redo"] is True

    bad_resp = client.post(
        "/api/v1/canvas/revisions/step",
        json={
            "doc_id": "doc_rent_001",
            "action": "redo",
            "current_index": 5,
            "total_revisions": 3,
        },
    )
    assert bad_resp.status_code == 400


def test_canvas_export_markdown_plain_text_and_json() -> None:
    client = _make_client()
    md = client.post(
        "/api/v1/canvas/export",
        json={
            "doc_id": "doc_01",
            "title": "Lease Deed / Draft",
            "content": "Clause 1 text",
            "format": "markdown",
            "version": 3,
        },
    )
    assert md.status_code == 200
    assert md.json()["filename"] == "Lease_Deed_Draft.md"
    assert md.json()["content"].startswith("# Lease Deed / Draft")

    txt = client.post(
        "/api/v1/canvas/export",
        json={
            "doc_id": "doc_01",
            "title": "Lease Deed",
            "content": "Clause 1 text",
            "format": "plain_text",
            "version": 3,
        },
    )
    assert txt.status_code == 200
    assert txt.json()["mime_type"] == "text/plain; charset=utf-8"

    js = client.post(
        "/api/v1/canvas/export",
        json={
            "doc_id": "doc_01",
            "title": "Lease Deed",
            "content": "Clause 1 text",
            "format": "json",
            "version": 3,
        },
    )
    assert js.status_code == 200
    parsed = json.loads(js.json()["content"])
    assert parsed["doc_id"] == "doc_01"
    assert parsed["version"] == 3
