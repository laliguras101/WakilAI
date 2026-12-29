param(
    [Parameter(Mandatory = $true)]
    [string]$ApkPath,

    [Parameter(Mandatory = $true)]
    [string]$VersionName,

    [Parameter(Mandatory = $true)]
    [int]$VersionCode,

    [string]$ReleaseNotes = "",
    [switch]$Mandatory,
    [int]$MinSupportedVersionCode = 0,
    [string]$ExternalDownloadUrl = "",
    [string]$ReleasesDir = "backend\data\releases"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $ApkPath -PathType Leaf)) {
    throw "APK file not found: $ApkPath"
}

$resolvedApk = (Resolve-Path -LiteralPath $ApkPath).Path
$fileInfo = Get-Item -LiteralPath $resolvedApk
$destDir = Join-Path (Get-Location).Path $ReleasesDir
New-Item -ItemType Directory -Force -Path $destDir | Out-Null

$safeName = "Wakil-v$VersionName-$VersionCode.apk" -replace '[^A-Za-z0-9._-]+', '-'
$destApk = Join-Path $destDir $safeName
Copy-Item -LiteralPath $resolvedApk -Destination $destApk -Force

$sha256 = (Get-FileHash -LiteralPath $destApk -Algorithm SHA256).Hash.ToLowerInvariant()
$manifest = [ordered]@{
    platform = "android"
    version_name = $VersionName.Trim()
    version_code = $VersionCode
    min_supported_version_code = [Math]::Max(0, $MinSupportedVersionCode)
    mandatory = [bool]$Mandatory
    release_notes = $ReleaseNotes.Trim()
    file_name = $safeName
    download_url = "/api/v1/app/download/$safeName"
    external_download_url = $ExternalDownloadUrl.Trim()
    sha256 = $sha256
    size_bytes = [int64]$fileInfo.Length
    published_at = (Get-Date).ToUniversalTime().ToString("o")
}

$manifestPath = Join-Path $destDir "latest.json"
$tmpPath = "$manifestPath.tmp"
$jsonText = $manifest | ConvertTo-Json -Depth 4
[System.IO.File]::WriteAllText($tmpPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
Move-Item -LiteralPath $tmpPath -Destination $manifestPath -Force

Write-Host "Published Wakil v$VersionName ($VersionCode) -> $destApk"
Write-Host "SHA-256: $sha256"
Write-Host "Size: $($fileInfo.Length) bytes"
Write-Host "Manifest: $manifestPath"
