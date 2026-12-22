#ifndef __MULTIBOTPRO_SCHEDULER_MQH__
#define __MULTIBOTPRO_SCHEDULER_MQH__
#property strict

//+------------------------------------------------------------------+
//| Synaptix Resource Governor (SRG) v2 - Cooperative Scheduler      |
//| Combines P0-P5 priority arbitration, coalescing ring queue,      |
//| microsecond frame budgets, risk-first per-symbol urgency sorting,|
//| idle SQLite WAL/row maintenance, slow-chart isolation, manual    |
//| AUTO/ECO/TURBO control, and cross-terminal Master+Slave leases.  |
//+------------------------------------------------------------------+

#define MBP_PRIO_P0_REALTIME     0
#define MBP_PRIO_P1_EXECUTION    1
#define MBP_PRIO_P2_FEED_SIGNAL  2
#define MBP_PRIO_P3_IPC_SYNC     3
#define MBP_PRIO_P4_VISUAL_DIAG  4
#define MBP_PRIO_P5_BACKGROUND   5

#define MBP_GOV_PRESSURE_GREEN   0
#define MBP_GOV_PRESSURE_YELLOW  1
#ifndef MBP_GOV_PRESSURE_ORANGE
#define MBP_GOV_PRESSURE_ORANGE  2
#endif
#ifndef MBP_GOV_PRESSURE_RED
#define MBP_GOV_PRESSURE_RED     3
#endif

#define MBP_GOV_MODE_AUTO        0
#define MBP_GOV_MODE_ECO         1
#define MBP_GOV_MODE_TURBO       2

#define MBP_SCHED_TASK_HEARTBEAT     1
#define MBP_SCHED_TASK_UI_CMD        2
#define MBP_SCHED_TASK_WORKER_IPC    3
#define MBP_SCHED_TASK_TRADE_CTRL    4
#define MBP_SCHED_TASK_RENKO_PUMP    5
#define MBP_SCHED_TASK_ATR_CACHE     6
#define MBP_SCHED_TASK_ACCOUNT_SYNC  7
#define MBP_SCHED_TASK_BRIDGE_SYNC   8
#define MBP_SCHED_TASK_DASHBOARD_UI  9
#define MBP_SCHED_TASK_VISUAL_OVL    10
#define MBP_SCHED_TASK_MAINTENANCE   11
#define MBP_SCHED_TASK_SHADOW_GOV    12

#define MBP_SCHED_RING_CAP 64

struct SMBP_SchedItem
{
   bool  used;
   int   taskType;
   int   symbolIndex;
   int   priority;
   ulong enqueuedMs;
   ulong maxWaitMs;
};

static SMBP_SchedItem g_SrgRing[MBP_SCHED_RING_CAP];
static bool  g_SrgDllActive = false;
static ulong g_SrgFrameStartUs = 0;
static ulong g_SrgFrameBudgetUs = 12000;
static ulong g_SrgLastTelemetryPollMs = 0;
static int   g_SrgTelemetry[10] = {0, 0, 0, 0, 0, 12000, 60, 0, 0, 0};
static int   g_SrgLastTickUs = 0;
static int   g_SrgLastTimerUs = 0;
static int   g_SrgManualMode = MBP_GOV_MODE_AUTO;
static ulong g_SrgLocalUiLeaseUntilMs = 0;
static ulong g_SrgLocalSafetyLeaseUntilMs = 0;
static ulong g_SrgLocalSlaveExecUntilMs = 0;
static ulong g_SrgLastDegradedCheckMs = 0;
static bool  g_SrgCurrentChartDegraded = false;
static ulong g_SrgLastDegradedWarnMs = 0;

string MBP_Gov_ModeGVName()
{
   return "MBP_GOV_MODE_" + MBP_TerminalInstanceToken();
}

bool MBP_Gov_CanUseDll()
{
#ifdef MBP_COMPILE_GOV_DLL
   if(!InpEnableResourceGovernor)
      return false;
   return (TerminalInfoInteger(TERMINAL_DLLS_ALLOWED) != 0 &&
           MQLInfoInteger(MQL_DLLS_ALLOWED) != 0);
#else
   return false;
#endif
}

void MBP_Gov_Init()
{
   for(int i = 0; i < MBP_SCHED_RING_CAP; i++)
      g_SrgRing[i].used = false;

   g_SrgManualMode = MBP_GOV_MODE_AUTO;
   string gvName = MBP_Gov_ModeGVName();
   if(GlobalVariableCheck(gvName))
   {
      int savedMode = (int)GlobalVariableGet(gvName);
      if(savedMode >= MBP_GOV_MODE_AUTO && savedMode <= MBP_GOV_MODE_TURBO)
         g_SrgManualMode = savedMode;
   }

   g_SrgDllActive = false;
   if(!MBP_Gov_CanUseDll())
      return;

#ifdef MBP_COMPILE_GOV_DLL
   string tag = MBP_TerminalInstanceToken() + "_" + MBP_SanitizeRuntimeToken(MBP_GetPrimaryBridgeChannel());
   string jsonPath = (IsParallelWorkerMode() || IsSlaveModeSelected())
                     ? ""
                     : (TerminalInfoString(TERMINAL_DATA_PATH) + "\\MQL5\\Files\\governor_state.json");
   if(SRG_InitW(tag, jsonPath) != 0)
   {
      g_SrgDllActive = true;
      SRG_ConfigureThresholds(InpGovCpuYellowPct, InpGovCpuOrangePct, InpGovCpuRedPct,
                              InpGovRamYellowPct, InpGovRamOrangePct, InpGovRamRedPct);
      SRG_SetCrossTerminalSync(InpGovCrossTerminalSync ? 1 : 0);
      SRG_SetManualMode(g_SrgManualMode);
      SRG_GetTelemetry(g_SrgTelemetry, 10);
   }
#endif
}

void MBP_Gov_Shutdown()
{
   if(g_SrgDllActive)
   {
#ifdef MBP_COMPILE_GOV_DLL
      SRG_Shutdown();
#endif
      g_SrgDllActive = false;
   }
}

void MBP_Gov_RefreshTelemetry(const bool force = false)
{
   ulong nowMs = GetTickCount64();
   if(!force && g_SrgLastTelemetryPollMs > 0 && nowMs >= g_SrgLastTelemetryPollMs &&
      (nowMs - g_SrgLastTelemetryPollMs) < MBP_Speed_GovTelemetryMs())
      return;
   g_SrgLastTelemetryPollMs = nowMs;

   if(g_SrgDllActive && MBP_Gov_CanUseDll())
   {
#ifdef MBP_COMPILE_GOV_DLL
      int buf[10];
      ArrayInitialize(buf, 0);
      int count = SRG_GetTelemetry(buf, 10);
      if(count >= 7)
      {
         for(int i = 0; i < MathMin(count, 10); i++)
            g_SrgTelemetry[i] = buf[i];
         if(count < 10)
            g_SrgTelemetry[9] = (nowMs < g_SrgLocalSlaveExecUntilMs) ? 1 : 0;
         return;
      }
#endif
   }

   int maxUs = MathMax(g_SrgLastTickUs, g_SrgLastTimerUs);
   int p = MBP_GOV_PRESSURE_GREEN;
   if(nowMs < g_SrgLocalUiLeaseUntilMs || nowMs < g_SrgLocalSafetyLeaseUntilMs || maxUs >= 150000)
      p = MBP_GOV_PRESSURE_RED;
   else if(nowMs < g_SrgLocalSlaveExecUntilMs || maxUs >= 60000)
      p = MBP_GOV_PRESSURE_ORANGE;
   else if(maxUs >= 20000)
      p = MBP_GOV_PRESSURE_YELLOW;

   if(g_SrgManualMode == MBP_GOV_MODE_ECO && p < MBP_GOV_PRESSURE_ORANGE)
      p = MBP_GOV_PRESSURE_ORANGE;
   else if(g_SrgManualMode == MBP_GOV_MODE_TURBO &&
           nowMs >= g_SrgLocalUiLeaseUntilMs &&
           nowMs >= g_SrgLocalSafetyLeaseUntilMs &&
           p > MBP_GOV_PRESSURE_YELLOW)
      p = MBP_GOV_PRESSURE_YELLOW;

   g_SrgTelemetry[0] = p;
   g_SrgTelemetry[5] = (p == MBP_GOV_PRESSURE_RED) ? 2000 : ((p == MBP_GOV_PRESSURE_ORANGE) ? 3000 : ((p == MBP_GOV_PRESSURE_YELLOW) ? 6000 : 12000));
   g_SrgTelemetry[6] = (p == MBP_GOV_PRESSURE_RED) ? 0 : ((p == MBP_GOV_PRESSURE_ORANGE) ? 10 : ((p == MBP_GOV_PRESSURE_YELLOW) ? 30 : 60));
   g_SrgTelemetry[7] = (nowMs < g_SrgLocalUiLeaseUntilMs) ? 1 : 0;
   g_SrgTelemetry[8] = (nowMs < g_SrgLocalSafetyLeaseUntilMs) ? 1 : 0;
   g_SrgTelemetry[9] = (nowMs < g_SrgLocalSlaveExecUntilMs) ? 1 : 0;
}

int MBP_Gov_PressureState()
{
   if(!InpEnableResourceGovernor)
      return MBP_GOV_PRESSURE_GREEN;
   MBP_Gov_RefreshTelemetry(false);
   return g_SrgTelemetry[0];
}

int MBP_Gov_GetManualMode()
{
   return g_SrgManualMode;
}

string MBP_Gov_ManualModeText()
{
   if(g_SrgManualMode == MBP_GOV_MODE_ECO)   return "ECO";
   if(g_SrgManualMode == MBP_GOV_MODE_TURBO) return "TURBO";
   return "AUTO";
}

color MBP_Gov_ManualModeColor()
{
   if(g_SrgManualMode == MBP_GOV_MODE_ECO)   return clrDarkGoldenrod;
   if(g_SrgManualMode == MBP_GOV_MODE_TURBO) return clrDarkGreen;
   return clrMidnightBlue;
}

void MBP_Gov_CycleManualMode()
{
   g_SrgManualMode = (g_SrgManualMode + 1) % 3;
   GlobalVariableSet(MBP_Gov_ModeGVName(), (double)g_SrgManualMode);
   if(g_SrgDllActive && MBP_Gov_CanUseDll())
   {
#ifdef MBP_COMPILE_GOV_DLL
      SRG_SetManualMode(g_SrgManualMode);
#endif
   }
   MBP_Gov_RefreshTelemetry(true);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print("[Governor] Mode switched to ", MBP_Gov_ManualModeText());
}

bool MBP_Gov_IsUiOrSafetyLeaseActive()
{
   ulong nowMs = GetTickCount64();
   if(nowMs < g_SrgLocalUiLeaseUntilMs || nowMs < g_SrgLocalSafetyLeaseUntilMs)
      return true;
   if(g_SrgDllActive)
   {
      MBP_Gov_RefreshTelemetry(false);
      return (g_SrgTelemetry[7] != 0 || g_SrgTelemetry[8] != 0);
   }
   return false;
}

bool MBP_Gov_IsSlaveExecLeaseActive()
{
   if(!InpEnableResourceGovernor || !InpGovCrossTerminalSync)
      return false;
   ulong nowMs = GetTickCount64();
   if(nowMs < g_SrgLocalSlaveExecUntilMs)
      return true;
   if(g_SrgDllActive)
   {
      MBP_Gov_RefreshTelemetry(false);
      return (g_SrgTelemetry[9] != 0);
   }
   return false;
}

void MBP_Gov_RaiseUiLease(const int durationMs)
{
   int ms = MathMax(50, MathMin(15000, durationMs));
   ulong until = GetTickCount64() + (ulong)ms;
   if(until > g_SrgLocalUiLeaseUntilMs)
      g_SrgLocalUiLeaseUntilMs = until;

   if(g_SrgDllActive && MBP_Gov_CanUseDll())
   {
#ifdef MBP_COMPILE_GOV_DLL
      SRG_RaisePriorityLease(0, ms);
      SRG_GetTelemetry(g_SrgTelemetry, 10);
#endif
   }
}

void MBP_Gov_RaiseSafetyLease(const int durationMs)
{
   int ms = MathMax(100, MathMin(15000, durationMs));
   ulong until = GetTickCount64() + (ulong)ms;
   if(until > g_SrgLocalSafetyLeaseUntilMs)
      g_SrgLocalSafetyLeaseUntilMs = until;

   if(g_SrgDllActive && MBP_Gov_CanUseDll())
   {
#ifdef MBP_COMPILE_GOV_DLL
      SRG_RaisePriorityLease(1, ms);
      SRG_GetTelemetry(g_SrgTelemetry, 10);
#endif
   }
}

void MBP_Gov_RaiseSlaveExecLease(const int durationMs)
{
   if(!InpEnableResourceGovernor || !InpGovCrossTerminalSync)
      return;

   int ms = MathMax(50, MathMin(10000, durationMs));
   ulong until = GetTickCount64() + (ulong)ms;
   if(until > g_SrgLocalSlaveExecUntilMs)
      g_SrgLocalSlaveExecUntilMs = until;

   if(g_SrgDllActive && MBP_Gov_CanUseDll())
   {
#ifdef MBP_COMPILE_GOV_DLL
      SRG_RaiseSlaveExecLease(ms);
#endif
   }
}

bool MBP_Gov_IsCurrentChartDegraded()
{
   if(!InpEnableResourceGovernor || !g_SrgDllActive || !MBP_Gov_CanUseDll())
      return false;

   ulong nowMs = GetTickCount64();
   if(g_SrgLastDegradedCheckMs > 0 && nowMs >= g_SrgLastDegradedCheckMs &&
      (nowMs - g_SrgLastDegradedCheckMs) < MBP_Speed_GovDegradedMs())
      return g_SrgCurrentChartDegraded;
   g_SrgLastDegradedCheckMs = nowMs;

#ifdef MBP_COMPILE_GOV_DLL
   bool deg = (SRG_IsChartDegraded(ChartID()) != 0);
   if(deg && !g_SrgCurrentChartDegraded &&
      (g_SrgLastDegradedWarnMs == 0 || nowMs - g_SrgLastDegradedWarnMs >= 60000))
   {
      g_SrgLastDegradedWarnMs = nowMs;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("[Governor] Slow chart %I64d (%s) isolated: non-critical visuals paused to protect healthy charts.",
                     ChartID(), _Symbol);
   }
   g_SrgCurrentChartDegraded = deg;
#endif
   return g_SrgCurrentChartDegraded;
}

bool MBP_Gov_QueueCoalescedFileWrite(const string key, const string fullPath, const string content)
{
   if(!InpEnableResourceGovernor || !g_SrgDllActive || !MBP_Gov_CanUseDll())
      return false;
#ifdef MBP_COMPILE_GOV_DLL
   return (SRG_QueueCoalescedWriteW(key, fullPath, content) != 0);
#else
   return false;
#endif
}

bool MBP_Gov_QueueAsyncFileAppend(const string fullPath, const string line)
{
   if(!InpEnableResourceGovernor || !g_SrgDllActive || !MBP_Gov_CanUseDll())
      return false;
#ifdef MBP_COMPILE_GOV_DLL
   return (SRG_QueueAsyncAppendW(fullPath, line) != 0);
#else
   return false;
#endif
}

int MBP_Gov_CountOpenBotRiskTrades()
{
   int openRisk = 0;
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(!SymbolData[i].active) continue;
      openRisk += SymbolData[i].PositionCount;
      if(SymbolData[i].GridLevels > 1 || SymbolData[i].ZoneActive)
         openRisk++;
   }
   return openRisk;
}

int MBP_Sched_BuildUrgencyOrder(int &outOrder[], int &outUrgency[])
{
   int total = ArraySize(SymbolData);
   ArrayResize(outOrder, 0);
   ArrayResize(outUrgency, 0);
   if(total <= 0)
      return 0;

   static int s_flatRotateCursor = 0;
   int start = s_flatRotateCursor % total;
   int n = 0;

   for(int step = 0; step < total; step++)
   {
      int idx = (start + step) % total;
      if(!SymbolData[idx].active)
         continue;

      int urg = 0;
      if(SymbolData[idx].GridLevels >= 2 ||
         SymbolData[idx].ZoneActive ||
         SymbolData[idx].GridPhase2Active ||
         SymbolData[idx].GridProtectionPending ||
         SymbolData[idx].GridInTrailing)
      {
         urg = 3; // P1: High-risk multi-leg / trailing / protection
      }
      else if(SymbolData[idx].PositionCount > 0 ||
              SymbolData[idx].GridLevels > 0 ||
              SymbolData[idx].MasterTicket > 0)
      {
         urg = 2; // P1: Active open exposure
      }
      else if(!SymbolData[idx].ProcessedThisCandle)
      {
         urg = 1; // P2: Pending bar evaluation
      }

      ArrayResize(outOrder, n + 1);
      ArrayResize(outUrgency, n + 1);
      outOrder[n] = idx;
      outUrgency[n] = urg;
      n++;
   }

   // Stable descending insertion sort by urgency (preserves rotating fairness within same tier)
   for(int i = 1; i < n; i++)
   {
      int keyIdx = outOrder[i];
      int keyUrg = outUrgency[i];
      int j = i - 1;
      while(j >= 0 && outUrgency[j] < keyUrg)
      {
         outOrder[j + 1] = outOrder[j];
         outUrgency[j + 1] = outUrgency[j];
         j--;
      }
      outOrder[j + 1] = keyIdx;
      outUrgency[j + 1] = keyUrg;
   }

   s_flatRotateCursor = (s_flatRotateCursor + 1) % total;
   return n;
}

void MBP_Sched_BeginFrame(const bool isWorker)
{
   g_SrgFrameStartUs = GetMicrosecondCount();
   if(!InpEnableResourceGovernor)
   {
      g_SrgFrameBudgetUs = 1000000;
      return;
   }

   MBP_Gov_RefreshTelemetry(false);
   ulong configuredMs = (ulong)MathMax(2, isWorker ? MBP_Speed_WorkerFrameBudgetMs() : MBP_Speed_CoordFrameBudgetMs());
   ulong baseUs = configuredMs * 1000;
   ulong dllUs = (g_SrgTelemetry[5] > 0) ? (ulong)g_SrgTelemetry[5] : baseUs;
   g_SrgFrameBudgetUs = MathMin(baseUs, dllUs);
}

void MBP_Sched_EndFrame(const bool isTimer)
{
   ulong elapsedUs = (g_SrgFrameStartUs > 0 && GetMicrosecondCount() >= g_SrgFrameStartUs)
                     ? (GetMicrosecondCount() - g_SrgFrameStartUs)
                     : 0;
   int clampedUs = (int)MathMin((ulong)10000000, elapsedUs);
   if(isTimer) g_SrgLastTimerUs = clampedUs;
   else        g_SrgLastTickUs  = clampedUs;

   if(g_SrgDllActive && MBP_Gov_CanUseDll())
   {
#ifdef MBP_COMPILE_GOV_DLL
      int pending = 0;
      for(int i = 0; i < MBP_SCHED_RING_CAP; i++)
         if(g_SrgRing[i].used) pending++;
      SRG_ReportChartMetrics(ChartID(),
                             isTimer ? -1 : clampedUs,
                             isTimer ? clampedUs : -1,
                             MBP_Gov_CountOpenBotRiskTrades(),
                             pending);
#endif
   }
}

bool MBP_Sched_HasBudget(const int priorityTier)
{
   if(priorityTier <= MBP_PRIO_P1_EXECUTION)
      return true;
   if(!InpEnableResourceGovernor)
      return true;

   int p = MBP_Gov_PressureState();
   if((MBP_Gov_IsUiOrSafetyLeaseActive() || MBP_Gov_IsSlaveExecLeaseActive()) &&
      priorityTier >= MBP_PRIO_P3_IPC_SYNC)
      return false;

   if((p >= MBP_GOV_PRESSURE_ORANGE || MBP_Gov_IsCurrentChartDegraded()) &&
      priorityTier >= MBP_PRIO_P4_VISUAL_DIAG)
      return false;

   ulong elapsed = (g_SrgFrameStartUs > 0 && GetMicrosecondCount() >= g_SrgFrameStartUs)
                   ? (GetMicrosecondCount() - g_SrgFrameStartUs)
                   : 0;

   ulong limitUs = g_SrgFrameBudgetUs;
   if(priorityTier == MBP_PRIO_P2_FEED_SIGNAL && MBP_Gov_CountOpenBotRiskTrades() > 0)
      limitUs = limitUs * 2;

   return (elapsed < limitUs);
}

uint MBP_Gov_ScaleIntervalMs(const uint baseMs, const int priorityTier)
{
   if(!InpEnableResourceGovernor || priorityTier <= MBP_PRIO_P1_EXECUTION)
      return baseMs;

   int p = MBP_Gov_PressureState();
   if(p == MBP_GOV_PRESSURE_RED)    return baseMs * 6;
   if(p == MBP_GOV_PRESSURE_ORANGE) return baseMs * 4;
   if(p == MBP_GOV_PRESSURE_YELLOW) return baseMs * 2;
   return baseMs;
}

void MBP_Sched_Enqueue(const int taskType, const int symbolIndex, const int priority, const ulong maxWaitMs, const bool coalesce)
{
   int freeIdx = -1;
   ulong nowMs = GetTickCount64();

   for(int i = 0; i < MBP_SCHED_RING_CAP; i++)
   {
      if(g_SrgRing[i].used)
      {
         if(coalesce && g_SrgRing[i].taskType == taskType && g_SrgRing[i].symbolIndex == symbolIndex)
         {
            if(priority < g_SrgRing[i].priority)
               g_SrgRing[i].priority = priority;
            if(maxWaitMs > 0 && (g_SrgRing[i].maxWaitMs == 0 || maxWaitMs < g_SrgRing[i].maxWaitMs))
               g_SrgRing[i].maxWaitMs = maxWaitMs;
            return;
         }
      }
      else if(freeIdx < 0)
      {
         freeIdx = i;
      }
   }

   if(freeIdx < 0)
      return;

   g_SrgRing[freeIdx].used = true;
   g_SrgRing[freeIdx].taskType = taskType;
   g_SrgRing[freeIdx].symbolIndex = symbolIndex;
   g_SrgRing[freeIdx].priority = priority;
   g_SrgRing[freeIdx].enqueuedMs = nowMs;
   g_SrgRing[freeIdx].maxWaitMs = maxWaitMs;
}

int MBP_Sched_EffectivePriority(const int ringIdx, const ulong nowMs)
{
   int prio = g_SrgRing[ringIdx].priority;

   int symIdx = g_SrgRing[ringIdx].symbolIndex;
   if(prio >= MBP_PRIO_P2_FEED_SIGNAL && prio <= MBP_PRIO_P3_IPC_SYNC &&
      symIdx >= 0 && symIdx < ArraySize(SymbolData) &&
      (SymbolData[symIdx].PositionCount > 0 || SymbolData[symIdx].GridLevels > 0 || SymbolData[symIdx].ZoneActive))
   {
      prio--;
   }

   if(g_SrgRing[ringIdx].maxWaitMs > 0 && nowMs >= g_SrgRing[ringIdx].enqueuedMs &&
      (nowMs - g_SrgRing[ringIdx].enqueuedMs) >= g_SrgRing[ringIdx].maxWaitMs &&
      prio > MBP_PRIO_P1_EXECUTION)
   {
      prio--;
   }

   return MathMax(MBP_PRIO_P0_REALTIME, prio);
}

bool MBP_Sched_PopNext(int &outTaskType, int &outSymbolIndex, int &outEffectivePrio)
{
   ulong nowMs = GetTickCount64();
   int bestIdx = -1;
   int bestPrio = 99;
   ulong oldestMs = 0;

   for(int i = 0; i < MBP_SCHED_RING_CAP; i++)
   {
      if(!g_SrgRing[i].used) continue;
      int eff = MBP_Sched_EffectivePriority(i, nowMs);
      if(eff < bestPrio || (eff == bestPrio && (bestIdx < 0 || g_SrgRing[i].enqueuedMs < oldestMs)))
      {
         bestPrio = eff;
         oldestMs = g_SrgRing[i].enqueuedMs;
         bestIdx = i;
      }
   }

   if(bestIdx < 0 || !MBP_Sched_HasBudget(bestPrio))
      return false;

   outTaskType = g_SrgRing[bestIdx].taskType;
   outSymbolIndex = g_SrgRing[bestIdx].symbolIndex;
   outEffectivePrio = bestPrio;
   g_SrgRing[bestIdx].used = false;
   return true;
}

void MBP_Gov_GovernExternalWorkers()
{
   if(!InpEnableResourceGovernor || !g_SrgDllActive || !MBP_Gov_CanUseDll())
      return;
   if(IsParallelWorkerMode() || IsSlaveModeSelected())
      return;

   static ulong s_lastGovMs = 0;
   ulong nowMs = GetTickCount64();
   if(s_lastGovMs > 0 && nowMs >= s_lastGovMs && (nowMs - s_lastGovMs) < MBP_Speed_GovExternalMs())
      return;
   s_lastGovMs = nowMs;

#ifdef MBP_COMPILE_GOV_DLL
   SRG_GovernShadowMasterW("ShadowMaster.exe", InpGovShadowMasterMemCapMB);
#endif
}

void MBP_Gov_RunIdleSqliteMaintenance()
{
   if(!InpEnableResourceGovernor || !InpV3_EnableSQLiteBridge)
      return;
   if(IsParallelWorkerMode() || IsSlaveModeSelected())
      return;
   if(MBP_Gov_PressureState() != MBP_GOV_PRESSURE_GREEN ||
      MBP_Gov_IsUiOrSafetyLeaseActive() ||
      MBP_Gov_IsSlaveExecLeaseActive())
      return;

   static ulong s_lastMaintMs = 0;
   ulong nowMs = GetTickCount64();
   if(s_lastMaintMs > 0 && nowMs >= s_lastMaintMs && (nowMs - s_lastMaintMs) < 900000)
      return;
   s_lastMaintMs = nowMs;

   string channels[];
   int chCount = MBP_ParseMasterBridgeChannels(channels);
   string runtimeDb = V3_GetDbFileName(InpV3_SQLitePath);

   for(int c = 0; c < chCount; c++)
   {
      string bridgeDb = V3_GetBridgeDatabaseFileName(InpV3_SQLitePath, channels[c]);
      if(bridgeDb == "")
         continue;
      int db = DatabaseOpen(bridgeDb, DATABASE_OPEN_READWRITE | DATABASE_OPEN_COMMON);
      if(db != INVALID_HANDLE)
      {
         DatabaseExecute(db, "PRAGMA busy_timeout=50;");
         DatabaseExecute(db, "DELETE FROM state_slave WHERE id NOT IN (SELECT id FROM state_slave ORDER BY id DESC LIMIT 50);");
         DatabaseExecute(db, "DELETE FROM state_master WHERE id NOT IN (SELECT id FROM state_master ORDER BY id DESC LIMIT 50);");
         DatabaseExecute(db, "PRAGMA wal_checkpoint(PASSIVE);");
         DatabaseClose(db);
      }
   }

   if(runtimeDb != "")
   {
      int db = DatabaseOpen(runtimeDb, DATABASE_OPEN_READWRITE | DATABASE_OPEN_COMMON);
      if(db != INVALID_HANDLE)
      {
         DatabaseExecute(db, "PRAGMA busy_timeout=50;");
         DatabaseExecute(db, "PRAGMA wal_checkpoint(PASSIVE);");
         DatabaseClose(db);
      }
   }
}

string MBP_Gov_StatusBadgeText()
{
   if(!InpEnableResourceGovernor)
      return "GOV:OFF";

   MBP_Gov_RefreshTelemetry(false);
   int p = g_SrgTelemetry[0];
   string tag = "GRN";
   if(p == MBP_GOV_PRESSURE_YELLOW)      tag = "YLW";
   else if(p == MBP_GOV_PRESSURE_ORANGE) tag = "ORG";
   else if(p >= MBP_GOV_PRESSURE_RED)    tag = "RED";

   string modePrefix = "";
   if(g_SrgManualMode == MBP_GOV_MODE_ECO)        modePrefix = "ECO/";
   else if(g_SrgManualMode == MBP_GOV_MODE_TURBO) modePrefix = "TRB/";

   if(g_SrgDllActive)
      return StringFormat("GOV:%s%s C:%d%% R:%d%%", modePrefix, tag, g_SrgTelemetry[1], g_SrgTelemetry[2]);

   return StringFormat("GOV:%s%s(MQL)", modePrefix, tag);
}

string MBP_Gov_DetailedStatusLine()
{
   MBP_Gov_RefreshTelemetry(false);
   int p = g_SrgTelemetry[0];
   string tag = (p == 0) ? "GRN" : ((p == 1) ? "YLW" : ((p == 2) ? "ORG" : "RED"));
   int budgetMs = MathMax(1, g_SrgTelemetry[5] / 1000);
   if(g_SrgDllActive)
      return StringFormat("State:%s | CPU %d%% | RAM %d%% | %dms | Q:%d",
                          tag, g_SrgTelemetry[1], g_SrgTelemetry[2], budgetMs, g_SrgTelemetry[4]);
   return StringFormat("State:%s (MQL) | Budget:%dms", tag, budgetMs);
}

#endif // __MULTIBOTPRO_SCHEDULER_MQH__
