# Work Log: Entry, Renko V3, SQLite Bridge, and Slave Sizing Fixes (2026-12-15)

## 1. Investigation Summary & Reasoning

Inspection of the MT5 Experts logs (`BTCUSD`, `BTCUSD_V3`, `ETHUSD_v3`, `LTCUSD_v3`) alongside the MQL5 codebase identified four distinct causes blocking trade entries:

1. **False `Renko V3 feed not ready` on internal Renko V3 symbols (`ETHUSD_v3`, `LTCUSD_v3`)**
   - **Evidence in logs:** Repeated `[EntryCheck] analysis=ETHUSD_v3 ... blocked_before_signal=Renko V3 feed not ready` and `[EntryCheck] analysis=LTCUSD_v3 ... blocked_before_signal=Renko V3 feed not ready`, while `BTCUSD_V3` (external custom feed) bypassed this check.
   - **Code root cause:** `MasterEvaluatePendingRenkoEntriesOnTimer()` ([MultiBotPro.mq5](MultiBotPro.mq5#L7325-L7333)) gates internal Renko V3 feeds on `MBP_RenkoV3CompletedShift(analysisSymbol, PERIOD_M1) < 0`. In `MBP_RenkoV3CompletedShift()` ([MultiBotPro_RenkoV3Sizing.mqh](MultiBotPro_RenkoV3Sizing.mqh#L46-L78)), `iBarShift(output, timeframe, (datetime)completed_time, timeframe == PERIOD_M1)` passed `exact = true` for `PERIOD_M1`. Because `CRenkoV3Publisher` records second-level brick timestamps while MT5 normalizes custom-symbol M1 bars to minute boundaries (`:00`), `iBarShift(..., true)` returned `-1` whenever `completed_time % 60 != 0`.
   - **Fix reasoning:** Keep the exact `iBarShift(..., true)` attempt first, then fall back to the minute-aligned timestamp (`completed - (completed % 60)`) with `exact = false`, verifying the matched bar's `iTime()` is within `60` seconds of `completed` so stale/unsynchronized caches still fail closed (`-1`).

2. **SQLite Handle Thrashing & `PRAGMA journal_mode = WAL` Lock Storms**
   - **Evidence in logs:** Coordinator (`BTCUSD,M1`) logged `Peak handler ms: timer=13500..22610 tick=3125..6296` every minute; workers stalled (`timer=260516`, `tick=354422`), triggering coordinator stale-assignment template reloads (`Deinit requested: reason=7`) and occasional `Async handshake timed out`.
   - **Code root cause:** `V3_OpenRuntimeDatabase()` in [hedgeBridge.mqh](hedgeBridge.mqh) cached only a single handle (`g_V3_CachedDbHandle`). Switching between the terminal-local runtime DB (`MultiBotPro_v3_T<token>.db`) and the channel-shared bridge IPC DB (`MultiBotPro_v3_IPC_<channel>.db`) closed the open handle via `V3_CloseCachedDatabase()`, reopened the other DB, and unconditionally executed `PRAGMA journal_mode = WAL` and `PRAGMA busy_timeout = 3000`.
   - **Fix reasoning:** Cache two independent handles (`g_V3_CachedRuntimeDbHandle` and `g_V3_CachedBridgeDbHandle`), apply only connection-local pragmas (`PRAGMA busy_timeout = 250` and `PRAGMA synchronous = NORMAL`) on open, and move `PRAGMA journal_mode = WAL` into a conditional helper `V3_EnsureWalMode()` called once during `V3_EnsureRuntimeSchema()` and `V3_EnsureBridgeSchema()`. Kept `MultiBotPro_HedgeBridge.mqh` byte-for-byte identical to `hedgeBridge.mqh`.

3. **BTCUSD Hedge Bridge Denials (`reason=lot_calc_failed`), Channel-Wide Cooldown Cascade, and Unused `Slave_InpSymbolMap`**
   - **Evidence in logs:** `BTCUSD_V3` fired repeated `SELL` signals (`lots=0.02`, `sl_pts≈49,000`, `risk=$9.71–$10.00`), but the Slave denied them with `reason=lot_calc_failed`, which set `HEDGE_A_PAUSE_FLAG` + `HEDGE_A_COOLDOWN_TIMER` for 2 minutes, blocking `ETHUSD_v3` and `LTCUSD_v3` (`hedge block: hedge cooldown`).
   - **Code root cause:**
     - `Slave_CalculateRobustLots()` in [MultiBotPro_SlaveRuntime.mqh](MultiBotPro_SlaveRuntime.mqh) returned `-1.0` silently when `totalLots < minVolume` (e.g., `desiredTradeCash / costPerLot < 0.01`) or when `Slave_FitLotsToMargin()` could not fit `minVolume` into free margin.
     - `Slave_GetMappedSymbol()` ignored `Slave_InpSymbolMap`.
     - `ProcessBridgePendingRequest()` in [MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh) applied a global channel pause (`_PAUSE_FLAG` / `_COOLDOWN_TIMER`) even for symbol-specific denials (`lot_calc_failed`, `symbol_limit`).
   - **Fix reasoning:**
     - Added `MBP_LOG_TIER_CRITICAL` diagnostic prints in `Slave_CalculateRobustLots()` showing exact `raw_lots`, `minVolume`, `desired_cash`, `sl_pts`, and `free_margin`.
     - Implemented `Slave_InpSymbolMap` parsing in `Slave_GetMappedSymbol()` (supporting `,` or `;` delimiters and `key=value` pairs, matching either the full name or prefix before `_`) using `StringTrimLeft`/`StringTrimRight` and `SymbolSelect`.
     - Added per-symbol hedge cooldown helpers (`GetSymbolHedgeCooldownGVName`, `SetSymbolHedgeCooldown`, `IsSymbolHedgeBlocked`) in [MultiBotPro_Helpers.mqh](MultiBotPro_Helpers.mqh), scoped `lot_calc_failed` and `symbol_limit` denials to that symbol in `ProcessBridgePendingRequest()`, enforced `IsSymbolHedgeBlocked()` in `CheckEntrySignals()` and `OpenTrade()`, and cleared `_SYM_CD_` GVs during Master Reset in [MultiBotPro.mq5](MultiBotPro.mq5).

4. **ShadowMaster MA Check Requiring Unused `MA3`–`MA5` & Truncating `[EntryTrace]`**
   - **Evidence in logs:** `LTCUSD_v3` logged `M15{MA1..MA5=n/a->n/a; B=NO_DATA S=NO_DATA}` even in ShadowMaster mode (`MA1 vs MA2`), and `ETHUSD_v3` `[EntryTrace]` lines were truncated by MT5 before the `Spread` field due to printing all 5 MAs per timeframe.
   - **Code root cause:** `CheckMABuySignal()`, `CheckMASellSignal()`, and `LogEntrySignalSnapshot()` in [MultiBotPro_TradeEntry.mqh](MultiBotPro_TradeEntry.mqh) unconditionally fetched all 5 MA buffers even when ShadowMaster mode only evaluates `MA1` and `MA2`.
   - **Fix reasoning:** When `InpEnableShadowMaster && SymbolData[symbolIndex].LastShadowUpdate > 0`, fetch and format only `requiredMAs = 2` (`MA1`, `MA2`) instead of `5`.

*(Note: Configuration/broker economics such as `GridRiskMoney` vs. `InpSlaveGain`/`InpMasterRisk`, `InpRenkoV3Size`, `MaxSpreadATR`, and `LTCUSD` spread vs. brick size still govern trade sizing and spread filtering at runtime via EA Inputs.)*

---

## 2. Modified Files & SHA256 Checksums

Backup location: `backups\pre_entry_fixes_20261215\`

| File | Functions / Symbols Changed | Pre-Edit SHA256 | Post-Edit SHA256 |
|---|---|---|---|
| `MultiBotPro_RenkoV3Sizing.mqh` | `MBP_RenkoV3CompletedShift` | `884293DB93D68A38B7D599B8EEDB44DD76908F09068B2ED81BAADEF04683C3B7` | `B7521CD4DFB7470A5EE060820E500694E71ABD10DAC0C6F2294F3B08EFFE0916` |
| `hedgeBridge.mqh` | `g_V3_CachedRuntimeDbHandle`, `g_V3_CachedBridgeDbHandle`, `V3_CloseCachedDatabase`, `V3_ReleaseDatabase`, `V3_OpenRuntimeDatabase`, `V3_EnsureWalMode`, `V3_EnsureRuntimeSchema`, `V3_EnsureBridgeSchema` | `A2F245F4FC2159255FFF307008A5911473995771264B5D38026680EFA400DBE9` | `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB` |
| `MultiBotPro_HedgeBridge.mqh` | Synchronized verbatim copy of `hedgeBridge.mqh` | `A2F245F4FC2159255FFF307008A5911473995771264B5D38026680EFA400DBE9` | `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB` |
| `MultiBotPro_SlaveRuntime.mqh` | `Slave_GetMappedSymbol`, `Slave_CalculateRobustLots` | `A11179004620A198B5CCE80533C38E379745E28006FBABB749692291B60997D9` | `736408FB48BF165D13C63AE4353FBF4336931F3DE960110D8B9FFBAC8EBFEE5C` |
| `MultiBotPro_Helpers.mqh` | `GetSymbolHedgeCooldownGVName`, `SetSymbolHedgeCooldown`, `IsSymbolHedgeBlocked` | `1A4D16F05629702C20185BAFA249B84897398B9074C86AD6E6DACB497341B6D0` | `234C8A1D8CA58C2F3E0813B685C18F0A4AB89C4B7B3E66F3D1D7CD1EBDCEF34A` |
| `MultiBotPro_GridZone_Positions.mqh` | `ProcessBridgePendingRequest`, `OpenTrade` | `7B5CB095D4B4932C5BACAAF4F3FFBD06F067D1851DC63B08B3756C835F1415B9` | `F1BBA92AE01C209BE31DA16187D520CAD89AE804EBAD53AB2715B1A60DFB2370` |
| `MultiBotPro_TradeEntry.mqh` | `LogEntrySignalSnapshot`, `CheckEntrySignals`, `CheckMABuySignal`, `CheckMASellSignal` | `658F9B94903B4CE8FBB3D416F6304FA2EFBB7F0DD62404D94BFCF0D8C63D90C1` | `04A406A706DDCD5DDFBE7A62F9E82AAC8ECD290EDBF90E1547EC97FDAA894138` |
| `MultiBotPro.mq5` | Master Reset cleanup (`GlobalVariablesDeleteAll(InpHedgeChannel + "_SYM_CD_")`) | `0483305CB4B86A083E97751398F97B9391EBBF7687FDB270BD9763C8DFB5C645` | `3719BB800E881CE43506C74129987B25327E9424DA087209FCDA0DF5B65943E8` |
| `MultiBotPro.ex5` | Recompiled EA binary | `D6BB2907720CCC757AD7F93517019969D5502326030B1E304C3E0DF7079A22EA` | `8CDBCF1A075F8FCF78B5938C2D2E60B9FA275B4E90C5618B19E21FE193A34E17` |

---

## 3. Chronological Log of Tools & APIs Called

1. **Workspace & Git State Inspection (`run_command`, `read_file`):**
   - `git status --short`, `git log -n 3 --oneline` — confirmed existing uncommitted workspace edits so git reset/checkout was avoided.
   - Located compiler `C:\Program Files\MetaTrader 5\MetaEditor64.exe` and inspected `compile_latest.log`, `compile_renko_v3_current.log`, `scripts\check.ps1`, `hedgeBridge.mqh`, `MultiBotPro_HedgeBridge.mqh`, `MultiBotPro_RenkoV3Sizing.mqh`, `MultiBotPro_SlaveRuntime.mqh`, `MultiBotPro_Helpers.mqh`, `MultiBotPro_GridZone_Positions.mqh`, `MultiBotPro_TradeEntry.mqh`, and `MultiBotPro.mq5`.
   - `Select-String` across `*.mq5, *.mqh` for all callers of `MBP_RenkoV3CompletedShift`, `V3_CloseCachedDatabase`, `V3_OpenRuntimeDatabase`, `V3_OpenBridgeDatabase`, `V3_ReleaseDatabase`, `Slave_GetMappedSymbol`, `IsHedgeBlocked`, `_PAUSE_FLAG`, and `_COOLDOWN_TIMER`.

2. **Pre-Edit Snapshot & Revert Tooling (`run_command`, `write_file`):**
   - Verified `hedgeBridge.mqh` and `MultiBotPro_HedgeBridge.mqh` pre-edit SHA256 hashes matched (`A2F245F4FC2159255FFF307008A5911473995771264B5D38026680EFA400DBE9`).
   - Copied all 9 target files (including `MultiBotPro.ex5`) into `backups\pre_entry_fixes_20261215\` and verified SHA256 hashes into `backups\pre_entry_fixes_20261215\manifest_sha256.txt`.
   - Created `backups\pre_entry_fixes_20261215\revert.ps1` and validated its syntax using `[System.Management.Automation.Language.Parser]::ParseFile(...)` (0 parse errors).

3. **Code Edits & MQL5/MT5/SQLite APIs Touched (`edit_file`, `run_command`):**
   - `MultiBotPro_RenkoV3Sizing.mqh`: `GlobalVariableGet`, `iBarShift`, `iTime`, `MathAbs`.
   - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `DatabaseOpen`, `DatabaseExecute`, `DatabasePrepare`, `DatabaseRead`, `DatabaseColumnText`, `DatabaseFinalize`, `DatabaseClose`, SQLite PRAGMAs (`journal_mode`, `busy_timeout`, `synchronous`), `StringCompare`, `StringFind`, `StringSubstr`.
   - `MultiBotPro_SlaveRuntime.mqh`: `StringTrimLeft`, `StringTrimRight`, `StringFind`, `StringSubstr`, `StringReplace`, `StringSplit`, `StringCompare`, `SymbolSelect`, `SymbolInfoDouble`, `AccountInfoDouble`, `PrintFormat`.
   - `MultiBotPro_Helpers.mqh`: `GetBaseSymbol`, `GetManagedBaseSymbol`, `StringToUpper`, `GlobalVariableCheck`, `GlobalVariableSet`, `GlobalVariableGet`, `GlobalVariableDel`, `TimeCurrent`, `MathCeil`, `PrintFormat`.
   - `MultiBotPro_GridZone_Positions.mqh`: `V3_ExtractJSONValue`, `GetManagedBaseSymbol`, `GetBaseSymbol`, `SetSymbolHedgeCooldown`, `IsSymbolHedgeBlocked`, `GlobalVariableSet`, `V3_InsertEventRow`, `PrintFormat`.
   - `MultiBotPro_TradeEntry.mqh`: `IsHedgeBlocked`, `IsSymbolHedgeBlocked`, `CopyBuffer`, `iMA`, `MBP_RenkoV3CompletedShift`, `GetActiveMAPeriod`, `DoubleToString`.
   - `MultiBotPro.mq5`: `GlobalVariablesDeleteAll`.

4. **Compilation & Verification (`run_command`, `read_file`):**
   - Ran `MetaEditor64.exe /compile:"...\MultiBotPro.mq5" /log:"...\compile_entry_fixes.log"`.
   - Ran `powershell -ExecutionPolicy Bypass -File .\scripts\check.ps1`.
   - Computed and verified post-edit SHA256 hashes of all 9 files.

---

## 4. Verification Results

- **MetaEditor64 Compile (`compile_entry_fixes.log`):**
  ```
  Result: 0 errors, 0 warnings, 256103 ms elapsed, cpu='X64 Regular'
  ```
- **Repository Check (`scripts\check.ps1`, exit code `0`):**
  ```
  == MultiBotPro repository check ==
  Root: C:\Users\Administrator\AppData\Roaming\MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075\MQL5\Experts\MultiBotPro
  Tool MetaEditor: C:\Program Files\MetaTrader 5\metaeditor64.exe
  Tool InnoSetup: C:\Program Files (x86)\Inno Setup 6\ISCC.exe
  Expected build/runtime paths present: Output, PackageStage, build, PythonApp\WinPython
  Latest compile/runtime log candidate: ...\build\logs\compile_current.log
  Log result: 0 errors, 0 warnings
  Bridge includes are synchronized.
  CHECK COMPLETE: 0 warning(s), 0 error(s).
  ```
- **Backup & Revert Script Validation:**
  - `backups\pre_entry_fixes_20261215\revert.ps1`: `0 parse errors` via PowerShell AST parser.
  - All 9 pre-edit files (including `MultiBotPro.ex5`) verified in `backups\pre_entry_fixes_20261215\manifest_sha256.txt`.
- **Runtime Note:** Two `terminal64.exe` instances (`PID 17048` / `53050085` and `PID 17708` / `53183326`) were running during compilation; reload or restart the EA on those charts so MT5 loads the newly compiled `MultiBotPro.ex5`. Live runtime behavior after reload was not executed/tested here.

---

## 5. How to Revert

To restore all 8 modified source files **and** the exact pre-edit `MultiBotPro.ex5` binary (leaving all unrelated uncommitted working-tree changes untouched), run:

```powershell
powershell -ExecutionPolicy Bypass -File ".\backups\pre_entry_fixes_20261215\revert.ps1"
```

The script copies every backed-up file back to the workspace root and verifies all 9 SHA256 checksums match the pre-edit snapshot.

---

## 6. Installer Repackaging (`Output\Synaptix_Prime_Setup.exe`)

- **Pipeline Executed:** `powershell -ExecutionPolicy Bypass -File .\scripts\build.ps1 -SkipMql -SkipDll` (exit code `0`)
  - Verified `scripts\check.ps1` (`0 errors, 0 warnings`) against `build\logs\compile_current.log` (copied from `compile_entry_fixes.log`).
  - Syntax-checked `PythonApp\ShadowMaster.py` and `PythonApp\init_database.py` (`python -m py_compile`).
  - Executed `build_installer.ps1`:
    - Built frozen `build\python-dist\ShadowMaster.exe` and `build\python-dist\init_database.exe` via PyInstaller 6.22.2 (Python 3.11.9) and verified `ShadowMaster.exe --check-runtime` (`ShadowMaster runtime OK`).
    - Staged `PackageStage\` with `MultiBotPro.ex5` → `E\SynaptixPrime.ex5`, `accel.dll`, `ShadowMaster.exe`, `init_database.exe`, fresh `MultiBotPro_v3.db`, `runtime_v3.json`, `romeo.*`, and presets/templates.
    - Compiled `MultiBotPro_ClientInstaller.iss` with Inno Setup 6.7.1 (`ISCC.exe`) in `87.157 sec`.
  - Updated `Output\build_manifest.json` (`built_at_utc`: `2026-12-15T11:08:23Z`).

- **Pre- vs. Post-Repackage Output Artifacts:**

| File | Pre-Repackage SHA256 (Size) | Post-Repackage SHA256 (Size) |
|---|---|---|
| `Output\Synaptix_Prime_Setup.exe` | `4A7F8E1332891232DD5CDF5856334D0AF15DA94F4FEBAADD35FAC760AC2C271F` (`57,062,450` bytes) | `1A48D2ABCC16B5D69C28763B2D80D19D700675FB866D2A06757BA0149624B591` (`54,780,060` bytes / `52.24 MB`) |
| `Output\build_manifest.json` | `D1A58B77DA2971683CA3221005CF78C53C299A846E73B46156F288AA532E134C` (`476` bytes) | `A5D37A478E45E0BBD5890269D6C36D47E1C856708F337D776C19A9068DD99755` (`516` bytes) |

- **Verified Staged Payload (`PackageStage\`):**
  - `E\SynaptixPrime.ex5` (`1,306,038` bytes, SHA256 `8CDBCF1A075F8FCF78B5938C2D2E60B9FA275B4E90C5618B19E21FE193A34E17`) — **exact match** to compiled `MultiBotPro.ex5`.
  - `E\PythonApp\ShadowMaster.exe` (`43,691,978` bytes, SHA256 `52A3C6D277D4FCEF8C5027ED540B236F2D96E341581E1D4E1FA23DAA8964B680`)
  - `E\PythonApp\init_database.exe` (`7,967,890` bytes, SHA256 `9AA4992AD35CED033627B9BE3D865C16497D897F9A4FE6CBAA0AE64BC76710A8`)
  - `E\MultiBotPro_v3.db` (`65,536` bytes, SHA256 `7DED24723D3AFEC576AAEBF1CCE70429C14501CD5AEF43AF32343F8843A1E93D`) — `PRAGMA integrity_check`: `('ok',)`
  - `L\accel.dll` (`582,935` bytes, SHA256 `52E82C2A3BE554AF7E86EA5E83226EA3C8BFE30F02575E16AA81AD7CF3AE2341`)
  - `E\runtime_v3.json` (`4` bytes), `E\romeo.bmp` (`3,126` bytes), `E\romeo.ico` (`191,072` bytes), `E\romeo_panel.bmp` (`1,254` bytes), `P\multibot.set` (`25,018` bytes), `T\multibot.set` (`11,136` bytes)
  - MZ header verified on `Output\Synaptix_Prime_Setup.exe`, `scripts\check.ps1` passed (`0 warning(s), 0 error(s)`), and `backups\pre_entry_fixes_20261215\revert.ps1` validated (`0 parse errors`).

- **Updated Revert Coverage:** `backups\pre_entry_fixes_20261215\revert.ps1` now also restores `Output\Synaptix_Prime_Setup.exe` and `Output\build_manifest.json` from `backups\pre_entry_fixes_20261215\Output\` and verifies all 11 SHA256 hashes.
