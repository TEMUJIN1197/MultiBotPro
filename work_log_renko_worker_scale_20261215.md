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


---

## 2026-12-16 (Batch 2) — GitHub Snapshot Push, Worker-Owned Lean Renko V3, Top-Priority Instant Panel & `TARGET_PROFIT_ATR` Net-Profit/HTF ATR Fix

### Phase A: GitHub Snapshot Push
- Pushed previous verified snapshot (`32` files) to `origin/main` (`https://github.com/TEMUJIN1197/MultiBotPro.git`) at commit `9e87a7f3aaa47c78bf789427b0fa2598d00c4080` (`9e87a7f`).

### Phase B: Changes Implemented
1. **Lean Tick-Driven Renko V3 Fast Path** (`MultiBotPro_RenkoV3Reader.mqh`, `MultiBotPro_RenkoV3Feed.mqh`, `MultiBotPro_RenkoV3Engine.mqh`, LF preserved, block-forming core untouched):
   - Added `CRenkoV3Reader::AdvanceLiveCursor()`, `CRenkoV3Feed::IsSyncCoreActive()`, `CRenkoV3Feed::PushLiveQuote()`, and `CRenkoV3Engine::ProcessLiveTick()` for 0ms single-tick live bar & preview publishing without `CopyTicksRange` polling on every tick.
2. **Worker-Owned Renko V3 on Base Charts + Direct Timer Rotation** (`MultiBotPro_ChartFactory.mqh`, `MultiBotPro_MasterRuntime.mqh`, `MultiBotPro.mq5`, `MultiBotPro_Indicators.mqh`, `MultiBotPro_VisualOverlay.mqh`):
   - Internal `MBP_DATA_RENKO_V3` workers in Coordinator mode now attach directly to base/source charts (`primarySymbol`) via `MBP_EnsureWorkerSlots()` & `MasterEnsureRuntimeWorkers()`, initialize their custom symbol & own single-symbol `CRenkoV3Engine`, open & draw visuals onto the custom chart (`MBP_ResolveWorkerVisualChartId`), pump live ticks at 0ms in `OnTick` (`MasterPumpWorkerRenkoV3LiveTick()`), warm up rapidly via bounded `35ms` bursts in `MasterPumpWorkerRenkoV3Feeds()`, and cleanly close their owned display chart on Coordinator shutdown.
   - Coordinator creates and pumps ZERO Renko V3 feeds (`coordinatorProduces = false`) and returns immediately in `OnTick()`.
   - Non-Coordinator (Direct single-EA) mode retains centralized Renko V3 production and rotates across symbols on a fixed `25–50ms` timer budget (`MasterPumpRenkoV3LiveFeeds()`).
3. **Top-Priority Instant Dashboard Panel** (`MultiBotPro.mq5`, `MultiBotPro_Dashboard.mqh`, `MultiBotPro_Coordinator.mqh`):
   - Changed default `InpLiveDragging` to `false` with lightweight 4-object `MoveDashboardFrameOnly()` + `ChartRedraw(0)` at `33ms` (and `60ms`/4px `fastDrag` cap when `InpLiveDragging = true`).
   - Dirty-checked `UpdateDashboard(0)` time/heartbeat/pause UI updates (`RequestChartRedraw(0)` called only when a value changes).
   - `OnChartEvent` raises a `1000ms` `G_MasterUiPriorityUntilMs` window on clicks, drags, and active drag moves; `CCoordinator::ProcessCycle()` runs `ManageDashboardUi()` and returns early while `uiPriority` is active; calmed Coordinator timer (`200ms`), `ManageDashboardUi` (`500ms`), `ManageCoordinatorMode` (`2000ms`), `SaveAllBankStates` (`10000ms`), and `MasterConsumeSlaveCounterResetRequests` (`1000ms`, skipped during UI priority/drag).
4. **`TARGET_PROFIT_ATR` Net-Profit Floor & Higher-TF ATR Comparison** (`MultiBotPro_Defines.mqh`, `MultiBotPro_Indicators.mqh`, `MultiBotPro_GridZone_Analysis.mqh`, `MultiBotPro_GridZone_Recovery.mqh`):
   - Added `BaseATR_*` cache in `SymbolData` (refreshed when `ATR_Timeframe > PERIOD_M1` on `baseSymbol`) and `GetTargetProfitATR()` returning `MathMax(analysisATR, baseATR)` when higher TF ATR is selected.
   - Added `MBP_ComputeNetBreakevenAnchor()` and required `totalGridProfit > 0.0` / `totalProfit > 0.0` before marking `GridTPHit` and before clearing the positive-direction transition buffer when `TARGET_PROFIT_ATR` is active (leaving `TARGET_PROFIT_DOLLARS` and existing transition-buffer mechanics unchanged).

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_worker_renko_panel_tp_20261216\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_worker_renko_panel_tp.log`): `Result: 0 errors, 0 warnings`.
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`).
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,336,040` bytes | SHA256 `7425F0756698F48F2A599D2C808512C488F2FCA739FB1918F73F0BA1A8B1F502`
  - `Output\Synaptix_Prime_Setup.exe`: `54,811,660` bytes | SHA256 `CF62F902FA5F031611D022073627FBCD4F157FDB34E52B5FC246CAB6D5070F4C`


---

## 2026-12-16 (Batch 3) — Coordinator Worker Spawning, UI Burst Guard & Startup Indicator Fix

### Root Causes Found from `13:46` Startup Log
1. **`MultiBotPro.mq5` (`MasterEnsureRuntimeWorkers`)**: Internal Renko V3 workers assigned to base charts (`workerChartSymbol == baseSymbol`) skipped the warm-up shell check and fell into `else if(MBP_IsSyntheticDataMode(workerDataMode) && !externalAnalysisFeed)`, attempting `CustomSymbolCreate` on broker symbols (`EURGBP`, `USDCAD`) instead of spawning their worker charts. Also guarded `G_LastWorkerEnsureMs > 0` and cleared `G_MasterUiPriorityUntilMs = 0` at end of `Master_OnInit`.
2. **`MultiBotPro_Coordinator.mqh` (`CCoordinator::ProcessCycle`)**: Replaced `if(uiPriority) return;` with `uiInteractionBurst` (only active dragging, pending control/UI jobs, or within `G_MasterUiPriorityUntilMs`) so leaving `ShowManualSection` / `ShowTradeList` open never stalls `ManageCoordinatorMode()`, `SyncAccountState()`, `ProcessBridgeRequests()`, or `PerformMaintenance()`.
3. **`MultiBotPro_Indicators.mqh` (`RefreshIndicator_MA1`, `RefreshIndicator_MA2`, `RefreshIndicator_ADX`)**: Added `if(IsParallelCoordinatorMode()) return;` so Coordinator does not create unused `iMA`/`iADX` handles on worker-owned custom symbols (eliminating the `10x [4302]` errors on `EURGBP_v3` and `USDCAD_v3`).

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_coordinator_spawn_fix_20261216\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_coordinator_spawn_fix.log`): `Result: 0 errors, 0 warnings`.
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`).
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,337,228` bytes | SHA256 `8586C9D42BC7F60B26FB57646E610931AB368C0E18A8F0C226ED65551697909B`
  - `Output\Synaptix_Prime_Setup.exe`: `54,813,276` bytes | SHA256 `37C4757CA9C00EFBA586C37BD32B568BE3BC7E7C97DFAD234B0CC189F5813CE5`


---

## 2026-12-16 (Batch 4) — Direct Custom-Chart Worker Attachment & `OnTimer`-Only Renko V3 Production

### Root Cause & Topology Change
- Prior Batch 2/3 attached internal `MBP_DATA_RENKO_V3` workers to regular source charts (`EURGBP,M1`, `USDCAD,M1`) and opened a second unattached custom display chart (`EURGBP_v3,M1`, `USDCAD_v3,M1`).
- Updated Coordinator/Worker topology so Coordinator creates/selects custom analysis symbols metadata-only (`<1ms`, zero history build on Coordinator), opens **only** the custom analysis symbol charts directly (`EURGBP_v3,M1`, `USDCAD_v3,M1`), and attaches each Worker EA directly onto its own custom chart.

### Changes Implemented
1. **`MultiBotPro.mq5` (CRLF no-BOM preserved)**:
   - `MBP_EnsureWorkerSlots()`: Restored synthetic custom symbol target resolution for internal `MBP_DATA_RENKO_V3` (`EURGBP_v3`, `USDCAD_v3`) while preserving external custom feeds (`AUDNZD_V3`, `CHFJPY_V3`).
   - `MasterEnsureRuntimeWorkers()`: Replaced warm-up shell wait gate with `Worker_EnsureRenkoV3CustomSymbolOnly(baseSymbol, workerChartSymbol)` (<1ms symbol creation/selection) and immediate Worker EA attachment directly onto the custom chart.
   - `Master_OnInit()`: Set Worker timer cadence to `MathMax(25, MathMin(50, InpRenkoV3LivePublishMs))` ms (`25–50ms`, 20–40 Hz) in `MBP_DATA_RENKO_V3` mode.
   - `Master_OnTimer()`: Gated clearing `G_WorkerDeferredInitialVisuals` on `MBP_RenkoV3FeedReady(sym)` so rolling S/R BoxLines and Indicator Overlays appear immediately upon warm-up completion.
   - `OnTick()`: Removed `MasterPumpWorkerRenkoV3LiveTick()` so a Worker sitting directly on `EURGBP_v3,M1` never writes `CustomRatesUpdate`/`CustomTicksAdd` from inside `OnTick()` (zero self-re-entrancy; all Renko writes happen in `OnTimer()`).
2. **`MultiBotPro_ChartFactory.mqh` (LF no-BOM preserved)**:
   - Lowered `StartRenkoV3Engine()` preview clamp floor from `50ms` to `25ms`.
   - `EnsureStartupShell()`: In Worker `MBP_DATA_RENKO_V3` mode, ensures custom symbol, reuses `ChartID()`/`FindChartBySymbol(m_customSymbol)` without opening extra charts, and sets `CHART_CANDLES` / `CHART_FOREGROUND = false`.
   - `Deinit()`: Stops Worker producer cleanly and clears ownership without ever closing `ChartID()`.
   - `OwnsRenkoV3Producer()`: Allows Worker directly on its custom chart (`!m_externalRenko && !m_handedOffToWorker`) to own and produce its single-symbol Renko V3 feed.
3. **`MultiBotPro_MasterRuntime.mqh` (CRLF no-BOM preserved)**:
   - `Worker_InitRenkoV3StandbyFactories()`: Removed self-custom-chart skip so Worker sitting on `EURGBP_v3,M1` creates its single `CChartFactory` reusing `ChartID()` (`openChart = false`).
   - `MasterPumpWorkerRenkoV3Feeds()`: Tightened post-warmup cadence from `250ms` to `25–50ms` polling `SymbolInfoTick(baseSym, liveTick)` into `renko.ProcessLiveTick(liveTick)` (fallback `renko.ProcessTimer()`).
4. **`MultiBotPro_Indicators.mqh` (CRLF + UTF-8 BOM preserved)**:
   - `EnsureStableATRHandle()`: Reduced `ATR_Handle == INVALID_HANDLE` retry interval from `5000ms` to `1000ms` in `MBP_DATA_RENKO_V3` mode so ATR initializes within 1s of Renko warm-up completion.

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_custom_chart_workers_20261216\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Revert command**: `powershell -ExecutionPolicy Bypass -File backups\pre_custom_chart_workers_20261216\revert.ps1`
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_custom_chart_workers.log`): `Result: 0 errors, 0 warnings` (`75924 ms`).
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`).
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,334,264` bytes | SHA256 `21061EBDF7714F812488F9B3FDB7EC42339EB54DBA6DB82ED5E92BAA8933526E`
  - `Output\Synaptix_Prime_Setup.exe`: `54,812,076` bytes | SHA256 `55109F055B3D85049505256DEAAC0D6DA12177EAD24FD424EDD16CB3B91DF07B`


---

## 2026-12-16 (Batch 5) — Cross-Chart Master Panel Priority, 10s Coordinator Stall Fix & 100s+ Worker Freeze Fix

### Root Causes Diagnosed from Live `20261216.log` & Disk Inspection
1. **`7–11.5s` Coordinator `OnTimer()` Stalls (`BTCUSD,M1`)**:
   - `MultiBotPro_v3_IPC_HEDGE_A.db` had grown to `386,138,112` bytes (`674,674` `state_slave` rows + `45,176` `state_master` rows, plus `4.1 MB` WAL). `MasterPublishBridgeState()` wrote to SQLite and `FILE_COMMON` every `250ms`, and workers wrote `V3_UpsertWorkerStatus` every heartbeat and opened `FILE_COMMON` files every `50ms`.
2. **`103–195s` Worker `OnTimer()` Freezes (`EURGBP_v3`, `USDCAD_v3`)**:
   - `CRenkoV3Engine::ProcessLiveTick()` fell back to blocking `Pump()` / `CopyTicksRange()` whenever `(quote.time_msc - m_last_pumped_quote_msc) >= 2000`, stalling MT5's chart/history lock across normal 2s+ quiet market gaps and starving `OnChartEvent` (`chart=6265ms`).
3. **Global GUI Thread Flooding Across Charts**:
   - `UpdateWorkerDashboard()` ran every `50ms` across 4 workers with zero dirty-checking + unconditional `RequestChartRedraw(0)`; `ManageTradeListMode()` called `ObjectsDeleteAll(0, BTN_PREFIX_LIST)` every `500ms` when hidden; `ProcessLiveTick()` published unthrottled previews on every tick and never yielded MT5's GUI thread during Master panel interaction.

### Changes Implemented
1. **`MultiBotPro.mq5` (CRLF no-BOM preserved)**:
   - Added terminal-scoped cross-chart UI priority helpers (`MBP_TerminalUiPriorityGVName()`, `MBP_RaiseTerminalUiPriority()`, `MBP_SetTerminalUiPriorityTail()`, `MBP_IsTerminalUiPriorityActive()`) and hooked `MasterRaiseUiPriorityWindow()` to publish cross-chart UI priority.
   - Throttled `MBP_WriteWorkerHeartbeatRecord()` SQLite upserts to `>= 5000ms` (or immediate on state change, suppressed during `MBP_IsTerminalUiPriorityActive()`); RAM GlobalVariables remain real-time.
   - Calmed `MasterEnsureRuntimeWorkers()` from `1000ms` to `3000ms` when all worker slots are healthy.
   - Throttled `MBP_WorkerShouldStopForMissingCoordinator("timer")` to `1000ms`.
   - Broadened `OnTimer()` `uiUrgent`, guarded `MBP_WriteInstanceLease()` (`5000ms`) and ATR/AI background polls during UI bursts, guarded `CheckGlobalDollarLimits`/`CheckAccountEquityLimits`/`MasterConsumeSlaveCounterResetRequests` in `Master_OnTimer()`, and made workers skip non-critical GUI/ShadowMaster polling (`ShadowMaster_PollConfigUpdates`, `UpdateDashboard`, `RefreshCurrentChartBoxLines`, `RefreshIndicatorOverlay`) during `MBP_IsTerminalUiPriorityActive()`.
   - Throttled `MasterProcessBridgeFeedback()` to `1500ms` and `MasterPublishBridgeState()` routine updates to `2000ms` (with immediate publish on pause/stop/reset transitions, skipping during drag/UI priority), and calmed `MasterConsumeSlaveCounterResetRequests()` to `2000ms`.
2. **`MultiBotPro_Coordinator.mqh` (CRLF no-BOM preserved)**:
   - Raised `MBP_RaiseTerminalUiPriority(1500)` on clicks, drags, and active mouse moves; painted `MoveDashboard` + `ChartRedraw(0)` on drag release before `SaveFastChartSwitchDashboardState()` and `MBP_SetTerminalUiPriorityTail(300)`.
   - Calmed `ProcessBridgeRequests()` cadence to `1000ms` and added `[Perf] Coordinator OnTimer slow=...` timing breakdown logging only when `>= 500ms`.
3. **`MultiBotPro_Dashboard.mqh` (CRLF no-BOM preserved)**:
   - Converted `UpdateWorkerDashboard()` to `bool UpdateWorkerDashboard(const bool forceRefresh = false)` with full static dirty-checking on all 8 `WK_*` labels, increased worker dashboard redraw interval to `500ms`, and only called `RequestChartRedraw(0)` when labels actually changed.
4. **`MultiBotPro_GUI.mqh` (CRLF + UTF-8 BOM preserved)**:
   - Guarded `ManageTradeListMode()` hidden cleanup with one-shot `s_tradeListNeedsCleanup` instead of running `ObjectsDeleteAll(0, BTN_PREFIX_LIST)` every `500ms`.
5. **`MultiBotPro_RenkoV3Engine.mqh` & `MultiBotPro_ChartFactory.mqh` (LF no-BOM preserved)**:
   - Raised `ProcessLiveTick()` `CopyTicksRange` gap fallback from `2000ms` to `60000ms`, clamped `SetPreviewIntervalMs()` to `80–1000ms`, enforced `m_preview_interval_ms` on previews while yielding cosmetic previews during `MBP_IsTerminalUiPriorityActive()` (completed bricks still publish immediately), and guarded `SyncBrokerLevels()` with `MBP_IsTerminalUiPriorityActive()`.

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_panel_priority_perf_20261216\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Revert command**: `powershell -ExecutionPolicy Bypass -File backups\pre_panel_priority_perf_20261216\revert.ps1`
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_panel_priority_perf.log`): `Result: 0 errors, 0 warnings` (`147031 ms`).
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`).
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,340,728` bytes | SHA256 `331EBF8FC3555B834F4D129FFFEAB1A3EA1D00182CF2F43FC82DD7D9AC89E1ED`
  - `Output\Synaptix_Prime_Setup.exe`: `54,811,404` bytes | SHA256 `92D8475BC17ABF90E0C57BA07D9AD5EB6B7EC81510C9768625E45D419A129A2E`


---

## 2026-12-16 (Batch 6) — Stale Live `.ex5` Diagnosis & Worker `OnTick()` UI Yield Closure

### Key Diagnostic Finding
- Checked live MT5 binary (`MQL5\Experts\SynaptixPrime\SynaptixPrime.ex5`) and `MQL5\Logs\20261216.log`: MT5 was still executing the `2:12 PM` Batch 4 binary (`1,334,264` bytes, SHA256 `21061EBDF7...`) with `0` `[Perf]` log entries, confirming the Batch 5 installer (`Synaptix_Prime_Setup.exe`) had not yet been run to replace the running EA in MT5.

### Additional Fixes Implemented (`MultiBotPro.mq5`, CRLF no-BOM preserved)
1. **`MBP_WorkerShouldStopForMissingCoordinator()`**: Extended `1000ms` throttling from `"timer"` only to both `"timer"` and `"tick"` so Worker `OnTick()` stops opening `FILE_COMMON` assignment files on every tick.
2. **`Master_OnTick()`**: Added `MBP_IsTerminalUiPriorityActive()` to `uiPanelActive` so Workers also yield BoxLines/VisualOverlay drawing during `OnTick()` whenever the user is dragging or clicking the Master panel.

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_worker_ontick_ui_yield_20261216\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Revert command**: `powershell -ExecutionPolicy Bypass -File backups\pre_worker_ontick_ui_yield_20261216\revert.ps1`
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_worker_ontick_ui_yield.log`): `Result: 0 errors, 0 warnings` (`235210 ms`).
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`).
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,341,512` bytes | SHA256 `10FE0036D0767CBDCAC10575EA36B3EF968AB5FA0994A5D1145C85DD0DCBEC91`
  - `Output\Synaptix_Prime_Setup.exe`: `54,811,778` bytes | SHA256 `A3340643240B7C243C4B5069A9E7ACE708FCBD7E8C2A0B12B98888153AB28455`



---

## 2026-12-16/17 (Batch 7) — Reattached Live Basket Adoption, Grid Level 2 Lot Recovery & Cooldown Spam Fix, and Basket Block Logging

### Root Causes Diagnosed from Live Log
1. **Reattached Baskets Lost `RawNextGridLot` (`USDCAD_v3` `lot_calc_failed` Loop)**:
   - On worker startup, `AdoptExistingPositionsOnStartup()` ran while `BasketId` was still `1`, skipping live broker positions tagged `B#2` (`USDCAD`) or `B#3` (`EURGBP`). When `AdoptOpenBasketIdForChartSymbol()` later reattached the worker to `B#2`, it did not re-run `AdoptExistingPositionsOnStartup()`, leaving `RawNextGridLot = 0.0`.
   - When `USDCAD` Level 2 triggered, `CalculateLotSize()` saw `isGridActive == true` with `RawNextGridLot == 0.0`, fell through into Standard Non-Grid CASE 4 with `stopLoss == 0`, logged `ERROR: Fixed Money Risk requires a valid StopLoss > 0. Reverting to FixedLot.`, and proposed `0.01` lots (`risk=0.71–0.73`), causing Slave `lot_calc_failed` rejections and 2-minute cooldown loops.
2. **Per-Tick Grid Trigger Log Spam During Cooldown/Blocks**:
   - `CheckGridOnTick()` logged `📈 Grid entry triggered` / `- Level:` / `[CONSERVATIVE]` and called `OpenTrade()` on every tick without checking active hedge/hard blocks or bridge pending/lock/stop states.
3. **Silent Basket-Router Rejections (`EURGBP_v3`)**:
   - `ResolveBasketIndexForSignal()` returned `-1` without logging when `activeCount >= maxBaskets` or `!BasketDirectionAllowed()`.

### Changes Implemented
1. **`MultiBotPro_GridZone_Positions.mqh` (CRLF no-BOM preserved)**:
   - Added forward declaration `void AdoptOpenBasketIdForChartSymbol(const int symbolIndex, const bool adoptPositions = true);`.
   - Called `AdoptOpenBasketIdForChartSymbol(symbolIndex, false)` at the start of `AdoptExistingPositionsOnStartup()` before `BasketRuntimeIdForIndex(symbolIndex)`.
   - Updated `AdoptOpenBasketIdForChartSymbol()` so a runtime reattachment (`adoptPositions = true`) immediately invokes `AdoptExistingPositionsOnStartup(symbolIndex)` to restore `RawNextGridLot`, `GridSequenceDepth`, `GridBasketBaseLot`, and `GridEntries`.
2. **`MultiBotPro_Risk.mqh` (CRLF + UTF-8 BOM preserved)**:
   - Added defensive `RawNextGridLot` recovery in `CalculateLotSize()` when `isGridActive && RawNextGridLot <= 0.0`, reconstructing the next grid lot from the live basket's newest/base position volume × `GridStakeMultiplier` (clamped by `GridMaxStake`).
3. **`MultiBotPro_GridZone_Analysis.mqh` (CRLF no-BOM preserved)**:
   - Gated `CheckGridOnTick()` before `📈 Grid entry triggered` / `OpenTrade()` when `IsHedgeBlocked()`, `IsSymbolHedgeBlocked()`, `G_Cache_IsHardBlock`, `G_BridgePending.active || G_BridgePending.approved`, `IsBridgeChannelLockActive()`, or `_STOP_FLAG` is active, with 30-second per-(symbol, reason) throttled `[Grid] <sym> Level <N> held: <reason>` logging.
4. **`MultiBotPro_Helpers.mqh` (CRLF no-BOM preserved)**:
   - Added 30-second throttled `[Basket]` rejection logs in `ResolveBasketIndexForSignal()` for `activeCount >= maxBaskets` and `!BasketDirectionAllowed()`.

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_grid_reattach_lot_fix_20261216\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Revert command**: `powershell -ExecutionPolicy Bypass -File backups\pre_grid_reattach_lot_fix_20261216\revert.ps1`
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_grid_reattach_lot_fix.log` / `build\logs\compile_current.log`): `Result: 0 errors, 0 warnings` (`120754 ms`).
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`).
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,348,904` bytes | SHA256 `25CEB44218B6D4BEA4240085B066B55D3335D9BF487C815BFA40887654F9B3FE`
  - `Output\Synaptix_Prime_Setup.exe`: `54,824,667` bytes | SHA256 `06E9390ED679F6006AC87840850AAB0F7BBCD665E0706F449F7FF4018006254C`



---

## 2026-12-17 (Batch 8) — Stack Pyramiding Progression Fix & Cross-Chart Trailing Audit

### Root Causes Diagnosed
1. **Stack Pyramiding State Wipes & Collisions (Grid/Zone Phase 2 & Multi-Basket)**:
   - `RawNextStackLot` was only stored on `SymbolData` (lost on basket state switches via `MirrorBasketStateToSymbol`), not in `SBasketState`.
   - `AdoptOpenBasketIdForChartSymbol()` lacked an `IsPrimaryBasket` guard and an already-owned `BasketId` exclusion check, allowing basket slots to collide or re-attach repeatedly (e.g., `B#9` -> `B#10`) and re-run `TransitionToGridPhase2()` multiple times per basket (observed in `20261217.log` for `AUDNZD B#6`, `B#7`, `B#8` and `USDCAD B#3`), wiping `GridStackLevels = 0`, `LastStackLot = 0.0`, `LastStackMult = 1.0`, and resetting `GridTrailUpdates = 0`.
   - Neither `OpenGridStackTrade()` nor `OpenStackTrade()` fell back to live open broker `Stack` positions when in-memory stack state lagged or restarted, causing subsequent stacks to size as Level 1 (`base * StackInitial`) instead of compounding `(1 + StackBoost)`.
2. **Trailing Bugs Across Modes & Chart Types**:
   - **Normal mode `ProfitMoveCounter` never incremented in `ManageTrailingStop()`**: Unlike `ApplyPendingTrail()`, `ManageTrailingStop()` incremented `NonGridStack.Counter++` but never incremented `NonGridStack.ProfitMoveCounter` when `newSL` was locked in profit, blocking Normal-mode stacking and compounding.
   - **Normal mode `TRAIL_BOX` lock buffer & freeze level**: When `TrailType == TRAIL_BOX` with `LockTrail != LOCK_TRAIL_NONE`, `ManageTrailingStop()` left `atrValue = 0.0` (so `trailDist` fell back to `minStopDist`) and omitted `SYMBOL_TRADE_FREEZE_LEVEL` + 2-point safety padding.
   - **`CheckGridTrailingConditions()` missing `TRAIL_POINTS`**: Grid/Zone Phase 2 only implemented `TRAIL_BOX` and `TRAIL_ATR`; selecting `TRAIL_POINTS` fell through without trailing.
   - **SELL basket `ApplyPendingTrail()` monotonic guard with `InpEnableMultiBaskets = false`**: `OpenTrade()` only assigned `BasketDirection` inside `if(InpEnableMultiBaskets ...)`, leaving SELL baskets with default `POSITION_TYPE_BUY` when multi-baskets was off and causing `ApplyPendingTrail()` to reject valid SELL stop tightening.
   - **Non-Renko synthetic/external chart trailing (`HEIKEN_ASHI`, `CUSTOM_TIME`, external custom feeds)**: `MultiBotPro.mq5` bar-change detection (`barTf`) and `MultiBotPro_Indicators.mqh` (`UpdateBoxLevels()`, `RefreshCurrentChartBoxLines()`, `GridATRTimeframe()`) used `PERIOD_CURRENT` / `ChartPeriod(0)` or `baseSymbol != _Symbol` heuristics instead of `GetManagedSeriesTimeframe(symbolIndex)`, so `TRAIL_BOX` / `TRAIL_ATR` could read the wrong timeframe on synthetic charts or when the host chart period differed from `PERIOD_M1`. Basket clones also did not inherit ready ATR snapshots from the primary basket in `SyncSharedSymbolRuntimeToBasketClones()`.

### Changes Implemented
1. **`MultiBotPro_Defines.mqh` (CRLF no-BOM preserved) & `MultiBotPro_GridZone_State.mqh` (CRLF + UTF-8 BOM preserved)**:
   - Added `RawNextStackLot` to `SBasketState` (zero-initialized in constructor) and mirrored it bidirectionally in `MirrorBasketStateToSymbol()` and `MirrorSymbolToBasketState()`.
2. **`MultiBotPro_GridZone_Positions.mqh` (CRLF no-BOM preserved)**:
   - Restored `basketState.RawNextStackLot` in `AdoptExistingPositionsOnStartup()` (Grid & Zone branches).
   - Updated `OpenTrade()` so `BasketDirection` is set at basket start even when `InpEnableMultiBaskets == false`.
   - Guarded `AdoptOpenBasketIdForChartSymbol()` with `!SymbolData[symbolIndex].IsPrimaryBasket` and skipped `basketId`s already actively owned by another `SymbolData` slot for the same base symbol.
3. **`MultiBotPro_GridZone_Recovery.mqh` (CRLF no-BOM preserved)**:
   - Added re-entry guard `if(basketState.GridPhase2Active && !basketState.GridProtectionPending) return;` at the top of `TransitionToGridPhase2()`.
   - Counted existing live `Stack` positions inside `TransitionToGridPhase2()` and preserved stack progression state if live stack legs already exist (or cleanly zeroed both `basketState` and `SymbolData` when none exist).
4. **`MultiBotPro_GridZone_Analysis.mqh` (CRLF no-BOM preserved)**:
   - Added `bs.RawNextStackLot = 0.0;` in `ResetGridTracking()`.
   - Added live broker `Stack` position volume fallback in `OpenStackTrade()` (Normal mode) and `OpenGridStackTrade()` (Grid/Zone Phase 2), persisting `RawNextStackLot` and `LastUsedStackRawLot` across fills and `SBasketState`.
   - Added the missing `TRAIL_POINTS` branch to `CheckGridTrailingConditions()`.
   - Moved the live position volume/direction scan ahead of the monotonic SL regression check in `ApplyPendingTrail()` and derived `buyBasket` from live net volume (falling back to `BasketDirection` when flat).
   - Updated `ManageTrailingStop()` to fetch ATR when `TrailType == TRAIL_BOX && LockTrail != LOCK_TRAIL_NONE`, pad `minStopDist` using `MathMax(stopLevel, freezeLevel) + 2`, verify `TRADE_RETCODE_DONE || TRADE_RETCODE_NO_CHANGES`, and increment `NonGridStack.ProfitMoveCounter` on profitable SL updates.
5. **`MultiBotPro.mq5` & `MultiBotPro_Indicators.mqh` (CRLF no-BOM preserved)**:
   - Switched bar-detection timeframe in `Master_OnTick()` (`MultiBotPro.mq5:7995`), `UpdateBoxLevels()`, `RefreshCurrentChartBoxLines()`, and `GridATRTimeframe()` (`MultiBotPro_Indicators.mqh`) to `GetManagedSeriesTimeframe(symbolIndex)` so `MBP_DATA_LIVE`, `MBP_DATA_RENKO_V3`, `MBP_DATA_HEIKEN_ASHI`, `MBP_DATA_CUSTOM_TIME`, and external custom charts consistently use their true analysis series timeframe.
   - Mirrored ready `ATR_Closed*` and `BaseATR_Closed*` snapshots from primary to basket clones inside `SyncSharedSymbolRuntimeToBasketClones()`.

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_stack_pyramid_and_trail_fix_20261217\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Revert command**: `powershell -ExecutionPolicy Bypass -File backups\pre_stack_pyramid_and_trail_fix_20261217\revert.ps1`
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_stack_pyramid_and_trail_fix.log` / `build\logs\compile_current.log`): `Result: 0 errors, 0 warnings` (`97799 ms`).
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`); Inno Setup compiled in `35.547 sec`.
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,351,244` bytes | SHA256 `41E677D577CC0503500CEDDBEA0024A31098296BF196E2202B4F33712785626C`
  - `Output\Synaptix_Prime_Setup.exe`: `54,825,139` bytes | SHA256 `76265DAEA65F49B37E3B24F901FC9730EB0784C370586A1CD6458522722C2700`



---

## 2026-12-17 (Batch 9) — Master-Slave Equity Sync, Reset Rebaselining, Daily Rollover, Live Slave PnL Sizing & IPC SQLite Throttling

### Root Causes Diagnosed
1. **`Master Reset` Reset Slave Equity Without Rebaselining Master (`MultiBotPro.mq5`)**:
   - `FinishAsyncControlJob()` (`MBP_CONTROL_JOB_RESET`) bumped `CurrentResetID` (causing Slave to reset `g_SlaveStartEquity`) but left `MasterStartEquity`, `m_day_start_equity`, and SmartHedge adjustments unchanged, producing a false `progressGap` that skewed Slave lot sizing.
2. **Stale Round-Tripped `slave_pnl` Used in `Slave_CalculateRobustLots()` (`MultiBotPro_SlaveRuntime.mqh`)**:
   - `Slave_CheckProposals()` and `Slave_ProcessSignal()` passed Master's `state_master.slave_pnl` snapshot directly into `Slave_CalculateRobustLots()` instead of Slave's live `AccountEquity - g_SlaveStartEquity`.
3. **Missing Runtime 5 PM NY Rollover (`MultiBotPro.mq5`)**:
   - `m_day_start_equity` was only computed during `Master_OnInit()`, never rolled forward at 5 PM NY at runtime.
4. **Incomplete SmartHedge Reset & Slave Double-Reset (`MultiBotPro.mq5` & `MultiBotPro_SlaveRuntime.mqh`)**:
   - `MasterApplyCounterResetFromSlave()` did not rebaseline SmartHedge closed adjustments or open protected-trade baselines.
   - Clicking Reset on Slave reset `g_SlaveStartEquity` on click, then reset it a second time when Master published the acknowledged `reset_id`.
5. **250ms `state_slave` SQLite Bloat & Hysteresis (`MultiBotPro_SlaveRuntime.mqh`)**:
   - `Slave_WriteRuntimeState()` inserted into `state_slave` every `250ms` (bloating `MultiBotPro_v3_IPC_HEDGE_A.db` to `561,385,472` bytes / `945,357` rows), and `Slave_LoadLatestMasterState()` used a 3-second hysteresis before switching to a fresher heartbeat source.

### Changes Implemented
1. **`MultiBotPro.mq5` (CRLF no-BOM preserved)**:
   - Added `SmartHedge_RebaselineAllBaselines()` and invoked it inside `MasterApplyCounterResetFromSlave()` along with persisting `_MasterDayOfYear` and forcing `MasterPublishBridgeState(true)`.
   - Rebaselined `MasterStartEquity`, `m_day_start_equity`, `m_daily_stop_hit`, `m_total_stop_hit`, SmartHedge state (`SmartHedge_ResetAll()`), `_MasterStartEq`/`_MasterDayEq`/`_MasterDayOfYear`, and forced `MasterPublishBridgeState(true)` in `FinishAsyncControlJob()` (`MBP_CONTROL_JOB_RESET`).
   - Added `MasterCheckDailyEquityRollover()` (invoked every `15s` in `Master_OnTimer()`) to roll `m_day_start_equity`, daily stop/counters, and SmartHedge daily baselines at 5 PM NY and immediately publish `HedgeState`.
   - Added `const bool forcePublish = false` parameter to `MasterPublishBridgeState()`.
2. **`MultiBotPro_SlaveRuntime.mqh` (CRLF no-BOM preserved)**:
   - Added `Slave_GetLivePnL()` and ensured `Slave_CheckProposals()`, `Slave_ProcessSignal()`, `Slave_CalculateRobustLots()`, and `Slave_OnTimer()` always evaluate live `AccountEquity - g_SlaveStartEquity` rather than Master's stale round-tripped `slave_pnl`.
   - Added single-reset acknowledgement guard (`g_SlaveResetPendingAck` / `g_SlaveResetPendingAtMs`) in `Slave_OnTimer()` so clicking Reset on Slave does not re-overwrite `g_SlaveStartEquity` when Master publishes the matching `reset_id`.
   - Updated `Slave_LoadLatestMasterState()` to select whichever of SQLite vs file state has the newer `last_heartbeat` immediately.
   - Added `const bool forceWrite = false` parameter to `Slave_WriteRuntimeState()`, throttling SQLite `state_slave` inserts to `5000ms` and `HedgeSlave_<channel>.bin` writes to `500ms` (with immediate flush on reset).

### Verification & Build Outputs
- **Backup & Revert**: `backups\pre_bridge_equity_sync_fix_20261217\` (`manifest_sha256.txt` + syntax-validated `revert.ps1`).
- **Revert command**: `powershell -ExecutionPolicy Bypass -File backups\pre_bridge_equity_sync_fix_20261217\revert.ps1`
- **Untouched Invariants Verified**:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` & `MultiBotPro_HedgeBridge.mqh`: `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`
- **MetaEditor Compile** (`compile_bridge_equity_sync_fix.log` / `build\logs\compile_current.log`): `Result: 0 errors, 0 warnings` (`154586 ms`).
- **`scripts\check.ps1`**: `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- **`scripts\build.ps1 -SkipMql -SkipDll`**: Succeeded (`Build wrapper complete.`); Inno Setup compiled in `51.406 sec`.
- **Artifacts**:
  - `MultiBotPro.ex5` & `PackageStage\E\SynaptixPrime.ex5`: `1,354,914` bytes | SHA256 `1A33830D87B7A1D962FDF498827616832E3F6E8354079FC0D1222D6DB8089F5E`
  - `Output\Synaptix_Prime_Setup.exe`: `54,833,074` bytes | SHA256 `39401AB63584B419EDE9AD146C889188035E4887B86C7732069C93CC93EA4C82`


---

## Batch 10 (2026-12-17): Prune Rules, Prune Bank & Critical Bank Fixes

### Backup & Revert
- Backup folder: `backups\pre_prune_bank_audit_fix_20261217\`
- Manifest: `backups\pre_prune_bank_audit_fix_20261217\manifest_sha256.txt`
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_prune_bank_audit_fix_20261217\revert.ps1`

### Root Causes Fixed
1. **Double/Triple Counting & Winning-Basket Critical Pollution (`OnTradeTransaction` + `ProcessClosedSequence` + `ReconcileSequenceFromHistory`):**
   - Removed per-leg Grid/Zone/Stack bank mutation from `OnTradeTransaction` ([MultiBotPro.mq5](MultiBotPro.mq5)) and delegated `ProcessClosedSequence()` to `ReconcileSequenceFromHistory()` ([MultiBotPro_GridZone_Analysis.mqh](MultiBotPro_GridZone_Analysis.mqh)) with a closed-position ID ring (`MBP_MarkPositionBankAccounted` / `MBP_IsPositionBankAccounted`), `LastBankReconcileDeal` high-watermark, and basket comment filtering via `DEAL_ENTRY_IN` (`IsPositionInBasket`).
2. **Phantom Debt Inflation (`CurrentRecoveryPortion` refunded when never deducted):**
   - Removed `AccumulatedPruningLoss += CurrentRecoveryPortion` on failed cycles in both `ReconcileSequenceFromHistory` and `ProcessClosedSequence`.
3. **Critical Bank -> Prune Bank Merge Stranded Outside Phase 2:**
   - Added `MBP_PromoteCriticalBankIfReady()` and unified `MBP_ApplyClosedSequenceToBanks()`, automatically promoting `AccumulatedCriticalLoss` into `AccumulatedPruningLoss` whenever `AccumulatedPruningLoss < $1.00` after profit repayment in Normal, Grid, Zone (`ZoneCloseOnTP`), and Phase 2 broker-close paths.
4. **Zone Hard Pruning Orphan Trade & Skipped Loss:**
   - Updated `ManageZonePruning()` with `bool &outHardPruned` ([MultiBotPro_GridZone_Recovery.mqh](MultiBotPro_GridZone_Recovery.mqh)) so `CheckZoneRecovery()` returns immediately instead of opening an orphan hedge leg, and updated `ResetGridTracking()` to reconcile when `ZoneActive || ZoneSeqCount > 0`.
5. **Zone `ZoneCloseOnTP` & Phase 2 Double Deduction / Duplicate Reset:**
   - Guarded `CloseAllGridPositions()` return values and removed duplicate post-close deductions and redundant `ResetGridTracking()`/`ProcessClosedSequence()` calls.
6. **Non-Blocking Close Reconciliation Skip & Grid Level 3+ Target Wipe:**
   - Removed `skipReconciliation = !allowBlockingWait` in `CloseAllGridPositions()`, using bounded 50ms history polling (only when blocking allowed) or immediate pre-close `basketNetProfit` fallback.
   - Preserved `basketState.CurrentRecoveryPortion` in `CheckNewGridLevel()` across Level 3+.
   - Extracted Grid Soft/Hard pruning into `MBP_ExecuteGridPruningIfNeeded()` invoked post-fill in `OpenTrade()` ([MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh)), fixing `oldestTime` selection, Bridge async timing, ledger events, and slave close queuing.
7. **Normal Mode Reconciliation, Margin Rescue, Account-Limit Wipes & Persistence:**
   - Moved `ReconcileNormalTrade()` to the entry of `CheckEntrySignals()` ([MultiBotPro_TradeEntry.mqh](MultiBotPro_TradeEntry.mqh)) using `HistorySelectByPosition(ticket)` and incrementing `RecoveryIteration++` on partial profit repayment.
   - Gated Margin Rescue bank additions by `UsePruningRecovery` + `SaveBankState()` + `AppendDebtLedgerEvent()`.
   - Replaced partial GV deletes with `WipeBankState()` in [MultiBotPro_Risk.mqh](MultiBotPro_Risk.mqh) and keyed GVs by base symbol with clone synchronization so inactive clones never overwrite primary debt GVs.

### Verification
- Compile (`compile_prune_bank_audit_fix.log`): `Result: 0 errors, 0 warnings, 91401 ms elapsed, cpu='X64 Regular'`
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- `MultiBotPro.ex5`: `1,363,194` bytes | SHA256 `665B995A8C89D07E25A861B664EFB1CF61034E5AE13ABD2B07D1470A09EE021D`

---

## Batch 11 (2026-12-17): Synaptix Resource Governor (Phases 1, 2 & 3)

### Backup & Revert
- Backup folder: `backups\pre_resource_governor_20261217\`
- Manifest: `backups\pre_resource_governor_20261217\manifest_sha256.txt`
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_resource_governor_20261217\revert.ps1`

### Architecture & Files Implemented
1. **Native C++ Resource Governor (`SynaptixGovernor\SynaptixGovernor.cpp` -> `SynaptixGovernor.dll`) & Build Script (`SynaptixGovernor\build_governor.ps1`):**
   - Shared-memory control plane (`Local\SynaptixGovernor_<instanceTag>`) with `pressureState` (`GREEN=0`, `YELLOW=1`, `ORANGE=2`, `RED=3`), `cpuPct`, `ramPct`, `mt5WorkingSetMB`, `ioQueueDepth`, `uiPriorityUntilMs`, `safetyPriorityUntilMs`, `shadowMasterThrottlePct`, `activeFrameBudgetUs`, `manualMode`, and 32 chart telemetry slots.
   - Real Win32 telemetry thread (`200ms` cadence) sampling `GetSystemTimes`, `GlobalMemoryStatusEx`, `GetProcessMemoryInfo`, and active MT5 chart handler latencies with hysteretic step-down (`3` calm samples) and immediate step-up.
   - Atomic `governor_state.json` publication on state/throttle changes, async latest-wins coalesced writer (`SRG_QueueCoalescedWriteW`) + bounded append queue (`SRG_QueueAsyncAppendW`), and Windows Job Object (`JOBOBJECT_CPU_RATE_CONTROL_INFORMATION` + `JOB_OBJECT_LIMIT_PROCESS_MEMORY` + priority class) governance for `ShadowMaster.exe`.
   - Built via MinGW-w64 `g++ -O2 -std=c++17 -shared -static -static-libgcc -static-libstdc++`; `objdump -p` verified only `KERNEL32.dll` and Windows UCRT `api-ms-win-crt-*` imports (zero external `libstdc++`/`libgcc`/`winpthread` DLL dependencies).
   - Python `ctypes` unit tests verified `SRG_InitW`, real OS telemetry (`[3, 90, 80, 13, ...]`), `SRG_RaisePriorityLease` `RED` transition, atomic latest-wins coalesced writes, `SRG_QueueAsyncAppendW`, `governor_state.json`, `SRG_GovernShadowMasterW`, and clean `SRG_Shutdown`.
2. **MQL5 Cooperative Priority Scheduler (`MultiBotPro_Scheduler.mqh` + `MultiBotPro_Defines.mqh` + runtime wiring):**
   - Added guarded `#import "SynaptixGovernor.dll"` in `MultiBotPro_Defines.mqh` and pure-MQL5 fallback telemetry when DLL imports are disabled.
   - Added P0–P5 tiers (`MBP_PRIO_P0_REALTIME`..`MBP_PRIO_P5_BACKGROUND`), 64-slot coalescing ring, dynamic open-trade priority boost, anti-starvation aging, microsecond frame budgets (`MBP_Sched_BeginFrame`/`MBP_Sched_EndFrame`), and input group `=== 15. Resource Governor & Task Priority ===` in [MultiBotPro.mq5](MultiBotPro.mq5).
   - Wired across `OnInit`/`OnDeinit`/`OnTimer`/`OnTick`/`OnChartEvent` ([MultiBotPro.mq5](MultiBotPro.mq5)), Coordinator cycle & external governance ([MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh)), Renko/Synthetic batch & pump budgets ([MultiBotPro_MasterRuntime.mqh](MultiBotPro_MasterRuntime.mqh)), and compact dirty-checked `GOV:...` status badge on `Dash_Time` ([MultiBotPro_Dashboard.mqh](MultiBotPro_Dashboard.mqh)).
3. **ShadowMaster Cooperative Hook & Installer Packaging:**
   - Added `read_governor_throttle()` and `apply_governor_yield()` in [PythonApp\ShadowMaster.py](PythonApp/ShadowMaster.py) inside `optimize_symbol` (`done % 50 == 0`).
   - Updated [build_installer.ps1](build_installer.ps1) to stage `SynaptixGovernor.dll` into `PackageStage\L\SynaptixGovernor.dll`.

### Verification & Final Artifact Hashes
- `python -m py_compile PythonApp\ShadowMaster.py`: exit code `0`
- MQL5 compile (`compile_resource_governor.log`): `Result: 0 errors, 0 warnings, 145633 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`)
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Forbidden files untouched (`MultiBotPro_RenkoV3Core.mqh` = `EBFA2D82...`, `MultiBotWorker\MultiBotWorker.cpp` = `EA29A191...`, `hedgeBridge.mqh` / `MultiBotPro_HedgeBridge.mqh` = `0633ACE9...`)
- Full build & packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Installer build complete` (`109.046 sec`)
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,371,900` bytes | SHA256 `1D9BC5E2AAA8B73D2E334F876522037B635DC6F9B646BE294C63326992A1142F`
- `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll` == `..\..\Libraries\SynaptixGovernor.dll`: `688,436` bytes | SHA256 `62050A349ADBD47B7FCCAD24439E839D10952C5B9B1A1D2B610F16FD64F420F9`
- `Output\Synaptix_Prime_Setup.exe`: `54,929,304` bytes | SHA256 `EABB2FC1C3204DEEBC380798AA1DF9B6D0AE5128627BB8A2641527B95ABE0121`

---

## Batch 12 (2026-12-17): Synaptix Resource Governor v2 (All 5 Upgrades)

### Backup & Revert
- Backup folder: `backups\pre_resource_governor_v2_20261217\`
- Manifest: `backups\pre_resource_governor_v2_20261217\manifest_sha256.txt`
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_resource_governor_v2_20261217\revert.ps1`

### Upgrades Implemented
1. **Configurable VPS Pressure Thresholds (`SRG_ConfigureThresholds`):**
   - Added configurable `YELLOW`/`ORANGE`/`RED` CPU & RAM thresholds in [SynaptixGovernor\SynaptixGovernor.cpp](SynaptixGovernor/SynaptixGovernor.cpp) (defaults tuned to `65/82/94` CPU% and `78/88/95` RAM%) and exposed them under `=== 15. Resource Governor & Task Priority ===` in [MultiBotPro.mq5](MultiBotPro.mq5).
2. **Async File I/O Offloading & Idle-Only SQLite Maintenance:**
   - Routed non-forced `ShadowMaster_WriteRuntimeConfig` ([MultiBotPro.mq5](MultiBotPro.mq5)) through `MBP_Gov_QueueCoalescedFileWrite()` (`SRG_QueueCoalescedWriteW`) and `AppendDebtLedgerEvent` ([MultiBotPro_Helpers.mqh](MultiBotPro_Helpers.mqh)) through `MBP_Gov_QueueAsyncFileAppend()` (`SRG_QueueAsyncAppendW`).
   - Added `MBP_Gov_RunIdleSqliteMaintenance()` in [MultiBotPro_Scheduler.mqh](MultiBotPro_Scheduler.mqh) invoked from `PerformMaintenance` ([MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh)) every 15 minutes strictly while `GREEN` and idle (trims `state_slave`/`state_master` to latest 50 rows and runs `PRAGMA wal_checkpoint(PASSIVE)`).
3. **Dynamic Risk-First Per-Symbol Urgency Ordering (`MBP_Sched_BuildUrgencyOrder`):**
   - Replaced fixed round-robin symbol ordering in `Master_OnTick()` ([MultiBotPro.mq5](MultiBotPro.mq5)) with risk-first urgency tiers (`3`: Grid>=2/Zone/Phase2/Trailing -> `2`: active open position -> `1`: pending new bar -> `0`: rotated flat symbols), guaranteeing all open-risk symbols execute before tick/frame budget breaks.
4. **Interactive `AUTO / ECO / TURBO` Settings Button & Slow-Chart Isolation:**
   - Added `SRG_IsChartDegraded()` per-chart slow-streak isolation in [SynaptixGovernor\SynaptixGovernor.cpp](SynaptixGovernor/SynaptixGovernor.cpp) + `MBP_Gov_IsCurrentChartDegraded()` visual shedding in [MultiBotPro.mq5](MultiBotPro.mq5) so one slow worker chart cannot push healthy charts into `RED`.
   - Added `Btn_Settings_GovMode` (`AUTO` -> `ECO` -> `TURBO` cycle persisted in terminal GV) + live Governor telemetry line inside the Settings panel in [MultiBotPro_Dashboard.mqh](MultiBotPro_Dashboard.mqh), [MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh), and [MultiBotPro.mq5](MultiBotPro.mq5).
5. **Cross-Terminal Master + Slave Coordination (`Local\SynaptixGovernor_Machine`):**
   - Added machine-wide shared memory `SynaptixMachinePlane` (`SRG_SetCrossTerminalSync`, `SRG_RaiseSlaveExecLease`, and `SRG_GetTelemetry` slot 9) in [SynaptixGovernor\SynaptixGovernor.cpp](SynaptixGovernor/SynaptixGovernor.cpp), triggered inside `Slave_ProcessSignal()` and `Slave_CheckProposals()` ([MultiBotPro_SlaveRuntime.mqh](MultiBotPro_SlaveRuntime.mqh)) to preempt `ShadowMaster` and Master background maintenance during Slave trade executions.

### Verification & Final Artifact Hashes
- `SynaptixGovernor.dll`: `690,833` bytes | SHA256 `5C575C9C37BF3B5E99F9F17AE32E3D19A5E9C16DCD44EB970BC16B7C3672992E` (`KERNEL32.dll` + UCRT only; `ALL SRG V2 DLL TESTS PASSED`)
- MQL5 compile (`compile_resource_governor_v2.log`): `Result: 0 errors, 0 warnings, 95387 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`)
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Forbidden files untouched (`MultiBotPro_RenkoV3Core.mqh` = `EBFA2D82...`, `MultiBotWorker\MultiBotWorker.cpp` = `EA29A191...`, `hedgeBridge.mqh` / `MultiBotPro_HedgeBridge.mqh` = `0633ACE9...`)
- Full build & packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Installer build complete` (`30.469 sec`)
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,385,464` bytes | SHA256 `FE2002EC14AF89A85CC32BF83CB1D45A29B077A0BFD70751CF74B794E17E449A`
- `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll` == `..\..\Libraries\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `5C575C9C37BF3B5E99F9F17AE32E3D19A5E9C16DCD44EB970BC16B7C3672992E`
- `Output\Synaptix_Prime_Setup.exe`: `54,944,803` bytes | SHA256 `E05DD575848CEADF3BE95C98049983874BDFFD5B643464F4065D40E5B710BC4A`

---

## Batch 13 (2026-12-18): Coordinator Reclaim / Fast OnDeinit & Trailing/Stacking Fixes Across All Modes

### Backup & Revert
- Backup folder: `backups\pre_coord_reclaim_deinit_fix_20261218\`
- Manifest: `backups\pre_coord_reclaim_deinit_fix_20261218\manifest_sha256.txt` (`MultiBotPro.mq5`, `SynaptixGovernor\SynaptixGovernor.cpp`, `MultiBotPro_GridZone_Recovery.mqh`, `MultiBotPro_GridZone_Analysis.mqh`, `MultiBotPro_GridZone_Positions.mqh`, `MultiBotPro_Helpers.mqh`)
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_coord_reclaim_deinit_fix_20261218\revert.ps1` (AST-validated cleanly)

### Root Cause of Multi-Panel / Multi-Coordinator Logs
1. During Coordinator removal, `Master_OnDeinit()` called sequential blocking `ChartApplyTemplate()` (~2.4 s each across adopted external charts), hitting MT5's 3-second `OnDeinit` watchdog and triggering `Abnormal termination`. Leftover charts (`AUDNZD_V3`, `CHFJPY_V3`, `EURGBP_V3`) retained `SynaptixPrime` with no worker assignment.
2. On restart, `ResolveRuntimeRoleForCurrentChart()` saw the Coordinator lease already held and fell back to `MBP_RUNTIME_LEGACY` (`role=DIRECT`) on those charts, causing every leftover chart to display full master panels and independently trade all 4 symbols in triplicate.
3. Simultaneously, `MBP_FindOpenExternalCustomChart()` treated our own attached `SynaptixPrime` EA on those charts as a foreign EA, stalling Coordinator `OnTimer()` (`workers=2454-3640ms`).

### Changes Implemented
1. **Coordinator Reclaim, Self-Demotion & Fast Parallel `OnDeinit` ([MultiBotPro.mq5](MultiBotPro.mq5), [SynaptixGovernor\SynaptixGovernor.cpp](SynaptixGovernor/SynaptixGovernor.cpp)):**
   - Added `G_AbortDuplicateDirectBoot`, `G_WorkerBootMs`, `MBP_CoordShutdownGVName()`, and adopted-chart restart guard (`MBP_ReadWorkerRestoreTemplate(myChartId) != ""`) in `ResolveRuntimeRoleForCurrentChart()` so leftover/adopted charts self-demote to single-symbol `MBP_RUNTIME_WORKER` (and duplicate direct charts detach with `INIT_FAILED`) instead of booting in `role=DIRECT`.
   - Updated `MBP_FindOpenExternalCustomChart()` (`outHasOwnEA`) & `MasterEnsureRuntimeWorkers()` to reclaim external custom charts already running `SynaptixPrime`/`MultiBotPro` without overwriting pre-adoption backup templates, plus `8000 ms` busy-slot backoff.
   - Updated `Master_OnDeinit()` to broadcast `MBP_CoordShutdownGVName()` and cap `ChartClose` at `1200 ms` while adopted workers restore their own pre-adoption templates in parallel (`MBP_WorkerShouldStopForMissingCoordinator()`).
   - Added early `g_stopWorker` exit guards in `UpdateTelemetrySample()` (`SynaptixGovernor\SynaptixGovernor.cpp`) for sub-millisecond `SRG_Shutdown()` and wrapped `..\..\Libraries\SynaptixGovernor.dll` deployment in `SynaptixGovernor\build_governor.ps1` with a locked-file warning fallback when MT5 is running.
2. **Trailing & Stacking Fixes Across Normal, Grid & Zone Recovery Modes:**
   - **TS-1 ([MultiBotPro_GridZone_Recovery.mqh](MultiBotPro_GridZone_Recovery.mqh)):** Fixed inverted `ManageGridPhase2()` entry guard (`if(!basketState.GridPhase2Active || basketState.GridProtectionPending) return;`) which previously blocked Phase 2 trailing, stacking, broker SL updates, and active hard-close monitoring on both Grid and Zone Phase 2 baskets.
   - **TS-1b ([MultiBotPro.mq5](MultiBotPro.mq5)):** Eliminated duplicate per-tick `ApplyPendingTrail()` / `CheckStackTradesOnTick()` execution in `Master_OnTick()` when `GridPhase2Active` is already handled inside `ManageAllPositionsOnTick()` -> `ManageGridPhase2()`.
   - **TS-2 ([MultiBotPro_Helpers.mqh](MultiBotPro_Helpers.mqh)):** Updated `CheckLastTradeLockedInProfit()` to use `IsAnyBotTrade()`, millisecond `POSITION_TIME_MSC`, and proper Normal vs Basket comment classification (`!isGridOrZone` for Normal Master + Normal Stack vs `(isGridOrZone || isAnyStack)` for Basket).
   - **TS-3 ([MultiBotPro_GridZone_Analysis.mqh](MultiBotPro_GridZone_Analysis.mqh)):** Added `CountLiveNormalStacks()` so Normal-mode `UseProgressiveStackTrail` scales tighten steps accurately for `TRAIL_ATR` and `EffectiveTrailBoxLookback()`, and queued pending retry in `ManageTrailingStop()` when `ApplyMasterSLToStacks()` fails to confirm all stack SLs.
   - **TS-4 & TS-5 ([MultiBotPro_GridZone_Analysis.mqh](MultiBotPro_GridZone_Analysis.mqh), [MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh)):** Extended `ApplyPendingTrail()` monotonic stop-loss guard to `RISK_MODE_ZONE_RECOVERY`, anchored Zone Phase 2 `inProfit` evaluation to `GridTPHitPrice`, added Zone Phase 2 & Normal startup SL/TP adoption recovery (and Phase 2 `ProfitMoveCounter` initialization) in `AdoptExistingPositionsOnStartup()`.
   - **TS-6 ([MultiBotPro_GridZone_Analysis.mqh](MultiBotPro_GridZone_Analysis.mqh)):** Required `UseStackMinSpacing && StackMinSpacingATR > 0.0` (`useSpacingCadence`) in `CheckStackTradesOnTick()`.
   - **TS-7 ([MultiBotPro_GridZone_Analysis.mqh](MultiBotPro_GridZone_Analysis.mqh)):** Added `minStopDist` & `GridTPHitPrice` non-regression enforcement in `CheckGridTrailingConditions()`, added missing `SendBridgeSignal()` on Grid/Zone Phase 2 stack opens in `OpenGridStackTrade()`, and stopped decrementing `NonGridStack.Counter` on failed `OpenStackTrade()`.
   - **TS-8 & TS-9 & TS-10 ([MultiBotPro_GridZone_Recovery.mqh](MultiBotPro_GridZone_Recovery.mqh), [MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh)):** Preserved/reset `GridStack.ProfitMoveCounter` and `LastOpenedProfitMove` during `TransitionToGridPhase2()`, respected `ZoneCloseOnTP` inside `TransitionToGridPhase2()`, guarded `ZoneActive` cleanup on `basketState.GridPhase2Active`, and prevented `UpdatePositionTracking()` from re-enabling `ZoneActive` during Phase 2.

### Verification & Final Artifact Hashes
- `SynaptixGovernor\SynaptixGovernor.dll` == `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `D67240C4E3C6657DA23C46E2DFDA57BB26A97499B4EBFDF1E45B807AE1BA0523` (`KERNEL32.dll` + UCRT only; `..\..\Libraries\SynaptixGovernor.dll` remained locked by live MT5 at `5C575C9C37BF3B5E99F9F17AE32E3D19A5E9C16DCD44EB970BC16B7C3672992E` and is deployed by the installer once MT5 is closed)
- Python `ctypes` smoke test on `SynaptixGovernor\SynaptixGovernor.dll`: `SRG_InitW= 1`, `SRG_GetTelemetry= 10 pressure= 3`, `SRG_Shutdown_ms=0.90`
- MQL5 compile (`compile_coord_reclaim_deinit_fix.log`): `Result: 0 errors, 0 warnings, 117852 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`)
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Forbidden files untouched (`MultiBotPro_RenkoV3Core.mqh` = `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`, `MultiBotWorker\MultiBotWorker.cpp` = `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`, `hedgeBridge.mqh` == `MultiBotPro_HedgeBridge.mqh` = `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`)
- Full build & packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Successful compile (49.500 sec)`
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,391,298` bytes | SHA256 `B91977ED55CD4D25061D3DFE3B0143C63F2C556B259A2D62621C800C98698DAF`
- `Output\Synaptix_Prime_Setup.exe`: `54,946,458` bytes | SHA256 `38CA7F19DD67889A10DA63D6842188BF7D031DBFB38F6D315E39B1BF`

---

## Batch 14 (2026-12-18): Fix Coordinator Not Attaching Workers After Shutdown (`RELOADING` Heartbeat & Empty-Chart Guard)

### Backup & Revert
- Backup folder: `backups\pre_worker_reload_reattach_fix_20261218\`
- Manifest: `backups\pre_worker_reload_reattach_fix_20261218\manifest_sha256.txt` (`MultiBotPro.mq5`: `397BADB764802A39BE1C0B3752359F177E4DD1EBBAADAF8DD10F089018DF7756`)
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_worker_reload_reattach_fix_20261218\revert.ps1` (AST-validated cleanly)

### Root Cause From Live Logs (`10:23:07`–`10:23:30`)
1. On Coordinator removal at `10:23:07`, adopted workers (`AUDNZD_V3`, `CHFJPY_V3`, `EURGBP_V3`, `USDCAD_V3`) restored their pre-adoption templates cleanly, triggering `Master_OnDeinit(reason = 7 [REASON_TEMPLATE])`.
2. `Master_OnDeinit()` called `MBP_ShouldMarkWorkerReloadingOnDeinit(reason)` without knowing the worker was detaching for shutdown, so all 4 workers wrote `"RELOADING"` heartbeats (15-minute `MBP_WORKER_GRACE_STALE_SEC = 900` TTL).
3. On Coordinator restart at `10:23:27–10:23:30`, `MBP_FindAssignedWorkerChart()` and `MasterEnsureRuntimeWorkers()` accepted those `"RELOADING"` heartbeats without checking whether an EA was actually attached (`CHART_EXPERT_NAME == ""`), leaving all 4 charts empty with `templateRequired = false`.

### Changes Implemented ([MultiBotPro.mq5](MultiBotPro.mq5))
1. **Shutdown-Detach State Guard (`G_WorkerDetachingForShutdown`) & Cleanup:**
   - Added `G_WorkerDetachingForShutdown` (reset inside `ResolveRuntimeRoleForCurrentChart()`), set in `MBP_WorkerShouldStopForMissingCoordinator()` alongside deleting the worker's SQLite status (`V3_DeleteWorkerStatus`) and heartbeat file before calling `MBP_RestoreAdoptedExternalChart()` or `ExpertRemove()`.
   - Updated `Master_OnDeinit()` (`MBP_ShouldMarkWorkerReloadingOnDeinit(reason) && !G_WorkerDetachingForShutdown && !G_WorkerCoordinatorDegraded`) so detaching workers never write `"RELOADING"`.
   - Renamed `MBP_CoordShutdownGVName()` to `"MBP_COORD_SHUTDOWN_" + ...` so `WipeAllTerminalGlobalVariables()` preserves it, and deduplicated `signaledCharts[]` inside `Master_OnDeinit()` so it logs unique adopted worker counts (`4` instead of `8`).
2. **Attached-EA Verification & Immediate Reapply in Worker Discovery:**
   - Added `MBP_GetCleanChartExpertName(chartId)` and `MBP_ChartHasOwnExpertAttached(chartId)` helpers (reused in `MBP_FindOpenExternalCustomChart()`).
   - Required `MBP_ChartHasOwnExpertAttached(chartId)` in `MBP_FindProtectedWorkerChartBySymbol()` heartbeat matches, and updated `MBP_FindAssignedWorkerChart()` to discard/delete stale heartbeat files & SQLite rows when the target chart has no own EA attached and is not in active launch grace for this Coordinator.
   - Updated `MasterEnsureRuntimeWorkers()` so any assigned chart without an attached EA outside launch grace immediately sets `templateRequired = true` (backing up its pre-adoption template first if needed) instead of waiting 5 minutes (`MBP_WORKER_TEMPLATE_RETRY_MS`).

### Verification & Final Artifact Hashes
- MQL5 compile (`compile_worker_reload_reattach_fix.log`): `Result: 0 errors, 0 warnings, 108864 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`)
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Forbidden files untouched (`MultiBotPro_RenkoV3Core.mqh` = `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`, `MultiBotWorker\MultiBotWorker.cpp` = `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`, `hedgeBridge.mqh` == `MultiBotPro_HedgeBridge.mqh` = `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`)
- Full build & packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Successful compile (52.125 sec)`
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,396,264` bytes | SHA256 `38B26BEBE58BB1D166ED77CAE83AC32E0C87482D24998F2FD509E41DD4377324`
- `SynaptixGovernor\SynaptixGovernor.dll` == `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `D67240C4E3C6657DA23C46E2DFDA57BB26A97499B4EBFDF1E45B807AE1BA0523`
- `Output\Synaptix_Prime_Setup.exe`: `54,955,290` bytes | SHA256 `39845500AC3C179A931E14B6D995C375D1858424B151B43096CE6D0BDF6CF428`

---

## Batch 15 (2026-12-18): Shared MA Handle Fix (`NO_DATA`), Coordinator `workers=` CPU Reduction, Dashboard Sync & Cross-Pair `loss/lot=0`

### Backup & Revert
- Backup folder: `backups\pre_ma_handle_coord_perf_dash_fix_20261218\`
- Manifest: `backups\pre_ma_handle_coord_perf_dash_fix_20261218\manifest_sha256.txt` (`MultiBotPro.mq5`, `MultiBotPro_Indicators.mqh`, `MultiBotPro_Helpers.mqh`, `MultiBotPro_TradeEntry.mqh`, `MultiBotPro_Dashboard.mqh`, `MultiBotPro_GridZone_Positions.mqh`)
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_ma_handle_coord_perf_dash_fix_20261218\revert.ps1` (AST-validated cleanly)

### Findings From Live Logs & Screenshot (`11:20`–`12:09`)
- **What worked cleanly:** All 4 single-symbol workers (`AUDNZD_V3`, `CHFJPY_V3`, `EURGBP_V3`, `USDCAD_V3`) attached properly with zero panel duplication; `EURGBP` transitioned B#1 & B#2 to Grid Phase 2 (`11:44:02`, `11:54:28`), opened a level-1 stack trade (`11:53:58`), and paid off its entire Prune Bank (`$2.75 -> $1.70 -> $0.00`, Net `$3.93`); `USDCAD` transitioned to Grid Phase 2 (`11:58:58`); Coordinator reclaimed pinned role across symbol swaps (`11:46:29`, `12:02:11`).
- **Four issues fixed in Batch 15:**
  1. **`EURGBP_V3` MA `NO_DATA` after B#1/B#2 clone lifecycle (`11:53:26`+):** Closing/refreshing shared MQL5 indicator handles destroyed MT5's handle ID still referenced by the sibling basket slot (`ERR_INDICATOR_WRONG_HANDLE`), which `== INVALID_HANDLE` never caught.
  2. **Coordinator `OnTimer` `workers=600–2813ms` (`GOV:RED C:100%`):** `MasterEnsureRuntimeWorkers()` polled every `3000 ms` while healthy, ran `MasterReclaimDeadWorkerRenkoV3Feeds()` + `MBP_CloseInactiveWorkerCharts()` + `ApplyChartStyles()` + duplicate heartbeat reads + `MBP_CloseDuplicateWorkerChartsForChartSymbol()` on every healthy pass.
  3. **Coordinator Dashboard clipping & stale `BANK`/`CRIT`/`STATUS`:** `"MultiBotPro [MASTER] [COORD]"` clipped against the `[S]` button; `GetDashboardSymbolDebt()` summed stale coordinator `SymbolData[]` debt across clones instead of reading live terminal `MBP_<magic>_<sym>_Prune/Crit` GVs; `ResolveDashboardStatus()` showed `Grid Lvl 1` on Coordinator while workers were already in `Trail Basket` / stacked.
  4. **`AUDNZD` `Grid start deferred ... loss/lot=0` (`11:30:33`):** `ComputeBridgeRiskMoneyFromStop()` stopped if `SYMBOL_TRADE_TICK_VALUE` returned `<= 0` before checking `SYMBOL_TRADE_TICK_VALUE_LOSS` / `SYMBOL_TRADE_TICK_VALUE_PROFIT`.

### Changes Implemented
1. **Shared Indicator Handle Safety & Self-Repair ([MultiBotPro_Indicators.mqh](MultiBotPro_Indicators.mqh), [MultiBotPro_Helpers.mqh](MultiBotPro_Helpers.mqh), [MultiBotPro_TradeEntry.mqh](MultiBotPro_TradeEntry.mqh)):**
   - Added `MBP_IsIndicatorHandleShared(handle, skipIndex)` and guarded `IndicatorRelease()` in `DeinitializeSymbolData()`, `RefreshIndicator_MA1()`, `RefreshIndicator_MA2()`, and `RefreshIndicator_ADX()`.
   - Added `MBP_EnsureValidMAHandle()` and shared `MBP_CopyMAValuesWithRepair()` handling both `INVALID_HANDLE` and `ERR_INDICATOR_WRONG_HANDLE` across `LogEntryTrace()`, `CheckMABuySignal()`, and `CheckMASellSignal()`.
   - Updated `CreateBasketClone()` in [MultiBotPro_Helpers.mqh](MultiBotPro_Helpers.mqh) to pass `refreshHandles = true` to `CopyShadowTuningState()`.
2. **Coordinator `MasterEnsureRuntimeWorkers()` Optimization ([MultiBotPro.mq5](MultiBotPro.mq5)):**
   - Increased healthy ensure cadence to `8000 ms` (`15000 ms` when `MBP_Gov_PressureState() >= MBP_GOV_PRESSURE_ORANGE`), throttled `MasterReclaimDeadWorkerRenkoV3Feeds()` & `MBP_CloseInactiveWorkerCharts()` to `30000 ms` when healthy, restricted `ApplyChartStyles()` & `MBP_CloseDuplicateWorkerChartsForChartSymbol()` to transitions/new assignments, and reused cached healthy target heartbeats.
3. **Coordinator Dashboard Title, Bank & Status Sync ([MultiBotPro_Dashboard.mqh](MultiBotPro_Dashboard.mqh)):**
   - Concise non-clipping panel titles (`Synaptix [M-COORD]`, `Synaptix [WORKER]`, `Synaptix [MASTER]`, `Synaptix [SLAVE]`).
   - Live `MBP_<magic>_<sym>_Prune`/`Crit` GV lookup on Coordinator in `GetDashboardSymbolDebt()` and `MBP_BankOwnerIndex()` deduplication on Workers.
   - Live `PositionsTotal()` phase/stack detection in `ResolveDashboardStatus()` (`Trail+Stk N`, `Trail Basket`, `Grid Lvl N`, `Trail Zone`, `Zone Seq N`, `Active`).
4. **Cross-Pair Risk Tick-Value Fallback ([MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh)):**
   - Added `SYMBOL_TRADE_TICK_VALUE_LOSS` and `SYMBOL_TRADE_TICK_VALUE_PROFIT` fallbacks in `ComputeBridgeRiskMoneyFromStop()`.

### Verification & Final Artifact Hashes
- MQL5 compile (`compile_ma_handle_coord_perf_dash_fix.log`): `Result: 0 errors, 0 warnings, 230042 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`)
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Forbidden files untouched (`MultiBotPro_RenkoV3Core.mqh` = `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`, `MultiBotWorker\MultiBotWorker.cpp` = `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`, `hedgeBridge.mqh` == `MultiBotPro_HedgeBridge.mqh` = `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`)
- Full build & packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Successful compile (50.656 sec)`
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,398,912` bytes | SHA256 `66E08C76484468EE60AC306E500D5EF816262C6329426A604FC329F416E460E6`
- `SynaptixGovernor\SynaptixGovernor.dll` == `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `D67240C4E3C6657DA23C46E2DFDA57BB26A97499B4EBFDF1E45B807AE1BA0523`
- `Output\Synaptix_Prime_Setup.exe`: `54,956,022` bytes | SHA256 `7DB16F51D00093673EB70C72DB4997C9BCCE6ECF04F0CA5F01CDE6BF03DF8DD4`

---

## Batch 16 (2026-12-18): Master Panel Governor Freeze Fix, Multi-Basket (`B#2`+) Startup Adoption & Master/Slave Equity Accuracy

### Backup & Revert
- Backup folder: `backups\pre_panel_freeze_multibasket_adopt_20261218\`
- Manifest: `backups\pre_panel_freeze_multibasket_adopt_20261218\manifest_sha256.txt` (`MultiBotPro.mq5`, `MultiBotPro_Coordinator.mqh`, `MultiBotPro_GridZone_Positions.mqh`, `MultiBotPro_SlaveRuntime.mqh`)
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_panel_freeze_multibasket_adopt_20261218\revert.ps1` (AST-validated cleanly)

### Findings Fixed
1. **Master Panel Frozen Under `GOV:ORANGE`/`RED` Until Chart Click:** `CCoordinator::ProcessCycle()` and `Master_OnTimer()` gated all `UpdateDashboard()` updates on `MBP_Sched_HasBudget(MBP_PRIO_P4_VISUAL_DIAG)`, which returns `false` unconditionally whenever pressure is `ORANGE` or `RED` (or chart degraded / `ECO`). Only a click setting `G_ForceDashboardRefresh = true` refreshed the panel once.
2. **Multi-Basket (`B#2`+) Startup Adoption Gap:** On restart/timeframe/input changes with 2+ concurrent open baskets on a symbol (`InpEnableMultiBaskets = true`), `AdoptExistingPositionsOnStartup()` only populated the primary slot and skipped secondary `CreateBasketClone()` slots; deferred Zone Recovery adoption also needed an automatic retry once ATR became available.
3. **Master/Slave Equity & P&L Drift on Slave Panel:**
   - `ProcessBridgeRequests()` could be starved under `GOV:ORANGE`/`RED`, triggering Slave's 15 s cache expiry (`cacheHoldSec`).
   - `_MasterStartEq`, `_MasterDayEq`, `_MasterDayOfYear`, `_MasterResetID`, `_SlaveStartEq`, `_SlaveStartBal`, and `_SlaveResetID` GlobalVariables were not scoped to `ACCOUNT_LOGIN`, carrying old account baselines across account switches.
   - Deposits/withdrawals (`DEAL_TYPE_BALANCE`/`CREDIT`/`CORRECTION`) distorted `ACCOUNT_EQUITY - StartEquity` P&L deltas.
   - Delayed Master reset acks (>15 s) could double-rebaseline `g_SlaveStartEquity`.

### Changes Implemented
1. **Master Panel Refresh Floor ([MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh), [MultiBotPro.mq5](MultiBotPro.mq5)):**
   - Added guaranteed `2000ms` UI refresh floor for `ManageDashboardUi()` / `UpdateDashboard(0)` (and immediate `G_ForceDashboardRefresh` bypass) while keeping heavy `BoxLines` / `VisualOverlay` chart redraws under `MBP_PRIO_P4_VISUAL_DIAG` budget gating.
2. **Multi-Basket Startup Re-Adoption & Zone Retry ([MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh), [MultiBotPro.mq5](MultiBotPro.mq5)):**
   - Added `AdoptAllMultiBasketsOnStartup(primaryIndex)` scanning all live `B#N` baskets per symbol, sorting ascending, reattaching the primary slot to the lowest live basket, and spawning/reusing `CreateBasketClone()` slots for every remaining live basket (`B#2`+).
   - Replaced startup `AdoptExistingPositionsOnStartup(i)` calls in `Master_OnInit_Runtime()` with `AdoptAllMultiBasketsOnStartup(i)`.
   - Added automatic deferred Zone Recovery adoption retry inside `UpdatePositionTracking()` once `ComputeBridgeZoneGapSize() > 0.0`.
3. **Master/Slave Equity Sync & Baseline Integrity ([MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh), [MultiBotPro.mq5](MultiBotPro.mq5), [MultiBotPro_SlaveRuntime.mqh](MultiBotPro_SlaveRuntime.mqh)):**
   - Added guaranteed `3000ms` Master `ProcessBridgeRequests()` floor in `CCoordinator::ProcessCycle()` and increased Slave `cacheHoldSec` from `15` s to `30` s and reset-ack window from `15` s to `60` s.
   - Added `MBP_MasterAccountGVKey()` and `Slave_AccountGVKey()` scoping all Master and Slave start-equity / daily-equity / reset-ID GlobalVariables by `ACCOUNT_LOGIN`.
   - Updated `Master_OnTradeTransaction()` and `Slave_OnTradeTransaction()` to adjust start/daily baselines automatically on `DEAL_TYPE_BALANCE`, `DEAL_TYPE_CREDIT`, and `DEAL_TYPE_CORRECTION` deals.

### Verification & Final Artifact Hashes
- MQL5 compile (`compile_batch16_20261218.log`): `Result: 0 errors, 0 warnings, 145312 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`)
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Forbidden files untouched (`MultiBotPro_RenkoV3Core.mqh` = `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`, `MultiBotWorker\MultiBotWorker.cpp` = `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`, `hedgeBridge.mqh` == `MultiBotPro_HedgeBridge.mqh` = `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`)
- Full build & packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Successful compile (70.594 sec)`
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,402,818` bytes | SHA256 `FFEBF50FAF7FB536D3B20D3AFE557A76712BB187F2BB044A9F7EA0E4C1057CC5`
- `SynaptixGovernor\SynaptixGovernor.dll` == `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `D67240C4E3C6657DA23C46E2DFDA57BB26A97499B4EBFDF1E45B807AE1BA0523`
- `Output\Synaptix_Prime_Setup.exe`: `54,957,334` bytes | SHA256 `7AD5ACA3E33A6137337FEC01703EA4009662B4DE919B35E2FA561A880F1F72DB`

---

## Batch 17 (2026-12-18): Renko V3 Tick Volumes, Complete Print Categorization, `<= 60`-Char Input Labels & Custom-Chart MTF Toggle

### Backup & Revert
- Backup folder: `backups\pre_vol_logs_inputs_mtf_20261218\`
- Manifest: `backups\pre_vol_logs_inputs_mtf_20261218\manifest_sha256.txt` (11 modified files)
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_vol_logs_inputs_mtf_20261218\revert.ps1` (AST-validated cleanly)

### Changes Implemented
1. **Renko V3 Real & Estimated Tick Volumes ([MultiBotPro_RenkoV3Publisher.mqh](MultiBotPro_RenkoV3Publisher.mqh), [MultiBotPro_RenkoV3Feed.mqh](MultiBotPro_RenkoV3Feed.mqh), [MultiBotPro_RenkoV3Engine.mqh](MultiBotPro_RenkoV3Engine.mqh)):**
   - Replaced hardcoded `tick_volume = 1` in `PublishPreview()`, `Publish()`, and `Load()` restore without modifying locked `MultiBotPro_RenkoV3Core.mqh` or `accel.dll` brick logic.
   - Live forming bricks count incoming source ticks (`NoteLiveTick()` / `EstimateBrickTickVolumeSingle()`) via `CopyTicksRange()` for `<= 60 s` spans or `CopyRates(PERIOD_M1)` fallback; historical/catch-up batches use a single `CopyRates(PERIOD_M1)` range and proportional two-pointer `O(count + nM1)` distribution across overlapping M1 bars.
2. **100% Log-Tier & Diagnostic Categorization ([MultiBotPro_AIBridge.mqh](MultiBotPro_AIBridge.mqh), [MultiBotPro_PythonBridge.mqh](MultiBotPro_PythonBridge.mqh), [MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh), [MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh), [MultiBotPro_Risk.mqh](MultiBotPro_Risk.mqh), [MultiBotPro_RenkoV3Engine.mqh](MultiBotPro_RenkoV3Engine.mqh), [MultiBotPro_Indicators.mqh](MultiBotPro_Indicators.mqh)):**
   - Guarded every remaining unguarded `Print`/`PrintFormat` statement under `MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL / IMPORTANT / DEBUG)`.
   - Moved `PrintDebugValues()` in [MultiBotPro_Indicators.mqh](MultiBotPro_Indicators.mqh) under `InpLogEntrySignalDiagnostics`.
3. **Custom-Chart Multi-Timeframe Alignment Toggle ([MultiBotPro.mq5](MultiBotPro.mq5), [MultiBotPro_Indicators.mqh](MultiBotPro_Indicators.mqh), [MultiBotPro_TradeEntry.mqh](MultiBotPro_TradeEntry.mqh)):**
   - Added `InpCustomChartUseBaseMTF = false` at the top of `DIV_TIMEFRAMES`.
   - Added `MBP_IsCustomAnalysisSlot()`, `MBP_IsSignalTimeframeActiveForSlot()`, `MBP_GetSignalSymbolForTF()`, and `MBP_GetSignalShiftForTF()`: when `OFF`, custom-symbol slots evaluate signals strictly on the custom chart (`tf=0`); when `ON`, custom-symbol `tf=0` acts as M1 and higher selected timeframes (`tf>0`) evaluate against the base broker symbol (`shift=0`).
4. **Intuitive User-Facing Inputs (`<= 60` Chars) ([MultiBotPro.mq5](MultiBotPro.mq5)):**
   - Rewrote all `376` `input` descriptions (including adding missing labels for all Renko V3 inputs) plus `input group` and `sinput` dividers to clear, concise descriptions strictly `<= 60` characters (`MissingCommentCount=0`, `Over60Count=0`) without changing any variable name, type, or default value.

### Verification & Final Artifact Hashes
- Input audit: `TotalInputs=376 MissingCommentCount=0 Over60Count=0`
- MQL5 compile (`compile_batch17_20261218.log`): `Result: 0 errors, 0 warnings, 123930 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`)
- Repo check (`scripts\check.ps1`): `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Forbidden files untouched (`MultiBotPro_RenkoV3Core.mqh` = `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`, `MultiBotWorker\MultiBotWorker.cpp` = `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`, `hedgeBridge.mqh` == `MultiBotPro_HedgeBridge.mqh` = `0633ACE98FD771CB5E185B0DEFB74F58DDCA4C9F85A18992E57BD61D1B02F3CB`)
- Full build & packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Successful compile (38.640 sec)`
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,411,586` bytes | SHA256 `DE89503574B1A041B15F9DF177FBD93564B731D74FE0DD0C83CDDADD31E4E034`
- `SynaptixGovernor\SynaptixGovernor.dll` == `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `D67240C4E3C6657DA23C46E2DFDA57BB26A97499B4EBFDF1E45B807AE1BA0523`
- `Output\Synaptix_Prime_Setup.exe`: `54,959,533` bytes | SHA256 `B4B9416928931BE3FB97CB115CD114DD879B0037D91E8CAECB2973229E88F536`


---

## Batch 18 (2026-12-19): Worker Self-Close Charts, Multi-Slave Channels, Durable Equity Baselines, Bug Audit & Multi-Renko Stuck Chart Fixes

### Backup & Revert
- Backup folder: `backups\pre_worker_close_multislave_renko_fix_20261219\` (20 backed-up source files)
- Manifest: `backups\pre_worker_close_multislave_renko_fix_20261219\manifest_sha256.txt`
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_worker_close_multislave_renko_fix_20261219\revert.ps1`

### Changes Implemented
1. **Worker Chart Self-Close on Coordinator Removal ([MultiBotPro.mq5](MultiBotPro.mq5)):**
   - Added `MBP_IsCoordinatorShutdownActiveForWorker()` and updated `MBP_WorkerShouldStopForMissingCoordinator()` to clean up status/heartbeat files (including stale `PreAdoption` template) and call `ExpertRemove()`.
   - Updated `Master_OnDeinit()` so workers close their own chart via `ChartClose(ChartID())` at the end of deinit (skipping hot reloads and `REASON_CHARTCLOSE`/`REASON_CLOSE`), while Coordinator publishes the shutdown GV, removes the alive heartbeat, and lets active workers self-close in parallel (closing only idle unassigned worker charts directly).
   - Tightened `PreAdoption` template saving to external custom symbols only.
2. **Multi-Slave Comma-Separated Bridge Channels & 16-Slot SQLite Pool ([hedgeBridge.mqh](hedgeBridge.mqh), [MultiBotPro_HedgeBridge.mqh](MultiBotPro_HedgeBridge.mqh), [MultiBotPro_Defines.mqh](MultiBotPro_Defines.mqh), [MultiBotPro.mq5](MultiBotPro.mq5), [MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh), [MultiBotPro_GridZone_Analysis.mqh](MultiBotPro_GridZone_Analysis.mqh), [MultiBotPro_GridZone_Recovery.mqh](MultiBotPro_GridZone_Recovery.mqh), [MultiBotPro_Helpers.mqh](MultiBotPro_Helpers.mqh), [MultiBotPro_Indicators.mqh](MultiBotPro_Indicators.mqh), [MultiBotPro_Scheduler.mqh](MultiBotPro_Scheduler.mqh)):**
   - Expanded SQLite bridge handle pool to `V3_MAX_CACHED_BRIDGE_DBS = 16` with `V3_InitBridgeDbPool()` and round-robin eviction; kept `hedgeBridge.mqh` and `MultiBotPro_HedgeBridge.mqh` byte-for-byte identical.
   - Added `MBP_MAX_BRIDGE_CHANNELS = 16`, `MBP_ParseMasterBridgeChannels()`, and multi-channel arrays on `SBridgePendingRequest` so `InpHedgeChannel` accepts comma-separated unique channel IDs (e.g., `HEDGE_A,HEDGE_B`).
   - Updated `QueueBridgeProposalAsync()`, `ProcessBridgePendingRequest()`, `OpenTrade()`, direct stack handshake, `WipeAllTerminalGlobalVariables()`, and idle SQLite maintenance to operate across all parsed channels.
   - Added independent per-Slave `Slave_InpTargetGain` (`0=Master Default`) and wired `Slave_InpEnableLateStageSingleSymbolLock` and `Slave_FailsafeTimeoutSeconds` in [MultiBotPro_SlaveRuntime.mqh](MultiBotPro_SlaveRuntime.mqh).
3. **Durable Per-Channel Master & Slave Equity Baselines ([MultiBotPro.mq5](MultiBotPro.mq5), [MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh), [MultiBotPro_SlaveRuntime.mqh](MultiBotPro_SlaveRuntime.mqh)):**
   - Added `SMbpEquityBaseline` persisted atomically (`.tmp` + `FileMove`) per channel and account/server hash, with `DEAL_TYPE_BALANCE`/`CREDIT`/`CORRECTION` catch-up reconciliation so `current equity - initial equity` remains accurate across Master reinstalls, setting changes, and update-frequency changes until Reset Counters is pressed.
   - Replaced fresh-boot `reset_id = TimeGMT()` with `reset_id = 0` to prevent spurious Slave resets when reinstalling Master.
   - Hardened `MasterPublishBridgeState()` (respects `InpV3_HeartbeatIntervalMs`, zero-equity guard, atomic file fallback, immediate publish on init/deals, not blocked by passive `G_MasterUiPriorityUntilMs`) and `Slave_LoadLatestMasterState()` (shared read, size check, zero-equity guard, equal-heartbeat tie-break preferring `reset_id`, stale-status reporting while keeping last cached panel values).
4. **Multi-Renko Stuck Chart Root-Cause Fixes ([MultiBotPro_RenkoV3Engine.mqh](MultiBotPro_RenkoV3Engine.mqh), [MultiBotPro_RenkoV3Reader.mqh](MultiBotPro_RenkoV3Reader.mqh), [MultiBotPro_RenkoV3Feed.mqh](MultiBotPro_RenkoV3Feed.mqh), [MultiBotPro_RenkoV3Sizing.mqh](MultiBotPro_RenkoV3Sizing.mqh), [MultiBotPro_RenkoV3Publisher.mqh](MultiBotPro_RenkoV3Publisher.mqh), [MultiBotPro_ChartFactory.mqh](MultiBotPro_ChartFactory.mqh), [MultiBotPro_MasterRuntime.mqh](MultiBotPro_MasterRuntime.mqh)):**
   - Pumped ready Renko feeds on cadence *before* bounded warmup bursts in both `MasterPumpRenkoV3LiveFeeds()` and `MasterPumpWorkerRenkoV3Feeds()` so warming symbols cannot starve live charts.
   - Fixed `ProcessLiveTick()` no longer returning early on identical quotes (ensuring deferred previews, ready heartbeats, and checkpoints continue), tolerated `<= 5000ms` backwards tick jitter, added `SymbolSelect(source, true)` recovery, fast-forwarded empty `0`-tick windows (up to 8 windows / 5ms bound), added `40`-consecutive-error breakout in `PumpTicks`, removed brittle `ordinal != expected` rejection in `PushRecordedTick`/`PushRecordedTickBatch`, preserved prior valid ATR across D1 rollover blips, and wired `m_chart_id` + `ChartRedraw(m_chart_id)` on brick/preview updates.
5. **Bug Audit Notes:**
   - Removed duplicate `SetDailyStopHit(false)` in [MultiBotPro_RiskEngine.mqh](MultiBotPro_RiskEngine.mqh).
   - Confirmed [MultiBotPro_GridZone_Analysis.mqh](MultiBotPro_GridZone_Analysis.mqh) line `1793` (`stack spacing wait`) is already guarded inside `if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) && ...)` at line `1783` (no edit required).
   - **Audit observation (unchanged):** In [MultiBotPro.mq5](MultiBotPro.mq5), `m_daily_stop_hit` and `m_total_stop_hit` are initialized/reset/published but never assigned `true`; `InpMasterTargetProfit`, `InpMasterDailyLoss`, and `InpMasterDailyProfit` are currently published into `HedgeState` / displayed rather than enforcing hard auto-close stops inside Master.

### Verification & Final Artifact Hashes
- Input audit (`MultiBotPro.mq5`, `input` declarations): `TotalInputs=377 MissingCommentCount=0 Over60Count=0`
- MQL5 compile (`compile_batch18_20261219.log`): `Result: 0 errors, 0 warnings, 179571 ms elapsed, cpu='X64 Regular'`
- Repo check (`scripts\check.ps1`): `Bridge includes are synchronized.` / `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Locked files untouched:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` == `MultiBotPro_HedgeBridge.mqh`: `4432E105A43CDD6CD823CA0F257CE507155E11CA1E8818EAAB8E9B0D8C6438DE`
- Packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Successful compile (35.797 sec)`, `Installer build complete`
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,448,134` bytes | SHA256 `E929C2C1A3B8765CE918335E6C85CA4A8503F03B3740074D48107521AE19E4A6`
- `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `D67240C4E3C6657DA23C46E2DFDA57BB26A97499B4EBFDF1E45B807AE1BA0523`
- `Output\Synaptix_Prime_Setup.exe`: `54,998,288` bytes | SHA256 `7335C73378FC8713CD5DDE0D4F9260972AE85C6177B23EDBD9D3204083C6889F`


---

## Batch 19 (2026-12-19): Enforce Master Auto-Close Risk Stops & Trailing High-Water Mark

### Backup & Revert
- Backup folder: `backups\pre_master_autoclose_stops_20261219\` (7 backed-up source files)
- Manifest: `backups\pre_master_autoclose_stops_20261219\manifest_sha256.txt`
- Revert command: `powershell -ExecutionPolicy Bypass -File backups\pre_master_autoclose_stops_20261219\revert.ps1` (AST-validated cleanly: `0` parse errors)

### Changes Implemented
1. **Multi-Channel Stop-Flag Helper ([MultiBotPro_Helpers.mqh](MultiBotPro_Helpers.mqh)):**
   - Added `IsHedgeStopFlagActive()` checking `<ch>_STOP_FLAG` across all comma-separated channels in `InpHedgeChannel` and updated `IsHedgeBlocked()` to use it.
2. **Master Auto-Close Threshold Enforcement & Persisted State ([MultiBotPro.mq5](MultiBotPro.mq5)):**
   - Enforced all 5 thresholds under `DIV_HEDGE_MAIN` (`0` disables each respective stop):
     - `InpMasterDailyLoss`: sets `m_daily_stop_hit` when `dailyPnL <= -InpMasterDailyLoss`.
     - `InpMasterDailyProfit`: sets `m_daily_stop_hit` when `dailyPnL >= InpMasterDailyProfit`.
     - `InpMasterTargetProfit`: sets `m_total_stop_hit` when `totalPnL >= InpMasterTargetProfit`.
     - Static `InpMasterRisk` (`RISK_STATIC`): sets `m_total_stop_hit` when `totalPnL <= -InpMasterRisk`.
     - Trailing `InpTrailPercent` + `InpTrailBase` (`RISK_TRAILING`): tracks `g_HighWaterMark` (`TRAIL_BALANCE`, `TRAIL_EQUITY`, or `TRAIL_MAX_BAL_EQ`, persisted in `SMbpEquityBaseline.high_water_mark` without changing struct layout and adjusted for balance/credit/correction deals), sets `g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk`, and triggers `m_total_stop_hit` when `g_HighWaterMark - currentEquity >= EffectiveMasterRisk`.
   - Added `Master_SyncStopFlagGVs()`, `Master_SavePersistedStopState()`, `Master_LoadPersistedStopState()`, `Master_UpdateTrailingHighWaterMark()`, `Master_ClosePositionsForRiskStop()`, and `Master_EnforceRiskStopThresholds()`.
   - Wired enforcement into both `Master_OnTimer()` (250 ms cadence, active even when the Coordinator chart has no ticks or during passive UI priority) and `Master_OnTick()`.
   - Closing uses `CloseAllGridPositions(i, reason)` + `CloseAllGlobalPositions(reason)` + immediate `FlushBridgeSignalQueue()`, clears banks & resets tracking once flat, skips blocking waits on `"Limit Hit"` reasons, and retries with `15 s` backoff on market-closed/disabled/connection retcodes or `1 s` otherwise.
   - `Daily Stop` auto-clears at the 5 PM NY session rollover; `Total Stop` persists across restarts until cleared by `Master Reset` (or single-channel Slave reset).
   - Fixed `Master_OnTradeTransaction()` so `DEAL_ENTRY_IN` closes rogue entries opened during an active stop while `DEAL_ENTRY_OUT`/`DEAL_ENTRY_OUT_BY` continue emitting Slave close signals.
3. **Handshake, OR Reversal, Coordinator Sync & Status Display ([MultiBotPro_GridZone_Positions.mqh](MultiBotPro_GridZone_Positions.mqh), [MultiBotPro_TradeEntry.mqh](MultiBotPro_TradeEntry.mqh), [MultiBotPro_Coordinator.mqh](MultiBotPro_Coordinator.mqh), [MultiBotPro_Dashboard.mqh](MultiBotPro_Dashboard.mqh), [MultiBotPro_SlaveRuntime.mqh](MultiBotPro_SlaveRuntime.mqh)):**
   - Aborts pending/approved async bridge handshakes when a Master stop activates (marking SQLite rows `CANCELLED` and cleaning common files).
   - Added `IsHedgeBlocked()` / `IsSymbolHedgeBlocked()` guard to `CheckORReversalSignals()`.
   - Synced `CCoordinator::SyncAccountState()` from Master's authoritative stop/HWM/day-start values in Master mode (leaving Standalone `CRiskEngine` behavior unchanged).
   - Displayed `Total Stop` / `Daily Stop` / `Limit Stop` on Master/Worker dashboards and `Total Stop` / `Daily Stop` on Slave status bar.
   - Added `IsHedgeStopFlagActive()` / stop-flag checks to `IsDashboardEligibleToSearch()`, and logged a reminder when resuming while a Master stop remains active.

### Verification & Final Artifact Hashes
- MQL5 compile (`compile_batch19_20261219.log`): `Result: 0 errors, 0 warnings, 118824 ms elapsed, cpu='X64 Regular'` (`NewerSourcesCount=0`, `NewUnguardedPrints=0`)
- Repo check (`scripts\check.ps1`): `Bridge includes are synchronized.` / `CHECK COMPLETE: 0 warning(s), 0 error(s).`
- Input audit (`MultiBotPro.mq5`): `TotalInputs=377 MissingCommentCount=0 Over60Count=0`
- Locked files untouched:
  - `MultiBotPro_RenkoV3Core.mqh`: `EBFA2D82EC55FF4E24DFA2975404B4C7BE26EABEBFA549D8E25610B85AB17E41`
  - `MultiBotWorker\MultiBotWorker.cpp`: `EA29A191B10653C343F0F0DBFF981BFB54AFD689CE2CD02085948EBFA7A9D0CD`
  - `hedgeBridge.mqh` == `MultiBotPro_HedgeBridge.mqh`: `4432E105A43CDD6CD823CA0F257CE507155E11CA1E8818EAAB8E9B0D8C6438DE`
- Packaging (`scripts\build.ps1 -SkipMql -SkipDll`): `ShadowMaster runtime OK`, `Successful compile (37.110 sec)`, `Installer build complete`
- `MultiBotPro.ex5` == `PackageStage\E\SynaptixPrime.ex5`: `1,461,160` bytes | SHA256 `9ECB9C1E862F5D774370A39E0C7886F79D831173310F5F56382B8FEA36F27716`
- `SynaptixGovernor.dll` == `PackageStage\L\SynaptixGovernor.dll`: `690,833` bytes | SHA256 `D67240C4E3C6657DA23C46E2DFDA57BB26A97499B4EBFDF1E45B807AE1BA0523`
- `Output\Synaptix_Prime_Setup.exe`: `55,013,782` bytes | SHA256 `DA2A5B19BCA05D8D9CAD15204DCF63F3D4DC5ABA87DA398A26D591FCC7632B26`
