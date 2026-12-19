$ErrorActionPreference = 'Stop'
$backupDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $backupDir '..\..')).Path
$manifestPath = Join-Path $backupDir 'manifest_sha256.txt'
$lines = Get-Content -Path $manifestPath | Where-Object { $_.Trim() -ne '' }
foreach ($line in $lines) {
  $parts = $line -split '\s+', 2
  $expectedHash = $parts[0].Trim()
  $relPath = $parts[1].Trim()
  $src = Join-Path $backupDir $relPath
  $dst = Join-Path $repoRoot $relPath
  Copy-Item -Path $src -Destination $dst -Force
  $actualHash = (Get-FileHash -Algorithm SHA256 -Path $dst).Hash
  if ($actualHash -ne $expectedHash) {
    throw "Hash mismatch after restoring $relPath (expected $expectedHash, got $actualHash)"
  }
  Write-Output "Restored: $relPath ($actualHash)"
}
Write-Output "Revert complete."
