param(
    [Parameter(Mandatory = $true)]
    [string]$VmIp,
    [string]$SshUser = "ubuntu",
    [string]$KeyPath = "$env:USERPROFILE\.ssh\oracle_wakil"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$StageDir = Join-Path $env:TEMP "wakil_oracle_stage"
$ArchivePath = Join-Path $env:TEMP "wakil_oracle_bundle.tar.gz"
$QdrantStorage = "C:\Users\bhugo\qdrant\storage"

Write-Host "==> Staging live WakilAI backend (skipping old backup folders & .venv)"
if (Test-Path $StageDir) { Remove-Item $StageDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$StageDir\backend\data" | Out-Null

# Copy backend source + requirements + scripts (exclude venvs/caches/data)
robocopy "$RepoRoot\backend\app" "$StageDir\backend\app" /E /XD __pycache__ .pytest_cache /XF *.pyc | Out-Null
Copy-Item "$RepoRoot\backend\requirements.txt" "$StageDir\backend\requirements.txt"

# Copy ONLY live data (~250 MB; skips 1.08 GB old qdrant backups).
# SQLite DBs use WAL mode locally, so copy .db + .db-wal/.db-shm cleanly via sqlite3 backup when present.
$liveFiles = @(
    "bm25_index.json",
    "corpus_manifest.json"
)
foreach ($f in $liveFiles) {
    $src = Join-Path "$RepoRoot\backend\data" $f
    if (Test-Path $src) {
        Copy-Item $src "$StageDir\backend\data\$f"
    }
}
$sqliteFiles = @("nkp_cache.db", "templates.db", "user_memory.db", "user_cases.db")
foreach ($db in $sqliteFiles) {
    $src = Join-Path "$RepoRoot\backend\data" $db
    $dst = Join-Path "$StageDir\backend\data" $db
    if (Test-Path $src) {
        if (Get-Command python -ErrorAction SilentlyContinue) {
            python -c "import sqlite3,sys; s=sqlite3.connect(sys.argv[1]); d=sqlite3.connect(sys.argv[2]); s.backup(d); d.close(); s.close()" $src $dst
        } else {
            Copy-Item $src $dst
            if (Test-Path "$src-wal") { Copy-Item "$src-wal" "$dst-wal" }
            if (Test-Path "$src-shm") { Copy-Item "$src-shm" "$dst-shm" }
        }
    }
}
if (Test-Path "$RepoRoot\backend\data\templates_files") {
    robocopy "$RepoRoot\backend\data\templates_files" "$StageDir\backend\data\templates_files" /E | Out-Null
}

# Copy live Qdrant server storage (606 MB, 53,775 pts)
if (Test-Path $QdrantStorage) {
    robocopy $QdrantStorage "$StageDir\qdrant\storage" /E | Out-Null
} else {
    throw "Qdrant storage not found at $QdrantStorage"
}

Write-Host "==> Packing tar.gz bundle..."
if (Test-Path $ArchivePath) { Remove-Item $ArchivePath -Force }
tar -czf $ArchivePath -C $StageDir backend qdrant
$sizeMb = [math]::Round((Get-Item $ArchivePath).Length / 1MB, 1)
Write-Host "    Bundle size: $sizeMb MB"

$sshTarget = "$SshUser@$VmIp"
Write-Host "==> Uploading bundle, .env (secret), and setup_vm.sh to $sshTarget ..."
ssh -i $KeyPath $sshTarget "mkdir -p ~/wakil/backend ~/qdrant"
scp -i $KeyPath $ArchivePath "${sshTarget}:~/wakil_oracle_bundle.tar.gz"
scp -i $KeyPath "$RepoRoot\backend\.env" "${sshTarget}:~/wakil/backend/.env"
scp -i $KeyPath "$PSScriptRoot\setup_vm.sh" "${sshTarget}:~/setup_vm.sh"

Write-Host "==> Extracting bundle on VM (leaving backend/.env private with chmod 600)..."
ssh -i $KeyPath $sshTarget "chmod 600 ~/wakil/backend/.env && tar -xzf ~/wakil_oracle_bundle.tar.gz -C ~ && mv ~/backend/* ~/wakil/backend/ 2>/dev/null || true && rmdir ~/backend 2>/dev/null || true && rm -f ~/wakil_oracle_bundle.tar.gz"

Remove-Item $StageDir -Recurse -Force
Remove-Item $ArchivePath -Force
Write-Host "==> Upload complete! Next run on the VM:"
Write-Host "    ssh -i `"$KeyPath`" $sshTarget `"bash ~/setup_vm.sh $VmIp`""
