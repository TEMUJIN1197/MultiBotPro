$ErrorActionPreference = "Stop"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$files = @(
  "MultiBotPro.mq5",
  "MultiBotPro_Coordinator.mqh",
  "MultiBotPro_Defines.mqh",
  "MultiBotPro_GridZone_Analysis.mqh",
  "MultiBotPro_GridZone_Positions.mqh",
  "MultiBotPro_GridZone_Recovery.mqh",
  "MultiBotPro_Helpers.mqh",
  "MultiBotPro_Indicators.mqh",
  "MultiBotPro_MasterRuntime.mqh",
  "MultiBotPro_RiskEngine.mqh",
  "MultiBotPro_Scheduler.mqh",
  "MultiBotPro_SlaveRuntime.mqh",
  "MultiBotPro_ChartFactory.mqh",
  "MultiBotPro_RenkoV3Engine.mqh",
  "MultiBotPro_RenkoV3Feed.mqh",
  "MultiBotPro_RenkoV3Publisher.mqh",
  "MultiBotPro_RenkoV3Reader.mqh",
  "MultiBotPro_RenkoV3Sizing.mqh",
  "hedgeBridge.mqh",
  "MultiBotPro_HedgeBridge.mqh"
)
foreach ($f in $files) {
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination (Join-Path $Root $f) -Force
  Write-Host "Restored $f"
}
Write-Host "Revert complete." -ForegroundColor Green
