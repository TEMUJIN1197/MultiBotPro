$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$targets = @(
  @{ File = 'MultiBotPro.mq5'; Hash = 'A4F434596C2BF2C8B87B8350C308DFB15755C2183C284F88EF3693F90B22B768' },
  @{ File = 'MultiBotPro_Defines.mqh'; Hash = 'CF38189233EB3C925D1574B0BF9082CB51727CB3441FAC4DFAD16179C93A0AE3' },
  @{ File = 'MultiBotPro_Coordinator.mqh'; Hash = '71B9DCCB50D50DC09345A76C980C507B6C16CB0A2C6937BDB2BBEA1D5B5B8CF3' },
  @{ File = 'MultiBotPro_MasterRuntime.mqh'; Hash = 'C714D34B5168F86116B8007B0713EDC41FE1CE0F7F97D03A8ADB7798F7769F6F' },
  @{ File = 'MultiBotPro_Dashboard.mqh'; Hash = '5807761ECCBE72D1225C586FADCE019170126AD4D8698CF16FC2B26719116471' },
  @{ File = 'PythonApp\ShadowMaster.py'; Hash = 'EA657AFA2A7E9B056A4B440C2E0B11606BBE893552819DDEA68B26D3C1F32ED5' },
  @{ File = 'build_installer.ps1'; Hash = 'C7BB7AA15A767F5C3828C6E5F50574B124B88888FDF8FBEEAAE6F8F29C34C0B4' }
)
foreach ($t in $targets) {
  $src = Join-Path $BackupDir $t.File
  $dst = Join-Path $Root $t.File
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $actual = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($actual -ne $t.Hash) { throw "Hash mismatch restoring $($t.File): expected $($t.Hash), got $actual" }
  Write-Host "Restored $($t.File) ($actual)"
}
Write-Host "Note: New files MultiBotPro_Scheduler.mqh and SynaptixGovernor\ were added by Batch 11 and can be removed manually if desired."
