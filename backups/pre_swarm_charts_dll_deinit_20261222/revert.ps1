$ErrorActionPreference = 'Stop'
$backupDir = $PSScriptRoot
$root = Split-Path -Parent (Split-Path -Parent $backupDir)
$manifest = Join-Path $backupDir 'manifest_sha256.txt'
if (-not (Test-Path -LiteralPath $manifest)) { throw "Missing manifest: $manifest" }

$lines = Get-Content -LiteralPath $manifest | Where-Object { $_ -match '\S' }
foreach ($line in $lines) {
  $parts = $line -split '  ', 2
  $expectedHash = $parts[0].Trim()
  $rel = $parts[1].Trim()
  $src = Join-Path $backupDir $rel
  $dst = Join-Path $root $rel
  if (-not (Test-Path -LiteralPath $src)) { throw "Missing backup file: $src" }
  $dstParent = Split-Path -Parent $dst
  New-Item -ItemType Directory -Force -Path $dstParent | Out-Null
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $actualHash = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($actualHash -ne $expectedHash) {
    throw "Hash mismatch after restoring $rel : expected $expectedHash got $actualHash"
  }
  Write-Host "Restored & verified: $rel"
}
Write-Host "Revert complete." -ForegroundColor Green
