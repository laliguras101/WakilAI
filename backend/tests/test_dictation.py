"""Unit and API tests for US-18 Speech-to-Text dictation normalization."""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from app.api.main import create_app
from app.api.routes_dictation import normalize_dictation_transcript


def test_normalize_english_dictation_extracts_sections():
    result = normalize_dictation_transcript(
        "  Under Muluki Dewani Samhita   section 391 what is the tenancy notice period? ",
        locale="en-US",
    )
    assert result.normalized_text == (
        "Under Muluki Dewani Samhita section 391 what is the tenancy notice period?"
    )
    assert result.detected_language == "EN"
    assert result.sender == "VOICE"
    assert "391" in result.section_numbers


def test_normalize_nepali_dictation_converts_digits_and_detects_np():
    result = normalize_dictation_transcript(
        "मुलुकी देवानी संहिता दफा ३९१ अनुसार घरबहाल सूचना\u200b कति दिन हो?",
        locale="ne-NP",
    )
    assert "\u200b" not in result.normalized_text
    assert "391" in result.normalized_text
    assert result.detected_language == "NP"
    assert result.sender == "VOICE"
    assert "391" in result.section_numbers


def test_normalize_nepglish_dictation_expands_statutory_aliases():
    result = normalize_dictation_transcript(
        "Gharbeti le 7 din ma nikalna milcha?",
        locale="auto",
    )
    assert result.detected_language == "EN"
    assert "landlord" in result.expanded_tokens
    assert "tenancy" in result.expanded_tokens


def test_normalize_rejects_whitespace_only_transcript():
    with pytest.raises(ValueError, match="empty"):
        normalize_dictation_transcript("   \u200b  ")


def test_dictation_normalize_endpoint_returns_200(isolated_settings):
    app = create_app(settings=isolated_settings)
    with TestClient(app) as client:
        resp = client.post(
            "/api/v1/dictation/normalize",
            json={
                "transcript": "घरबेटीले ७ दिनमा निकाल्न मिल्छ?",
                "locale": "ne-NP",
            },
        )
    assert resp.status_code == 200
    payload = resp.json()
    assert payload["detected_language"] == "NP"
    assert payload["sender"] == "VOICE"
    assert "7" in payload["normalized_text"]
