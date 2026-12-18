$ErrorActionPreference = "Stop"
$BackupDir = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $BackupDir "..\..")).Path
$targets = @(
  @{ File = 'SynaptixGovernor\SynaptixGovernor.cpp'; Hash = 'B5A0CA79E24F9DFDB6E00D64E00E960A29EEED2C3C1609B74DE40E858BCE87B0' },
  @{ File = 'MultiBotPro_Defines.mqh'; Hash = '17A9BC29B14D2F658E10D2A1804E4B3D77D2956E2180FA16348FECAE85F7C64A' },
  @{ File = 'MultiBotPro_Scheduler.mqh'; Hash = 'D9203E62A4470AEE8BDF6106DABE2FBAE77C041726C8AD3907970336DCCE979E' },
  @{ File = 'MultiBotPro.mq5'; Hash = 'E83AE76F306D2433108254E18F1C0BC684EE92E04F37CA035BB1D2FBB1989022' },
  @{ File = 'MultiBotPro_Helpers.mqh'; Hash = '59225FFD89C35B0B4A12BD6765DD06A26D0A44DFAC598589107E3D7291E64DA1' },
  @{ File = 'MultiBotPro_Coordinator.mqh'; Hash = 'FBEEA0605B9F624E106930AF18B7F51585E320175BD3F1A626A361B506C8AA86' },
  @{ File = 'MultiBotPro_Dashboard.mqh'; Hash = 'BCFDD24B2953042EA04B2E858308B6262B04C27D17381D42BB71912D5B93FBFB' },
  @{ File = 'MultiBotPro_SlaveRuntime.mqh'; Hash = '81C214AFB14F68209410394F2D1163BC31251B48B6B35C54C0BF21E6F8BAE583' }
)
foreach ($t in $targets) {
  $src = Join-Path $BackupDir $t.File
  $dst = Join-Path $Root $t.File
  Copy-Item -LiteralPath $src -Destination $dst -Force
  $actual = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
  if ($actual -ne $t.Hash) { throw "Hash mismatch restoring $($t.File): expected $($t.Hash), got $actual" }
  Write-Host "Restored $($t.File) ($actual)"
}
