$ErrorActionPreference = "Stop"
$backupRoot = $PSScriptRoot
$repoRoot = (Resolve-Path (Join-Path $backupRoot "..\..")).Path
$files = @(
  "MultiBotPro.mq5",
  "MultiBotPro_Coordinator.mqh",
  "MultiBotPro_Dashboard.mqh",
  "MultiBotPro_GUI.mqh",
  "MultiBotPro_RenkoV3Engine.mqh",
  "MultiBotPro_ChartFactory.mqh",
  "MultiBotPro.ex5",
  "Output\Synaptix_Prime_Setup.exe",
  "Output\build_manifest.json"
)
foreach ($f in $files) {
  $src = Join-Path $backupRoot $f
  $dst = Join-Path $repoRoot $f
  $dstDir = Split-Path -Parent $dst
  if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
  Copy-Item -Path $src -Destination $dst -Force
  Write-Host "Restored $f"
}
$stageDst = Join-Path $repoRoot "PackageStage\E\SynaptixPrime.ex5"
if (Test-Path (Split-Path -Parent $stageDst)) {
  Copy-Item -Path (Join-Path $backupRoot "MultiBotPro.ex5") -Destination $stageDst -Force
  Write-Host "Restored PackageStage\E\SynaptixPrime.ex5"
}
Write-Host "Revert complete."
