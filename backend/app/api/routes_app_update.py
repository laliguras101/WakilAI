"""In-app Android APK update endpoints backed by `backend/data/releases/` + optional Firestore sync.

Public routes (exempt from maintenance mode and auth so clients can always fetch updates):
  - `GET /api/v1/app/latest`                 : Compare installed app version against latest release.
  - `GET /api/v1/app/download/{filename}`    : Stream APK binary with SHA-256 header and safe path checks.

Admin routes (protected by `require_admin_if_required` in `api/main.py`):
  - `GET /api/v1/admin/app/release`          : Current release manifest & local APK inventory.
  - `POST /api/v1/admin/app/release`         : Upload a new `.apk` + metadata, compute SHA-256, sync cluster.
  - `PUT /api/v1/admin/app/release`          : Publish/update metadata (e.g. external HTTPS GitHub Release URL).
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import re
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional
from urllib.parse import urlparse

from fastapi import APIRouter, File, Form, HTTPException, Query, Request, UploadFile, status
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field

from app.config import Settings, get_settings

logger = logging.getLogger(__name__)

public_router = APIRouter(prefix="/api/v1/app", tags=["App Updates"])
admin_router = APIRouter(prefix="/api/v1/admin/app", tags=["Admin Console"])

MAX_APK_BYTES = 250 * 1024 * 1024  # 250 MB safety cap
_CHUNK_BYTES = 1024 * 1024
_SAFE_APK_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.apk$")
_SHA256_HEX_RE = re.compile(r"^[a-fA-F0-9]{64}$")
_SEMVER_RE = re.compile(r"^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?")


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _releases_dir(request: Request) -> Path:
    cfg: Settings = getattr(request.app.state, "settings", None) or get_settings()
    override = getattr(request.app.state, "releases_dir", None)
    path = Path(override) if override is not None else (cfg.data_dir / "releases")
    path.mkdir(parents=True, exist_ok=True)
    return path


def _manifest_path(releases_dir: Path) -> Path:
    return releases_dir / "latest.json"


def _safe_apk_filename(raw_name: str) -> str:
    base = Path(raw_name or "").name.strip()
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", base).strip(".-")
    if not cleaned.lower().endswith(".apk"):
        cleaned = f"{cleaned}.apk" if cleaned else "Wakil-update.apk"
    if not _SAFE_APK_NAME_RE.match(cleaned):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid APK filename. Use only letters, numbers, dots, underscores, or hyphens ending in .apk.",
        )
    return cleaned


def _resolve_apk_path(releases_dir: Path, filename: str) -> Path:
    if not _SAFE_APK_NAME_RE.match(filename or ""):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid APK filename.")
    root = releases_dir.resolve()
    candidate = (root / filename).resolve()
    try:
        candidate.relative_to(root)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid APK path.") from exc
    return candidate


def _validate_download_url(raw_url: str) -> str:
    url = (raw_url or "").strip()
    if not url:
        return ""
    if url.startswith("/api/v1/app/download/"):
        fname = url[len("/api/v1/app/download/") :]
        if not _SAFE_APK_NAME_RE.match(fname):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid relative APK download path.",
            )
        return url
    parsed = urlparse(url)
    if parsed.scheme.lower() != "https" or not parsed.netloc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="External download_url must use https:// (or relative /api/v1/app/download/<file>.apk).",
        )
    return url


def _parse_semver(raw: str) -> tuple[int, int, int]:
    match = _SEMVER_RE.match((raw or "").strip())
    if not match:
        return (0, 0, 0)
    return (int(match.group(1) or 0), int(match.group(2) or 0), int(match.group(3) or 0))


def _is_newer_release(
    *,
    latest_code: int,
    latest_name: str,
    current_code: int,
    current_name: str,
) -> bool:
    if latest_code > 0 and current_code > 0:
        return latest_code > current_code
    if latest_name and current_name:
        return _parse_semver(latest_name) > _parse_semver(current_name)
    return False


def _read_local_manifest(releases_dir: Path) -> Optional[dict[str, Any]]:
    path = _manifest_path(releases_dir)
    if not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8-sig"))
        return data if isinstance(data, dict) else None
    except Exception as exc:
        logger.warning("Failed to read app release manifest %s: %s", path, exc)
        return None


def _write_local_manifest(releases_dir: Path, manifest: dict[str, Any]) -> None:
    tmp = releases_dir / "latest.json.tmp"
    tmp.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, _manifest_path(releases_dir))


def _merged_manifest(request: Request, releases_dir: Path) -> Optional[dict[str, Any]]:
    local = _read_local_manifest(releases_dir)
    state_sync = getattr(request.app.state, "state_sync", None)
    remote: Optional[dict[str, Any]] = None
    if state_sync is not None and getattr(state_sync, "enabled", False):
        remote = state_sync.get_app_release()
    if local and not remote:
        return local
    if remote and not local:
        return remote
    if not local and not remote:
        return None
    local_code = int(local.get("version_code") or 0)
    remote_code = int(remote.get("version_code") or 0)
    if remote_code > local_code:
        return remote
    if remote_code == local_code and str(remote.get("published_at") or "") > str(local.get("published_at") or ""):
        return remote
    return local


def _effective_download_url(manifest: dict[str, Any], releases_dir: Path) -> tuple[str, bool]:
    file_name = str(manifest.get("file_name") or "").strip()
    local_exists = False
    if file_name and _SAFE_APK_NAME_RE.match(file_name):
        local_exists = _resolve_apk_path(releases_dir, file_name).is_file()
    if local_exists:
        return (f"/api/v1/app/download/{file_name}", True)
    external = str(manifest.get("external_download_url") or manifest.get("download_url") or "").strip()
    if external.startswith("https://"):
        return (external, False)
    source_node_url = str(manifest.get("updated_by_node_url") or "").strip().rstrip("/")
    if file_name and _SAFE_APK_NAME_RE.match(file_name) and source_node_url.startswith("https://"):
        return (f"{source_node_url}/api/v1/app/download/{file_name}", False)
    return (external, False)


def _list_local_apks(releases_dir: Path) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    for entry in sorted(releases_dir.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True):
        if entry.is_file() and _SAFE_APK_NAME_RE.match(entry.name):
            st = entry.stat()
            items.append(
                {
                    "file_name": entry.name,
                    "size_bytes": st.st_size,
                    "modified_at": datetime.fromtimestamp(st.st_mtime, tz=timezone.utc).isoformat(),
                }
            )
    return items


class AppReleaseMetadataRequest(BaseModel):
    version_name: str = Field(..., min_length=1, max_length=40)
    version_code: int = Field(..., ge=1, le=10_000_000)
    min_supported_version_code: int = Field(default=0, ge=0, le=10_000_000)
    mandatory: bool = False
    release_notes: str = Field(default="", max_length=4000)
    download_url: str = Field(default="", max_length=1000)
    external_download_url: str = Field(default="", max_length=1000)
    file_name: str = Field(default="", max_length=130)
    sha256: str = Field(default="", max_length=64)
    size_bytes: int = Field(default=0, ge=0)
    platform: str = Field(default="android", max_length=24)


@public_router.get("/latest")
async def get_latest_app_release(
    request: Request,
    platform: str = Query(default="android"),
    version_code: int = Query(default=0, ge=0),
    version_name: str = Query(default=""),
) -> dict[str, Any]:
    """Return latest published app release and whether the caller should update."""
    plat = (platform or "android").strip().lower()
    releases_dir = _releases_dir(request)
    manifest = _merged_manifest(request, releases_dir)
    if not manifest or (plat != "all" and str(manifest.get("platform") or "android").lower() != plat):
        return {
            "available": False,
            "mandatory": False,
            "platform": plat,
            "version_name": version_name,
            "version_code": version_code,
            "min_supported_version_code": 0,
            "release_notes": "",
            "sha256": "",
            "size_bytes": 0,
            "file_name": "",
            "download_url": "",
            "published_at": "",
            "source": "none",
        }

    latest_code = int(manifest.get("version_code") or 0)
    latest_name = str(manifest.get("version_name") or "").strip()
    min_supported = int(manifest.get("min_supported_version_code") or 0)
    dl_url, hosted_locally = _effective_download_url(manifest, releases_dir)
    newer = bool(dl_url) and _is_newer_release(
        latest_code=latest_code,
        latest_name=latest_name,
        current_code=version_code,
        current_name=version_name,
    )
    mandatory = bool(manifest.get("mandatory")) or (
        min_supported > 0 and version_code > 0 and version_code < min_supported
    )
    return {
        "available": newer,
        "mandatory": mandatory if newer else False,
        "platform": str(manifest.get("platform") or "android").lower(),
        "version_name": latest_name,
        "version_code": latest_code,
        "min_supported_version_code": min_supported,
        "release_notes": str(manifest.get("release_notes") or "").strip(),
        "sha256": str(manifest.get("sha256") or "").strip().lower(),
        "size_bytes": int(manifest.get("size_bytes") or 0),
        "file_name": str(manifest.get("file_name") or "").strip(),
        "download_url": dl_url,
        "published_at": str(manifest.get("published_at") or ""),
        "source": "backend" if hosted_locally else "external",
    }


@public_router.get("/download/{filename}")
async def download_app_apk(request: Request, filename: str) -> FileResponse:
    """Stream a published Android APK with strict path containment and integrity headers."""
    releases_dir = _releases_dir(request)
    apk_path = _resolve_apk_path(releases_dir, filename)
    if not apk_path.is_file():
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="APK release file not found.")
    manifest = _read_local_manifest(releases_dir) or {}
    sha = str(manifest.get("sha256") or "") if manifest.get("file_name") == apk_path.name else ""
    headers = {
        "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff",
    }
    if sha:
        headers["X-Wakil-APK-SHA256"] = sha
    return FileResponse(
        path=str(apk_path),
        media_type="application/vnd.android.package-archive",
        filename=apk_path.name,
        headers=headers,
    )


@admin_router.get("/release")
async def admin_get_app_release(request: Request) -> dict[str, Any]:
    """Inspect active app release manifest and locally stored APK binaries."""
    releases_dir = _releases_dir(request)
    manifest = _merged_manifest(request, releases_dir)
    local_apks = _list_local_apks(releases_dir)
    dl_url = ""
    local_ready = False
    if manifest:
        dl_url, local_ready = _effective_download_url(manifest, releases_dir)
    return {
        "release": manifest,
        "effective_download_url": dl_url,
        "local_file_ready": local_ready,
        "local_apks": local_apks,
    }


@admin_router.put("/release")
async def admin_set_app_release_metadata(
    request: Request,
    body: AppReleaseMetadataRequest,
) -> dict[str, Any]:
    """Update published release metadata (for external HTTPS URLs or already-uploaded APKs)."""
    releases_dir = _releases_dir(request)
    clean_sha = (body.sha256 or "").strip().lower()
    if clean_sha and not _SHA256_HEX_RE.match(clean_sha):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="sha256 must be a 64-character hex digest.",
        )
    file_name = _safe_apk_filename(body.file_name) if body.file_name.strip() else ""
    dl_url = _validate_download_url(body.download_url)
    ext_url = _validate_download_url(body.external_download_url)
    if not dl_url and not ext_url:
        if file_name and _resolve_apk_path(releases_dir, file_name).is_file():
            dl_url = f"/api/v1/app/download/{file_name}"
        else:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Provide either a valid https:// download_url or an existing local file_name.",
            )
    if ext_url.startswith("https://") and not dl_url:
        dl_url = ext_url
    elif dl_url.startswith("https://") and not ext_url:
        ext_url = dl_url

    manifest = {
        "platform": body.platform.strip().lower() or "android",
        "version_name": body.version_name.strip(),
        "version_code": int(body.version_code),
        "min_supported_version_code": int(body.min_supported_version_code),
        "mandatory": bool(body.mandatory),
        "release_notes": body.release_notes.strip(),
        "file_name": file_name,
        "download_url": dl_url,
        "external_download_url": ext_url,
        "sha256": clean_sha,
        "size_bytes": int(body.size_bytes),
        "published_at": _utc_now_iso(),
    }
    _write_local_manifest(releases_dir, manifest)
    state_sync = getattr(request.app.state, "state_sync", None)
    if state_sync is not None and getattr(state_sync, "enabled", False):
        state_sync.set_app_release(manifest)
    admin_store = getattr(request.app.state, "admin_store", None)
    if admin_store is not None:
        claims = getattr(request.state, "firebase_claims", None) or {}
        admin_store.record_audit_event(
            code="OK",
            title=f"App release metadata published: v{manifest['version_name']} ({manifest['version_code']})",
            actor_email=str(claims.get("email") or "admin"),
            is_alert=False,
        )
    return {"ok": True, "release": manifest}


@admin_router.post("/release")
async def admin_upload_app_release(
    request: Request,
    apk: UploadFile = File(...),
    version_name: str = Form(...),
    version_code: int = Form(...),
    release_notes: str = Form(""),
    mandatory: bool = Form(False),
    min_supported_version_code: int = Form(0),
    external_download_url: str = Form(""),
) -> dict[str, Any]:
    """Upload an `.apk` directly to the backend, compute SHA-256, publish manifest, and sync cluster."""
    if version_code < 1:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="version_code must be >= 1.")
    clean_ver = version_name.strip()
    if not clean_ver or len(clean_ver) > 40:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid version_name.")
    ext_url = _validate_download_url(external_download_url) if external_download_url.strip() else ""

    releases_dir = _releases_dir(request)
    raw_name = apk.filename or f"Wakil-v{clean_ver}-{version_code}.apk"
    file_name = _safe_apk_filename(raw_name)
    target = _resolve_apk_path(releases_dir, file_name)
    tmp_path = releases_dir / f".{file_name}.uploading"

    digest = hashlib.sha256()
    total_bytes = 0
    first_chunk = True
    try:
        with tmp_path.open("wb") as out:
            while True:
                chunk = await apk.read(_CHUNK_BYTES)
                if not chunk:
                    break
                if first_chunk:
                    first_chunk = False
                    if not chunk.startswith(b"PK"):
                        raise HTTPException(
                            status_code=status.HTTP_400_BAD_REQUEST,
                            detail="Uploaded file is not a valid APK/ZIP archive.",
                        )
                total_bytes += len(chunk)
                if total_bytes > MAX_APK_BYTES:
                    raise HTTPException(
                        status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
                        detail=f"APK exceeds {MAX_APK_BYTES // (1024 * 1024)} MB limit.",
                    )
                digest.update(chunk)
                out.write(chunk)
        if total_bytes == 0:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Uploaded APK is empty.")
        os.replace(tmp_path, target)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except Exception:
            pass
        raise
    finally:
        await apk.close()

    manifest = {
        "platform": "android",
        "version_name": clean_ver,
        "version_code": int(version_code),
        "min_supported_version_code": max(0, int(min_supported_version_code)),
        "mandatory": bool(mandatory),
        "release_notes": release_notes.strip()[:4000],
        "file_name": file_name,
        "download_url": f"/api/v1/app/download/{file_name}",
        "external_download_url": ext_url,
        "sha256": digest.hexdigest(),
        "size_bytes": total_bytes,
        "published_at": _utc_now_iso(),
    }
    _write_local_manifest(releases_dir, manifest)

    state_sync = getattr(request.app.state, "state_sync", None)
    if state_sync is not None and getattr(state_sync, "enabled", False):
        state_sync.set_app_release(manifest)
    admin_store = getattr(request.app.state, "admin_store", None)
    if admin_store is not None:
        claims = getattr(request.state, "firebase_claims", None) or {}
        admin_store.record_audit_event(
            code="OK",
            title=f"App APK uploaded: {file_name} (v{clean_ver}+{version_code}, {total_bytes} bytes)",
            actor_email=str(claims.get("email") or "admin"),
            is_alert=False,
        )
    return {"ok": True, "release": manifest}
