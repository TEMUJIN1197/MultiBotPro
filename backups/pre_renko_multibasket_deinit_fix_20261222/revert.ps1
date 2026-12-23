$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Resolve-Path (Join-Path $here '..\..')
$files = @(
  'MultiBotPro.mq5',
  'MultiBotPro_MasterRuntime.mqh',
  'MultiBotPro_RenkoV3Engine.mqh',
  'MultiBotPro_ReferenceChartEngines.mqh',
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
Write-Host "Reverted pre_renko_multibasket_deinit_fix_20261222 successfully."
