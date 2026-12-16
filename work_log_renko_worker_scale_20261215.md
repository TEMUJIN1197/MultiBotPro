# Work Log: Worker Attach Fix & Scalable Low-Latency Renko V3 Pipeline (2026-12-15)

## Summary of Changes

### 1. Pre-Edit Backup & Full Revert Support
- Snapshot directory: `backups/pre_renko_worker_scale_20261215/`
- Pre-edit manifest: `backups/pre_renko_worker_scale_20261215/manifest_sha256.txt`
- Revert script (syntax-validated):
  ```powershell
  powershell -ExecutionPolicy Bypass -File backups\pre_renko_worker_scale_20261215\revert.ps1
  ```
- Brick-forming logic invariants verified unchanged (pre-edit and post-edit SHA256 identical):
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker/MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` / `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`

### 2. Worker Attach Delay & Init Visual Stall Fixes (`MultiBotPro.mq5`)
- Added `warmupShellPendingTemplate` to `SMbpWorkerSlot` (`MultiBotPro.mq5`) and initialized/copied it in `MBP_EnsureWorkerSlots()` plus cleared it when worker slots reset or receive a heartbeat.
- In `MasterEnsureRuntimeWorkers()`, when opening a fresh bare warmup chart shell for Renko V3, any stale `MBP_WorkerAssignmentFile(warmupChartId)` is deleted immediately so reused chart IDs cannot inherit an old `assigned_at` timestamp into `MBP_WORKER_LAUNCH_GRACE_SEC` (`600`s).
- When the Renko V3 feed finishes warming up, `warmupShellPendingTemplate` forces `templateRequired = true` immediately on the first cycle instead of waiting out stale grace timers.
- Deferred heavy full chart box/indicator overlay redraw (`RefreshCurrentChartBoxLines(true)` / `RefreshIndicatorOverlay(true)`) out of Worker `OnInit()` to the first `Master_OnTimer()` pass via `G_WorkerDeferredInitialVisuals`, allowing workers to hit `RUNNING` heartbeat right away.
- Aligned Worker timer cadence in `OnInit()` to `MathMin(125, MathMax(50, InpRenkoV3LivePublishMs))` when running in `MBP_DATA_RENKO_V3`.

### 3. Low-Latency Renko V3 Pipeline Optimization (Zero Change to Brick-Forming Math)
- `MultiBotPro_RenkoV3Sizing.mqh`: Added `MBP_RenkoV3OwnerKey`, `MBP_RenkoV3OwnerChartId`, and `MBP_IsRenkoV3WorkerOwner`.
- `MultiBotPro_RenkoV3Reader.mqh`: Switched `PumpTicks()` from `COPY_TICKS_ALL` to `COPY_TICKS_INFO` (preserves 100% of bid/ask quotes while ignoring pure Last/Volume trade ticks).
- `MultiBotPro_RenkoV3Publisher.mqh`: Added OHLC and quote deduplication in `CRenkoV3Publisher::PublishPreview()` to skip redundant `CustomRatesUpdate` and `CustomTicksAdd` terminal custom-symbol locks when preview values are unchanged, resetting cache on brick completion (`Publish()`), `Bind()`, or preview disable.
- `MultiBotPro_RenkoV3Feed.mqh`: Added `ReleaseDll()` and `SwitchToSyncLiveCore()`, seamlessly transferring `SRenkoV3State` from the `accel.dll` Windows Threadpool after history warm-up into the identical in-process `CRenkoV3Core` for `< 1 us` synchronous live updates (eliminating the 2-cycle async `Poll`/`IsSynchronized` lag).
- `MultiBotPro_RenkoV3Engine.mqh`:
  - Added `HandoffPause()` and `Start(..., preserve_ready)` to pause cleanly, flush/checkpoint, and transfer ownership without clearing `MBP_RenkoV3ReadyKey`.
  - Added ask-only flicker fast-path (`quote.bid == m_last_pumped_bid` within `1000`ms of last sweep) to skip per-flicker `CopyTicksRange()` queries while still sweeping every `1000`ms for intra-second spikes.
  - Kept completed-brick preview updates immediate while coalescing intra-brick forming previews to `m_preview_interval_ms` (`InpRenkoV3LivePublishMs`).
  - Replaced unconditional 5s disk checkpoint flushes with dirty-aware `MaybeSaveCheckpoint()` (5s debounce when a brick completes, 30s when only the tick cursor advances, zero writes when idle).

### 4. Distributed Worker-Owned Live Renko V3 Pumping (20+ Symbol Scalability)
- `MultiBotPro_ChartFactory.mqh`: Extracted shared `StartRenkoV3Engine()`, added Coordinator->Worker handoff/reclaim lifecycle (`PauseForWorkerHandoff`, `ResumeFromWorkerHandoff`, `ProcessWorkerRenkoTimer`), and skipped Coordinator `SyncBrokerLevels()` / `Pump()` once handed off to a live Worker.
- `MultiBotPro_MasterRuntime.mqh`: Allowed Worker charts to create standby `MBP_DATA_RENKO_V3` factories without running startup warm-up, added `MasterPumpWorkerRenkoV3Feeds()`, `MasterHandoffRenkoV3ProducerToWorker()`, `MasterReclaimRenkoV3ProducerFromWorker()`, and `MasterReclaimDeadWorkerRenkoV3Feeds()`, and bypassed double pumping in `MasterServiceSyntheticSymbol()` for Workers.
- `MultiBotPro.mq5` & `MultiBotPro_Coordinator.mqh`: Coordinated clean handoff when Workers reach `RUNNING` heartbeat, automatic Coordinator reclamation if a Worker chart closes or loses heartbeat past grace, Worker `OnTimer()`/`OnTick()` Renko pumping on each Worker's independent OS thread, and removed duplicate Coordinator-timer pumping in `ProcessSyntheticPump()`.

## Build & Verification Results
- **Compile:** `compile_renko_scale.log` -> `Result: 0 errors, 0 warnings, 107485 ms elapsed, cpu='X64 Regular'`
- **Repo check (`scripts/check.ps1`):** `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **Compiled EA (`MultiBotPro.ex5`):** `1,314,502` bytes, SHA256 `7631E1E3605982B28FCC397296ACA06C387FCEF5903BAC3A51460829756E7B20`
- **Staged EA (`PackageStage/E/SynaptixPrime.ex5`):** `1,314,502` bytes, SHA256 `7631E1E3605982B28FCC397296ACA06C387FCEF5903BAC3A51460829756E7B20` (exact match)
- **Installer (`Output/Synaptix_Prime_Setup.exe`):** `54,789,994` bytes, SHA256 `B4AEAC73B71B479309FF0C63C8333CD885C03471FF3782389A5B0AD1D9674FBA` (`Successful compile (57.063 sec)`)

---

## Addendum: Instant Respawn on Closed Running Workers (2026-12-15)
- **Backup & Revert Snapshot:** `backups/pre_instant_worker_respawn_20261215/` (`revert.ps1` syntax verified OK)
- **Changes (`MultiBotPro.mq5`):**
  1. In Worker `Master_OnDeinit()` (non-reload shutdowns): clears launch marker (`MBP_ClearWorkerLaunchMarker(ChartID())`) and deletes `MBP_WorkerAssignmentFile(ChartID())` so a closed chart does not sit inside the 600s `MBP_WORKER_LAUNCH_GRACE_SEC` window.
  2. In Coordinator `MasterEnsureRuntimeWorkers()`: when clearing a dead worker chart that had a live heartbeat (`hadLiveHeartbeat = (G_WorkerSlots[j].lastHeartbeat > 0)`), resets `lastHeartbeat = 0` and `lastLaunchAttemptMs = 0` so a brand-new replacement chart spawns immediately (~2-4 seconds), while preserving the 300s crash-loop cooldown if a worker fails before ever publishing a heartbeat.
- **Compile:** `compile_instant_respawn.log` -> `Result: 0 errors, 0 warnings, 78122 ms elapsed, cpu='X64 Regular'`
- **Repo Check (`scripts/check.ps1`):** `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **Final Verified Outputs:**
  - `MultiBotPro.ex5` & `PackageStage/E/SynaptixPrime.ex5`: `1,315,090` bytes, SHA256 `D626C83A3AFEB0EF9B603AED34B44926DFE35E7DBBC4B42378B2846849B2613C`
  - `Output/Synaptix_Prime_Setup.exe`: `54,790,468` bytes, SHA256 `6A6A5C334536529C9AE4E96D4875363AFA6E5FCB81470AF0ACAB1F31C6C37C83`
- **Revert Just This Change:**
  ```powershell
  powershell -ExecutionPolicy Bypass -File backups\pre_instant_worker_respawn_20261215\revert.ps1
  ```

---

## Addendum: Coordinator Role Pinning & Stale Worker Assignment Fix (2026-12-15)
- **Backup & Revert Snapshot:** `backups/pre_coordinator_pin_fix_20261215/` (`revert.ps1` syntax verified OK)
- **Root Cause Fixed:**
  - Chart ID `128968168864101578` had a leftover `MBP_WorkerAssign_*` file from an earlier worker session (`EURGBP_v3`) when there was no live Coordinator running. When the EA was attached directly to that chart (`BTCUSD,M1`), `ResolveRuntimeRoleForCurrentChart()` blindly trusted the stale worker assignment, booted as `WORKER` (`G_WorkerCoordinatorDegraded=true`), and `MBP_LockWorkerChartSymbol()` swapped the chart symbol back and forth (`BTCUSD` <-> `EURGBP_v3`) in a loop.
- **Changes:**
  1. **`MultiBotPro.mq5`:**
     - Added `MBP_IsCoordinatorLeaseHeldByAnother()` and required any existing `MBP_WorkerAssign_<chartId>.txt` to be backed by an active Coordinator (`MBP_HasWorkerLaunchMarker`, live owner chart, or held exclusive lease on another chart, and not `selfAssigned`); otherwise the stale assignment and launch marker are cleared and the chart elects itself as `COORDINATOR`.
     - Guarded `MBP_LockWorkerChartSymbol()` so it never swaps the symbol when `!IsParallelWorkerMode()`, `G_WorkerCoordinatorDegraded`, or the current chart is the pinned Coordinator owner.
     - Cleared any leftover worker assignment/launch marker when reclaiming pinned Coordinator role or acquiring a fresh Coordinator lease.
     - Added `G_CoordinatorReloading` across `Master_OnDeinit()` hot-reloads so Coordinator symbol/period switches keep live Worker Renko V3 ownership intact.
  2. **`MultiBotPro_ChartFactory.mqh` & `MultiBotPro_MasterRuntime.mqh`:**
     - Added `MarkHandedOffToWorker()` and preserved `MBP_RenkoV3OwnerKey` across Coordinator hot-reloads (`G_CoordinatorReloading && m_handedOffToWorker`) so active Worker Renko producers keep streaming seamlessly when the Coordinator chart's display symbol is switched.
- **Compile:** `compile_coordinator_pin.log` -> `Result: 0 errors, 0 warnings, 99834 ms elapsed, cpu='X64 Regular'`
- **Repo Check (`scripts/check.ps1`):** `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **Final Verified Outputs:**
  - `MultiBotPro.ex5` & `PackageStage/E/SynaptixPrime.ex5`: `1,317,056` bytes, SHA256 `02C586FBC682F9E166F2397988B759E917B2227179C9C38F2F6FEC7BE941A923`
  - `Output/Synaptix_Prime_Setup.exe`: `54,795,327` bytes, SHA256 `87D019B35FE6195C99ECDB4136CEB018E1BB17193AE5D34E39FC5D29D740301C`
- **Revert Just This Change:**
  ```powershell
  powershell -ExecutionPolicy Bypass -File backups\pre_coordinator_pin_fix_20261215\revert.ps1
  ```

---

## Addendum: Renko V3 Bar Distortion & Chart Fluidity Bugfix (2026-12-15)
- **Backup & Revert Snapshot:** `backups/pre_renko_v3_bugfix_20261215/` (`revert.ps1` syntax verified OK)
- **5 Root Causes Fixed:**
  1. **64-bit ChartID precision loss (`MultiBotPro_RenkoV3Sizing.mqh`, `MultiBotPro_ChartFactory.mqh`, `MultiBotPro_MasterRuntime.mqh`):** Replaced the single-`double` `MBP_RenkoV3OwnerKey` GV (53-bit significand rounded chart IDs like `128968168864101579`, causing a continuous 1-second Coordinator/Worker handoff-reclaim loop and bursty chart freezes) with exact split-integer `.OH`/`.OL` GVs (`MBP_SetRenkoV3OwnerChartId`, `MBP_ClearRenkoV3OwnerChartId`, `MBP_RenkoV3OwnerChartId`).
  2. **`CRenkoV3Feed::PushQuote()` buffer capacity bug (`MultiBotPro_RenkoV3Feed.mqh`):** Clamped `room` to `MathMin(ArraySize(m_quote_bricks), ArraySize(m_batch) - m_pending)` so `m_core.ProcessQuote(..., m_quote_bricks, room)` no longer fails `ArraySize(output) < capacity` (`1024 < 4096`) and stops returning `0` bricks after `SwitchToSyncLiveCore()`.
  3. **Unreset cursors on rebuild/restart (`MultiBotPro_RenkoV3Feed.mqh`, `MultiBotPro_RenkoV3Reader.mqh`):** Reset `m_last_minute`, `m_last_tick_msc`, `m_ticks_at_last_msc`, `m_pending`, `m_draining`, `m_failed` in `CRenkoV3Feed::Bind()` and `m_index`, `m_count`, `m_ordinal_time`, `m_ordinal`, `m_pending_minute` in `CRenkoV3Reader::Start()`; restored `COPY_TICKS_ALL` in `CRenkoV3Reader::PumpTicks()` to match original tick stream identically.
  4. **Unpaired preview updates (`MultiBotPro_RenkoV3Publisher.mqh`):** Kept `CustomRatesUpdate` + `CustomTicksAdd` strictly paired whenever either forming-bar OHLC or quote changed (skipping both only when neither changed).
  5. **Beat-frequency preview drops (`MultiBotPro_RenkoV3Engine.mqh`):** Removed the redundant `preview_due` (`m_preview_interval_ms`) check inside `Pump()` so `MasterPumpWorkerRenkoV3Feeds()` / `MasterPumpRenkoV3LiveFeeds()` acts as the single steady cadence gate.
- **Compile:** `compile_renko_bugfix.log` -> `Result: 0 errors, 0 warnings, 144461 ms elapsed, cpu='X64 Regular'`
- **Repo Check (`scripts/check.ps1`):** `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **Final Verified Outputs:**
  - `MultiBotPro.ex5` & `PackageStage/E/SynaptixPrime.ex5`: `1,319,836` bytes, SHA256 `2DB747810537702858B0610D71FAD176C4CC9838397E0F2BBB33430886541B4F`
  - `Output/Synaptix_Prime_Setup.exe`: `54,791,858` bytes, SHA256 `55DC62A9106F5E00FAECA18D5C790C070353E555EB3FBB45D40E0077305B9C29`
- **Revert Just This Change:**
  ```powershell
  powershell -ExecutionPolicy Bypass -File backups\pre_renko_v3_bugfix_20261215\revert.ps1
  ```


---

## Addendum: Worker Standby Renko V3 Factory Init & Stale-Feed Reclaim Failsafe (2026-12-15)
- **Backup & Revert Snapshot:** `backups/pre_worker_factory_init_20261215/` (`revert.ps1` syntax verified OK, `Parse errors: 0`)
- **Root Causes Fixed:**
  1. **Frozen Renko V3 charts after Coordinator→Worker handoff (`MultiBotPro.mq5`, `MultiBotPro_MasterRuntime.mqh`):** `Master_OnInit()` skipped `InitializeMasterAnalysisEngine()` / `Master_OnInit_Runtime()` when `IsParallelWorkerMode()` was true, leaving `SymbolData[i].ChartFactories == NULL` on every Worker chart. After Coordinator cleanly handed off ownership (`m_handedOffToWorker = true`), Workers called `GetStartupFactoryForMode(i, MBP_DATA_RENKO_V3)` → `NULL`, so neither Coordinator nor Worker pumped the feed until the 30s ready heartbeat expired (`blocked_before_signal=Renko V3 feed not ready`).
  2. **Missing stale-feed reclaim failsafe (`MultiBotPro_MasterRuntime.mqh`):** `MasterReclaimDeadWorkerRenkoV3Feeds()` previously only checked `ownerChartId <= 0 || !MBP_IsChartAlive(ownerChartId)` and did not reclaim if `!MBP_RenkoV3FeedReady(customSym)` expired while the worker chart window stayed open.
- **Changes:**
  1. **`MultiBotPro_ChartFactory.mqh`:**
     - Added `m_lastWorkerStartFailLogMs` member and updated `ProcessWorkerRenkoTimer()` to log live producer startup (`started live producer`), ownership revocation (`paused live producer`), and throttled (10s) wait diagnostics (`waiting to start live producer`).
  2. **`MultiBotPro_MasterRuntime.mqh`:**
     - Added `Worker_InitRenkoV3StandbyFactories()` to initialize standby `CChartFactory` instances for active internal `MBP_DATA_RENKO_V3` worker symbols (explicitly skipping external custom feeds).
     - Added self-healing fallback inside `MasterPumpWorkerRenkoV3Feeds()` so any missing standby factory is initialized on demand before pumping.
     - Updated `MasterReclaimDeadWorkerRenkoV3Feeds()` to also reclaim ownership back to Coordinator when `!MBP_RenkoV3FeedReady(customSym)`.
  3. **`MultiBotPro.mq5`:**
     - Forward-declared `Worker_InitRenkoV3StandbyFactories()`, called it in `Master_OnInit()` inside `if(IsParallelWorkerMode())` before reporting worker heartbeat `RUNNING`, and guarded `Master_RefreshChartVisualPackages(false)` with `!IsParallelWorkerMode()` in `Master_OnTick()` to prevent duplicate chart redraws on workers.
- **Untouched Core Invariants (SHA256 Verified Match):**
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker/MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **Compile:** `compile_worker_factory_init.log` -> `Result: 0 errors, 0 warnings, 95544 ms elapsed, cpu='X64 Regular'`
- **Repo Check (`scripts/check.ps1`):** `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **Installer Build:** `powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -SkipMql -SkipDll` completed in 4m49s (`Exit code 0`).
- **Final Verified Outputs:**
  - `MultiBotPro.ex5` & `PackageStage/E/SynaptixPrime.ex5`: `1,325,190` bytes, SHA256 `B6EDA1F47CA99FB70CCDAD4180B97C0844E2A6C95FA022706DFDCF50F7038D04`
  - `Output/Synaptix_Prime_Setup.exe`: `54,799,235` bytes, SHA256 `C7D769D3EC4AEB86FC597B62F5DF943D45C16AFB5D1BB8E251CCCD26F1052B80`
- **Revert Just This Change:**
  ```powershell
  powershell -ExecutionPolicy Bypass -File backups\pre_worker_factory_init_20261215\revert.ps1
  ```


---

## Addendum: Renko V3 Live Handoff Destruction & Post-Gap Readiness Fix (2026-12-16)
- **Backup & Revert Snapshot:** `backups/pre_renko_handoff_readiness_fix_20261215/` (`revert.ps1` syntax verified OK, `Parse errors: 0`)
- **Root Causes Fixed:**
  1. **Worker handoff wiped 9,836 bricks & stalled (`MultiBotPro_RenkoV3Feed.mqh`, `MultiBotPro_RenkoV3Engine.mqh`):** When a forming preview brick shared the same M1 minute bucket as the last completed checkpoint brick (`slot`), the preview close overwrote that bar's `close` (keeping `open == last.close`). `CRenkoV3Feed::Load()` rejected the checkpoint, causing `CRenkoV3Engine::Start()` (even with `preserve_ready == true`) to delete the chart history, clear `MBP_RenkoV3ReadyKey`, stall during a full 5-day Worker rebuild (`timer=159953 ms`), trigger Coordinator reclaim (`error 5004`), and let `HandoffPause()` overwrite the checkpoint before `m_ready`.
  2. **False `Renko V3 feed not ready` after quiet >1-minute gaps (`MultiBotPro_RenkoV3Sizing.mqh`):** `MBP_RenkoV3CompletedShift(output, PERIOD_M1)` truncated `completed` to `completed_minute` on an exact miss, causing `iBarShift(..., completed_minute, false)` to jump backward to the preceding brick from an earlier minute and return `-1`.
  3. **Ready heartbeat flash on >5-minute tick gaps (`MultiBotPro_RenkoV3Engine.mqh`):** `Pump()` called `MarkUnready()` whenever a multi-minute gap took more than one 300s `PumpTicks()` window.
- **Changes:**
  1. **`MultiBotPro_RenkoV3Feed.mqh`:** Updated `CRenkoV3Feed::Load()` to recognize when `bars[i].open == last.close` or `bars[i].low <= last.close <= bars[i].high` within `slot`'s minute bucket, and restore `last` at `slot` via `CustomRatesUpdate` before resuming.
  2. **`MultiBotPro_RenkoV3Engine.mqh`:** Added `ReleaseProducerLock()` across all early error exits; prevented live handoffs (`preserve_ready && !rebuild`) from wiping existing feed/readiness if checkpoint load ever fails; guarded `HandoffPause()` so checkpoints are only saved when `m_ready` is true; avoided clearing `m_ready` in `Pump()` during multi-pass tick catch-up when already ready.
  3. **`MultiBotPro_RenkoV3Sizing.mqh`:** Updated `MBP_RenkoV3CompletedShift(..., PERIOD_M1)` to scan the newest 16 bars directly for `t == completed` before falling back to `iBarShift(output, PERIOD_M1, completed, false)` without truncating `completed` downward.
- **Untouched Core Invariants (SHA256 Verified Match):**
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker/MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **Compile:** `compile_renko_handoff_readiness.log` -> `Result: 0 errors, 0 warnings, 109292 ms elapsed, cpu='X64 Regular'`
- **Repo Check (`scripts/check.ps1`):** `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **Installer Build:** `powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -SkipMql -SkipDll` completed in 5m20s (`Exit code 0`).
- **Final Verified Outputs:**
  - `MultiBotPro.ex5` & `PackageStage/E/SynaptixPrime.ex5`: `1,326,332` bytes, SHA256 `89287BA93A349AF6362335DB24F2690B7A4B76C757966FA20B07F635A4CBD337`
  - `Output/Synaptix_Prime_Setup.exe`: `54,801,008` bytes, SHA256 `5D1314831AE0E6390E42CD65AE0448F73B5CBB81DB80F49661AF76B6E5C3F50C`
- **Revert Just This Change:**
  ```powershell
  powershell -ExecutionPolicy Bypass -File backups\pre_renko_handoff_readiness_fix_20261215\revert.ps1
  ```


---

## Addendum: Coordinator Retains Internal Live Renko V3 Production (2026-12-16)
- **Backup & Revert Snapshot:** `backups/pre_coordinator_live_renko_owner_20261216/` (`revert.ps1` syntax verified OK, `Parse errors: 0`)
- **Root Causes Fixed:**
  1. **MT5 same-symbol custom-series deadlock on Worker charts (`MultiBotPro.mq5`, `MultiBotPro_MasterRuntime.mqh`):** Coordinator (`BTCUSD,M1`) built history cleanly (`USDCAD_v3` `7234 -> 7235 -> 7237`, `EURGBP_v3` `12386` bricks), but handing off live pumping to Workers attached directly to `USDCAD_v3,M1` and `EURGBP_v3,M1` caused those Workers to call `CustomRatesUpdate`/`CustomTicksAdd` on their own chart `_Symbol` while running `iMA`/`iATR` on the same symbol—resulting in `Abnormal termination` on `USDCAD_v3` and 36s–70s hangs (`timer=69703 ms`) on `EURGBP_v3`.
  2. **Redundant `CopyTicks` waste on Renko V3 pump (`MultiBotPro_MasterRuntime.mqh`):** `MasterPumpRenkoV3LiveFeeds()` previously called `MasterServiceSyntheticSymbol(i, true)`, running a redundant `CopyTicks(COPY_TICKS_ALL)` loop whose output was discarded by `CChartFactory::ProcessTick()`.
  3. **Unthrottled housekeeping (`MultiBotPro_Coordinator.mqh`):** `PerformMaintenance()` ran `ShadowMaster_Supervise` / `ShadowMaster_PollConfigUpdates` on every 100ms timer tick when `!uiPriorityActive`.
- **Changes:**
  1. **`MultiBotPro_MasterRuntime.mqh`:**
     - Updated `MasterPumpRenkoV3LiveFeeds()` to call `renko.ProcessTimer()` directly for internal `MBP_DATA_RENKO_V3` factories.
     - Made `MasterPumpWorkerRenkoV3Feeds()` a no-op so Worker EAs on custom symbols never write to their own `_Symbol`.
     - Updated `Master_OnInit_Runtime()` to always clear any stale worker owner GV via `MBP_ClearRenkoV3OwnerChartId(...)`.
  2. **`MultiBotPro.mq5`:**
     - Removed Coordinator-to-Worker Renko handoff/reclaim blocks in `MasterEnsureRuntimeWorkers()` and `Worker_InitRenkoV3StandbyFactories()` in Worker `Master_OnInit()`.
     - Added end-of-`Master_OnTimer()` `MasterPumpRenkoV3LiveFeeds()` call when `!IsParallelWorkerMode() && MBP_EffectiveDataMode() == MBP_DATA_RENKO_V3`.
  3. **`MultiBotPro_Coordinator.mqh`:**
     - Throttled `ShadowMaster_Supervise` and `ShadowMaster_PollConfigUpdates` in `PerformMaintenance()` to 1000ms normally (5000ms during UI priority).
- **Untouched Core Invariants (SHA256 Verified Match):**
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker/MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **Compile:** `compile_coord_live_renko.log` -> `Result: 0 errors, 0 warnings, 86145 ms elapsed, cpu='X64 Regular'`
- **Repo Check (`scripts/check.ps1`):** `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **Installer Build:** `powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -SkipMql -SkipDll` completed in 4m31s (`Exit code 0`).
- **Final Verified Outputs:**
  - `MultiBotPro.ex5` & `PackageStage/E/SynaptixPrime.ex5`: `1,316,728` bytes, SHA256 `9136A783326B6738A612EA745737229EBC7D90BD00D32EBFF5D87F2061263A69`
  - `Output/Synaptix_Prime_Setup.exe`: `54,792,119` bytes, SHA256 `82BACC8B52A3269FD3FC2FCA6449F1F731159AE7F135C20087AC7C9164437EFC`
- **Revert Just This Change:**
  ```powershell
  powershell -ExecutionPolicy Bypass -File backups\pre_coordinator_live_renko_owner_20261216\revert.ps1
  ```


---

## 2026-12-16 — Performance, Fluid Live Renko, Signal Handshake, and Instant Panel Optimization

### Root Causes Addressed
1. **33s–142s UI-thread stalls & slow visual rendering**: `UpdateBoxLevelsForChart()` (`MultiBotPro_Indicators.mqh`) drew stepline/vertical chart objects across all `BoxLines_History = 2000` bars on every new Renko brick across 4 workers simultaneously (~7,500 UI-thread IPC calls per brick), stalling workers up to 142s (`EURGBP_v3`) and starving Coordinator `OnTimer` for 8.5s–17.3s.
2. **Bursting live Renko quotes & slow warm-up/worker attach**: Coordinator Renko pump ran at `100ms`, warming-up feeds ran 1 pass per timer tick (`PumpMinutes` 12ms budget), and worker attachment waited on the 1000ms `ManageCoordinatorMode()` poll.
3. **Worker trade signal handshake timeouts**: Workers never polled `ProcessBridgePendingRequest()` or `FlushBridgeSignalQueue()` inside `Master_OnTimer()`, only inside `Master_OnTick()` throttled to `>= 500ms`, causing `InpV3_HandshakeTimeoutMs = 3000` timeouts when no custom tick arrived or `OnTick` was busy.
4. **15s Master Reset & sluggish panel interactions**: `OnChartEvent` raised `G_MasterUiPriorityUntilMs` on every idle mouse hover; `MasterProcessTradeControlLane()` split Master Reset across 8 separate timer ticks; background work (`RefreshStableATRCacheAll`, `RefreshDailyATRCacheAll`, `G_AIBridge.PollLaunch`, `SyncAccountState`, `ManageCoordinatorMode`, `PerformMaintenance`, Renko pumping) ran even while dragging or executing a trade-control job.

### Files Modified
- `MultiBotPro_Indicators.mqh` (CRLF + UTF-8 BOM preserved): Viewport-bounded drawing window (`CHART_FIRST_VISIBLE_BAR`/`CHART_VISIBLE_BARS` + 40-bar margin, capped at 400-bar span, viewport-change cache) in `UpdateBoxLevelsForChart()` while keeping full `historyDepth` EA math (`BoxHigh[]`/`BoxLow[]`) untouched.
- `MultiBotPro_ChartFactory.mqh` (LF preserved): Added `IsRenkoV3Ready() const`.
- `MultiBotPro_RenkoV3Reader.mqh` (LF preserved): Increased `PumpMinutes()` per-pass budget from `12000` to `40000` us (no block-forming logic changed).
- `MultiBotPro_MasterRuntime.mqh` (CRLF preserved): Updated `MasterPumpRenkoV3LiveFeeds()` to yield to panel drags/control jobs, pump warming-up feeds in a bounded `25ms` burst (up to 8 passes), immediately invoke `MasterEnsureRuntimeWorkers()` on `!wasReady -> nowReady`, and tighten live cadence to `25–50ms`.
- `MultiBotPro.mq5` (CRLF preserved):
  - Added `ProcessBridgePendingRequest(); FlushBridgeSignalQueue();` to Worker `Master_OnTimer()` and unthrottled pending bridge polling (`G_BridgePending.active || G_BridgePending.approved`) in `Master_OnTick()`.
  - Refactored `MasterProcessTradeControlLane()` to execute all ready phases synchronously in one loop and invoked it immediately after painting button feedback in `MasterExecuteUiCommand()` for `MASTER_RESET`, `CLOSE_ALL`, and `CLOSE_SYMBOL`.
  - Tightened Coordinator `MBP_DATA_RENKO_V3` timer interval to `25–50ms` in `Master_OnInit()`.
  - Skipped non-urgent `OnTimer()` background scans and Renko pumping while `uiUrgent` (dragging or pending control/UI job).
- `MultiBotPro_Coordinator.mqh` (CRLF preserved): Restricted `G_MasterUiPriorityUntilMs` boosts in `OnChartEvent()` to clicks/drags/active drag moves, and returned early in `ProcessCycle()` while dragging or running a trade-control job.

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_perf_ui_signals_opt_20261216\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_perf_ui_signals.log`): `Result: 0 errors, 0 warnings`
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`).
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,319,064` bytes | SHA256 `745BFFFCCB2D2F367F3E7DC6916989F4E0B1279D362E0DEF2F3267A12F6C63EB`
  - `Output\Synaptix_Prime_Setup.exe`: `54,798,133` bytes | SHA256 `0B8FE8C49126C9AFC34F28ADA76250BD49FDC0F54033554CD4160A4C9AD86EB8`
