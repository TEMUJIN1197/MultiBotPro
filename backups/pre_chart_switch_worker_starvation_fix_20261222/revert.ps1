$ErrorActionPreference = 'Stop'
# Restores all files from pre_chart_switch_worker_starvation_fix_20261222,
# including MultiBotPro.ex5 so no recompile is needed after reverting.
# Note: this script does NOT modify .git history.
$backupDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$rootDir = Split-Path -Parent (Split-Path -Parent $backupDir)
$manifestPath = Join-Path $backupDir "manifest_sha256.txt"

if (-not (Test-Path -LiteralPath $manifestPath)) {
  throw "Missing manifest file: $manifestPath"
}

$entries = @()
foreach ($line in Get-Content -LiteralPath $manifestPath) {
  if ([string]::IsNullOrWhiteSpace($line)) { continue }
  if ($line -notmatch '^([0-9A-Fa-f]{64})\s{2}(.+)$') {
    throw "Invalid manifest line: $line"
  }
  $expectedHash = $Matches[1].ToUpper()
  $name = $Matches[2]
  $src = Join-Path $backupDir $name
  if (-not (Test-Path -LiteralPath $src)) { throw "Missing backup file: $src" }
  $actualHash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash.ToUpper()
  if ($actualHash -ne $expectedHash) {
    throw "SHA256 mismatch for backup file $name (expected $expectedHash, got $actualHash)"
  }
  $entries += $name
}

foreach ($f in $entries) {
  $src = Join-Path $backupDir $f
  $dst = Join-Path $rootDir $f
  Copy-Item -LiteralPath $src -Destination $dst -Force
  Write-Host "Restored $f"
}

Write-Host "Revert complete from $backupDir" -ForegroundColor Green
