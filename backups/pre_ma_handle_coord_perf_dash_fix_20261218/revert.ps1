$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$targets = @(
@{ File = 'MultiBotPro.mq5'; Hash = '5DE687FA26D2F1911CDECA0AC158F688A0EC016397181DBFFF68B4CB0D23167E' },
  @{ File = 'MultiBotPro_Indicators.mqh'; Hash = 'BC0A1E5E2EA072C67A0325EBF1BAA0B990989F4D972E7F04D7ED56BDF0A7862D' },
  @{ File = 'MultiBotPro_Helpers.mqh'; Hash = 'ED0DD34A1FA47F6AA90DB58218E9E82E6784F0E422FA0D25AC354A1CEDB5C492' },
  @{ File = 'MultiBotPro_TradeEntry.mqh'; Hash = 'A560A0C0E45BF753AC4BD4E486F87FE6A5EF0A599EAF9497771EC4E852409247' },
  @{ File = 'MultiBotPro_Dashboard.mqh'; Hash = 'C27CC55055741DBBB184CEB6B048B7AD4B21D2DF1EAF03A64260C9D746B05D0B' },
  @{ File = 'MultiBotPro_GridZone_Positions.mqh'; Hash = 'B75971BF08A8A7F0EA5758CE7AAA0740FBCF70F3FC285EA12EEEC8ACDCA9E014' }
)
foreach ($t in $targets) {
  $src = Join-Path $BackupDir $t.File
  $dst = Join-Path $Root $t.File
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $actual = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($actual -ne $t.Hash) { throw "Hash mismatch restoring $($t.File): expected $($t.Hash), got $actual" }
  Write-Host "Restored $($t.File) ($actual)"
}
