$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$RepoRoot = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$Files = @(
    "MultiBotPro.mq5",
    "MultiBotPro_Coordinator.mqh",
    "MultiBotPro_GridZone_Positions.mqh",
    "MultiBotPro_SlaveRuntime.mqh"
)
foreach ($f in $Files) {
    $src = Join-Path $BackupDir $f
    $dst = Join-Path $RepoRoot $f
    if (-not (Test-Path -LiteralPath $src)) { throw "Missing backup file: $src" }
    Copy-Item -LiteralPath $src -Destination $dst -Force
    Write-Host "Restored $f"
}
Write-Host "Revert complete." -ForegroundColor Green
