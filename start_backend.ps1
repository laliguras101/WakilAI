<#
.SYNOPSIS
    Starts, stops, or checks the full WakilAI backend stack (FastAPI + Qdrant + SearXNG).

.DESCRIPTION
    Auto-detects your environment:
    - Native Windows mode (if local qdrant.exe and backend Python venv are present)
    - Docker Compose mode (recommended for sharing with friends on any machine)

    Never prints secrets or API keys from backend\.env.

.PARAMETER Mode
    auto (default), native, or docker.

.PARAMETER Stop
    Stops running WakilAI backend services.

.PARAMETER Status
    Prints health status for Qdrant, SearXNG, FastAPI, and Tailscale Funnel.

.PARAMETER Build
    Forces a Docker image rebuild (docker mode only).

.PARAMETER Funnel
    Starts/verifies Tailscale Funnel HTTPS proxy on port 8000 (if Tailscale is installed).

.PARAMETER QuickTunnel
    Starts Docker Compose with the zero-account Cloudflare Quick Tunnel profile.

.PARAMETER BindHost
    Host interface for native FastAPI uvicorn (default: 127.0.0.1).

.PARAMETER Port
    Port for FastAPI (default: 8000).
#>
[CmdletBinding()]
param(
    [ValidateSet("auto", "native", "docker")]
    [string]$Mode = "auto",
    [switch]$Stop,
    [switch]$Status,
    [switch]$Build,
    [switch]$Funnel,
    [switch]$QuickTunnel,
    [switch]$Gpu,
    [string]$BindHost = "127.0.0.1",
    [int]$Port = 8000
)

$ErrorActionPreference = "Stop"
$RepoRoot = $PSScriptRoot
$BackendDir = Join-Path $RepoRoot "backend"
$EnvPath = Join-Path $BackendDir ".env"
$EnvExamplePath = Join-Path $BackendDir ".env.example"
$LogDir = Join-Path $RepoRoot ".run_logs"
$PidFile = Join-Path $LogDir "pids.json"

# Native Windows paths (override via environment variables if installed elsewhere)
$QdrantExe = if ($env:WAKIL_QDRANT_EXE) { $env:WAKIL_QDRANT_EXE } else { Join-Path $env:USERPROFILE "qdrant\qdrant.exe" }
$QdrantCfg = if ($env:WAKIL_QDRANT_CFG) { $env:WAKIL_QDRANT_CFG } else { Join-Path $env:USERPROFILE "qdrant\config.yaml" }
$SearxngDir = if ($env:WAKIL_SEARXNG_DIR) { $env:WAKIL_SEARXNG_DIR } else { Join-Path $env:USERPROFILE "searxng" }
$SearxngPy = if ($env:WAKIL_SEARXNG_PYTHON) { $env:WAKIL_SEARXNG_PYTHON } else { Join-Path $env:USERPROFILE ".venvs\searxng\Scripts\python.exe" }
$BackendPy = if ($env:WAKIL_BACKEND_PYTHON) { $env:WAKIL_BACKEND_PYTHON } else { Join-Path $env:USERPROFILE ".venvs\wakil-backend\Scripts\python.exe" }
$TailscaleExe = "C:\Program Files\Tailscale\tailscale.exe"

function Test-HttpOk {
    param([string]$Url, [int]$TimeoutSec = 3)
    try {
        $resp = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
        return ($resp.StatusCode -ge 200 -and $resp.StatusCode -lt 400)
    } catch {
        return $false
    }
}

function Wait-HttpOk {
    param([string]$Name, [string]$Url, [int]$MaxSeconds = 60)
    Write-Host -NoNewline "Waiting for $Name ($Url)"
    for ($i = 0; $i -lt $MaxSeconds; $i++) {
        if (Test-HttpOk -Url $Url -TimeoutSec 2) {
            Write-Host " OK" -ForegroundColor Green
            return $true
        }
        Write-Host -NoNewline "."
        Start-Sleep -Seconds 1
    }
    Write-Host " TIMEOUT" -ForegroundColor Red
    return $false
}

function Ensure-EnvFile {
    if (-not (Test-Path $EnvPath)) {
        if (Test-Path $EnvExamplePath) {
            Copy-Item $EnvExamplePath $EnvPath
            Write-Host "Created backend\.env from backend\.env.example." -ForegroundColor Yellow
            Write-Host "Add your GEMINI_API_KEY (or GEMINI_API_KEYS) to backend\.env, then re-run this script." -ForegroundColor Yellow
            exit 1
        }
        throw "Missing backend\.env and backend\.env.example."
    }
    # Check non-empty API key without printing any secret value.
    $hasKey = $false
    foreach ($line in Get-Content $EnvPath) {
        if ($line -match '^\s*(GEMINI_API_KEY|GEMINI_API_KEYS|KILOCODE_API_KEY|OPENAI_API_KEY)\s*=\s*(.+?)\s*$') {
            if ($Matches[2].Trim()) { $hasKey = $true; break }
        }
    }
    if (-not $hasKey) {
        Write-Host "Warning: backend\.env has no LLM API key set (GEMINI_API_KEY / GEMINI_API_KEYS / KILOCODE_API_KEY / OPENAI_API_KEY)." -ForegroundColor Yellow
    }
}

function Show-Status {
    Write-Host "=== WakilAI Backend Status ===" -ForegroundColor Cyan
    $qOk = Test-HttpOk "http://127.0.0.1:6333/healthz"
    $sOk = Test-HttpOk "http://127.0.0.1:8888/"
    $fOk = Test-HttpOk "http://127.0.0.1:$Port/health"
    Write-Host ("Qdrant  (127.0.0.1:6333) : {0}" -f ($(if ($qOk) { "UP" } else { "DOWN" })))
    Write-Host ("SearXNG (127.0.0.1:8888) : {0}" -f ($(if ($sOk) { "UP" } else { "DOWN" })))
    Write-Host ("FastAPI (127.0.0.1:{0}) : {1}" -f $Port, ($(if ($fOk) { "UP" } else { "DOWN" })))
    if ($fOk) {
        try {
            $h = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 3
            Write-Host ("  Points={0}  BM25={1}  Corpus={2}  Embed={3} ({4})" -f $h.qdrant_points, $h.bm25_docs, $h.corpus_documents, $h.embedding_provider, $h.embedding_model)
        } catch {}
    }
    if (Test-Path $TailscaleExe) {
        Write-Host "--- Tailscale Funnel ---"
        & $TailscaleExe funnel status 2>&1
    }
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        try {
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "SilentlyContinue"
            $ps = docker compose -f (Join-Path $RepoRoot "docker-compose.yml") ps 2>$null
            $rc = $LASTEXITCODE
            $ErrorActionPreference = $prevEap
            if ($rc -eq 0 -and $ps) {
                Write-Host "--- Docker Compose ---"
                $ps
            }
        } catch {
            $ErrorActionPreference = "Stop"
        }
    }
}

function Resolve-Mode {
    if ($Mode -ne "auto") { return $Mode }
    if ((Test-Path $BackendPy) -and (Test-Path $QdrantExe)) {
        return "native"
    }
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        return "docker"
    }
    throw "Neither native WakilAI venv/Qdrant nor Docker was found. Install Docker Desktop and run again."
}

function Stop-Native {
    if (Test-Path $PidFile) {
        $pids = Get-Content $PidFile -Raw | ConvertFrom-Json
        foreach ($prop in $pids.PSObject.Properties) {
            $procId = [int]$prop.Value
            $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
            if ($proc) {
                Write-Host "Stopping $($prop.Name) (PID $procId)..."
                Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
            }
        }
        Remove-Item $PidFile -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "No PID file found at $PidFile."
    }
}

if ($Status) {
    Show-Status
    exit 0
}

$EffectiveMode = Resolve-Mode
Write-Host "WakilAI backend mode: $EffectiveMode" -ForegroundColor Cyan

if ($Stop) {
    if ($EffectiveMode -eq "docker") {
        docker compose -f (Join-Path $RepoRoot "docker-compose.yml") --profile tunnel --profile quick-tunnel down
    } else {
        Stop-Native
    }
    exit 0
}

Ensure-EnvFile

if ($EffectiveMode -eq "docker") {
    $ComposeFile = Join-Path $RepoRoot "docker-compose.yml"
    $QdrantStorage = Join-Path $RepoRoot "docker\qdrant_storage"
    if (-not (Test-Path $QdrantStorage)) {
        New-Item -ItemType Directory -Path $QdrantStorage -Force | Out-Null
    }
    $dockerArgs = @("compose", "-f", $ComposeFile)
    $GpuCompose = Join-Path $RepoRoot "docker-compose.gpu.yml"
    if ($Gpu -and (Test-Path $GpuCompose)) {
        $dockerArgs += @("-f", $GpuCompose)
    }
    if ($QuickTunnel) {
        $dockerArgs += @("--profile", "quick-tunnel")
    }
    $dockerArgs += @("up", "-d")
    if ($Build) {
        $dockerArgs += "--build"
    }
    docker @dockerArgs
    if ($LASTEXITCODE -ne 0) {
        throw "docker compose up failed (exit $LASTEXITCODE). Make sure Docker Desktop is running and has at least 6 GB RAM allocated."
    }
    Wait-HttpOk -Name "WakilAI FastAPI" -Url "http://127.0.0.1:$Port/health" -MaxSeconds 120 | Out-Null
    Show-Status
    if ($QuickTunnel) {
        Write-Host "`nCloudflare Quick Tunnel URL (check logs):" -ForegroundColor Green
        docker compose -f $ComposeFile logs --tail 30 cloudflared-quick
    }
    Write-Host "`nLogs: docker compose logs -f wakil-api"
    Write-Host "Stop: .\start_backend.ps1 -Mode docker -Stop"
    exit 0
}

# --- Native Windows mode ---
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$pidMap = @{}
if (Test-Path $PidFile) {
    try {
        (Get-Content $PidFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object {
            $pidMap[$_.Name] = [int]$_.Value
        }
    } catch {}
}

# 1. Qdrant Server
if (-not (Test-HttpOk "http://127.0.0.1:6333/healthz")) {
    Write-Host "Starting Qdrant Server..."
    $qOut = Join-Path $LogDir "qdrant.out.log"
    $qErr = Join-Path $LogDir "qdrant.err.log"
    $qProc = Start-Process -FilePath $QdrantExe -ArgumentList @("--config-path", "`"$QdrantCfg`"") `
        -WorkingDirectory (Split-Path $QdrantExe -Parent) -WindowStyle Hidden `
        -RedirectStandardOutput $qOut -RedirectStandardError $qErr -PassThru
    $pidMap["qdrant"] = $qProc.Id
    Wait-HttpOk -Name "Qdrant" -Url "http://127.0.0.1:6333/healthz" -MaxSeconds 30 | Out-Null
} else {
    Write-Host "Qdrant already running on 127.0.0.1:6333" -ForegroundColor Green
}

# 2. Native SearXNG (optional if installed)
$SearxScript = Join-Path $SearxngDir "run_waitress.py"
if ((Test-Path $SearxngPy) -and (Test-Path $SearxScript)) {
    if (-not (Test-HttpOk "http://127.0.0.1:8888/")) {
        Write-Host "Starting native SearXNG..."
        $sOut = Join-Path $LogDir "searxng.out.log"
        $sErr = Join-Path $LogDir "searxng.err.log"
        $sProc = Start-Process -FilePath $SearxngPy -ArgumentList @("`"$SearxScript`"") `
            -WorkingDirectory $SearxngDir -WindowStyle Hidden `
            -RedirectStandardOutput $sOut -RedirectStandardError $sErr -PassThru
        $pidMap["searxng"] = $sProc.Id
        Wait-HttpOk -Name "SearXNG" -Url "http://127.0.0.1:8888/" -MaxSeconds 30 | Out-Null
    } else {
        Write-Host "SearXNG already running on 127.0.0.1:8888" -ForegroundColor Green
    }
}

# 3. FastAPI (with offline HF cache & GPU warmup)
if (-not (Test-HttpOk "http://127.0.0.1:$Port/health")) {
    Write-Host "Starting WakilAI FastAPI on ${BindHost}:${Port}..."
    $env:HF_HUB_DISABLE_XET = "1"
    $env:HF_HUB_OFFLINE = "1"
    $env:HF_HUB_DISABLE_SYMLINKS_WARNING = "1"
    $fOut = Join-Path $LogDir "fastapi.out.log"
    $fErr = Join-Path $LogDir "fastapi.err.log"
    $fProc = Start-Process -FilePath $BackendPy `
        -ArgumentList @("-m", "uvicorn", "app.main:app", "--host", $BindHost, "--port", "$Port") `
        -WorkingDirectory $BackendDir -WindowStyle Hidden `
        -RedirectStandardOutput $fOut -RedirectStandardError $fErr -PassThru
    $pidMap["fastapi"] = $fProc.Id
    Wait-HttpOk -Name "WakilAI FastAPI" -Url "http://127.0.0.1:$Port/health" -MaxSeconds 60 | Out-Null
} else {
    Write-Host "FastAPI already running on 127.0.0.1:$Port" -ForegroundColor Green
}

$pidMap | ConvertTo-Json | Set-Content -Path $PidFile -Encoding UTF8

# 4. Optional Tailscale Funnel
if ($Funnel) {
    if (Test-Path $TailscaleExe) {
        Write-Host "Ensuring Tailscale Funnel is active on port $Port..."
        & $TailscaleExe funnel --bg $Port
    } else {
        Write-Host "Tailscale not found at $TailscaleExe; skipping Funnel." -ForegroundColor Yellow
    }
}

Write-Host ""
Show-Status
Write-Host "`nLogs folder : $LogDir"
Write-Host "Stop command: .\start_backend.ps1 -Stop"
