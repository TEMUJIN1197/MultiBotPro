$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Resolve-Path (Join-Path $here '..\..')
$files = @(
  'MultiBotPro.mq5',
  'MultiBotPro_GridZone_Analysis.mqh',
  'MultiBotPro_GridZone_Recovery.mqh',
  'MultiBotPro_TradeEntry.mqh',
  'MultiBotPro.ex5'
)
foreach ($f in $files) {
  $src = Join-Path $here $f
  $dst = Join-Path $root $f
  if (Test-Path $src) {
    Copy-Item -Force -Path $src -Destination $dst
    Write-Host "Restored $f"
  }
}
Write-Host "Reverted pre_worker_config_sync_riskmode_fix_20261225 successfully."
