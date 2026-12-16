param([switch]$RetryCompile)

$ErrorActionPreference = "Continue"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Push-Location $Root

try {
    $errors = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]

    function Test-RequiredFile {
        param([string]$Path)
        if (-not (Test-Path -LiteralPath $Path)) {
            $errors.Add("Missing required file: $Path")
        }
    }

    Write-Host "== MultiBotPro repository check =="
    Write-Host "Root: $Root"

    $required = @(
        "MultiBotPro.mq5",
        "hedgeBridge.mqh",
        "MultiBotPro_HedgeBridge.mqh",
        "PythonApp\ShadowMaster.py",
        "PythonApp\init_database.py",
        "MultiBotWorker\MultiBotWorker.cpp",
        "extras\schema_clean.sql"
    )
    foreach ($file in $required) { Test-RequiredFile $file }

    $tools = [ordered]@{
        MetaEditor = @(
            "C:\Program Files\MetaTrader 5\metaeditor64.exe",
            "C:\Program Files (x86)\MetaTrader 5\metaeditor64.exe"
        )
        InnoSetup = @(
            "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
            "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
            "$env:LOCALAPPDATA\Programs\Antigravity\resources\app\node_modules\innosetup\bin\ISCC.exe"
        )
    }

    foreach ($tool in $tools.GetEnumerator()) {
        $found = $tool.Value | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($found) {
            Write-Host ("Tool {0}: {1}" -f $tool.Key, $found)
        } else {
            $warnings.Add("Tool not found: $($tool.Key)")
        }
    }

    # Build outputs, compiler logs, and the embedded Python runtime are expected
    # in a working MT5 build tree. Report their presence for context, but do not
    # classify them as source or compile warnings.
    $expectedOutputPaths = @("Output", "PackageStage", "build", "PythonApp\WinPython") |
        Where-Object { Test-Path -LiteralPath $_ }
    if ($expectedOutputPaths) {
        Write-Host ("Expected build/runtime paths present: {0}" -f ($expectedOutputPaths -join ", "))
    }

    $compileLogCandidates = @()
    $currentCompileLog = Join-Path $Root "build\logs\compile_current.log"
    if (Test-Path -LiteralPath $currentCompileLog) {
        $compileLogCandidates += Get-Item -LiteralPath $currentCompileLog
    }
    $compileLogCandidates += Get-ChildItem -Path . -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "*compile*.log" -or $_.Name -eq "MultiBotPro.log" -or $_.Name -like "compile*.txt" } |
        Sort-Object LastWriteTime -Descending

    $latestCompileLog = $compileLogCandidates | Select-Object -First 1
    if ($latestCompileLog) {
        Write-Host "Latest compile/runtime log candidate: $($latestCompileLog.FullName)"
        $logText = Get-Content -LiteralPath $latestCompileLog.FullName -Raw -ErrorAction SilentlyContinue
        if ($logText -match "Result:\s*(\d+)\s+errors?,\s*(\d+)\s+warnings?") {
            Write-Host "Log result: $($Matches[1]) errors, $($Matches[2]) warnings"
            if ([int]$Matches[1] -gt 0) {
                $message = "Latest log reports compile errors: $($latestCompileLog.Name)"
                if ($RetryCompile) { $warnings.Add($message) } else { $errors.Add($message) }
            }
        } else {
            $message = "Latest compile log has no Result line yet: $($latestCompileLog.FullName)"
            if ($RetryCompile) { $warnings.Add($message) } else { $errors.Add($message) }
        }
    } else {
        if ($RetryCompile) { $warnings.Add("No compile log found.") } else { $errors.Add("No compile log found.") }
    }

    if ((Test-Path "hedgeBridge.mqh") -and (Test-Path "MultiBotPro_HedgeBridge.mqh")) {
        $activeHash = (Get-FileHash "hedgeBridge.mqh" -Algorithm SHA256).Hash
        $compatHash = (Get-FileHash "MultiBotPro_HedgeBridge.mqh" -Algorithm SHA256).Hash
        if ($activeHash -ne $compatHash) {
            $warnings.Add("Active and compatibility bridge includes differ.")
        } else {
            Write-Host "Bridge includes are synchronized."
        }
    }

    if ((Test-Path "sqlite_schema.sql") -and (Test-Path "extras\schema_clean.sql")) {
        $rootSchema = Get-Content "sqlite_schema.sql" -Raw
        $v3Schema = Get-Content "extras\schema_clean.sql" -Raw
        if ($rootSchema -notmatch "CREATE TABLE IF NOT EXISTS signals" -or
            $rootSchema -match "signal_queue") {
            $warnings.Add("Root sqlite_schema.sql appears legacy; runtime v3 schema is extras/schema_clean.sql and hedgeBridge.mqh.")
        }
        if ($v3Schema -notmatch "shadow_params") {
            $warnings.Add("extras/schema_clean.sql does not expose shadow_params.")
        }
    }

    foreach ($warning in $warnings) { Write-Warning $warning }
    foreach ($err in $errors) { Write-Error $err }

    if ($errors.Count -gt 0) {
        Write-Host "CHECK FAILED" -ForegroundColor Red
        exit 1
    }

    Write-Host "CHECK COMPLETE: $($warnings.Count) warning(s), 0 error(s)." -ForegroundColor Green
    exit 0
}
finally {
    Pop-Location
}
