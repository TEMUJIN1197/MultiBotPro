$ErrorActionPreference = 'Stop'
$backupDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$rootDir = Split-Path -Parent (Split-Path -Parent $backupDir)
$files = @(
  "MultiBotPro_GridZone_Positions.mqh",
  "MultiBotPro_Risk.mqh",
  "MultiBotPro_GridZone_Analysis.mqh",
  "MultiBotPro_Helpers.mqh"
)
foreach ($f in $files) {
  $src = Join-Path $backupDir $f
  $dst = Join-Path $rootDir $f
  if (-not (Test-Path $src)) { throw "Missing backup file: $src" }
  Copy-Item -Path $src -Destination $dst -Force
  Write-Host "Restored $f"
}
Write-Host "Revert complete from $backupDir"
