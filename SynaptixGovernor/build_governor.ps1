$ErrorActionPreference = "Stop"

$Here = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $Here "..")).Path
$MqlLibraries = (Resolve-Path (Join-Path $Root "..\..\Libraries")).Path

$Src = Join-Path $Here "SynaptixGovernor.cpp"
$OutDll = Join-Path $Here "SynaptixGovernor.dll"
$RootDll = Join-Path $Root "SynaptixGovernor.dll"
$LibDll = Join-Path $MqlLibraries "SynaptixGovernor.dll"

$gpp = (Get-Command g++.exe -ErrorAction Stop).Source
$objdump = (Get-Command objdump.exe -ErrorAction SilentlyContinue)

Write-Host "[Governor] Building SynaptixGovernor.dll with $gpp..."
& $gpp -O2 -std=c++17 -shared -static -static-libgcc -static-libstdc++ -o $OutDll $Src -lpsapi -lkernel32 "-Wl,--kill-at"
if ($LASTEXITCODE -ne 0) { throw "g++ build failed with exit code $LASTEXITCODE" }

if ($objdump) {
    $deps = & $objdump.Source -p $OutDll | Select-String "DLL Name:" | ForEach-Object { $_.ToString().Trim() }
    Write-Host "[Governor] Imported DLLs:"
    $deps | ForEach-Object { Write-Host "  $_" }
    $badDeps = $deps | Where-Object { $_ -match "libstdc\+\+|libgcc|winpthread" }
    if ($badDeps) { throw "Unexpected non-static runtime DLL dependency: $badDeps" }
}

Copy-Item -LiteralPath $OutDll -Destination $RootDll -Force
try {
    Copy-Item -LiteralPath $OutDll -Destination $LibDll -Force -ErrorAction Stop
} catch [System.IO.IOException] {
    Write-Warning "[Governor] Skipped copying to $LibDll because it is locked by a running process (likely MT5). Root SynaptixGovernor.dll is updated for installer staging."
}

$hOut = (Get-FileHash -LiteralPath $OutDll -Algorithm SHA256).Hash
$h = (Get-FileHash -LiteralPath $RootDll -Algorithm SHA256).Hash
if ($hOut -ne $h) { throw "SHA256 mismatch between $OutDll and $RootDll" }
Write-Host "[Governor] Built and deployed SynaptixGovernor.dll ($((Get-Item $RootDll).Length) bytes, SHA256=$h)"
