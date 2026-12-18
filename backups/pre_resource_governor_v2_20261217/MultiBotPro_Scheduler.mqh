#ifndef __MULTIBOTPRO_SCHEDULER_MQH__
#define __MULTIBOTPRO_SCHEDULER_MQH__
#property strict

//+------------------------------------------------------------------+
//| Synaptix Resource Governor (SRG) - MQL5 Cooperative Scheduler    |
//| Combines P0-P5 priority arbitration, coalescing ring queue,      |
//| microsecond frame budgets, aging, open-risk boost, and           |
//| SynaptixGovernor.dll OS telemetry / Job Object integration.      |
//+------------------------------------------------------------------+

#define MBP_PRIO_P0_REALTIME     0
#define MBP_PRIO_P1_EXECUTION    1
#define MBP_PRIO_P2_FEED_SIGNAL  2
#define MBP_PRIO_P3_IPC_SYNC     3
#define MBP_PRIO_P4_VISUAL_DIAG  4
#define MBP_PRIO_P5_BACKGROUND   5

#define MBP_GOV_PRESSURE_GREEN   0
#define MBP_GOV_PRESSURE_YELLOW  1
#define MBP_GOV_PRESSURE_ORANGE  2
#define MBP_GOV_PRESSURE_RED     3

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
static int   g_SrgTelemetry[9] = {0, 0, 0, 0, 0, 12000, 60, 0, 0};
static int   g_SrgLastTickUs = 0;
static int   g_SrgLastTimerUs = 0;
static int   g_SrgLocalPressure = MBP_GOV_PRESSURE_GREEN;
static ulong g_SrgLocalUiLeaseUntilMs = 0;
static ulong g_SrgLocalSafetyLeaseUntilMs = 0;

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

   g_SrgDllActive = false;
   if(!MBP_Gov_CanUseDll())
      return;

#ifdef MBP_COMPILE_GOV_DLL
   string tag = MBP_TerminalInstanceToken() + "_" + MBP_SanitizeRuntimeToken(InpHedgeChannel);
   string jsonPath = IsParallelWorkerMode()
                     ? ""
                     : (TerminalInfoString(TERMINAL_DATA_PATH) + "\\MQL5\\Files\\governor_state.json");
   if(SRG_InitW(tag, jsonPath) != 0)
   {
      g_SrgDllActive = true;
      SRG_GetTelemetry(g_SrgTelemetry, 9);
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
      (nowMs - g_SrgLastTelemetryPollMs) < 100)
      return;
   g_SrgLastTelemetryPollMs = nowMs;

   if(g_SrgDllActive && MBP_Gov_CanUseDll())
   {
#ifdef MBP_COMPILE_GOV_DLL
      int buf[9];
      ArrayInitialize(buf, 0);
      if(SRG_GetTelemetry(buf, 9) >= 7)
      {
         for(int i = 0; i < 9; i++)
            g_SrgTelemetry[i] = buf[i];
         return;
      }
#endif
   }

   // Pure MQL5 fallback telemetry based on handler timing + local leases
   ulong now = GetTickCount64();
   int maxUs = MathMax(g_SrgLastTickUs, g_SrgLastTimerUs);
   int p = MBP_GOV_PRESSURE_GREEN;
   if(now < g_SrgLocalUiLeaseUntilMs || now < g_SrgLocalSafetyLeaseUntilMs || maxUs >= 150000)
      p = MBP_GOV_PRESSURE_RED;
   else if(maxUs >= 60000)
      p = MBP_GOV_PRESSURE_ORANGE;
   else if(maxUs >= 20000)
      p = MBP_GOV_PRESSURE_YELLOW;

   g_SrgLocalPressure = p;
   g_SrgTelemetry[0] = p;
   g_SrgTelemetry[7] = (now < g_SrgLocalUiLeaseUntilMs) ? 1 : 0;
   g_SrgTelemetry[8] = (now < g_SrgLocalSafetyLeaseUntilMs) ? 1 : 0;
   g_SrgTelemetry[5] = (p == MBP_GOV_PRESSURE_RED) ? 2000 : ((p == MBP_GOV_PRESSURE_ORANGE) ? 3000 : ((p == MBP_GOV_PRESSURE_YELLOW) ? 6000 : 12000));
   g_SrgTelemetry[6] = (p == MBP_GOV_PRESSURE_RED) ? 0 : ((p == MBP_GOV_PRESSURE_ORANGE) ? 10 : ((p == MBP_GOV_PRESSURE_YELLOW) ? 30 : 60));
}

int MBP_Gov_PressureState()
{
   if(!InpEnableResourceGovernor)
      return MBP_GOV_PRESSURE_GREEN;
   MBP_Gov_RefreshTelemetry(false);
   return g_SrgTelemetry[0];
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
      SRG_GetTelemetry(g_SrgTelemetry, 9);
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
      SRG_GetTelemetry(g_SrgTelemetry, 9);
#endif
   }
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

void MBP_Sched_BeginFrame(const bool isWorker)
{
   g_SrgFrameStartUs = GetMicrosecondCount();
   if(!InpEnableResourceGovernor)
   {
      g_SrgFrameBudgetUs = 1000000;
      return;
   }

   MBP_Gov_RefreshTelemetry(false);
   ulong configuredMs = (ulong)MathMax(2, isWorker ? InpGovWorkerFrameBudgetMs : InpGovCoordinatorFrameBudgetMs);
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
   if(MBP_Gov_IsUiOrSafetyLeaseActive() && priorityTier >= MBP_PRIO_P3_IPC_SYNC)
      return false;

   if(p >= MBP_GOV_PRESSURE_ORANGE && priorityTier >= MBP_PRIO_P4_VISUAL_DIAG)
      return false;

   ulong elapsed = (g_SrgFrameStartUs > 0 && GetMicrosecondCount() >= g_SrgFrameStartUs)
                   ? (GetMicrosecondCount() - g_SrgFrameStartUs)
                   : 0;

   // P2 Feed/Signals get extra slack when there is open risk on the terminal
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

   // Dynamic boost for P2/P3 tasks on symbols holding open trades
   int symIdx = g_SrgRing[ringIdx].symbolIndex;
   if(prio >= MBP_PRIO_P2_FEED_SIGNAL && prio <= MBP_PRIO_P3_IPC_SYNC &&
      symIdx >= 0 && symIdx < ArraySize(SymbolData) &&
      (SymbolData[symIdx].PositionCount > 0 || SymbolData[symIdx].GridLevels > 0 || SymbolData[symIdx].ZoneActive))
   {
      prio--;
   }

   // Anti-starvation aging (never promotes above P1)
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
   if(s_lastGovMs > 0 && nowMs >= s_lastGovMs && (nowMs - s_lastGovMs) < 2000)
      return;
   s_lastGovMs = nowMs;

#ifdef MBP_COMPILE_GOV_DLL
   SRG_GovernShadowMasterW("ShadowMaster.exe", InpGovShadowMasterMemCapMB);
#endif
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

   if(g_SrgDllActive)
      return StringFormat("GOV:%s C:%d%% R:%d%%", tag, g_SrgTelemetry[1], g_SrgTelemetry[2]);

   return StringFormat("GOV:%s(MQL)", tag);
}

#endif // __MULTIBOTPRO_SCHEDULER_MQH__
