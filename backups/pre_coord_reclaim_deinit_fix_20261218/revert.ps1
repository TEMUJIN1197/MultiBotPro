$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$targets = @(
@{ File = 'MultiBotPro.mq5'; Hash = 'E4860FDD752C57A966E0909F19EF02508DF0A4AE16C2D8657A4314CEADB40956' },
  @{ File = 'SynaptixGovernor\SynaptixGovernor.cpp'; Hash = '0E4CFF006296818EF4482A5E1BE2EFC4AEC83227307FA876C7EB4B90E3B7A035' },
  @{ File = 'MultiBotPro_GridZone_Recovery.mqh'; Hash = 'F1C4C8BF8BA3CA07055C54588B72902A176D92502CD6ABFB67921C62D4B52BD3' },
  @{ File = 'MultiBotPro_GridZone_Analysis.mqh'; Hash = '7802A8C413F300E17F306A3B06C7EAE672EB8D62E7E1B9F20EB672EDAC1033F3' },
  @{ File = 'MultiBotPro_GridZone_Positions.mqh'; Hash = '1D83582CE9C4011E3136648DF23479928395AD886FDFE1DD0F3B34DD55B4CE56' },
  @{ File = 'MultiBotPro_Helpers.mqh'; Hash = '6CAE3D8680AB4F08DF364AE95D34D702E4F45BF417EA8BCB09237F89EA4BF034' }
)
foreach ($t in $targets) {
  $src = Join-Path $BackupDir $t.File
  $dst = Join-Path $Root $t.File
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $actual = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($actual -ne $t.Hash) { throw "Hash mismatch restoring $($t.File): expected $($t.Hash), got $actual" }
  Write-Host "Restored $($t.File) ($actual)"
}
