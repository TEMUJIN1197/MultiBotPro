$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Resolve-Path (Join-Path $here '..\..')
$files = @(
  'MultiBotPro.mq5',
  'MultiBotPro_Helpers.mqh',
  'MultiBotPro_GridZone_Positions.mqh',
  'MultiBotPro_GridZone_Analysis.mqh',
  'MultiBotPro_GridZone_Recovery.mqh',
  'MultiBotPro_SlaveRuntime.mqh',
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
Write-Host "Reverted pre_master_slave_target_stop_tightening_20261223 successfully."
