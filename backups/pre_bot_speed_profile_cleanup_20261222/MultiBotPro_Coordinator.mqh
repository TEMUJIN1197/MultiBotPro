//+------------------------------------------------------------------+
//|                                        MultiBotPro_Coordinator.mqh |
//|                               Copyright 2025, Expert Advisor Pro |
//|                        Coordinator/Master Orchestration & IPC Hub |
//+------------------------------------------------------------------+
#ifndef __MULTIBOTPRO_COORDINATOR_MQH__
#define __MULTIBOTPRO_COORDINATOR_MQH__

#include "MultiBotPro_SystemState.mqh"
#include "MultiBotPro_MessageQueue.mqh"
#include "MultiBotPro_RiskEngine.mqh"

#define MBP_COORDINATOR_MAX_WORKER_MESSAGES_PER_CYCLE 16

class CCoordinator
{
private:
   CSystemState *m_systemState;
   CMbpMessageQueue *m_coordinatorQueue;
   CMbpMessageQueue *m_workerQueue;
   CRiskEngine *m_riskEngine;

   static ulong m_lastBankSaveMs;
   static ulong m_lastSyntheticPumpMs;
   static ulong m_lastDeferredHousekeepingMs;
   static ulong m_lastAccountSyncMs;
   static ulong m_lastDashboardUiMs;
   static ulong m_lastCoordinatorManageMs;
   static ulong m_lastBridgeProcessMs;
   static ulong m_lastTesterSupportMs;

public:
   CCoordinator(CSystemState *sysState, CMbpMessageQueue *coordQueue, CMbpMessageQueue *workerQueue, CRiskEngine *riskEngine) :
      m_systemState(sysState),
      m_coordinatorQueue(coordQueue),
      m_workerQueue(workerQueue),
      m_riskEngine(riskEngine)
   {
      m_lastBankSaveMs = 0;
      m_lastSyntheticPumpMs = 0;
      m_lastDeferredHousekeepingMs = 0;
      m_lastAccountSyncMs = 0;
      m_lastDashboardUiMs = 0;
      m_lastCoordinatorManageMs = 0;
      m_lastBridgeProcessMs = 0;
      m_lastTesterSupportMs = 0;
   }

   ~CCoordinator() {}

   // Initialize coordinator at startup
   void Initialize()
   {
      if(!m_systemState) return;
      m_systemState.SetDayStartEquity(AccountInfoDouble(ACCOUNT_EQUITY));
      m_systemState.SetHighWaterMark(AccountInfoDouble(ACCOUNT_EQUITY));
      m_systemState.SetMasterStartEquity(AccountInfoDouble(ACCOUNT_EQUITY));
      MqlDateTime dt;
      TimeToStruct(TimeCurrent(), dt);
      m_systemState.SetCurrentDayOfYear(dt.day_of_year);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("CCoordinator: Initialized");
   }

   // Main coordinator cycle (called from OnTimer)
   void ProcessCycle()
   {
      ulong t0 = GetTickCount64();
      ulong dDash = 0, dSync = 0, dWorkers = 0, dBridge = 0, dMaint = 0;
      ulong timerNowMs = GetTickCount();
      bool coordinatorMode = IsParallelCoordinatorMode();
      bool workerMode = IsParallelWorkerMode();

      // Publish heartbeats first. This must stay ahead of worker/chart
      // maintenance so workers do not pause while the coordinator is doing
      // heavier management work later in this timer pass.
      PublishHeartbeats(coordinatorMode);

      // Start click-originated commands before account synchronization,
      // message draining, or chart maintenance. Close/reset work is phased
      // through the timer lane, so command acknowledgement stays lightweight.
      ConsumeUiCommands();

      // Drain worker IPC before heavier account/chart/UI work so the bounded
      // queue cannot fill during long coordinator management passes.
      if(coordinatorMode)
         ProcessWorkerMessages();

      if(!m_systemState || !m_riskEngine) return;

      // Advance reset/close control work before account synchronization,
      // dashboard rendering, and chart housekeeping so button actions get
      // the earliest timer slice after command intake.
      ProcessTradeControl();

      if(IsDragging || G_DashboardDragArmed || MasterHasPendingTradeControlJob())
      {
         if(!IsDragging && !G_DashboardDragArmed && ShouldRun(m_lastDashboardUiMs, timerNowMs, 125))
            ManageDashboardUi(workerMode);
         return;
      }

      // Service Renko after urgent controls but before account, dashboard,
      // bridge, and housekeeping work can lengthen the live quote interval.
      ProcessSyntheticPump(timerNowMs, coordinatorMode);

      // Manage coordinator worker spawning/reconciliation BEFORE P4 dashboard visuals.
      // Keep 2.5s floor when any slot is unready; relax to 5s once all workers are healthy.
      bool hasUnreadySlot = false;
      int slotCount = ArraySize(G_WorkerSlots);
      if(slotCount <= 0)
         hasUnreadySlot = true;
      for(int ws = 0; ws < slotCount; ws++)
      {
         if(G_WorkerSlots[ws].symbol != "" &&
            (G_WorkerSlots[ws].chartId <= 0 || G_WorkerSlots[ws].lastHeartbeat <= 0))
         {
            hasUnreadySlot = true;
            break;
         }
      }
      uint coordFloorMs = hasUnreadySlot ? 2500 : 5000;
      uint coordCadenceMs = MathMin(coordFloorMs, MBP_Gov_ScaleIntervalMs(hasUnreadySlot ? 2000 : 4000, MBP_PRIO_P3_IPC_SYNC));
      bool coordFloorDue = (coordinatorMode &&
                            (m_lastCoordinatorManageMs == 0 || timerNowMs < m_lastCoordinatorManageMs ||
                             (timerNowMs - m_lastCoordinatorManageMs) >= coordFloorMs));
      if(coordinatorMode &&
         (coordFloorDue ||
          (MBP_Sched_HasBudget(MBP_PRIO_P3_IPC_SYNC) &&
           ShouldRun(m_lastCoordinatorManageMs, timerNowMs, coordCadenceMs))))
      {
         m_lastCoordinatorManageMs = timerNowMs;
         ulong s0 = GetTickCount64();
         ManageCoordinatorMode();
         dWorkers = GetTickCount64() - s0;
      }

      bool uiPriority = MasterIsUiPriorityWindowActive();

      // Dashboard UI management (P4 Visuals: scaled by Governor with bounded floor)
      int dashPressure = MBP_Gov_PressureState();
      uint dashFloorMs = (dashPressure >= MBP_GOV_PRESSURE_RED) ? 3000 : ((dashPressure == MBP_GOV_PRESSURE_ORANGE) ? 2000 : 1000);
      uint dashboardCadenceMs = uiPriority
                                ? 150
                                : MathMin(dashFloorMs, MBP_Gov_ScaleIntervalMs(1000, MBP_PRIO_P4_VISUAL_DIAG));
      bool runDashboardUi = false;
      if(G_ForceDashboardRefresh)
      {
         m_lastDashboardUiMs = timerNowMs;
         runDashboardUi = true;
      }
      else if((MBP_Sched_HasBudget(MBP_PRIO_P4_VISUAL_DIAG) ||
               (!workerMode && !IsDragging && !G_DashboardDragArmed)) &&
              ShouldRun(m_lastDashboardUiMs, timerNowMs, dashboardCadenceMs))
      {
         runDashboardUi = true;
      }

      if(runDashboardUi)
      {
         ulong s0 = GetTickCount64();
         ManageDashboardUi(workerMode);
         dDash = GetTickCount64() - s0;
      }

      bool uiInteractionBurst = (IsDragging || G_DashboardDragArmed ||
                                 MasterHasPendingTradeControlJob() ||
                                 MasterHasQueuedUiCommands() ||
                                 MBP_Gov_IsUiOrSafetyLeaseActive() ||
                                 (GetTickCount() < G_MasterUiPriorityUntilMs));

      // Keep active UI interactions (clicks, collapse, scale, settings, drags) top-priority
      // without starving worker spawning or bridge equity publishing on its floor.
      if(uiInteractionBurst)
      {
         uint configuredBridgeMsBurst = (uint)MathMax(200, MathMin(10000, (InpV3_HeartbeatIntervalMs > 0) ? InpV3_HeartbeatIntervalMs : 1000));
         uint bridgeFloorMsBurst = MathMax(configuredBridgeMsBurst, (uint)2000);
         if(!workerMode && !IsDragging && !G_DashboardDragArmed && !MasterHasPendingTradeControlJob() &&
            (m_lastBridgeProcessMs == 0 || timerNowMs < m_lastBridgeProcessMs ||
             (timerNowMs - m_lastBridgeProcessMs) >= bridgeFloorMsBurst))
         {
            m_lastBridgeProcessMs = timerNowMs;
            ProcessBridgeRequests();
         }
         return;
      }

      // Sync system state with current account after urgent UI control work (P3).
      uint syncCadenceMs = MBP_Gov_ScaleIntervalMs(1000, MBP_PRIO_P3_IPC_SYNC);
      if(MBP_Sched_HasBudget(MBP_PRIO_P3_IPC_SYNC) &&
         ShouldRun(m_lastAccountSyncMs, timerNowMs, syncCadenceMs))
      {
         ulong s0 = GetTickCount64();
         SyncAccountState();
         dSync = GetTickCount64() - s0;
      }

      // Bridge processing (P3 IPC sync, respects InpV3_HeartbeatIntervalMs with guaranteed floor so Slave equity/PnL stays fresh under GOV:RED).
      uint configuredBridgeMs = (uint)MathMax(200, MathMin(10000, (InpV3_HeartbeatIntervalMs > 0) ? InpV3_HeartbeatIntervalMs : 1000));
      uint bridgeFloorMs = MathMax(configuredBridgeMs, (uint)2000);
      uint bridgeCadenceMs = MathMin(bridgeFloorMs, MBP_Gov_ScaleIntervalMs(configuredBridgeMs, MBP_PRIO_P3_IPC_SYNC));
      bool bridgeFloorDue = (!workerMode &&
                             (m_lastBridgeProcessMs == 0 || timerNowMs < m_lastBridgeProcessMs ||
                              (timerNowMs - m_lastBridgeProcessMs) >= bridgeFloorMs));
      if(bridgeFloorDue ||
         (MBP_Sched_HasBudget(MBP_PRIO_P3_IPC_SYNC) &&
          ShouldRun(m_lastBridgeProcessMs, timerNowMs, bridgeCadenceMs)))
      {
         m_lastBridgeProcessMs = timerNowMs;
         ulong s0 = GetTickCount64();
         ProcessBridgeRequests();
         dBridge = GetTickCount64() - s0;
      }

      // Periodic maintenance (P5 Background + Idle SQLite WAL/Pruning + External Process Governor).
      if(MBP_Sched_HasBudget(MBP_PRIO_P5_BACKGROUND))
      {
         ulong s0 = GetTickCount64();
         PerformMaintenance(timerNowMs);
         dMaint = GetTickCount64() - s0;
      }
      MBP_Gov_GovernExternalWorkers();

      // Worker charts need a timer-side overlay pulse because live/custom bars do
      // not always arrive through the normal tick path while panel UI is active.
      RefreshWorkerChartOverlay(workerMode, coordinatorMode);

      // License verification
      VerifyLicensePeriodic(workerMode);

      // Tester support (throttled to 500ms on live charts)
      uint testerCadenceMs = MQLInfoInteger(MQL_TESTER) ? 250 : 500;
      if(ShouldRun(m_lastTesterSupportMs, timerNowMs, testerCadenceMs))
         HandleTesterMode(workerMode, coordinatorMode);

      ulong totalMs = GetTickCount64() - t0;
      if(coordinatorMode && totalMs >= 500 && MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
         PrintFormat("[Perf] Coordinator OnTimer slow=%I64ums (dash=%I64u sync=%I64u workers=%I64u bridge=%I64u maint=%I64u)",
                     totalMs, dDash, dSync, dWorkers, dBridge, dMaint);
   }

   // Handle chart event from OnChartEvent
   void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
   {
      if(id == CHARTEVENT_OBJECT_DRAG)
      {
         G_MasterUiPriorityUntilMs = GetTickCount() + 1000;
         MBP_RaiseTerminalUiPriority(1500);
         OnPanelDrag(sparam);
         return;
      }

      if(id == CHARTEVENT_MOUSE_MOVE)
      {
         if(IsDragging || G_DashboardDragArmed)
         {
            G_MasterUiPriorityUntilMs = GetTickCount() + 1000;
            MBP_RaiseTerminalUiPriority(1500);
         }
         HandleDashboardMouseMove((int)lparam, (int)dparam, (int)StringToInteger(sparam));
         return;
      }

      if(id == CHARTEVENT_OBJECT_CLICK)
      {
         G_MasterUiPriorityUntilMs = GetTickCount() + 1000;
         if(MQLInfoInteger(MQL_TESTER) && StringFind(sparam, "Btn_") == 0)
            return;

         MBP_RaiseTerminalUiPriority(1500);
         HandleDashboardClick(sparam);
         return;
      }
   }

   // Process incoming worker messages
   int ProcessWorkerMessages()
   {
      if(!m_workerQueue) return 0;

      int processedCount = 0;
      SMbpMessage msg;

      while(processedCount < MBP_COORDINATOR_MAX_WORKER_MESSAGES_PER_CYCLE &&
            m_workerQueue.Dequeue(msg))
      {
         switch(msg.msgType)
         {
            case MBP_MSG_RISK_BREACH:
               HandleWorkerRiskBreach(msg);
               break;
            case MBP_MSG_POSITION_OPEN:
            case MBP_MSG_POSITION_CLOSE:
            case MBP_MSG_POSITION_MODIFY:
               HandleWorkerPositionUpdate(msg);
               break;
            default:
               break;
         }
         processedCount++;
      }

      return processedCount;
   }

private:

   // === PRIVATE HELPERS ===

   bool ShouldRun(ulong &lastRunMs, const ulong nowMs, const uint cadenceMs)
   {
      if(lastRunMs == 0 || nowMs <= lastRunMs || (nowMs - lastRunMs) >= cadenceMs)
      {
         lastRunMs = nowMs;
         return true;
      }

      return false;
   }

   void SyncAccountState()
   {
      if(!m_riskEngine) return;

      if(IsBridgeRuntimeEnabled() && !IsParallelWorkerMode())
      {
         m_systemState.SetDayStartEquity(m_day_start_equity);
         m_systemState.SetMasterStartEquity(MasterStartEquity);
         m_systemState.SetHighWaterMark(g_HighWaterMark);
         m_systemState.SetTrailingStopLevel(g_TrailingStopLevel);
         m_systemState.SetEffectiveMasterRisk(EffectiveMasterRisk);
         m_systemState.SetDailyStopHit(m_daily_stop_hit);
         m_systemState.SetTotalStopHit(m_total_stop_hit);
         m_systemState.SetCurrentDayOfYear(m_current_day_of_year);
      }
      else
      {
         m_riskEngine.UpdateHighWaterMark();
         m_riskEngine.CheckAndResetDailyMetrics();
      }
      double currentEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      m_systemState.SetCacheIsTradingTime(IsTradingTime());

      if(IsParallelCoordinatorMode())
      {
         for(int s = 0; s < ArraySize(SymbolData); s++)
         {
            if(SymbolData[s].active)
               UpdatePositionTracking(s);
         }
      }
   }

   void PublishHeartbeats(bool coordinatorMode)
   {
      MasterPublishWorkerHeartbeat();

      if(coordinatorMode)
      {
         MBP_WriteCoordinatorAliveHeartbeat(G_RuntimeCoordinatorKey, ChartID());
         MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, IsPaused);
         MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, G_ResetPending || MasterHasPendingTradeControlJob());
      }
   }

   void ConsumeUiCommands()
   {
      MasterConsumeUiCommands();
   }

   void ManageCoordinatorMode()
   {
      MasterEnsureRuntimeWorkers();
   }

   void ManageDashboardUi(bool workerMode)
   {
      bool shouldManageDashboardUi = (!workerMode &&
                                      (ShowManualSection || ShowTradeList || Panel_IsModifying || MQLInfoInteger(MQL_TESTER)));
      bool uiPriorityActive = MasterIsUiPriorityWindowActive() || shouldManageDashboardUi;

      if(DashboardEnabledForThisChart() && !IsDragging && !G_DashboardDragArmed)
      {
         if(workerMode)
         {
            UpdateDashboard(0);
         }
         else if(shouldManageDashboardUi)
         {
            ManageManualSystem();
         }
         else
         {
            UpdateDashboard(0);
            if(!DashboardCollapsed)
            {
               if(Panel_IsModifying) ManageModificationMode();
               else ManageTradeListMode();
            }
            else if(!Panel_IsModifying)
            {
               ObjectsDeleteAll(0, BTN_PREFIX_LIST);
            }
         }
      }
   }

   void ProcessTradeControl()
   {
      MasterProcessTradeControlLane();
   }

   void ProcessBridgeRequests()
   {
      ProcessBridgePendingRequest();
      FlushBridgeSignalQueue();
      MasterProcessBridgeFeedback();
      MasterPublishBridgeState();
   }

   void PerformMaintenance(ulong timerNowMs)
   {
      bool uiPriorityActive = MasterIsUiPriorityWindowActive();
      uint bankSaveIntervalMs = 60000;

      if(timerNowMs - m_lastBankSaveMs >= bankSaveIntervalMs)
      {
         SaveAllBankStates();
         m_lastBankSaveMs = timerNowMs;
      }

      uint housekeepingIntervalMs = MBP_Gov_ScaleIntervalMs(uiPriorityActive ? 15000 : 10000, MBP_PRIO_P5_BACKGROUND);
      if(m_lastDeferredHousekeepingMs == 0 || timerNowMs < m_lastDeferredHousekeepingMs ||
         (timerNowMs - m_lastDeferredHousekeepingMs) >= housekeepingIntervalMs)
      {
         if(ShadowMaster_ShouldOwnRuntime())
            ShadowMaster_Supervise(false);
         ShadowMaster_PollConfigUpdates(false);
         MBP_Gov_RunIdleSqliteMaintenance();
         m_lastDeferredHousekeepingMs = timerNowMs;
      }
   }

   void ProcessSyntheticPump(ulong timerNowMs, bool coordinatorMode)
   {
      // Renko V3 owns a dedicated quote-to-custom-symbol lane. The timer is
      // configured to wake at this cadence, and every owned Renko producer is
      // pumped in the same pass. Keep this cadence stable during panel use;
      // the worker DLLs process independently and this publisher call is the
      // short operation that hands each worker its latest forming brick.
      if(MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
      {
         // OnTimer() pumps MasterPumpSyntheticLiveFeeds() / MasterPumpWorkerSyntheticFeeds()
         // ahead of ProcessCycle(), so avoid double-pumping inside the same timer pass.
         m_lastSyntheticPumpMs = timerNowMs;
         return;
      }

      bool uiPriorityActive = MasterIsUiPriorityWindowActive();
      int configuredPumpMs = InpSyntheticPumpIntervalMs;
      uint syntheticPumpIntervalMs = (configuredPumpMs <= 0) ? 0 : (uint)configuredPumpMs;
      uint effectivePumpIntervalMs = syntheticPumpIntervalMs;

      if(uiPriorityActive)
      {
         if(effectivePumpIntervalMs == 0)
            effectivePumpIntervalMs = 250;
         else
            effectivePumpIntervalMs = MathMax((uint)250, effectivePumpIntervalMs * 4);
      }

      if(effectivePumpIntervalMs == 0 ||
         m_lastSyntheticPumpMs == 0 ||
         (timerNowMs - m_lastSyntheticPumpMs) >= effectivePumpIntervalMs)
      {
         MasterPumpTimerServices();
         m_lastSyntheticPumpMs = timerNowMs;
      }
   }

   void RefreshWorkerChartOverlay(bool workerMode, bool coordinatorMode)
   {
      if(!workerMode || coordinatorMode) return;
      if(G_IS_DEINIT || IsStopped()) return;
   }

   void VerifyLicensePeriodic(bool workerMode)
   {
      if(workerMode) return;

      static int auth_timer_ticks = 0;
      static int failed_network_retries = 0;
      auth_timer_ticks++;
      if(auth_timer_ticks >= 28800)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Running background license verification...");
         if(!VerifyLicense())
         {
            if(G_LicenseExpiredExplicit)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Subscription expired mid-session. Executing a hard shutdown.");
               for(int i = 0; i < ArraySize(SymbolData); i++)
               {
                  if(SymbolData[i].active)
                  {
                     CloseAllGridPositions(i, "License Expired");
                     ResetGridTracking(i);
                  }
               }
               CloseAllGlobalPositions("License Expired");
               ExpertRemove();
               return;
            }
            else
            {
               // Communication or network error: schedule retry in 5 minutes (2400 ticks at 125ms)
               auth_timer_ticks = 28800 - 2400;
               failed_network_retries++;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                  Print(EmojiWarning(), " Background license check connection failure (attempt #", failed_network_retries, "). Retrying in 5 minutes.");
               return;
            }
         }
         else
         {
            failed_network_retries = 0;
         }
         auth_timer_ticks = 0;
      }
   }

   void HandleTesterMode(bool workerMode, bool coordinatorMode)
   {
      MasterHandleTesterCharts();

      if(MQLInfoInteger(MQL_TESTER) && !workerMode)
         MasterPollDashboardButtons();

      const bool isTester = (bool)MQLInfoInteger(MQL_TESTER);
      const bool ticksStale = (G_LastRealTickMs == 0 || (GetTickCount64() - G_LastRealTickMs) >= 1000);
      const bool renko = (MBP_EffectiveDataMode() == MBP_DATA_RENKO_V3);
      if((isTester || ((ForceTimerExecution || renko) && ticksStale)) &&
         !MasterIsUiPriorityWindowActive() && !coordinatorMode)
         Master_OnTick();
   }

   void HandleDashboardClick(const string &sparam)
   {
      if(G_DashboardDragArmed && !IsDragging)
      {
         G_DashboardDragArmed = false;
         DragInteractionX = 0;
         DragInteractionY = 0;
         ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
      }

      if(sparam == "Dash_BG" || sparam == "Dash_Title" || sparam == "Dash_RobotPic")
      {
         G_DashboardDragArmed = true;
         G_DashboardDragStartX = DashboardX;
         G_DashboardDragStartY = DashboardY;
         ChartSetInteger(0, CHART_MOUSE_SCROLL, false);
         return;
      }

      if(StringFind(sparam, "Btn_") == 0)
      {
         ProcessButtonClick(sparam);
         return;
      }

      if(StringFind(sparam, "MAN_") == 0)
      {
         ProcessManualButtonClick(sparam);
         return;
      }

      if(StringFind(sparam, BTN_PREFIX_LIST) == 0)
      {
         ProcessTradeListClick(sparam);
         return;
      }

      if(StringFind(sparam, "NewsLine_") >= 0 || StringFind(sparam, "NewsIcon_") >= 0)
      {
         string idStr = StringSubstr(sparam, 9);
         ShowNewsDetails("NewsLine_" + idStr);
      }
      else if(StringFind(sparam, "Row_Sym_") == 0)
      {
         ProcessSymbolRowClick(sparam);
      }
   }

   void ProcessButtonClick(const string &buttonName)
   {
      int queuedSymbolIndex = -1;
      int queuedCommand = MBP_UI_CMD_NONE;

      if(buttonName == "Btn_MasterReset") queuedCommand = MBP_UI_CMD_MASTER_RESET;
      else if(buttonName == "Btn_Pause") queuedCommand = MBP_UI_CMD_TOGGLE_PAUSE;
      else if(buttonName == "Btn_Collapse") queuedCommand = MBP_UI_CMD_TOGGLE_COLLAPSE;
      else if(buttonName == "Btn_Dash_Scale_P") queuedCommand = MBP_UI_CMD_DASH_SCALE_UP;
      else if(buttonName == "Btn_Dash_Scale_M") queuedCommand = MBP_UI_CMD_DASH_SCALE_DOWN;
      else if(buttonName == "Btn_ToggleMan") queuedCommand = MBP_UI_CMD_TOGGLE_MANUAL_SECTION;
      else if(buttonName == "Btn_ToggleList") queuedCommand = MBP_UI_CMD_TOGGLE_TRADE_LIST;
      else if(buttonName == "Btn_CloseAll") queuedCommand = MBP_UI_CMD_CLOSE_ALL;
      else if(buttonName == "Btn_Settings_Open") queuedCommand = MBP_UI_CMD_OPEN_SETTINGS_PANEL;
      else if(buttonName == "Btn_Settings_Close") queuedCommand = MBP_UI_CMD_CLOSE_SETTINGS_PANEL;
      else if(buttonName == "Btn_Settings_Scale_P") queuedCommand = MBP_UI_CMD_SETTINGS_SCALE_UP;
      else if(buttonName == "Btn_Settings_Scale_M") queuedCommand = MBP_UI_CMD_SETTINGS_SCALE_DOWN;
      else if(buttonName == "Btn_Settings_Mode_Select") queuedCommand = MBP_UI_CMD_SETTINGS_MODE_NEXT;
      else if(buttonName == "Btn_Settings_Mode_OK") queuedCommand = MBP_UI_CMD_SETTINGS_APPLY_MODE;
      else if(buttonName == "Btn_Settings_GovMode") queuedCommand = MBP_UI_CMD_SETTINGS_GOV_MODE_CYCLE;
      else if(buttonName == "Btn_CloseChart")
      {
         queuedCommand = MBP_UI_CMD_CLOSE_SYMBOL;
         queuedSymbolIndex = ResolveDashboardFocusSymbolIndex();
         if(queuedSymbolIndex < 0)
         {
            queuedSymbolIndex = GetSymbolIndex(_Symbol);
            if(queuedSymbolIndex == -1)
               queuedSymbolIndex = GetSymbolIndex(RealSymbol);
         }
      }

      if(queuedCommand != MBP_UI_CMD_NONE)
      {
         bool isImmediateUiCommand = (queuedCommand == MBP_UI_CMD_TOGGLE_PAUSE ||
                                      queuedCommand == MBP_UI_CMD_TOGGLE_COLLAPSE ||
                                      queuedCommand == MBP_UI_CMD_DASH_SCALE_UP ||
                                      queuedCommand == MBP_UI_CMD_DASH_SCALE_DOWN ||
                                      queuedCommand == MBP_UI_CMD_TOGGLE_MANUAL_SECTION ||
                                      queuedCommand == MBP_UI_CMD_TOGGLE_TRADE_LIST ||
                                      queuedCommand == MBP_UI_CMD_OPEN_SETTINGS_PANEL ||
                                      queuedCommand == MBP_UI_CMD_CLOSE_SETTINGS_PANEL ||
                                      queuedCommand == MBP_UI_CMD_SETTINGS_SCALE_UP ||
                                      queuedCommand == MBP_UI_CMD_SETTINGS_SCALE_DOWN ||
                                      queuedCommand == MBP_UI_CMD_SETTINGS_MODE_NEXT ||
                                      queuedCommand == MBP_UI_CMD_SETTINGS_APPLY_MODE ||
                                      queuedCommand == MBP_UI_CMD_SETTINGS_GOV_MODE_CYCLE ||
                                      queuedCommand == MBP_UI_CMD_MASTER_RESET ||
                                      queuedCommand == MBP_UI_CMD_CLOSE_ALL ||
                                      queuedCommand == MBP_UI_CMD_CLOSE_SYMBOL);

         if(!MQLInfoInteger(MQL_TESTER) && isImmediateUiCommand)
         {
            RememberDashboardButtonHandled(buttonName);
            MasterRaiseUiPriorityWindow(1200);

            SMasterUiCommand immediateCmd;
            ZeroMemory(immediateCmd);
            immediateCmd.type = queuedCommand;
            immediateCmd.symbolIndex = queuedSymbolIndex;
            immediateCmd.buttonName = buttonName;
            MasterExecuteUiCommand(immediateCmd);
         }
         else
         {
            MasterEnqueueUiCommand(queuedCommand, queuedSymbolIndex, buttonName);
            ChartRedraw(0);
         }
      }

      RememberDashboardButtonHandled(buttonName);
      if(ObjectFind(0, buttonName) >= 0)
         ObjectSetInteger(0, buttonName, OBJPROP_STATE, false);
      ChartRedraw(0);
   }

   void ProcessManualButtonClick(const string &buttonName)
   {
      RememberDashboardButtonHandled(buttonName);
      if(ObjectFind(0, buttonName) >= 0)
         ObjectSetInteger(0, buttonName, OBJPROP_STATE, false);
      MasterRaiseUiPriorityWindow(1200);

      if(buttonName == MAN_BTN_SCALE_P)
      {
         if(Panel_Scale < 2.5) Panel_Scale += 0.1;
         Panel_ManX = (int)ObjectGetInteger(0, "MAN_BG", OBJPROP_XDISTANCE);
         Panel_ManY = (int)ObjectGetInteger(0, "MAN_BG", OBJPROP_YDISTANCE);
         ObjectsDeleteAll(0, "MAN_");
         DrawManualEntryPanel();
         ChartRedraw(0);
         return;
      }
      if(buttonName == MAN_BTN_SCALE_M)
      {
         if(Panel_Scale > 0.5) Panel_Scale -= 0.1;
         Panel_ManX = (int)ObjectGetInteger(0, "MAN_BG", OBJPROP_XDISTANCE);
         Panel_ManY = (int)ObjectGetInteger(0, "MAN_BG", OBJPROP_YDISTANCE);
         ObjectsDeleteAll(0, "MAN_");
         DrawManualEntryPanel();
         ChartRedraw(0);
         return;
      }
      if(buttonName == MAN_BTN_LOT_P)
      {
         double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
         if(step <= 0) step = 0.01;
         Panel_ManualLot += step;
         Panel_ManualLot = NormalizeDouble(Panel_ManualLot, 2);
         if(ObjectFind(0, MAN_EDIT_LOT) >= 0)
            ObjectSetString(0, MAN_EDIT_LOT, OBJPROP_TEXT, DoubleToString(Panel_ManualLot, 2));
         ChartRedraw(0);
         return;
      }
      if(buttonName == MAN_BTN_LOT_PP)
      {
         double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
         if(step <= 0) step = 0.01;
         Panel_ManualLot += (step * 10);
         Panel_ManualLot = NormalizeDouble(Panel_ManualLot, 2);
         if(ObjectFind(0, MAN_EDIT_LOT) >= 0)
            ObjectSetString(0, MAN_EDIT_LOT, OBJPROP_TEXT, DoubleToString(Panel_ManualLot, 2));
         ChartRedraw(0);
         return;
      }
      if(buttonName == MAN_BTN_LOT_M)
      {
         double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
         if(step <= 0) step = 0.01;
         double min = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(min <= 0) min = 0.01;
         Panel_ManualLot -= step;
         if(Panel_ManualLot < min) Panel_ManualLot = min;
         Panel_ManualLot = NormalizeDouble(Panel_ManualLot, 2);
         if(ObjectFind(0, MAN_EDIT_LOT) >= 0)
            ObjectSetString(0, MAN_EDIT_LOT, OBJPROP_TEXT, DoubleToString(Panel_ManualLot, 2));
         ChartRedraw(0);
         return;
      }
      if(buttonName == MAN_BTN_LOT_MM)
      {
         double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
         if(step <= 0) step = 0.01;
         double min = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(min <= 0) min = 0.01;
         Panel_ManualLot -= (step * 10);
         if(Panel_ManualLot < min) Panel_ManualLot = min;
         Panel_ManualLot = NormalizeDouble(Panel_ManualLot, 2);
         if(ObjectFind(0, MAN_EDIT_LOT) >= 0)
            ObjectSetString(0, MAN_EDIT_LOT, OBJPROP_TEXT, DoubleToString(Panel_ManualLot, 2));
         ChartRedraw(0);
         return;
      }

      int idx = -1;
      if(RealSymbol != "") idx = GetSymbolIndex(RealSymbol);
      if(idx == -1) idx = GetSymbolIndex(_Symbol);
      if(idx == -1 && ArraySize(SymbolData) > 0) idx = 0;

      if(buttonName == MAN_BTN_BUY)
      {
         if(idx >= 0)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(">>> MANUAL BUY BUTTON CLICKED for Index ", idx, " (", SymbolData[idx].symbol, ")");
            OpenTrade(idx, ORDER_TYPE_BUY, Panel_ManualLot, false, true);
            ChartRedraw(0);
         }
         return;
      }
      if(buttonName == MAN_BTN_SELL)
      {
         if(idx >= 0)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(">>> MANUAL SELL BUTTON CLICKED for Index ", idx, " (", SymbolData[idx].symbol, ")");
            OpenTrade(idx, ORDER_TYPE_SELL, Panel_ManualLot, false, true);
            ChartRedraw(0);
         }
         return;
      }
      if(buttonName == MAN_BTN_CLOSE)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(">>> MANUAL PANIC CLOSE CLICKED");
         CloseAllGlobalPositions("Manual Button");
         if(idx >= 0)
         {
            CloseAllGridPositions(idx, "Manual Button");
            ResetGridTracking(idx);
         }
         ChartRedraw(0);
         return;
      }
   }

   void ProcessTradeListClick(const string &buttonName)
   {
      RememberDashboardButtonHandled(buttonName);
      if(ObjectFind(0, buttonName) >= 0)
         ObjectSetInteger(0, buttonName, OBJPROP_STATE, false);
      MasterRaiseUiPriorityWindow(1000);

      if(StringFind(buttonName, BTN_PREFIX_LIST + "CLOSE_") == 0)
      {
         string ticketStr = StringSubstr(buttonName, StringLen(BTN_PREFIX_LIST + "CLOSE_"));
         ulong ticket = (ulong)StringToInteger(ticketStr);
         if(ticket > 0)
         {
            Trade.PositionClose(ticket);
            ObjectsDeleteAll(0, BTN_PREFIX_LIST);
            ManageTradeListMode();
            ChartRedraw(0);
         }
         return;
      }
      if(StringFind(buttonName, BTN_PREFIX_LIST + "EDIT_") == 0)
      {
         string ticketStr = StringSubstr(buttonName, StringLen(BTN_PREFIX_LIST + "EDIT_"));
         ulong ticket = (ulong)StringToInteger(ticketStr);
         if(ticket > 0 && PositionSelectByTicket(ticket))
         {
            Panel_SelectedTicket = ticket;
            Panel_IsModifying = true;
            double sl = PositionGetDouble(POSITION_SL);
            double tp = PositionGetDouble(POSITION_TP);
            double pr = PositionGetDouble(POSITION_PRICE_OPEN);
            if(sl == 0) sl = pr;
            if(tp == 0) tp = pr;
            CreateLineObj(MP_HL_SL, sl, clrRed);
            CreateLineObj(MP_HL_TP, tp, clrLime);
            ObjectsDeleteAll(0, BTN_PREFIX_LIST);
            ChartRedraw(0);
         }
         return;
      }
   }

   void ProcessSymbolRowClick(const string &symbolRowObj)
   {
      static string lastClickedSymObj = "";
      static uint lastClickTimeSym = 0;
      uint currentTime = GetTickCount();

      if(symbolRowObj == lastClickedSymObj && (currentTime - lastClickTimeSym) < 500)
      {
         int row = (int)StringToInteger(StringSubstr(symbolRowObj, 8));
         int idx = GetDashboardSymbolIndexByRow(row);
         if(idx >= 0 && idx < ArraySize(SymbolData))
         {
            string targetSymbol = ResolveManagedAnalysisSymbol(idx);
            string targetBaseSymbol = (SymbolData[idx].BaseSymbol != "") ? SymbolData[idx].BaseSymbol : GetBaseSymbol(targetSymbol);
            SetDashboardFocusSymbol(targetBaseSymbol);
            SaveFastChartSwitchDashboardState();

            if(targetSymbol == "")
               targetSymbol = targetBaseSymbol;

            if(targetSymbol != "" && SymbolSelect(targetSymbol, true))
            {
               MarkFastChartSwitchPending();
               ResetLastError();
               ENUM_TIMEFRAMES targetPeriod = MBP_IsSyntheticDataMode(SymbolData[idx].DataMode)
                                              ? PERIOD_M1
                                              : (ENUM_TIMEFRAMES)ChartPeriod(0);
               if(!ChartSetSymbolPeriod(0, targetSymbol, targetPeriod))
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Dashboard symbol switch failed for ", targetSymbol, ". Error=", _LastError);
            }
            else
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Dashboard symbol switch skipped. Symbol unavailable: ", targetSymbol);
            }
         }
      }

      lastClickedSymObj = symbolRowObj;
      lastClickTimeSym = currentTime;
   }

   bool IsDashboardDragHandlePoint(const int mouseX, const int mouseY)
   {
      if(!DashboardEnabledForThisChart() || ObjectFind(0, "Dash_BG") < 0)
         return false;

      int width = GetDashboardWidth();
      int headerHeight = S_Dash(30);
      int controlStartX = IsWorkerDashboardMode() ? S_Dash(215) : S_Dash(215);

      return (mouseX >= DashboardX &&
              mouseX <= DashboardX + width &&
              mouseY >= DashboardY &&
              mouseY <= DashboardY + headerHeight &&
              mouseX < DashboardX + controlStartX);
   }

   void HandleDashboardMouseMove(const int mouseX, const int mouseY, const int buttons)
   {
      bool leftButtonDown = ((buttons & 1) == 1);

      if(!leftButtonDown)
      {
         if(IsDragging || G_DashboardDragArmed)
         {
            if(IsDragging)
            {
               DashboardX = MathMax(0, mouseX - DragInteractionX);
               DashboardY = MathMax(0, mouseY - DragInteractionY);
            }
            IsDragging = false;
            G_DashboardDragArmed = false;
            DragInteractionX = 0;
            DragInteractionY = 0;
            ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
            MoveDashboard(DashboardX, DashboardY);
            SyncDashboardHeartbeatLayout();
            ChartRedraw(0);
            SaveFastChartSwitchDashboardState();
            MBP_SetTerminalUiPriorityTail(300);
         }
         return;
      }

      if(!DashboardEnabledForThisChart() || (DashboardCollapsed && ObjectFind(0, "Dash_BG") < 0))
         return;

      if(!IsDragging)
      {
         if(!G_DashboardDragArmed && !IsDashboardDragHandlePoint(mouseX, mouseY))
            return;

         IsDragging = true;
         G_DashboardDragArmed = false;
         DragInteractionX = mouseX - DashboardX;
         DragInteractionY = mouseY - DashboardY;
         G_DashboardDragStartX = DashboardX;
         G_DashboardDragStartY = DashboardY;
         ChartSetInteger(0, CHART_MOUSE_SCROLL, false);
         MasterRaiseUiPriorityWindow(1500);
         MBP_RaiseTerminalUiPriority(1500);
      }

      int newX = MathMax(0, mouseX - DragInteractionX);
      int newY = MathMax(0, mouseY - DragInteractionY);
      if(newX == DashboardX && newY == DashboardY)
         return;

      DashboardX = newX;
      DashboardY = newY;
      static ulong lastPaintMs = 0;
      static int s_lastDragPaintX = -1;
      static int s_lastDragPaintY = -1;
      ulong now = GetTickCount64();
      uint dragThrottleMs = InpLiveDragging ? 60 : 33;
      if(now - lastPaintMs < dragThrottleMs)
         return;
      if(InpLiveDragging && s_lastDragPaintX >= 0 &&
         MathAbs(DashboardX - s_lastDragPaintX) < 4 &&
         MathAbs(DashboardY - s_lastDragPaintY) < 4)
         return;
      lastPaintMs = now;
      s_lastDragPaintX = DashboardX;
      s_lastDragPaintY = DashboardY;
      if(InpLiveDragging)
         MoveDashboard(DashboardX, DashboardY, true);
      else
         MoveDashboardFrameOnly(DashboardX, DashboardY);
      G_MasterUiPriorityUntilMs = GetTickCount() + 1000;
      MBP_RaiseTerminalUiPriority(1500);
   }

   void HandleWorkerRiskBreach(const SMbpMessage &msg)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("CCoordinator: Worker risk breach from " + msg.senderSymbol);
      if(m_riskEngine)
         m_riskEngine.SetEquityBlock("Worker risk breach: " + msg.dataStr);
   }

   void HandleWorkerPositionUpdate(const SMbpMessage &msg)
   {
      if(m_coordinatorQueue)
         m_coordinatorQueue.AcknowledgeById(msg.ackId);
   }
};

// Static member initialization
ulong CCoordinator::m_lastBankSaveMs = 0;
ulong CCoordinator::m_lastSyntheticPumpMs = 0;
ulong CCoordinator::m_lastDeferredHousekeepingMs = 0;
ulong CCoordinator::m_lastAccountSyncMs = 0;
ulong CCoordinator::m_lastDashboardUiMs = 0;
ulong CCoordinator::m_lastCoordinatorManageMs = 0;
ulong CCoordinator::m_lastBridgeProcessMs = 0;
ulong CCoordinator::m_lastTesterSupportMs = 0;

#endif

