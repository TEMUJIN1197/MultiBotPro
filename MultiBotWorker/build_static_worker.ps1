$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$compilerCandidates = @(
    (Join-Path $root ".tools\LLVM-MinGW\bin\x86_64-w64-mingw32-clang++.exe"),
    (Join-Path $root ".tools\LLVM-MinGW\bin\clang++.exe"),
    (Join-Path $root ".tools\mingw64\bin\g++.exe"),
    "C:\ProgramData\mingw64\mingw64\bin\g++.exe",
    "C:\Program Files\LLVM-MinGW\bin\clang++.exe",
    "C:\Program Files\LLVM-MinGW\bin\g++.exe"
)
$compiler = $compilerCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $compiler) {
    $compiler = Get-ChildItem -LiteralPath (Join-Path $root ".tools\LLVM-MinGW\bin") -Filter "clang-*.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch "format|tidy|scan|check|cl|cpp|d|offload|nvlink|repl|sycl|linker" } |
        Select-Object -First 1 -ExpandProperty FullName
}
if (-not $compiler) {
    $compilerCommand = Get-Command g++.exe -ErrorAction SilentlyContinue
    if ($compilerCommand) { $compiler = $compilerCommand.Source }
}
if (-not $compiler) { throw "No MinGW/LLVM-MinGW compiler found. Install MinGW or LLVM-MinGW first." }

$compilerBin = Split-Path -Parent $compiler
$objdumpCandidates = @(
    (Join-Path $compilerBin "llvm-objdump.exe"),
    (Join-Path $compilerBin "objdump.exe"),
    "C:\ProgramData\mingw64\mingw64\bin\objdump.exe"
)
$objdump = $objdumpCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $objdump) {
    $objdumpCommand = Get-Command objdump.exe -ErrorAction SilentlyContinue
    if ($objdumpCommand) { $objdump = $objdumpCommand.Source }
}
if (-not $objdump) { throw "objdump.exe or llvm-objdump.exe is required to validate the built DLL." }

$stageDir = Join-Path $root "build\mingw"
New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
$stagedDll = Join-Path $stageDir "accel.dll"
$outDll = Join-Path $root "accel.dll"
$sources = @((Join-Path $PSScriptRoot "dllmain.cpp"), (Join-Path $PSScriptRoot "MultiBotWorker.cpp"))

$compilerLeaf = Split-Path -Leaf $compiler
if ($compilerLeaf -like "*clang*") {
    & $compiler -target x86_64-w64-mingw32 -rtlib=compiler-rt -unwindlib=libunwind `
        -stdlib=libc++ -fuse-ld=lld -std=gnu++17 -O2 -DNDEBUG -shared -static `
        -DMULTIBOTWORKER_EXPORTS -o $stagedDll @sources -lc++ -lc++abi -lunwind
} else {
    & $compiler -std=c++17 -O2 -DNDEBUG -shared -static -static-libgcc -static-libstdc++ `
        -DMULTIBOTWORKER_EXPORTS -o $stagedDll @sources
}
if ($LASTEXITCODE -ne 0) { throw "Worker DLL build failed with exit code $LASTEXITCODE" }

$peInfo = & $objdump -p $stagedDll | Out-String
$requiredExports = @(
    "TestConnection",
    "CalculateGridMath",
    "MBP_BoxBuildPayloadW",
    "MBP_EnsureWorkersW",
    "MBP_FileExistsW",
    "MBP_IsWorkerProcessRunningW",
    "MBP_QueryWorkerStatusW",
    "MBP_StopWorkersW",
    "MBP_StartShadowMasterW",
    "MBP_ShadowLaunchStatus",
    "MBP_StopProcessByImagePathW",
    "MBP_RenkoV3Create",
    "MBP_RenkoV3Submit",
    "MBP_RenkoV3Poll",
    "MBP_RenkoV3Drain",
    "MBP_RenkoV3Snapshot",
    "MBP_RenkoV3Destroy",
    "MBP_CustomTimeCreate",
    "MBP_CustomTimeSubmit",
    "MBP_CustomTimePoll",
    "MBP_CustomTimeDrain",
    "MBP_CustomTimeSnapshot",
    "MBP_CustomTimeDestroy",
    "MBP_HeikenAshiCreate",
    "MBP_HeikenAshiSubmit",
    "MBP_HeikenAshiSubmitBars",
    "MBP_HeikenAshiPoll",
    "MBP_HeikenAshiDrain",
    "MBP_HeikenAshiSnapshot",
    "MBP_HeikenAshiDestroy"
)
foreach ($requiredExport in $requiredExports) {
    if ($peInfo -notmatch ("\b" + [regex]::Escape($requiredExport) + "\b")) {
        throw "Built DLL is missing required export: $requiredExport"
    }
}
if ($peInfo -match "(?i)DLL Name:\s*(libwinpthread|libgcc_s|libstdc\+\+|libc\+\+|libunwind)") {
    throw "Built DLL still depends on a MinGW/LLVM runtime DLL. Refusing to replace accel.dll."
}

Copy-Item -LiteralPath $stagedDll -Destination $outDll -Force
Write-Host "Built and validated static worker DLL: $outDll" -ForegroundColor Green
Write-Host "Compiler: $compiler"

