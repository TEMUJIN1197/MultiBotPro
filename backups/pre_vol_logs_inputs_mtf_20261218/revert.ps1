$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$RepoRoot = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$Files = @(
    "MultiBotPro.mq5",
    "MultiBotPro_RenkoV3Publisher.mqh",
    "MultiBotPro_RenkoV3Feed.mqh",
    "MultiBotPro_RenkoV3Engine.mqh",
    "MultiBotPro_Indicators.mqh",
    "MultiBotPro_TradeEntry.mqh",
    "MultiBotPro_AIBridge.mqh",
    "MultiBotPro_PythonBridge.mqh",
    "MultiBotPro_Coordinator.mqh",
    "MultiBotPro_GridZone_Positions.mqh",
    "MultiBotPro_Risk.mqh"
)
foreach ($f in $Files) {
    $src = Join-Path $BackupDir $f
    $dst = Join-Path $RepoRoot $f
    if (-not (Test-Path -LiteralPath $src)) { throw "Missing backup file: $src" }
    Copy-Item -LiteralPath $src -Destination $dst -Force
    Write-Host "Restored $f"
}
Write-Host "Revert complete." -ForegroundColor Green
