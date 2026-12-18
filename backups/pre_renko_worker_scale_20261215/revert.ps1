param([switch]$SkipHashVerify)

$ErrorActionPreference = "Stop"

$BackupDir = $PSScriptRoot
$RepoRoot = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$ManifestPath = Join-Path $BackupDir "manifest_sha256.txt"

$FilesToRestore = @(
    "MultiBotPro.mq5",
    "MultiBotPro_RenkoV3Sizing.mqh",
    "MultiBotPro_RenkoV3Reader.mqh",
    "MultiBotPro_RenkoV3Publisher.mqh",
    "MultiBotPro_RenkoV3Feed.mqh",
    "MultiBotPro_RenkoV3Engine.mqh",
    "MultiBotPro_ChartFactory.mqh",
    "MultiBotPro_MasterRuntime.mqh",
    "MultiBotPro_Coordinator.mqh",
    "MultiBotPro.ex5",
    "Output\Synaptix_Prime_Setup.exe",
    "Output\build_manifest.json"
)

Write-Host "Restoring files from $BackupDir to $RepoRoot..."

foreach ($relPath in $FilesToRestore) {
    $src = Join-Path $BackupDir $relPath
    $dst = Join-Path $RepoRoot $relPath
    if (-not (Test-Path -LiteralPath $src)) {
        throw "Backup file missing: $src"
    }
    $dstParent = Split-Path -Parent $dst
    if (-not (Test-Path -LiteralPath $dstParent)) {
        New-Item -ItemType Directory -Force -Path $dstParent | Out-Null
    }
    Copy-Item -LiteralPath $src -Destination $dst -Force
    Write-Host "Restored: $relPath"
}

if (-not $SkipHashVerify) {
    if (-not (Test-Path -LiteralPath $ManifestPath)) {
        throw "Manifest missing: $ManifestPath"
    }
    $expected = @{}
    foreach ($line in (Get-Content -LiteralPath $ManifestPath -Encoding UTF8)) {
        if ($line -match '^([0-9A-Fa-f]{64})\s+\*(.+)$') {
            $expected[$Matches[2]] = $Matches[1].ToUpperInvariant()
        }
    }
    foreach ($relPath in $expected.Keys) {
        $target = Join-Path $RepoRoot $relPath
        $actual = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToUpperInvariant()
        if ($actual -ne $expected[$relPath]) {
            throw "Hash mismatch after restore for $relPath (expected $($expected[$relPath]), got $actual)"
        }
    }
    Write-Host "SHA256 verification passed for all $($expected.Count) tracked files." -ForegroundColor Green
}

Write-Host "Revert complete." -ForegroundColor Green
