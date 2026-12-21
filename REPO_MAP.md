# MultiBotPro Repo Map

This repository is an MT5 Expert Advisor product bundle. Keep root-level MQL5 files
and root-level resource images in place until build automation proves relocation is
safe; MetaEditor include/resource resolution currently depends on those paths.

## Active Runtime Sources

- `MultiBotPro.mq5` is the active EA entry point.
- `hedgeBridge.mqh` and `MultiBotPro_HedgeBridge.mqh` are an intentional
  byte-identical mirror (`scripts/check.ps1` enforces matching SHA-256 hashes).
  `MultiBotPro.mq5` includes `hedgeBridge.mqh`; `build.ps1` and
  `support_bundle.ps1` reference `MultiBotPro_HedgeBridge.mqh` as the canonical
  name. Keep both files identical when editing (edit `hedgeBridge.mqh` and copy
  it over `MultiBotPro_HedgeBridge.mqh`, or edit both together).
- `PythonApp/ShadowMaster.py` is the ShadowMaster optimizer/sentiment runtime.
- `MultiBotWorker/` contains the native C++ worker/DLL source.

## Archived Dormant Modules, Scripts, And Logs

The following unreferenced/stale files were moved out of the root directory into
`archive/` (keeping them recoverable without cluttering builds or checks):

- `archive/mqh/`: `MultiBotPro_Globals.mqh`, `MultiBotPro_Cache.mqh`,
  `MultiBotPro_SignalEngine.mqh`, `MultiBotPro_TradeManager.mqh`, and
  `MultiBotPro_PythonBridge.mqh` (superseded by `MultiBotPro_AIBridge.mqh`).
- `archive/scripts/`: one-off fix scripts (`fix_errors.py`, `fix_errors2.py`,
  `fix_final.py`).
- `archive/logs/`: legacy root compile logs (`compile.log`,
  `compile_after_renko_fix.log`, `compile_log.txt`, `compile_main.log`,
  `compile_overhaul.log`, `new_compile.log`, `MultiBotPro.log`).

## Tooling

- Inno Setup 6 compiler: `%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe`
- Git is installed (`C:\Program Files\Git\cmd\git.exe`) and a local repository
  is initialized in the repo root.
- Current compile log path: `build\logs\compile_current.log`.

## Save States & Revert

Every `backups\pre_*\` folder contains a `manifest_sha256.txt` and `revert.ps1`.
To roll back a save state:

```powershell
powershell -ExecutionPolicy Bypass -File backups\<name>\revert.ps1
```

## Schemas

- Runtime v3 schema behavior is implemented in `hedgeBridge.mqh` and mirrored by
  `PythonApp/init_database.py` / `extras/schema_clean.sql`.
- Root `sqlite_schema.sql` uses older table names such as `signal_queue`; treat it
  as legacy documentation until an active caller proves otherwise.
- `schemas/runtime_v3.sql` is the documentation copy for the current v3 shape.

## Generated Or Packaged Artifacts

The following are build/runtime output and should not be edited as source:

- `Output/`
- `PackageStage/`
- `build/`
- `*.ex5`
- installer `*.exe`
- SQLite `*.db`, `*.db-wal`, `*.db-shm`
- compile/runtime `*.log`
- `PythonApp/WinPython/`

## Packaging

- `build_installer.ps1`, `bundle_assets.ps1`, and `combine_assets.ps1` are existing
  packaging helpers.
- `scripts/build.ps1` is the conservative orchestration wrapper.
- `scripts/check.ps1` is the read-only health check.
- Synaptix Prime Setup installer version is `1.0` going forward (`AppVersion=1.0`
  in `MultiBotPro_ClientInstaller.iss`).

## Current Hardening Rules

- Do not introduce a new `hedge_bridge` module.
- Preserve master/slave bridge semantics.
- Preserve the core signal, grid, zone, recovery, and trade-management flow.
- ShadowMaster may tune parameters in the background when enabled, but all output
  must be validated before use.
