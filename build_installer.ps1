param(
    [string]$WorkerDllPath,
    [switch]$SkipPythonBuild
)

$ErrorActionPreference = "Stop"

$ProjectRoot = $PSScriptRoot
$Mql5Root = (Resolve-Path (Join-Path $ProjectRoot "..\..")).Path
$StageRoot = Join-Path $ProjectRoot "PackageStage"
$StageExpertsRoot = Join-Path $StageRoot "E"
$StageLibrariesRoot = Join-Path $StageRoot "L"
$StagePresetsRoot = Join-Path $StageRoot "P"
$StageTemplatesRoot = Join-Path $StageRoot "T"
$OutputRoot = Join-Path $ProjectRoot "Output"
if (-not $WorkerDllPath) {
    $WorkerDllPath = Join-Path $ProjectRoot "accel.dll"
} else {
    $WorkerDllPath = (Resolve-Path -LiteralPath $WorkerDllPath).Path
}
$InnoCompilerCandidates = @(
    "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
    "C:\Program Files\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    "C:\ProgramData\chocolatey\bin\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Antigravity\resources\app\node_modules\innosetup\bin\ISCC.exe"
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $InnoCompilerCandidates) {
    $cmdOnPath = (Get-Command ISCC.exe -ErrorAction SilentlyContinue)
    if ($cmdOnPath) { $InnoCompilerCandidates = $cmdOnPath.Source }
}
$InnoCompiler = $InnoCompilerCandidates
function Copy-RequiredFile {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$DestinationDirectory
    )

    if (-not (Test-Path $Source)) {
        throw "Missing required file: $Source"
    }

    if (-not (Test-Path $DestinationDirectory)) {
        New-Item -ItemType Directory -Path $DestinationDirectory | Out-Null
    }

    Copy-Item -LiteralPath $Source -Destination $DestinationDirectory -Force
}

function Copy-OptionalFile {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$DestinationDirectory
    )

    if (-not (Test-Path $Source)) { return }

    if (-not (Test-Path $DestinationDirectory)) {
        New-Item -ItemType Directory -Path $DestinationDirectory | Out-Null
    }

    Copy-Item -LiteralPath $Source -Destination $DestinationDirectory -Force
}

if ($SkipPythonBuild) {
    Write-Host ">>> Reusing prebuilt Python executables from PythonApp\" -ForegroundColor Yellow
    $dist = Join-Path $ProjectRoot "PythonApp"
    foreach ($name in "ShadowMaster","init_database") {
        $exe = Join-Path $dist "$name.exe"
        if (-not (Test-Path -LiteralPath $exe)) {
            throw "Missing prebuilt executable: $exe (run without -SkipPythonBuild to rebuild)"
        }
    }
} else {
    $python = (Get-Command python.exe -ErrorAction Stop).Source
    $dependencyDir = Join-Path $ProjectRoot "build\release-deps"
    if (Test-Path -LiteralPath $dependencyDir) {
        $env:PYTHONPATH = "$dependencyDir;$env:PYTHONPATH"
    }
    $env:NLTK_DATA = Join-Path $ProjectRoot "build\nltk_data"
    & $python -c "import PyInstaller, MetaTrader5, numpy, pandas, nltk"
    if ($LASTEXITCODE -ne 0) { throw "Install the build dependencies with python -m pip install -r PythonApp/requirements-build.txt." }
    $lexicon = Join-Path $env:NLTK_DATA "sentiment\vader_lexicon.zip"
    if (-not (Test-Path -LiteralPath $lexicon)) {
        & $python -c "import nltk,os; nltk.download('vader_lexicon', download_dir=os.environ['NLTK_DATA'], raise_on_error=True)"
        if ($LASTEXITCODE -ne 0) { throw "Could not prepare the VADER lexicon." }
    }
    $dist = Join-Path $ProjectRoot "build\python-dist"
    $work = Join-Path $ProjectRoot "build\pyinstaller"
    $spec = Join-Path $ProjectRoot "build\spec"
    foreach ($name in "ShadowMaster","init_database") {
        $source = Join-Path $ProjectRoot "PythonApp\$name.py"
        $extra = @()
        if ($name -eq "ShadowMaster") {
            # ShadowMaster is headless and does not use pandas Styler. Exclude
            # optional GUI/Styler modules so PyInstaller does not bundle a broken
            # Tcl/Tk install or warn about the unused optional jinja2 dependency.
            $extra = @(
                "--add-data", "${lexicon};nltk_data/sentiment",
                "--exclude-module", "scipy",
                "--exclude-module", "matplotlib",
                "--exclude-module", "sklearn",
                "--exclude-module", "tkinter",
                "--exclude-module", "pandas.io.formats.style"
            )
        }
        & $python -m PyInstaller @extra --clean --noconfirm --onefile --console --name $name --distpath $dist --workpath $work --specpath $spec $source
        if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed for $name." }
    }
    & (Join-Path $dist "ShadowMaster.exe") --check-runtime
    if ($LASTEXITCODE -ne 0) { throw "Frozen ShadowMaster runtime check failed." }
}
if (Test-Path -LiteralPath $StageRoot) {
    $resolved = (Resolve-Path -LiteralPath $StageRoot).Path
    if ($resolved -ne (Join-Path $PSScriptRoot "PackageStage") -or ((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unexpected staging directory: $resolved"
    }
    try {
        Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction Stop
    } catch {
        # A running terminal may still have a bundled executable loaded from
        # PackageStage. Preserve that live directory and build into an isolated
        # staging folder instead of stopping the user's bot process.
        $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
        $StageRoot = Join-Path $ProjectRoot "PackageStage_SynaptixPrime_$stamp"
        $StageExpertsRoot = Join-Path $StageRoot "E"
        $StageLibrariesRoot = Join-Path $StageRoot "L"
        $StagePresetsRoot = Join-Path $StageRoot "P"
        $StageTemplatesRoot = Join-Path $StageRoot "T"
        Write-Warning "PackageStage is locked; using isolated staging directory: $StageRoot"
    }
}
New-Item -ItemType Directory -Path $StageExpertsRoot | Out-Null
New-Item -ItemType Directory -Path $StageLibrariesRoot | Out-Null
New-Item -ItemType Directory -Path $StagePresetsRoot | Out-Null
New-Item -ItemType Directory -Path $StageTemplatesRoot | Out-Null
if (-not (Test-Path $OutputRoot)) {
    New-Item -ItemType Directory -Path $OutputRoot | Out-Null
}

Write-Host ">>> Staging expert payload" -ForegroundColor Yellow
$expert = Get-Item -LiteralPath (Join-Path $ProjectRoot "MultiBotPro.ex5"), (Join-Path $ProjectRoot "build\rc-compile\MultiBotPro.ex5") -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
if (-not $expert) { throw "Compile MultiBotPro.mq5 before packaging." }
$newerSources = Get-ChildItem -LiteralPath $ProjectRoot -File | Where-Object {
    $_.Name -match '^MultiBotPro.*\.mq[h5]$' -and $_.LastWriteTimeUtc -gt $expert.LastWriteTimeUtc
}
if ($newerSources) { throw "EA build is stale. Recompile MultiBotPro.mq5 before packaging." }
Write-Host "Staging compiled EA from $($expert.FullName)"
Copy-RequiredFile -Source $expert.FullName -DestinationDirectory $StageExpertsRoot
Move-Item -LiteralPath (Join-Path $StageExpertsRoot "MultiBotPro.ex5") -Destination (Join-Path $StageExpertsRoot "SynaptixPrime.ex5") -Force
Copy-RequiredFile -Source (Join-Path $ProjectRoot "romeo.bmp") -DestinationDirectory $StageExpertsRoot
Copy-RequiredFile -Source (Join-Path $ProjectRoot "romeo_panel.bmp") -DestinationDirectory $StageExpertsRoot
Copy-RequiredFile -Source (Join-Path $ProjectRoot "romeo.ico") -DestinationDirectory $StageExpertsRoot
Copy-RequiredFile -Source (Join-Path $ProjectRoot "runtime_v3.json") -DestinationDirectory $StageExpertsRoot
if (-not (Test-Path -LiteralPath $WorkerDllPath)) {
    throw "Worker DLL not found: $WorkerDllPath"
}
Copy-Item -LiteralPath $WorkerDllPath -Destination (Join-Path $StageLibrariesRoot "accel.dll") -Force
$GovernorDllPath = Join-Path $ProjectRoot "SynaptixGovernor.dll"
Copy-RequiredFile -Source $GovernorDllPath -DestinationDirectory $StageLibrariesRoot
$stagedPythonRoot = Join-Path $StageExpertsRoot "PythonApp"
foreach ($name in "ShadowMaster","init_database") {
    Copy-RequiredFile -Source (Join-Path $dist "$name.exe") -DestinationDirectory $stagedPythonRoot
}
& (Join-Path $dist "init_database.exe") $StageExpertsRoot
if ($LASTEXITCODE -ne 0) { throw "Could not generate the clean runtime database." }

$presetPath = Join-Path $Mql5Root "Presets\multibot.set"
$templatePath = Join-Path $Mql5Root "Profiles\Templates\multibot.set"
$fallbackPresetPath = Join-Path $ProjectRoot "S\P\multibot.set"
$fallbackTemplatePath = Join-Path $ProjectRoot "S\T\multibot.set"
if (-not (Test-Path $presetPath) -and (Test-Path $fallbackPresetPath)) {
    $presetPath = $fallbackPresetPath
}
if (-not (Test-Path $templatePath) -and (Test-Path $fallbackTemplatePath)) {
    $templatePath = $fallbackTemplatePath
}
Copy-OptionalFile -Source $presetPath -DestinationDirectory $StagePresetsRoot
Copy-OptionalFile -Source $templatePath -DestinationDirectory $StageTemplatesRoot

if (-not (Test-Path $presetPath)) {
    Write-Warning "Preset not found at $presetPath. Installer will still build without it."
}

if (-not (Test-Path $templatePath)) {
    Write-Warning "Template preset not found at $templatePath. Installer will still build without it."
}

if (-not $InnoCompiler -or -not (Test-Path -LiteralPath $InnoCompiler)) {
    throw "Inno Setup Compiler (ISCC.exe) not found at $InnoCompiler"
}

Write-Host ">>> Compiling installer" -ForegroundColor Green
& $InnoCompiler "/DStageRoot=$StageRoot" (Join-Path $ProjectRoot "MultiBotPro_ClientInstaller.iss")
if ($LASTEXITCODE -ne 0) {
    throw "Installer compilation failed with exit code $LASTEXITCODE."
}

Write-Host ">>> Installer build complete" -ForegroundColor Cyan
