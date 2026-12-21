$ErrorActionPreference = 'Stop'
# Restores all files from pre_repo_hardening_panel_spacing_20261221, including
# MultiBotPro.ex5 so no recompile is needed after reverting.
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

$archivedFiles = @(
  "archive\mqh\MultiBotPro_Globals.mqh",
  "archive\mqh\MultiBotPro_Cache.mqh",
  "archive\mqh\MultiBotPro_SignalEngine.mqh",
  "archive\mqh\MultiBotPro_TradeManager.mqh",
  "archive\mqh\MultiBotPro_PythonBridge.mqh",
  "archive\scripts\fix_errors.py",
  "archive\scripts\fix_errors2.py",
  "archive\scripts\fix_final.py",
  "archive\logs\compile.log",
  "archive\logs\compile_after_renko_fix.log",
  "archive\logs\compile_log.txt",
  "archive\logs\compile_main.log",
  "archive\logs\compile_overhaul.log",
  "archive\logs\new_compile.log",
  "archive\logs\MultiBotPro.log"
)

foreach ($rel in $archivedFiles) {
  $p = Join-Path $rootDir $rel
  if (Test-Path -LiteralPath $p) {
    Remove-Item -LiteralPath $p -Force
    Write-Host "Removed archived copy $rel"
  }
}

foreach ($sub in @("archive\mqh", "archive\scripts", "archive\logs", "archive")) {
  $dir = Join-Path $rootDir $sub
  if ((Test-Path -LiteralPath $dir) -and ((Get-ChildItem -LiteralPath $dir -Force | Measure-Object).Count -eq 0)) {
    Remove-Item -LiteralPath $dir -Force
    Write-Host "Removed empty directory $sub"
  }
}

Write-Host "Revert complete from $backupDir" -ForegroundColor Green
