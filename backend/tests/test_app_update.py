"""Tests for backend-hosted in-app APK updates (`/api/v1/app/*` and `/api/v1/admin/app/release`)."""

from __future__ import annotations

import hashlib
import io
import zipfile
from types import SimpleNamespace
from typing import Any, Optional

from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.api.routes_app_update import admin_router, public_router


def _build_minimal_apk_bytes(marker: str = "wakil-v14") -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr("AndroidManifest.xml", marker)
    return buf.getvalue()


class _FakeSync:
    def __init__(self) -> None:
        self.enabled = True
        self.node_id = "node-a"
        self.manifest: Optional[dict[str, Any]] = None

    def set_app_release(self, manifest: dict[str, Any]) -> None:
        self.manifest = dict(manifest)

    def get_app_release(self) -> Optional[dict[str, Any]]:
        return dict(self.manifest) if self.manifest else None


def _make_client(tmp_path) -> tuple[TestClient, _FakeSync]:
    app = FastAPI()
    sync = _FakeSync()
    app.state.releases_dir = tmp_path / "releases"
    app.state.state_sync = sync
    app.state.admin_store = None
    app.state.settings = SimpleNamespace(data_dir=tmp_path)
    app.include_router(public_router)
    app.include_router(admin_router)
    return TestClient(app), sync


def test_app_update_upload_latest_download_and_validation(tmp_path):
    client, sync = _make_client(tmp_path)

    # Empty state reports no update available.
    r0 = client.get("/api/v1/app/latest", params={"version_code": 13, "version_name": "1.0.12"})
    assert r0.status_code == 200
    assert r0.json()["available"] is False

    # Reject non-PK/ZIP payloads.
    bad = client.post(
        "/api/v1/admin/app/release",
        data={"version_name": "1.0.13", "version_code": "14"},
        files={"apk": ("bad.apk", b"not-an-apk", "application/vnd.android.package-archive")},
    )
    assert bad.status_code == 400

    # Valid APK upload computes SHA-256, writes manifest, and mirrors to cluster sync.
    apk_bytes = _build_minimal_apk_bytes()
    expected_sha = hashlib.sha256(apk_bytes).hexdigest()
    up = client.post(
        "/api/v1/admin/app/release",
        data={
            "version_name": "1.0.13",
            "version_code": "14",
            "release_notes": "Faster updates and bug fixes.",
            "mandatory": "false",
            "min_supported_version_code": "12",
        },
        files={"apk": ("Wakil-v1.0.13-14.apk", apk_bytes, "application/vnd.android.package-archive")},
    )
    assert up.status_code == 200
    assert up.json()["release"]["sha256"] == expected_sha
    assert sync.manifest is not None and sync.manifest["version_code"] == 14

    # Caller on v13 sees optional update.
    r13 = client.get("/api/v1/app/latest", params={"version_code": 13, "version_name": "1.0.12"})
    assert r13.status_code == 200
    body = r13.json()
    assert body["available"] is True
    assert body["mandatory"] is False
    assert body["source"] == "backend"
    assert body["download_url"] == "/api/v1/app/download/Wakil-v1.0.13-14.apk"

    # Caller below min_supported_version_code (12) sees mandatory update.
    r11 = client.get("/api/v1/app/latest", params={"version_code": 11, "version_name": "1.0.10"})
    assert r11.status_code == 200
    assert r11.json()["mandatory"] is True

    # Caller already on v14 sees no update.
    r14 = client.get("/api/v1/app/latest", params={"version_code": 14, "version_name": "1.0.13"})
    assert r14.status_code == 200
    assert r14.json()["available"] is False

    # Download streams exact APK bytes + SHA-256 header.
    dl = client.get("/api/v1/app/download/Wakil-v1.0.13-14.apk")
    assert dl.status_code == 200
    assert dl.content == apk_bytes
    assert dl.headers["x-wakil-apk-sha256"] == expected_sha

    # Path traversal blocked.
    trav = client.get("/api/v1/app/download/..%2Fsecret.apk")
    assert trav.status_code in (400, 404)


def test_app_update_metadata_https_validation_and_cluster_fallback(tmp_path):
    client, sync = _make_client(tmp_path)

    # Reject non-HTTPS external download URL.
    bad_url = client.put(
        "/api/v1/admin/app/release",
        json={
            "version_name": "1.0.14",
            "version_code": 15,
            "download_url": "http://insecure.example/wakil.apk",
        },
    )
    assert bad_url.status_code == 400

    # Valid external HTTPS release works even with no local APK file.
    ok_url = client.put(
        "/api/v1/admin/app/release",
        json={
            "version_name": "1.0.14",
            "version_code": 15,
            "release_notes": "GitHub release mirror.",
            "download_url": "https://github.com/laliguras101/WakilAI/releases/download/v1.0.14/Wakil.apk",
            "mandatory": True,
        },
    )
    assert ok_url.status_code == 200

    # Simulate a second node seeing newer Firestore metadata pointing to node A's hosted APK.
    sync.manifest = {
        "platform": "android",
        "version_name": "1.0.15",
        "version_code": 16,
        "min_supported_version_code": 0,
        "mandatory": False,
        "release_notes": "Hosted on peer node.",
        "file_name": "Wakil-v1.0.15-16.apk",
        "download_url": "/api/v1/app/download/Wakil-v1.0.15-16.apk",
        "external_download_url": "",
        "updated_by_node_url": "https://desktop-3ep8fpk.taila38ac5.ts.net",
        "published_at": "2026-12-30T00:00:00+00:00",
    }
    res = client.get("/api/v1/app/latest", params={"version_code": 13, "version_name": "1.0.12"})
    assert res.status_code == 200
    data = res.json()
    assert data["available"] is True
    assert data["version_code"] == 16
    assert data["source"] == "external"
    assert data["download_url"] == "https://desktop-3ep8fpk.taila38ac5.ts.net/api/v1/app/download/Wakil-v1.0.15-16.apk"
