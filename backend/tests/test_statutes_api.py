"""Tests for Sprint 5 statute provenance lookup and Canvas citation bridge APIs."""

from __future__ import annotations

from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.api.routes_statutes import router as statutes_router


def _create_test_client() -> TestClient:
    app = FastAPI()
    app.include_router(statutes_router)
    return TestClient(app)


def test_list_statutes_returns_verified_entries() -> None:
    client = _create_test_client()
    response = client.get("/api/v1/statutes")
    assert response.status_code == 200
    items = response.json()
    assert len(items) >= 4
    labels = {item["citation_label"] for item in items}
    assert "Muluki Dewani 2074, Sec. 391" in labels
    assert "NKP 2078 Decision #10245" in labels


def test_lookup_statute_exact_and_devanagari() -> None:
    client = _create_test_client()

    res_en = client.get(
        "/api/v1/statutes/lookup",
        params={"citation": "Muluki Dewani 2074, Sec. 391"},
    )
    assert res_en.status_code == 200
    data = res_en.json()
    assert data["is_verified"] is True
    assert data["section_number"] == "391"
    assert data["provenance_source"] == "Nepal Law Commission"
    assert data["precedent_note"]["bench_type"] == "Division Bench"

    res_ne = client.get(
        "/api/v1/statutes/lookup",
        params={"citation": "मुलुकी देवानी संहिता दफा ३८६"},
    )
    assert res_ne.status_code == 200
    assert res_ne.json()["section_number"] == "386"
    assert res_ne.json()["is_verified"] is True


def test_lookup_nkp_precedent() -> None:
    client = _create_test_client()
    res = client.get(
        "/api/v1/statutes/lookup",
        params={"citation": "[NKP 2078 Decision #10245]"},
    )
    assert res.status_code == 200
    data = res.json()
    assert data["kind"] == "NKP"
    assert data["is_verified"] is True
    assert data["section_number"] == "10245"


def test_lookup_unknown_citation_returns_unverified_stub() -> None:
    client = _create_test_client()
    res = client.get(
        "/api/v1/statutes/lookup",
        params={"citation": "Imaginary Act 2099, Sec. 999"},
    )
    assert res.status_code == 200
    data = res.json()
    assert data["is_verified"] is False
    assert data["act_no"] == "Pending Corpus Verification"


def test_insert_citation_to_canvas_english_nepali_and_dedupe() -> None:
    client = _create_test_client()
    first = client.post(
        "/api/v1/canvas/insert-citation",
        json={
            "citation": "Muluki Dewani 2074, Sec. 391",
            "doc_id": "draft_001",
            "language": "EN",
            "existing_text": "Clause 5: Dispute Resolution.",
        },
    )
    assert first.status_code == 200
    body = first.json()
    assert body["inserted"] is True
    assert body["doc_id"] == "draft_001"
    assert "Muluki Dewani 2074, Sec. 391" in body["quote_block"]
    assert "security deposit" in body["appended_text"].lower()

    duplicate = client.post(
        "/api/v1/canvas/insert-citation",
        json={
            "citation": "Muluki Dewani 2074, Sec. 391",
            "doc_id": "draft_001",
            "language": "EN",
            "existing_text": body["appended_text"],
        },
    )
    assert duplicate.status_code == 200
    assert duplicate.json()["inserted"] is False

    nepali = client.post(
        "/api/v1/canvas/insert-citation",
        json={
            "citation": "Muluki Dewani 2074, Sec. 391",
            "doc_id": "draft_001",
            "language": "NP",
            "existing_text": "",
        },
    )
    assert nepali.status_code == 200
    assert "दफा ३९१" in nepali.json()["quote_block"]


def test_main_app_registers_statute_and_canvas_routes() -> None:
    from app.api.main import app as main_app

    paths = {route.path for route in main_app.routes}
    assert "/api/v1/statutes" in paths
    assert "/api/v1/statutes/lookup" in paths
    assert "/api/v1/canvas/insert-citation" in paths
