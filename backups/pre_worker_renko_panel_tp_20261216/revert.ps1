$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = Split-Path -Parent (Split-Path -Parent $scriptDir)

$restoreMap = @(
  @{ Src = 'MultiBotPro.mq5'; Dst = 'MultiBotPro.mq5' },
  @{ Src = 'MultiBotPro_Defines.mqh'; Dst = 'MultiBotPro_Defines.mqh' },
  @{ Src = 'MultiBotPro_Dashboard.mqh'; Dst = 'MultiBotPro_Dashboard.mqh' },
  @{ Src = 'MultiBotPro_Coordinator.mqh'; Dst = 'MultiBotPro_Coordinator.mqh' },
  @{ Src = 'MultiBotPro_MasterRuntime.mqh'; Dst = 'MultiBotPro_MasterRuntime.mqh' },
  @{ Src = 'MultiBotPro_ChartFactory.mqh'; Dst = 'MultiBotPro_ChartFactory.mqh' },
  @{ Src = 'MultiBotPro_RenkoV3Engine.mqh'; Dst = 'MultiBotPro_RenkoV3Engine.mqh' },
  @{ Src = 'MultiBotPro_RenkoV3Feed.mqh'; Dst = 'MultiBotPro_RenkoV3Feed.mqh' },
  @{ Src = 'MultiBotPro_RenkoV3Reader.mqh'; Dst = 'MultiBotPro_RenkoV3Reader.mqh' },
  @{ Src = 'MultiBotPro_Indicators.mqh'; Dst = 'MultiBotPro_Indicators.mqh' },
  @{ Src = 'MultiBotPro_VisualOverlay.mqh'; Dst = 'MultiBotPro_VisualOverlay.mqh' },
  @{ Src = 'MultiBotPro_GridZone_Analysis.mqh'; Dst = 'MultiBotPro_GridZone_Analysis.mqh' },
  @{ Src = 'MultiBotPro_GridZone_Recovery.mqh'; Dst = 'MultiBotPro_GridZone_Recovery.mqh' },
  @{ Src = 'MultiBotPro.ex5'; Dst = 'MultiBotPro.ex5' },
  @{ Src = 'Synaptix_Prime_Setup.exe'; Dst = 'Output\Synaptix_Prime_Setup.exe' },
  @{ Src = 'build_manifest.json'; Dst = 'Output\build_manifest.json' }
)

New-Item -ItemType Directory -Force -Path (Join-Path $repoRoot 'Output') | Out-Null

foreach ($item in $restoreMap) {
  $srcPath = Join-Path $scriptDir $item.Src
  $dstPath = Join-Path $repoRoot $item.Dst
  if (-not (Test-Path -LiteralPath $srcPath)) {
    throw "Missing backup file: $srcPath"
  }
  Copy-Item -LiteralPath $srcPath -Destination $dstPath -Force
  $srcHash = (Get-FileHash -LiteralPath $srcPath -Algorithm SHA256).Hash
  $dstHash = (Get-FileHash -LiteralPath $dstPath -Algorithm SHA256).Hash
  if ($srcHash -ne $dstHash) {
    throw "SHA256 mismatch restoring $($item.Dst): expected $srcHash, got $dstHash"
  }
  Write-Host "[OK] Restored $($item.Dst) ($dstHash)"
}

$stageEx5 = Join-Path $repoRoot 'PackageStage\E\SynaptixPrime.ex5'
if (Test-Path -LiteralPath (Split-Path -Parent $stageEx5)) {
  Copy-Item -LiteralPath (Join-Path $scriptDir 'MultiBotPro.ex5') -Destination $stageEx5 -Force
  Write-Host "[OK] Synced PackageStage\E\SynaptixPrime.ex5"
}

Write-Host "Revert complete."