$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$files = @(
    'MultiBotPro_RenkoV3Sizing.mqh',
    'hedgeBridge.mqh',
    'MultiBotPro_HedgeBridge.mqh',
    'MultiBotPro_SlaveRuntime.mqh',
    'MultiBotPro_Helpers.mqh',
    'MultiBotPro_GridZone_Positions.mqh',
    'MultiBotPro_TradeEntry.mqh',
    'MultiBotPro.mq5',
    'MultiBotPro.ex5'
)

foreach ($file in $files) {
    $src = Join-Path $PSScriptRoot $file
    $dst = Join-Path $Root $file
    if (-not (Test-Path -LiteralPath $src)) {
        throw "Backup file missing: $src"
    }
    Copy-Item -LiteralPath $src -Destination $dst -Force
}

$outputFiles = @(
    @{ Src = (Join-Path $PSScriptRoot 'Output\Synaptix_Prime_Setup.exe'); Dst = (Join-Path $Root 'Output\Synaptix_Prime_Setup.exe') },
    @{ Src = (Join-Path $PSScriptRoot 'Output\build_manifest.json'); Dst = (Join-Path $Root 'Output\build_manifest.json') }
)
$restoredCount = $files.Count
foreach ($entry in $outputFiles) {
    if (Test-Path -LiteralPath $entry.Src) {
        $dstDir = Split-Path $entry.Dst -Parent
        if (-not (Test-Path -LiteralPath $dstDir)) {
            New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
        }
        Copy-Item -LiteralPath $entry.Src -Destination $entry.Dst -Force
        $restoredCount++
    }
}

foreach ($file in $files) {
    $src = Join-Path $PSScriptRoot $file
    $dst = Join-Path $Root $file
    $srcHash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
    $dstHash = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
    if ($srcHash -ne $dstHash) {
        throw "Verification failed after revert for $file (expected $srcHash, got $dstHash)"
    }
}

foreach ($entry in $outputFiles) {
    if (Test-Path -LiteralPath $entry.Src) {
        $srcHash = (Get-FileHash -LiteralPath $entry.Src -Algorithm SHA256).Hash
        $dstHash = (Get-FileHash -LiteralPath $entry.Dst -Algorithm SHA256).Hash
        if ($srcHash -ne $dstHash) {
            throw "Verification failed after revert for $($entry.Dst) (expected $srcHash, got $dstHash)"
        }
    }
}

Write-Host "Reverted $restoredCount files (source, MultiBotPro.ex5, and Output installer) from $PSScriptRoot to $Root and verified all SHA256 hashes." -ForegroundColor Green
