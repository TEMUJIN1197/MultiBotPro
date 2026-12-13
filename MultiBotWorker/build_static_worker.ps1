$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$compilerCandidates = @(
    "C:\ProgramData\mingw64\mingw64\bin\g++.exe",
    (Join-Path $root ".tools\LLVM-MinGW\bin\clang-22.exe"),
    "C:\Program Files\LLVM-MinGW\bin\g++.exe"
)
$compiler = $compilerCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $compiler) {
    $compilerCommand = Get-Command g++.exe -ErrorAction SilentlyContinue
    if ($compilerCommand) { $compiler = $compilerCommand.Source }
}
if (-not $compiler) { throw "No MinGW/LLVM-MinGW compiler found. Install MinGW or LLVM-MinGW first." }

$objdump = Join-Path (Split-Path -Parent $compiler) "objdump.exe"
if (-not (Test-Path -LiteralPath $objdump)) {
    $objdump = "C:\ProgramData\mingw64\mingw64\bin\objdump.exe"
}
if (-not (Test-Path -LiteralPath $objdump)) {
    $objdumpCommand = Get-Command objdump.exe -ErrorAction SilentlyContinue
    if ($objdumpCommand) { $objdump = $objdumpCommand.Source }
}
if (-not (Test-Path -LiteralPath $objdump)) { throw "objdump.exe is required to validate the built DLL." }

$stageDir = Join-Path $root "build\mingw"
New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
$stagedDll = Join-Path $stageDir "accel.dll"
$outDll = Join-Path $root "accel.dll"
$sources = @((Join-Path $PSScriptRoot "dllmain.cpp"), (Join-Path $PSScriptRoot "MultiBotWorker.cpp"))

if ((Split-Path -Leaf $compiler) -like "clang*") {
    & $compiler -target x86_64-w64-mingw32 -rtlib=compiler-rt -unwindlib=libunwind `
        -stdlib=libc++ -fuse-ld=lld -std=gnu++17 -O2 -shared -static `
        -DMULTIBOTWORKER_EXPORTS -o $stagedDll @sources -lc++ -lc++abi -lunwind
} else {
    & $compiler -std=c++17 -O2 -DNDEBUG -shared -static -static-libgcc -static-libstdc++ `
        -DMULTIBOTWORKER_EXPORTS -o $stagedDll @sources
}
if ($LASTEXITCODE -ne 0) { throw "Worker DLL build failed with exit code $LASTEXITCODE" }

$peInfo = & $objdump -p $stagedDll | Out-String
foreach ($requiredExport in @("MBP_StartShadowMasterW", "MBP_RenkoV3Create", "MBP_RenkoV3Submit", "MBP_RenkoV3Poll", "MBP_RenkoV3Drain", "MBP_RenkoV3Snapshot", "MBP_RenkoV3Destroy")) {
    if ($peInfo -notmatch [regex]::Escape($requiredExport)) {
        throw "Built DLL is missing required export: $requiredExport"
    }
}
if ($peInfo -match "DLL Name: (libwinpthread|libgcc_s|libstdc\+\+)" ) {
    throw "Built DLL still depends on a MinGW runtime DLL. Refusing to replace accel.dll."
}

Copy-Item -LiteralPath $stagedDll -Destination $outDll -Force
Write-Host "Built and validated static worker DLL: $outDll" -ForegroundColor Green
Write-Host "Compiler: $compiler"

