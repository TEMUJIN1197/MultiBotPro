$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$targets = @(
  @{ File = 'MultiBotPro.mq5'; Hash = 'FA1D25C3FD36384E39F61549CD649022AE1FDF3EECB67C001F2907587C90E5A4' },
  @{ File = 'MultiBotPro_Defines.mqh'; Hash = '87AF1CB944DD9AC89FE1609892E90A6FA06D56CDC6C9233204FDD386DE83CF02' },
  @{ File = 'MultiBotPro_Indicators.mqh'; Hash = 'A0B4CF762329A1D2E96351D9EB9B6CAA38C11507217E8024105BF4F9727902AF' },
  @{ File = 'MultiBotPro_GridZone_Analysis.mqh'; Hash = '6B078B4FA17844191129D631A240C6089308D3B5EDEFDE1D03C9B91793C09A89' },
  @{ File = 'MultiBotPro_GridZone_Recovery.mqh'; Hash = 'E9120AD66E9E7F0C1993B837C231376FEEACB565DE24E501BA1CAEED4193B1EB' },
  @{ File = 'MultiBotPro_GridZone_Positions.mqh'; Hash = '2D12B830727A29F8CD2169D023318EE4F994AF0595984DC79D9F2BEFF4066012' },
  @{ File = 'MultiBotPro_TradeEntry.mqh'; Hash = '04A406A706DDCD5DDFBE7A62F9E82AAC8ECD290EDBF90E1547EC97FDAA894138' },
  @{ File = 'MultiBotPro_Risk.mqh'; Hash = 'FB35E0AC676411CA98EEA99DA47A43759E2A1567862219F3B4DBE093F71CE7F1' }
)
foreach ($t in $targets) {
  $src = Join-Path $BackupDir $t.File
  $dst = Join-Path $Root $t.File
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $actual = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($actual -ne $t.Hash) { throw "Hash mismatch restoring $($t.File): expected $($t.Hash), got $actual" }
  Write-Host "Restored $($t.File) ($actual)"
}
