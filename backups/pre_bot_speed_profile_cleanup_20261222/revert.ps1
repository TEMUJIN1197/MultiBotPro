$ErrorActionPreference = 'Stop'
$backupDir = $PSScriptRoot
$root = Split-Path -Parent (Split-Path -Parent $backupDir)
$manifest = Join-Path $backupDir 'manifest_sha256.txt'
foreach ($line in (Get-Content -LiteralPath $manifest | Where-Object { $_ -match '\S' })) {
  $parts = $line -split '  ', 2
  $expected = $parts[0].Trim()
  $rel = $parts[1].Trim()
  Copy-Item -LiteralPath (Join-Path $backupDir $rel) -Destination (Join-Path $root $rel) -Force
  $actual = (Get-FileHash -LiteralPath (Join-Path $root $rel) -Algorithm SHA256).Hash
  if ($actual -ne $expected) { throw "Hash mismatch restoring $rel" }
  Write-Host "Restored & verified: $rel"
}
Write-Host "Revert complete." -ForegroundColor Green
