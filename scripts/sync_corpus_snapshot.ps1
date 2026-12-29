<#
.SYNOPSIS
Pulls a read-only legal corpus snapshot from the primary WakilAI server into local backend/data
so secondary servers match the exact corpus_version hash reported by GET /health.

.EXAMPLE
.\scripts\sync_corpus_snapshot.ps1 -PrimarySsh "laliguras@192.168.2.26" -RemoteRepo "~/WakilAI"
.\scripts\sync_corpus_snapshot.ps1 -PrimarySsh "user@homelab" -IncludeQdrantSnapshot
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$PrimarySsh,

    [string]$RemoteRepo = "~/WakilAI",
    [string]$LocalDataDir = (Join-Path $PSScriptRoot "..\backend\data"),
    [string]$LocalApiBase = "http://127.0.0.1:8000",
    [switch]$IncludeQdrantSnapshot
)

$ErrorActionPreference = "Stop"
$resolvedData = (Resolve-Path $LocalDataDir).Path
Write-Host "Syncing corpus snapshot from ${PrimarySsh}:${RemoteRepo}/backend/data -> $resolvedData"

$files = @(
    "corpus_manifest.json",
    "bm25_index.json",
    "nkp_cache.db",
    "templates.db"
)

foreach ($f in $files) {
    $src = "${PrimarySsh}:${RemoteRepo}/backend/data/$f"
    $dst = Join-Path $resolvedData "$f.tmp"
    $final = Join-Path $resolvedData $f
    Write-Host "  Fetching $f ..."
    & scp -C $src $dst
    if ($LASTEXITCODE -ne 0) {
        if (Test-Path $dst) { Remove-Item $dst -Force }
        Write-Warning "Skipped $f (missing on remote or scp exited $LASTEXITCODE)"
        continue
    }
    Move-Item -Path $dst -Destination $final -Force
    Write-Host "  Updated $f"
}

if ($IncludeQdrantSnapshot) {
    Write-Host ""
    Write-Host "To sync Qdrant vectors with zero drift:"
    Write-Host "  1. On primary:   curl -X POST http://127.0.0.1:6333/collections/wakil_nepal_laws_local_qwen3_1024/snapshots"
    Write-Host "  2. Copy latest snapshot from primary's qdrant/storage/snapshots/ via scp"
    Write-Host "  3. On secondary: upload snapshot to POST http://127.0.0.1:6333/collections/wakil_nepal_laws_local_qwen3_1024/snapshots/upload?priority=snapshot"
}

Write-Host ""
Write-Host "Done. Next steps:"
Write-Host "  1. Restart wakil-api so BM25/NKP/manifest reload: docker compose restart wakil-api"
Write-Host "  2. Clear caches (with Admin Bearer token):      POST $LocalApiBase/api/v1/admin/cache/clear"
Write-Host "  3. Verify parity via GET $LocalApiBase/health -> compare 'corpus_version' across all servers."
