$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$targets = @(@{ File = 'MultiBotPro.mq5'; Hash = '397BADB764802A39BE1C0B3752359F177E4DD1EBBAADAF8DD10F089018DF7756' })
foreach ($t in $targets) {
  $src = Join-Path $BackupDir $t.File
  $dst = Join-Path $Root $t.File
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $actual = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($actual -ne $t.Hash) { throw "Hash mismatch restoring $($t.File): expected $($t.Hash), got $actual" }
  Write-Host "Restored $($t.File) ($actual)"
}
