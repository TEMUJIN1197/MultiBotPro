$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Resolve-Path (Join-Path $here '..\..')
$hashes = Get-Content -Raw -Path (Join-Path $here 'hashes.json') | ConvertFrom-Json
foreach ($prop in $hashes.PSObject.Properties) {
  $f = $prop.Name
  $expected = $prop.Value
  $src = Join-Path $here $f
  $dst = Join-Path $root $f
  if (-not (Test-Path $src)) {
    throw "Missing backup file: $src"
  }
  $actual = (Get-FileHash -Algorithm SHA256 -Path $src).Hash
  if ($actual -ne $expected) {
    throw "Backup hash mismatch for $f (expected $expected, got $actual)"
  }
  Copy-Item -Force -Path $src -Destination $dst
  Write-Host "Restored $f (SHA256 verified)"
}
Write-Host "Reverted pre_renko_holiday_stall_fix_20261228 successfully."
