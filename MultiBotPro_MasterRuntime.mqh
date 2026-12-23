#ifndef __MULTIBOTPRO_MASTERRUNTIME_MQH__
#define __MULTIBOTPRO_MASTERRUNTIME_MQH__

//+------------------------------------------------------------------+
//|                                   MultiBotPro_MasterRuntime.mqh |
//|                                  Copyright 2026, MetaQuotes Ltd. |
//+------------------------------------------------------------------+

#include "MultiBotPro_Defines.mqh"
#include "MultiBotPro_ChartFactory.mqh"

// --- GLOBALS ---
static datetime G_MasterLastCheckTime = 0;
static double   G_MasterDayStartEquity = 0.0;
static int      G_MasterCurrentDayOfYear = -1;
static bool     G_MasterDailyStopHit = false;
static bool     G_MasterTotalStopHit = false;
static ulong    G_MasterStopTradingUntil = 0;
static long     G_MasterHostChartID = 0;
static ulong    G_MasterHostVisibilityHealUntil = 0;

// Shadow master pulse tracking
static bool    G_ShadowMasterActive = false;
static string  G_ShadowMasterStatus = "";

bool MBP_IsSyntheticChartMode(ENUM_MBP_CHART_MODE mode)
{
   return (mode == MBP_CHART_HEIKEN_ASHI ||
           mode == MBP_CHART_CUSTOM_TIME || mode == MBP_CHART_RENKO_V3);
}

string MBP_ResolveDataModeSuffix(const ENUM_MBP_DATA_MODE mode)
{
   switch(mode)
   {
      case MBP_DATA_HEIKEN_ASHI:   return InpHeikenAshiSuffix;
      case MBP_DATA_CUSTOM_TIME:   return InpCustomTimeSuffix;
      case MBP_DATA_RENKO_V3:      return "V3";
      default:                     return "";
   }
}

string ResolveSyntheticChartSymbolName(string baseSymbol, ENUM_MBP_DATA_MODE mode)
{
   if(mode == MBP_DATA_RENKO_V3)
      return MBP_RenkoV3OutputSymbol(baseSymbol);
   string suffix = MBP_ResolveDataModeSuffix(mode);
   if(suffix != "" && StringSubstr(suffix, 0, 1) != "_" && StringSubstr(suffix, 0, 1) != ".")
      suffix = "_" + suffix;

   return MBP_TerminalScopedCustomSymbolName(baseSymbol, suffix);
}

void MBP_DeselectTerminalTaggedCustomSymbols(const string baseSymbol, const string suffix)
{
   string normalizedSuffix = suffix;
   if(normalizedSuffix == "") normalizedSuffix = "_Custom";
   else if(StringSubstr(normalizedSuffix, 0, 1) != "_" && StringSubstr(normalizedSuffix, 0, 1) != ".")
      normalizedSuffix = "_" + normalizedSuffix;
   string taggedPrefix = baseSymbol + normalizedSuffix + "_T";
   int total = SymbolsTotal(true);
   for(int i = total - 1; i >= 0; i--)
   {
      string oldName = SymbolName(i, true);
      if(StringFind(oldName, taggedPrefix) != 0 ||
         (StringLen(oldName) != StringLen(taggedPrefix) + 8 && StringLen(oldName) != StringLen(taggedPrefix) + 7) ||
         !SymbolInfoInteger(oldName, SYMBOL_CUSTOM))
         continue;
      bool legacyTag = true;
      for(int c = StringLen(taggedPrefix); c < StringLen(oldName); c++)
      {
         ushort ch = StringGetCharacter(oldName, c);
         if(!((ch >= '0' && ch <= '9') || (ch >= 'A' && ch <= 'Z')))
         {
            legacyTag = false;
            break;
         }
      }
      if(!legacyTag)
         continue;
      if(StringFind(SymbolInfoString(oldName, SYMBOL_PATH), "SynaptixPrime") < 0)
         continue;
      bool chartOpen = false;
      for(long chartId = ChartFirst(); chartId >= 0; chartId = ChartNext(chartId))
      {
         if(StringCompare(ChartSymbol(chartId), oldName, false) == 0)
         {
            chartOpen = true;
            break;
         }
      }
      if(chartOpen)
         continue; // Existing tagged charts remain usable until the user closes them.
      if(SymbolSelect(oldName, false) && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[ChartIsolation] Removed terminal-tagged custom symbol from Market Watch: ", oldName,
               "; terminal separation now uses custom-symbol group ", MBP_TerminalCustomSymbolGroup());
   }
}

void MBP_DeselectForeignTerminalCustomSymbols()
{
   const string productGroupRoot = "SynaptixPrime";
   string currentGroup = MBP_TerminalCustomSymbolGroup();
   for(int i = SymbolsTotal(true) - 1; i >= 0; i--)
   {
      string name = SymbolName(i, true);
      if(!SymbolInfoInteger(name, SYMBOL_CUSTOM))
         continue;
      string path = SymbolInfoString(name, SYMBOL_PATH);
      bool belongsToProduct = (StringCompare(path, productGroupRoot, false) == 0 ||
                               StringFind(path, productGroupRoot + "\\") == 0);
      if(!belongsToProduct || MBP_OwnsCustomSymbol(name))
         continue;

      bool chartOpen = false;
      for(long chartId = ChartFirst(); chartId >= 0; chartId = ChartNext(chartId))
      {
         if(StringCompare(ChartSymbol(chartId), name, false) == 0)
         {
            chartOpen = true;
            break;
         }
      }
      if(chartOpen)
         continue;
      if(SymbolSelect(name, false) && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[ChartIsolation] Removed custom symbol from another terminal namespace: ",
               name, " path=", path, " current_group=", currentGroup);
   }
}

bool MBP_InitFactoryForDataMode(CChartFactory &factory, const string baseSym, const ENUM_MBP_DATA_MODE dataMode)
{
   ENUM_MBP_CHART_MODE chartMode = MBP_DataModeToChartMode(dataMode);
   if(!MBP_IsSyntheticChartMode(chartMode))
      return false;

   MBP_DeselectTerminalTaggedCustomSymbols(baseSym, MBP_ResolveDataModeSuffix(dataMode));

   switch(chartMode)
   {
      case MBP_CHART_HEIKEN_ASHI:
         factory.Init(baseSym, chartMode, MBP_ResolveDataModeSuffix(dataMode),
                      0, InpHeikenAshiHistoryDays, InpHeikenAshiFixedStart);
         return true;
      case MBP_CHART_CUSTOM_TIME:
         factory.Init(baseSym, chartMode, MBP_ResolveDataModeSuffix(dataMode),
                      InpCustomTimeSeconds, InpCustomTimeHistoryDays, InpCustomTimeFixedStart);
         return true;
      case MBP_CHART_RENKO_V3:
         factory.Init(baseSym, chartMode, "V3", 0, InpRenkoV3HistoryDays);
         return true;
      default:
         return false;
   }
}

CChartFactory *GetStartupFactoryForMode(const int symbolIndex, const ENUM_MBP_DATA_MODE requestedMode)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return NULL;
   if(CheckPointer(SymbolData[symbolIndex].ChartFactories) == POINTER_INVALID)
      return NULL;

   for(int i = 0; i < SymbolData[symbolIndex].ChartFactories.Total(); i++)
   {
      CChartFactory *factory = (CChartFactory*)SymbolData[symbolIndex].ChartFactories.At(i);
      if(CheckPointer(factory) == POINTER_INVALID)
         continue;
      if(factory.GetChartType() != MBP_DataModeToChartMode(requestedMode))
         continue;
      if(factory.GetChartType() == MBP_DataModeToChartMode(requestedMode))
         return factory;
   }

   return NULL;
}

void MBP_DestroyChartFactoryArray(const int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(CheckPointer(SymbolData[symbolIndex].ChartFactories) == POINTER_INVALID)
      return;

   for(int j = 0; j < SymbolData[symbolIndex].ChartFactories.Total(); j++)
   {
      CChartFactory *factory = (CChartFactory*)SymbolData[symbolIndex].ChartFactories.At(j);
      if(CheckPointer(factory) != POINTER_INVALID)
         factory.Deinit();
   }

   delete SymbolData[symbolIndex].ChartFactories;
   SymbolData[symbolIndex].ChartFactories = NULL;
}

long MBP_FindChartBySymbol(const string sym)
{
   long curr = ChartFirst();
   while(curr >= 0)
   {
      if(ChartSymbol(curr) == sym)
         return curr;
      curr = ChartNext(curr);
   }

   return 0;
}

bool MBP_BringChartToFront(const long chartID)
{
   if(chartID <= 0)
      return false;

   ChartSetInteger(chartID, CHART_BRING_TO_TOP, true);
   ChartRedraw(chartID);
   return true;
}

void ScheduleMasterHostVisibilityHeal(const uint durationMs = 5000)
{
   ulong deadline = (ulong)GetTickCount() + (ulong)MathMax(500, (int)durationMs);
   if(deadline > G_MasterHostVisibilityHealUntil)
      G_MasterHostVisibilityHealUntil = deadline;
}

bool EnsureAssociatedChartVisibleForSymbol(const int symbolIndex,
                                           const ENUM_MBP_DATA_MODE requestedMode,
                                           string &outChartSymbol)
{
   outChartSymbol = "";

   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return false;

   int primaryIndex = symbolIndex;
   string focusBaseSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   if(focusBaseSymbol != "")
   {
      int basePrimaryIndex = GetPrimarySymbolIndexByBase(focusBaseSymbol, true);
      if(basePrimaryIndex >= 0)
         primaryIndex = basePrimaryIndex;
   }

   string baseSym = GetManagedBaseSymbol(primaryIndex);
   if(baseSym == "")
      baseSym = GetBaseSymbol(SymbolData[primaryIndex].symbol);
   if(baseSym == "")
      baseSym = SymbolData[primaryIndex].symbol;

   if(MBP_IsSyntheticDataMode(requestedMode))
   {
      CChartFactory *factory = GetStartupFactoryForMode(primaryIndex, requestedMode);
      if(CheckPointer(factory) == POINTER_INVALID)
      {
         outChartSymbol = ResolveSyntheticChartSymbolName(baseSym, requestedMode);
         long existingChartID = MBP_FindChartBySymbol(outChartSymbol);
         if(existingChartID > 0)
         {
            ApplyChartStyles(existingChartID);
            ScheduleMasterHostVisibilityHeal();
            RestoreMasterHostChartFocus();
            return true;
         }

         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: No startup factory found for ", baseSym, " in mode ", MBP_DataModeToText(requestedMode), ".");
         return false;
      }

      if(!factory.PrepareStartup(5, 8))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: Unable to prepare associated chart for ", factory.GetCustomSymbol(), ".");
         return false;
      }

      outChartSymbol = factory.GetCustomSymbol();
      long chartID = factory.GetChartID();
      if(chartID <= 0)
         chartID = MBP_FindChartBySymbol(outChartSymbol);
      if(chartID <= 0)
         return false;

      ApplyChartStyles(chartID);
      factory.DrawVisuals(0);
      ChartRedraw(chartID);
      ScheduleMasterHostVisibilityHeal();
      RestoreMasterHostChartFocus();
      return true;
   }

   outChartSymbol = baseSym;
   if(!SymbolSelect(baseSym, true))
      return false;

   long chartID = MBP_FindChartBySymbol(baseSym);
   if(chartID <= 0)
   {
      ResetLastError();
      ENUM_TIMEFRAMES targetPeriod = (G_MasterHostChartID > 0) ? (ENUM_TIMEFRAMES)ChartPeriod(G_MasterHostChartID) : _Period;
      chartID = ChartOpen(baseSym, targetPeriod);
      if(chartID > 0)
         ApplyChartStyles(chartID);
   }

   if(chartID <= 0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: Unable to open live chart window for ", baseSym, ".");
      return false;
   }

   ApplyChartStyles(chartID);
   ChartRedraw(chartID);
   ScheduleMasterHostVisibilityHeal();
   RestoreMasterHostChartFocus();
   return true;
}

void RestoreMasterHostChartFocus()
{
   if(G_MasterHostChartID <= 0)
      return;

   ChartSetInteger(G_MasterHostChartID, CHART_BRING_TO_TOP, true);
   ChartRedraw(G_MasterHostChartID);
}

void MaintainMasterHostChartVisibility()
{
   if(G_MasterHostChartID <= 0 || G_MasterHostVisibilityHealUntil == 0)
      return;

   RestoreMasterHostChartFocus();

   if(ShowDashboard)
   {
      if(IsDragging || G_DashboardDragArmed)
      {
         ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);
      }
      else
      {
         bool missingCorePanel = (ObjectFind(0, "Dash_BG") < 0);
         if(missingCorePanel)
         {
            ResetDashboardHeartbeat();
            EnsureMasterDashboardReady(true);
         }
         else
         {
            ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);
            UpdateDashboard(0);
            ChartRedraw(0);
         }
      }
   }

   if((ulong)GetTickCount() >= G_MasterHostVisibilityHealUntil)
      G_MasterHostVisibilityHealUntil = 0;
}

void BatchOpenSyntheticChartWindows(const ENUM_MBP_DATA_MODE requestedMode)
{
   if(!MBP_IsSyntheticDataMode(requestedMode))
      return;
   if(IsParallelWorkerMode())
      return;

   bool openedVisibleChart = false;
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      CChartFactory *factory = GetStartupFactoryForMode(i, requestedMode);
      if(CheckPointer(factory) == POINTER_INVALID)
         continue;

      string baseSym = GetManagedBaseSymbol(i);
      if(baseSym == "")
         baseSym = GetBaseSymbol(SymbolData[i].symbol);
      if(baseSym == "")
         baseSym = SymbolData[i].symbol;
      bool shouldOpenDedicatedChart = WorkerShouldOpenDedicatedSyntheticChart(baseSym);

      if(factory.EnsureStartupShell(1, shouldOpenDedicatedChart))
      {
         if(shouldOpenDedicatedChart)
         {
            openedVisibleChart = true;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("[MasterRuntime] Startup chart shell ready for ", factory.GetCustomSymbol(), ".");
         }
         else
            if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("[MasterRuntime] Startup chart shell ready for ", factory.GetCustomSymbol(), " (headless worker assignment).");
      }
      else
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: Failed to prepare startup shell for ", factory.GetCustomSymbol(), ".");
   }

   if(openedVisibleChart)
   {
      ScheduleMasterHostVisibilityHeal(8000);
      RestoreMasterHostChartFocus();
   }
}

void BatchPrepareSyntheticCharts(const ENUM_MBP_DATA_MODE requestedMode)
{
   if(!MBP_IsSyntheticDataMode(requestedMode))
      return;

   bool openedVisibleChart = false;
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      CChartFactory *factory = GetStartupFactoryForMode(i, requestedMode);
      if(CheckPointer(factory) == POINTER_INVALID)
         continue;

      string baseSym = GetManagedBaseSymbol(i);
      if(baseSym == "")
         baseSym = GetBaseSymbol(SymbolData[i].symbol);
      if(baseSym == "")
         baseSym = SymbolData[i].symbol;
      bool shouldOpenDedicatedChart = WorkerShouldOpenDedicatedSyntheticChart(baseSym);

      if(factory.PrepareStartup(1, 1, shouldOpenDedicatedChart))
      {
         if(factory.IsHistoryPending())
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print("[MasterRuntime] History warm-up pending for ", factory.GetCustomSymbol(), ".");
         }
         else if(shouldOpenDedicatedChart)
         {
            openedVisibleChart = true;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("[MasterRuntime] Synthetic startup ready for ", factory.GetCustomSymbol(), ".");
         }
         else
            if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("[MasterRuntime] Synthetic startup ready for ", factory.GetCustomSymbol(), " (headless worker assignment).");
      }
      else
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: Synthetic startup exhausted retries for ", factory.GetCustomSymbol(), ".");
   }

   if(openedVisibleChart)
   {
      ScheduleMasterHostVisibilityHeal(8000);
      RestoreMasterHostChartFocus();
   }
}

bool WorkerShouldOpenDedicatedSyntheticChart(const string baseSymbol)
{
   // Only the worker launcher opens coordinator V3 charts, after warm-up.
   return !(IsParallelCoordinatorMode() && MBP_EffectiveDataMode() == MBP_DATA_RENKO_V3);
}

bool PrepareSymbolStartupChart(int symbolIndex, ENUM_MBP_DATA_MODE requestedMode, string &analysisSymbol)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return false;

   string baseSym = GetManagedBaseSymbol(symbolIndex);
   if(baseSym == "")
      baseSym = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   analysisSymbol = baseSym;
   if(!MBP_IsSyntheticDataMode(requestedMode))
      return true;

   if(IsParallelCoordinatorMode())
   {
      analysisSymbol = baseSym;
      return true;
   }

   analysisSymbol = ResolveSyntheticChartSymbolName(baseSym, requestedMode);
   bool shouldOpenDedicatedChart = WorkerShouldOpenDedicatedSyntheticChart(baseSym);

   CChartFactory *factory = GetStartupFactoryForMode(symbolIndex, requestedMode);
   if(CheckPointer(factory) != POINTER_INVALID)
   {
      string previousWorkerHeartbeatState = G_WorkerHeartbeatStateOverride;
      bool publishBuildingHeartbeat = (IsParallelWorkerMode() &&
                                       MBP_IsSyntheticDataMode(requestedMode));
      if(publishBuildingHeartbeat)
      {
         G_WorkerHeartbeatStateOverride = "BUILDING_CUSTOM_CHART";
         MasterPublishWorkerHeartbeatState("BUILDING_CUSTOM_CHART", true);
      }

      if(factory.PrepareStartup(1, 1, shouldOpenDedicatedChart))
      {
         analysisSymbol = factory.GetCustomSymbol();
         if(SymbolSelect(analysisSymbol, true))
         {
            MqlTick startupTick;
            ZeroMemory(startupTick);
            bool hasStartupTick = SymbolInfoTick(baseSym, startupTick);
            if(hasStartupTick && startupTick.time_msc <= 0 && startupTick.time > 0)
               startupTick.time_msc = (long)startupTick.time * 1000;
            factory.ProcessTimer(startupTick, hasStartupTick);
            long startupTickMsc = hasStartupTick ? startupTick.time_msc : 0;
            SymbolData[symbolIndex].LastProcessedSourceTickMsc = startupTickMsc;
            SymbolData[symbolIndex].LastProcessedSourceTickCountAtMsc = (startupTickMsc > 0) ? 1 : 0;
            if(shouldOpenDedicatedChart)
               if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("[MasterRuntime] Analysis symbol ready for ", baseSym, " -> ", analysisSymbol, ".");
            else
               if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("[MasterRuntime] Analysis symbol ready for ", baseSym, " -> ", analysisSymbol, " (headless worker assignment).");
            if(publishBuildingHeartbeat)
            {
               G_WorkerHeartbeatStateOverride = previousWorkerHeartbeatState;
               MasterPublishWorkerHeartbeatState("", true);
            }
            if(IsParallelWorkerMode())
               MasterPublishWorkerHeartbeatState(G_WorkerBootstrapCompleted ? "RUNNING" : "BOOTING", true);
            return true;
         }
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: Analysis symbol activation failed for ", analysisSymbol, ".");
      }
      else
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: Synthetic startup preparation failed for ", factory.GetCustomSymbol(), ".");
      if(publishBuildingHeartbeat)
      {
         G_WorkerHeartbeatStateOverride = previousWorkerHeartbeatState;
         MasterPublishWorkerHeartbeatState("", true);
      }
      return false;
   }

   if(!SymbolInfoInteger(analysisSymbol, SYMBOL_CUSTOM))
      return false;

   return SymbolSelect(analysisSymbol, true);
}

long MBP_NormalizeManagedTickMsc(MqlTick &tick)
{
   if(tick.time_msc <= 0 && tick.time > 0)
      tick.time_msc = (long)tick.time * 1000;
   return tick.time_msc;
}

int MBP_RuntimeTickBatchLimit()
{
   if(MasterIsUiPriorityWindowActive() || MBP_Gov_IsUiOrSafetyLeaseActive())
      return 8;
   int p = MBP_Gov_PressureState();
   if(p >= MBP_GOV_PRESSURE_RED)    return 8;
   if(p == MBP_GOV_PRESSURE_ORANGE) return 16;
   if(p == MBP_GOV_PRESSURE_YELLOW) return 32;
   return 64;
}

int MBP_ProcessSyntheticTickBatch(const int symbolIndex, const MqlTick &ticks[])
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return 0;
   if(CheckPointer(SymbolData[symbolIndex].ChartFactories) == POINTER_INVALID)
      return 0;

   long initialCursorMsc = SymbolData[symbolIndex].LastProcessedSourceTickMsc;
   int initialCursorCount = MathMax(0, SymbolData[symbolIndex].LastProcessedSourceTickCountAtMsc);
   int skippedAtInitialCursor = 0;
   long finalCursorMsc = initialCursorMsc;
   int finalCursorCount = initialCursorCount;
   int firstProcessIndex = -1;
   int processed = 0;
   for(int i = 0; i < ArraySize(ticks); i++)
   {
      MqlTick tick = ticks[i];
      long tickMsc = MBP_NormalizeManagedTickMsc(tick);
      if(tickMsc <= 0)
         continue;
      if(initialCursorMsc > 0)
      {
         if(tickMsc < initialCursorMsc)
            continue;
         if(tickMsc == initialCursorMsc && skippedAtInitialCursor < initialCursorCount)
         {
            skippedAtInitialCursor++;
            continue;
         }
      }
      if(firstProcessIndex < 0)
         firstProcessIndex = i;

      if(finalCursorMsc == tickMsc)
         finalCursorCount++;
      else
      {
         finalCursorMsc = tickMsc;
         finalCursorCount = 1;
      }

      processed++;
   }

   if(processed <= 0 || firstProcessIndex < 0)
      return 0;

   for(int j = 0; j < SymbolData[symbolIndex].ChartFactories.Total(); j++)
   {
      CChartFactory *factory = (CChartFactory*)SymbolData[symbolIndex].ChartFactories.At(j);
      if(CheckPointer(factory) != POINTER_INVALID)
      {
         if(factory.IsHistoryPending())
            continue;
         factory.ProcessTickBatch(ticks, firstProcessIndex, processed);
      }
   }

   SymbolData[symbolIndex].LastProcessedSourceTickMsc = finalCursorMsc;
   SymbolData[symbolIndex].LastProcessedSourceTickCountAtMsc = finalCursorCount;

   return processed;
}

void MasterServiceSyntheticSymbol(const int symbolIndex, const bool withHeartbeat)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(!SymbolData[symbolIndex].active)
      return;
   if(CheckPointer(SymbolData[symbolIndex].ChartFactories) == POINTER_INVALID)
      return;

   // Synthetic engines (Renko V3, Custom Time, Heiken Ashi) own their source
   // cursor, including same-millisecond ordinals. Avoid copying the same broker
   // ticks through the legacy pump.
   if(MBP_IsSyntheticDataMode(SymbolData[symbolIndex].DataMode))
   {
      if(IsParallelWorkerMode())
         return;
      CChartFactory *syn = GetStartupFactoryForMode(symbolIndex, SymbolData[symbolIndex].DataMode);
      if(withHeartbeat && CheckPointer(syn) != POINTER_INVALID)
         syn.ProcessTimer();
      return;
   }

   string baseSym = GetManagedBaseSymbol(symbolIndex);
   if(baseSym == "")
      baseSym = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   if(baseSym == "")
      return;

   // Allow each DLL's independent history worker to finish before advancing
   // that symbol's live tick cursor. This preserves strict history/live order
   // while every symbol's history is transformed concurrently in the DLL.
   MqlTick emptyPollTick;
   ZeroMemory(emptyPollTick);
   bool historyStillPending = false;
   for(int j = 0; j < SymbolData[symbolIndex].ChartFactories.Total(); j++)
   {
      CChartFactory *factory = (CChartFactory*)SymbolData[symbolIndex].ChartFactories.At(j);
      if(CheckPointer(factory) == POINTER_INVALID || !factory.IsHistoryPending())
         continue;
      factory.ProcessTimer(emptyPollTick, false);
      if(factory.IsHistoryPending())
         historyStillPending = true;
   }
   if(historyStillPending)
      return;

   MqlTick heartbeatTick;
   ZeroMemory(heartbeatTick);
   bool hasLiveTick = SymbolInfoTick(baseSym, heartbeatTick);
   long latestTickMsc = hasLiveTick ? MBP_NormalizeManagedTickMsc(heartbeatTick) : 0;

   if(SymbolData[symbolIndex].LastProcessedSourceTickMsc <= 0 && latestTickMsc > 0)
   {
      SymbolData[symbolIndex].LastProcessedSourceTickMsc = latestTickMsc;
      SymbolData[symbolIndex].LastProcessedSourceTickCountAtMsc = 0;
   }

   bool processedNewTicks = false;
   if(latestTickMsc >= SymbolData[symbolIndex].LastProcessedSourceTickMsc && latestTickMsc > 0)
   {
      int copyLimit = MBP_RuntimeTickBatchLimit() + MathMax(4, SymbolData[symbolIndex].LastProcessedSourceTickCountAtMsc);
      int maxPasses = (MasterIsUiPriorityWindowActive() || MBP_Gov_PressureState() >= MBP_GOV_PRESSURE_ORANGE) ? 1 : 2;
      for(int pass = 0; pass < maxPasses; pass++)
      {
         MqlTick sourceTicks[];
         int copied = CopyTicks(baseSym, sourceTicks, COPY_TICKS_ALL,
                                (ulong)MathMax(0, SymbolData[symbolIndex].LastProcessedSourceTickMsc),
                                copyLimit);
         if(copied <= 0)
            break;

         int processedCount = MBP_ProcessSyntheticTickBatch(symbolIndex, sourceTicks);
         if(processedCount <= 0)
            break;

         processedNewTicks = true;
         heartbeatTick = sourceTicks[MathMin(ArraySize(sourceTicks) - 1,
                            MathMax(0, copied - 1))];
         MBP_NormalizeManagedTickMsc(heartbeatTick);
         hasLiveTick = true;

         long processedCursorMsc = SymbolData[symbolIndex].LastProcessedSourceTickMsc;
         if(processedCursorMsc >= latestTickMsc && processedCount < copied)
            break;
         if(copied < copyLimit)
            break;

         MqlTick newestTick = sourceTicks[ArraySize(sourceTicks) - 1];
         long newestTickMsc = MBP_NormalizeManagedTickMsc(newestTick);
         if(newestTickMsc >= latestTickMsc)
            break;
      }
   }

   if(!withHeartbeat && !processedNewTicks)
      return;

   for(int j = 0; j < SymbolData[symbolIndex].ChartFactories.Total(); j++)
   {
      CChartFactory *factory = (CChartFactory*)SymbolData[symbolIndex].ChartFactories.At(j);
      if(CheckPointer(factory) == POINTER_INVALID)
         continue;

      if(withHeartbeat)
         factory.ProcessTimer(heartbeatTick, hasLiveTick);
   }
}

//+------------------------------------------------------------------+
//| STUB: Mark the shadow master sync pulse (for overlay display)    |
//+------------------------------------------------------------------+
void MarkShadowMasterPulse(bool isActive, string status)
{
   G_ShadowMasterActive = isActive;
   G_ShadowMasterStatus = status;
}

//+------------------------------------------------------------------+
//| LEGACY COMPATIBILITY: Shutdown analyzed engine                   |
//+------------------------------------------------------------------+
void ShutdownMasterAnalysisEngine()
{
   ShutdownMasterRuntime();
   G_MasterDailyStopHit = false;
   G_MasterTotalStopHit = false;
   G_ShadowMasterActive = false;
}

//+------------------------------------------------------------------+
//| Pump background runtime services (heartbeat, state sync)         |
//+------------------------------------------------------------------+
void MasterPumpRuntimeServices()
{
   int total = ArraySize(SymbolData);
   if(total <= 0)
      return;

   // Each Renko V3 symbol has an independent DLL engine. Feed more of those
   // async queues per pass; keep UI interaction on a one-symbol slice.
   int p = MBP_Gov_PressureState();
   int cap = (p >= MBP_GOV_PRESSURE_RED || MasterIsUiPriorityWindowActive()) ? 1
             : ((p == MBP_GOV_PRESSURE_ORANGE) ? 2 : ((p == MBP_GOV_PRESSURE_YELLOW) ? 4 : 8));
   int budget = MathMin(cap, total);
   for(int step = 0; step < budget; step++)
   {
      int index = (G_RuntimePumpCursor + step) % total;
      MasterServiceSyntheticSymbol(index, false);
   }
   G_RuntimePumpCursor = (G_RuntimePumpCursor + budget) % total;
}

//+------------------------------------------------------------------+
//| Pump background timer services (Adaptive ATR, visuals)           |
//+------------------------------------------------------------------+
void MasterPumpTimerServices()
{
   int total = ArraySize(SymbolData);
   if(total > 0)
   {
      int p = MBP_Gov_PressureState();
      int cap = (p >= MBP_GOV_PRESSURE_RED || MasterIsUiPriorityWindowActive()) ? 1
                : ((p == MBP_GOV_PRESSURE_ORANGE) ? 2 : ((p == MBP_GOV_PRESSURE_YELLOW) ? 4 : 8));
      int budget = MathMin(cap, total);
      for(int step = 0; step < budget; step++)
      {
         int index = (G_TimerPumpCursor + step) % total;
         MasterServiceSyntheticSymbol(index, true);
      }
      G_TimerPumpCursor = (G_TimerPumpCursor + budget) % total;
   }

   MaintainMasterHostChartVisibility();
}

// Helper to deduplicate synthetic producers per base symbol (case-insensitive)
bool MBP_BaseSymbolSeen(const string &seen[], const string baseSym)
{
   for(int k = 0; k < ArraySize(seen); ++k)
   {
      if(StringCompare(seen[k], baseSym, false) == 0)
         return true;
   }
   return false;
}

void MBP_AddBaseSymbolSeen(string &seen[], const string baseSym)
{
   if(baseSym == "" || MBP_BaseSymbolSeen(seen, baseSym))
      return;
   int n = ArraySize(seen);
   ArrayResize(seen, n + 1);
   seen[n] = baseSym;
}

// Synthetic live publishing has its own fixed-cadence lane. Unlike the general
// maintenance pump, it visits every active producer on every due pass and is
// not reduced to one symbol while dashboard/UI work is active.
void MasterPumpSyntheticLiveFeeds()
{
   // Non-coordinator (single-EA) mode only: rotate through active symbols on a
   // fixed timer budget. Coordinator mode delegates each symbol to its own Worker.
   const ENUM_MBP_DATA_MODE activeMode = MBP_EffectiveDataMode();
   if(IsParallelCoordinatorMode() || IsParallelWorkerMode() ||
      !MBP_IsSyntheticDataMode(activeMode))
      return;

   if(IsDragging || G_DashboardDragArmed || MasterHasPendingTradeControlJob())
      return;

   const int total = ArraySize(SymbolData);
   if(total <= 0)
      return;

   bool anyWarmingUp = false;
   for(int i = 0; i < total; ++i)
   {
      if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(SymbolData[i].DataMode))
         continue;
      if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
         continue;
      CChartFactory *factory = GetStartupFactoryForMode(i, SymbolData[i].DataMode);
      if(CheckPointer(factory) != POINTER_INVALID && !factory.IsSyntheticReady())
      {
         anyWarmingUp = true;
         break;
      }
   }

   static ulong lastPumpMs = 0;
   static int directRotateCursor = 0;
   const ulong nowMs = GetTickCount64();
   ulong cadenceMs = anyWarmingUp ? (ulong)MathMin((uint)100, MBP_Speed_SyntheticPumpMs()) : MBP_Speed_SyntheticPumpMs();

   // Always service already-ready synthetic symbols first so a slow warming
   // symbol never starves live charts from updating.
   if(lastPumpMs == 0 || nowMs < lastPumpMs || (nowMs - lastPumpMs) >= cadenceMs)
   {
      lastPumpMs = nowMs;
      for(int i = 0; i < total; ++i)
      {
         if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(SymbolData[i].DataMode))
            continue;
         if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
            continue;
         CChartFactory *factory = GetStartupFactoryForMode(i, SymbolData[i].DataMode);
         if(CheckPointer(factory) == POINTER_INVALID || !factory.IsSyntheticReady())
            continue;
         string baseSym = SymbolData[i].BaseSymbol;
         if(baseSym == "")
            baseSym = GetManagedBaseSymbol(i);
         MqlTick liveTick;
         ZeroMemory(liveTick);
         if(baseSym != "" && SymbolInfoTick(baseSym, liveTick) && MBP_NormalizeManagedTickMsc(liveTick) > 0)
            factory.ProcessSyntheticLiveTick(liveTick);
         else
            factory.ProcessSyntheticPump();
      }
   }

   if(anyWarmingUp)
   {
      const ulong burstStartMs = GetTickCount64();
      for(int pass = 0; pass < 8; ++pass)
      {
         if(pass > 0 &&
            (IsStopped() || IsDragging || G_DashboardDragArmed ||
             MasterHasPendingTradeControlJob() || MasterIsUiPriorityWindowActive() ||
             (GetTickCount64() - burstStartMs) >= 20))
            break;

         bool stillWarming = false;
         for(int step = 0; step < total; ++step)
         {
            int i = (directRotateCursor + step) % total;
            if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(SymbolData[i].DataMode))
               continue;
            if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
               continue;
            CChartFactory *factory = GetStartupFactoryForMode(i, SymbolData[i].DataMode);
            if(CheckPointer(factory) == POINTER_INVALID || factory.IsSyntheticReady())
               continue;
            factory.ProcessSyntheticPump();
            directRotateCursor = (i + 1) % total;
            if(!factory.IsSyntheticReady())
               stillWarming = true;
            if((GetTickCount64() - burstStartMs) >= 20)
            {
               stillWarming = true;
               break;
            }
         }
         if(!stillWarming)
            break;
      }
   }
}

void MasterPumpRenkoV3LiveFeeds()
{
   MasterPumpSyntheticLiveFeeds();
}

bool Worker_EnsureRenkoV3CustomSymbolOnly(const string baseSym, const string customSym)
{
   if(baseSym == "" || customSym == "" || MBP_RenkoV3ExternalSymbol(customSym))
      return false;
   if(!SymbolInfoInteger(customSym, SYMBOL_CUSTOM))
   {
      ResetLastError();
      if(!CustomSymbolCreate(customSym, MBP_TerminalCustomSymbolGroup(), baseSym))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[WorkerRuntime] CustomSymbolCreate failed for ", customSym, " Error: ", _LastError);
         return false;
      }
   }
   if(!MBP_OwnsCustomSymbol(customSym))
      return false;
   CustomSymbolSetInteger(customSym, SYMBOL_DIGITS, (int)SymbolInfoInteger(baseSym, SYMBOL_DIGITS));
   CustomSymbolSetDouble(customSym, SYMBOL_POINT, SymbolInfoDouble(baseSym, SYMBOL_POINT));
   CustomSymbolSetDouble(customSym, SYMBOL_TRADE_TICK_SIZE, SymbolInfoDouble(baseSym, SYMBOL_TRADE_TICK_SIZE));
   return SymbolSelect(customSym, true);
}

bool Worker_EnsureSyntheticCustomSymbolOnly(const string baseSym,
                                            const string customSym,
                                            const ENUM_MBP_DATA_MODE mode)
{
   if(mode == MBP_DATA_RENKO_V3)
      return Worker_EnsureRenkoV3CustomSymbolOnly(baseSym, customSym);
   if(baseSym == "" || customSym == "" || MBP_IsExternalCustomAnalysisSymbol(customSym))
      return false;
   if(!SymbolInfoInteger(customSym, SYMBOL_CUSTOM))
   {
      ResetLastError();
      if(!CustomSymbolCreate(customSym, MBP_TerminalCustomSymbolGroup(), baseSym))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[WorkerRuntime] CustomSymbolCreate failed for ", customSym, " Error: ", _LastError);
         return false;
      }
   }
   if(!MBP_OwnsCustomSymbol(customSym))
      return false;
   CustomSymbolSetInteger(customSym, SYMBOL_DIGITS, (int)SymbolInfoInteger(baseSym, SYMBOL_DIGITS));
   CustomSymbolSetDouble(customSym, SYMBOL_POINT, SymbolInfoDouble(baseSym, SYMBOL_POINT));
   CustomSymbolSetDouble(customSym, SYMBOL_TRADE_TICK_SIZE, SymbolInfoDouble(baseSym, SYMBOL_TRADE_TICK_SIZE));
   return SymbolSelect(customSym, true);
}

void Worker_InitSyntheticStandbyFactories()
{
   const ENUM_MBP_DATA_MODE effectiveMode = MBP_EffectiveDataMode();
   if(!IsParallelWorkerMode() || !MBP_IsSyntheticDataMode(effectiveMode))
      return;

   const int total = ArraySize(SymbolData);
   string seenBase[];
   ArrayResize(seenBase, 0);
   for(int i = 0; i < total; ++i)
   {
      const ENUM_MBP_DATA_MODE mode = SymbolData[i].DataMode;
      if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(mode))
         continue;
      if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
         continue;

      string baseSym = SymbolData[i].BaseSymbol;
      if(baseSym == "")
         baseSym = GetManagedBaseSymbol(i);
      if(baseSym == "")
         baseSym = GetBaseSymbol(SymbolData[i].symbol);
      if(baseSym == "")
         baseSym = SymbolData[i].symbol;
      if(baseSym == "")
         continue;
      if(MBP_BaseSymbolSeen(seenBase, baseSym))
         continue;

      string analysisSym = SymbolData[i].AnalysisSymbol;
      if(analysisSym == "")
         analysisSym = SymbolData[i].symbol;
      if(analysisSym != "" &&
         StringCompare(analysisSym, baseSym, false) != 0 &&
         MBP_IsExternalCustomAnalysisSymbol(analysisSym))
         continue;

      // Ensure no other SymbolData[] slot already holds a factory for this baseSym.
      bool dupFactory = false;
      for(int k = 0; k < total; ++k)
      {
         if(k == i || !SymbolData[k].active)
            continue;
         string otherBase = SymbolData[k].BaseSymbol;
         if(otherBase == "")
            otherBase = GetManagedBaseSymbol(k);
         if(otherBase == "")
            otherBase = GetBaseSymbol(SymbolData[k].symbol);
         if(otherBase == "")
            otherBase = SymbolData[k].symbol;
         if(StringCompare(otherBase, baseSym, false) == 0 &&
            CheckPointer(GetStartupFactoryForMode(k, mode)) != POINTER_INVALID)
         {
            dupFactory = true;
            break;
         }
      }
      if(dupFactory)
         continue;
      MBP_AddBaseSymbolSeen(seenBase, baseSym);

      CChartFactory *existing = GetStartupFactoryForMode(i, mode);
      if(mode == MBP_DATA_RENKO_V3)
      {
         if(CheckPointer(existing) != POINTER_INVALID)
            continue;

         if(CheckPointer(SymbolData[i].ChartFactories) == POINTER_INVALID)
         {
            SymbolData[i].ChartFactories = new CArrayObj();
            SymbolData[i].ChartFactories.FreeMode(true);
         }

         CChartFactory *f = new CChartFactory();
         if(MBP_InitFactoryForDataMode(f, baseSym, MBP_DATA_RENKO_V3))
         {
            if(MBP_RenkoV3ExternalSymbol(f.GetCustomSymbol()))
            {
               delete f;
               continue;
            }
            SymbolData[i].ChartFactories.Add(f);
            f.EnsureStartupShell(1, false);
            f.PrepareStartup(1, 1, false);
            MBP_SetRenkoV3OwnerChartId(f.GetCustomSymbol(), ChartID());
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print("[WorkerRuntime] Worker-owned Renko V3 producer started on custom chart ", _Symbol,
                     " (source=", baseSym, ", chart=", f.GetChartID(), ").");
         }
         else
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
               Print("[WorkerRuntime] WARNING: Failed to create worker Renko V3 factory for ", baseSym, ".");
            delete f;
         }
         continue;
      }

      // CUSTOM_TIME / HEIKEN_ASHI: reuse existing factory from Master_OnInit_Runtime() if present.
      CChartFactory *f = existing;
      if(CheckPointer(f) == POINTER_INVALID)
      {
         if(CheckPointer(SymbolData[i].ChartFactories) == POINTER_INVALID)
         {
            SymbolData[i].ChartFactories = new CArrayObj();
            SymbolData[i].ChartFactories.FreeMode(true);
         }

         f = new CChartFactory();
         if(!MBP_InitFactoryForDataMode(f, baseSym, mode))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
               Print("[WorkerRuntime] WARNING: Failed to create worker ", MBP_DataModeToText(mode),
                     " factory for ", baseSym, ".");
            delete f;
            continue;
         }
         SymbolData[i].ChartFactories.Add(f);
      }

      f.EnsureStartupShell(1, false);
      f.PrepareStartup(1, 1, false);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[WorkerRuntime] Worker-owned ", MBP_DataModeToText(mode),
               " producer started on custom chart ", _Symbol,
               " (source=", baseSym, ", chart=", f.GetChartID(), ").");
   }
}

void Worker_InitRenkoV3StandbyFactories()
{
   Worker_InitSyntheticStandbyFactories();
}

void MasterPumpWorkerSyntheticLiveTick()
{
   if(!IsParallelWorkerMode() || !MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
      return;
   if(IsDragging || G_DashboardDragArmed || MasterHasPendingTradeControlJob())
      return;

   static ulong  s_lastPumpMs = 0;
   static long   s_lastTickMsc = 0;
   static double s_lastBid = 0.0;
   const ulong nowMs = GetTickCount64();

   const int total = ArraySize(SymbolData);
   for(int i = 0; i < total; ++i)
   {
      if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(SymbolData[i].DataMode))
         continue;
      if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
         continue;
      CChartFactory *factory = GetStartupFactoryForMode(i, SymbolData[i].DataMode);
      if(CheckPointer(factory) == POINTER_INVALID || !factory.OwnsSyntheticProducer())
         continue;
      string baseSym = SymbolData[i].BaseSymbol;
      if(baseSym == "")
         baseSym = GetManagedBaseSymbol(i);
      if(baseSym == "")
         continue;
      MqlTick liveTick;
      ZeroMemory(liveTick);
      if(SymbolInfoTick(baseSym, liveTick) && MBP_NormalizeManagedTickMsc(liveTick) > 0)
      {
         if(total == 1 && s_lastPumpMs > 0 && nowMs >= s_lastPumpMs && (nowMs - s_lastPumpMs) < 50 &&
            liveTick.time_msc == s_lastTickMsc && liveTick.bid == s_lastBid)
            return;
         s_lastPumpMs = nowMs;
         s_lastTickMsc = liveTick.time_msc;
         s_lastBid = liveTick.bid;
         factory.ProcessSyntheticLiveTick(liveTick);
      }
   }
}

void MasterPumpWorkerRenkoV3LiveTick()
{
   MasterPumpWorkerSyntheticLiveTick();
}

void MasterPumpWorkerSyntheticFeeds()
{
   const ENUM_MBP_DATA_MODE activeMode = MBP_EffectiveDataMode();
   if(!IsParallelWorkerMode() || !MBP_IsSyntheticDataMode(activeMode))
      return;
   if(IsDragging || G_DashboardDragArmed || MasterHasPendingTradeControlJob())
      return;

   const int total = ArraySize(SymbolData);
   bool anyWarmingUp = false;
   for(int i = 0; i < total; ++i)
   {
      if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(SymbolData[i].DataMode))
         continue;
      if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
         continue;
      CChartFactory *factory = GetStartupFactoryForMode(i, SymbolData[i].DataMode);
      if(CheckPointer(factory) != POINTER_INVALID && factory.OwnsSyntheticProducer() && !factory.IsSyntheticReady())
      {
         anyWarmingUp = true;
         break;
      }
   }

   static ulong lastSweepMs = 0;
   static int workerRotateCursor = 0;
   const ulong nowMs = GetTickCount64();
   ulong cadenceMs = anyWarmingUp ? (ulong)MathMin((uint)100, MBP_Speed_SyntheticPumpMs()) : MBP_Speed_SyntheticPumpMs();

   // Always service ready synthetic feeds first so a warming symbol never starves them.
   if(lastSweepMs == 0 || nowMs < lastSweepMs || (nowMs - lastSweepMs) >= cadenceMs)
   {
      lastSweepMs = nowMs;
      for(int i = 0; i < total; ++i)
      {
         if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(SymbolData[i].DataMode))
            continue;
         if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
            continue;
         CChartFactory *factory = GetStartupFactoryForMode(i, SymbolData[i].DataMode);
         if(CheckPointer(factory) == POINTER_INVALID || !factory.OwnsSyntheticProducer() || !factory.IsSyntheticReady())
            continue;
         string baseSym = SymbolData[i].BaseSymbol;
         if(baseSym == "")
            baseSym = GetManagedBaseSymbol(i);
         MqlTick liveTick;
         ZeroMemory(liveTick);
         if(baseSym != "" && SymbolInfoTick(baseSym, liveTick) && MBP_NormalizeManagedTickMsc(liveTick) > 0)
            factory.ProcessSyntheticLiveTick(liveTick);
         else
            factory.ProcessSyntheticPump();
      }
   }

   if(anyWarmingUp)
   {
      const ulong burstStartMs = GetTickCount64();
      for(int pass = 0; pass < 12; ++pass)
      {
         if(pass > 0 &&
            (IsStopped() || IsDragging || G_DashboardDragArmed ||
             MasterHasPendingTradeControlJob() || MasterIsUiPriorityWindowActive() ||
             (GetTickCount64() - burstStartMs) >= 35))
            break;

         bool stillWarming = false;
         for(int step = 0; step < total; ++step)
         {
            int i = (workerRotateCursor + step) % total;
            if(!SymbolData[i].active || !MBP_IsSyntheticDataMode(SymbolData[i].DataMode))
               continue;
            if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
               continue;
            CChartFactory *factory = GetStartupFactoryForMode(i, SymbolData[i].DataMode);
            if(CheckPointer(factory) == POINTER_INVALID || !factory.OwnsSyntheticProducer() || factory.IsSyntheticReady())
               continue;
            factory.ProcessSyntheticPump();
            workerRotateCursor = (i + 1) % total;
            if(!factory.IsSyntheticReady())
               stillWarming = true;
            if((GetTickCount64() - burstStartMs) >= 35)
            {
               stillWarming = true;
               break;
            }
         }
         if(!stillWarming)
            break;
      }
   }
}

void MasterPumpWorkerRenkoV3Feeds()
{
   MasterPumpWorkerSyntheticFeeds();
}

long MBP_ResolveWorkerVisualChartId(const int symbolIndex, string &outSymbol, ENUM_TIMEFRAMES &outPeriod)
{
   outSymbol = _Symbol;
   outPeriod = (ENUM_TIMEFRAMES)ChartPeriod(0);
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return 0;

   outSymbol = SymbolData[symbolIndex].symbol;
   if(!IsParallelWorkerMode() || SymbolData[symbolIndex].DataMode != MBP_DATA_RENKO_V3)
      return 0;

   string analysisSym = SymbolData[symbolIndex].AnalysisSymbol;
   if(analysisSym == "")
      analysisSym = SymbolData[symbolIndex].symbol;
   if(analysisSym == "" || StringCompare(_Symbol, analysisSym, false) == 0)
      return 0;

   outSymbol = analysisSym;
   outPeriod = PERIOD_M1;
   CChartFactory *renko = GetStartupFactoryForMode(symbolIndex, MBP_DATA_RENKO_V3);
   long cid = (CheckPointer(renko) != POINTER_INVALID) ? renko.GetChartID() : 0;
   if(cid <= 0 || StringCompare(ChartSymbol(cid), analysisSym, false) != 0)
      cid = MBP_FindChartBySymbol(analysisSym);
   return (cid > 0) ? cid : -1;
}

int MBP_FindCoordinatorRenkoSymbolIndex(const string baseSym)
{
   for(int i = 0; i < ArraySize(SymbolData); ++i)
   {
      if(!SymbolData[i].active || SymbolData[i].DataMode != MBP_DATA_RENKO_V3)
         continue;
      string managedBase = GetManagedBaseSymbol(i);
      if(managedBase == "")
         managedBase = GetBaseSymbol(SymbolData[i].symbol);
      if(managedBase == "")
         managedBase = SymbolData[i].symbol;
      if(StringCompare(managedBase, baseSym, false) == 0)
         return i;
   }
   return -1;
}

void MasterHandoffRenkoV3ProducerToWorker(const string baseSym,
                                          const string customSym,
                                          const long workerChartId)
{
   if(IsParallelWorkerMode() || baseSym == "" || customSym == "" || workerChartId <= 0)
      return;

   int idx = MBP_FindCoordinatorRenkoSymbolIndex(baseSym);
   if(idx < 0)
      return;

   CChartFactory *factory = GetStartupFactoryForMode(idx, MBP_DATA_RENKO_V3);
   if(CheckPointer(factory) == POINTER_INVALID)
      return;

   if(factory.IsHandedOffToWorker())
   {
      if(MBP_RenkoV3OwnerChartId(customSym) != workerChartId &&
         MBP_SetRenkoV3OwnerChartId(customSym, workerChartId) &&
         MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      {
         Print("[Renko V3] Producer ownership transferred for ", baseSym,
               " (", customSym, ") -> worker chart ", workerChartId, ".");
      }
      return;
   }

   if(factory.CanHandoffToWorker() && factory.PauseForWorkerHandoff())
   {
      MBP_SetRenkoV3OwnerChartId(customSym, workerChartId);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[Renko V3] Producer handed off for ", baseSym,
               " (", customSym, ") -> worker chart ", workerChartId, ".");
   }
}

void MasterReclaimRenkoV3ProducerFromWorker(const string baseSym,
                                            const string customSym)
{
   if(IsParallelWorkerMode() || baseSym == "" || customSym == "")
      return;

   MBP_ClearRenkoV3OwnerChartId(customSym);
   int idx = MBP_FindCoordinatorRenkoSymbolIndex(baseSym);
   if(idx < 0)
      return;

   CChartFactory *factory = GetStartupFactoryForMode(idx, MBP_DATA_RENKO_V3);
   if(CheckPointer(factory) != POINTER_INVALID && factory.IsHandedOffToWorker())
   {
      factory.ResumeFromWorkerHandoff();
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[Renko V3] Producer reclaimed by coordinator for ", baseSym,
               " (", customSym, ").");
   }
}

void MasterReclaimDeadWorkerRenkoV3Feeds()
{
   if(IsParallelWorkerMode() || MBP_EffectiveDataMode() != MBP_DATA_RENKO_V3)
      return;

   for(int i = 0; i < ArraySize(SymbolData); ++i)
   {
      if(!SymbolData[i].active || SymbolData[i].DataMode != MBP_DATA_RENKO_V3)
         continue;
      CChartFactory *factory = GetStartupFactoryForMode(i, MBP_DATA_RENKO_V3);
      if(CheckPointer(factory) == POINTER_INVALID || !factory.IsHandedOffToWorker())
         continue;
      const string customSym = factory.GetCustomSymbol();
      const long ownerChartId = MBP_RenkoV3OwnerChartId(customSym);
      const bool ownerDead = (ownerChartId <= 0 || !MBP_IsChartAlive(ownerChartId));
      const bool feedStale = (!ownerDead && !MBP_RenkoV3FeedReady(customSym));
      if(ownerDead || feedStale)
      {
         string baseSym = GetManagedBaseSymbol(i);
         if(baseSym == "")
            baseSym = GetBaseSymbol(SymbolData[i].symbol);
         if(baseSym == "")
            baseSym = SymbolData[i].symbol;
         if(feedStale && MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[Renko V3] Worker chart ", ownerChartId, " stopped updating ", customSym,
                  " (ready heartbeat expired); reclaiming producer to coordinator.");
         MasterReclaimRenkoV3ProducerFromWorker(baseSym, customSym);
      }
   }
}

//+------------------------------------------------------------------+
//| Orchestrate Visual Drawing across all active factories           |
//+------------------------------------------------------------------+
void Master_DrawVisuals(long magic)
{
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(!SymbolData[i].active) continue;
      if(CheckPointer(SymbolData[i].ChartFactories) != POINTER_INVALID)
      {
         for(int j=0; j<SymbolData[i].ChartFactories.Total(); j++)
         {
            CChartFactory *factory = (CChartFactory*)SymbolData[i].ChartFactories.At(j);
            if(CheckPointer(factory) != POINTER_INVALID)
               factory.DrawVisuals(magic);
         }
      }
   }
}

void Master_RefreshChartVisualPackages(const bool allowFullRedraw)
{
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(!SymbolData[i].active) continue;
      if(CheckPointer(SymbolData[i].ChartFactories) == POINTER_INVALID)
         continue;

      for(int j = 0; j < SymbolData[i].ChartFactories.Total(); j++)
      {
         CChartFactory *factory = (CChartFactory*)SymbolData[i].ChartFactories.At(j);
         if(CheckPointer(factory) != POINTER_INVALID)
            factory.RefreshNativeVisuals(allowFullRedraw);
      }
   }
}

//+------------------------------------------------------------------+
//| STUB: Strategy tester multi-chart management                     |
//+------------------------------------------------------------------+
void MasterHandleTesterCharts()
{
   // In live mode, do nothing.
}

//+------------------------------------------------------------------+
//| Get the analysis/synthetic symbol for a given symbol index       |
//+------------------------------------------------------------------+
string GetAnalysisSymbolByIndex(int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return _Symbol;
   return SymbolData[symbolIndex].symbol;
}

//+------------------------------------------------------------------+
//| Prepare the current tick data for a symbol                       |
//+------------------------------------------------------------------+
bool MasterPrepareSymbolTick(int symbolIndex, MqlTick &outTick, bool &outHasNewTick)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return false;

   string sym = SymbolData[symbolIndex].symbol;
   string execSym = GetManagedBaseSymbol(symbolIndex);
   if(execSym != "")
      sym = execSym;
   if(!SymbolInfoTick(sym, outTick))
      return false;

   long currentMs = MBP_NormalizeManagedTickMsc(outTick);
   outHasNewTick = (currentMs != SymbolData[symbolIndex].LastTickMsc);
   if(outHasNewTick)
      SymbolData[symbolIndex].LastTickMsc = currentMs;

   return true;
}

//+------------------------------------------------------------------+
//| Core Master initializer                                          |
//+------------------------------------------------------------------+
void ShutdownMasterRuntime()
{
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🧠 Shutting down Master Runtime...");
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      MBP_DestroyChartFactoryArray(i);
   }
}   

int Master_OnInit_Runtime()
{
   if(!IsParallelWorkerMode() && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print(EmojiBrain(), " Initializing Master Runtime...");
   G_MasterHostChartID = IsParallelWorkerMode() ? 0 : ChartID();
   if(!IsParallelWorkerMode())
      ScheduleMasterHostVisibilityHeal(10000);
   
   Bundle_SetupEnvironment();
   
   G_MasterDayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   MqlDateTime dt;
   TimeCurrent(dt);
   G_MasterCurrentDayOfYear = dt.day_of_year;
   
   string primaryCh = MBP_GetPrimaryBridgeChannel();
   if(GlobalVariableCheck(primaryCh + "_COOLDOWN_TIMER"))
      G_MasterStopTradingUntil = (ulong)GlobalVariableGet(primaryCh + "_COOLDOWN_TIMER");

   MBP_DeselectForeignTerminalCustomSymbols();

   string seenInitBase[];
   ArrayResize(seenInitBase, 0);
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      MBP_DestroyChartFactoryArray(i);
      SymbolData[i].ChartFactories = new CArrayObj();
      SymbolData[i].ChartFactories.FreeMode(true);
      SymbolData[i].LastTickMsc = 0;
      SymbolData[i].LastProcessedSourceTickMsc = 0;
      SymbolData[i].LastProcessedSourceTickCountAtMsc = 0;

      string baseSym = SymbolData[i].BaseSymbol;
      if(baseSym == "")
         baseSym = GetManagedBaseSymbol(i);
      if(baseSym == "")
         baseSym = GetBaseSymbol(SymbolData[i].symbol);
      if(baseSym == "")
         baseSym = SymbolData[i].symbol;

      // When the runtime symbol list names an external custom chart (for
      // example BTCUSD_V3), it is the analysis feed. Do not also instantiate
      // this bot's Renko producer for the underlying BTCUSD. That duplicate
      // producer wastes the longest startup work and may compete for the same
      // visible custom-symbol series.
      string analysisSym = SymbolData[i].AnalysisSymbol;
      if(analysisSym == "")
         analysisSym = SymbolData[i].symbol;
      bool externalAnalysisFeed = (analysisSym != "" &&
                                   StringCompare(analysisSym, baseSym, false) != 0 &&
                                   MBP_IsExternalCustomAnalysisSymbol(analysisSym));
      if(externalAnalysisFeed)
      {
         SymbolData[i].DataMode = MBP_DATA_LIVE;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
            Print("[MasterRuntime] Using external analysis feed ", analysisSym,
                  " for ", baseSym, "; skipping internal synthetic producer.");
         continue;
      }

      if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
         continue;
      if(MBP_BaseSymbolSeen(seenInitBase, baseSym))
         continue;

      ENUM_MBP_DATA_MODE activeDataMode = SymbolData[i].DataMode;
      bool prepareOnlyActiveMode = MBP_IsSyntheticDataMode(activeDataMode);

      // In Coordinator mode each base-chart Worker builds and owns its single
      // symbol's Renko V3 feed directly (lean 1-symbol per thread model). Only
      // non-Coordinator (Direct single-EA) mode builds Renko V3 centrally.
      bool workerOwnsSymbol = (!IsParallelWorkerMode() || MBP_RuntimeWorkerOwnsSymbol(baseSym));
      bool coordinatorProduces = false;
      if(prepareOnlyActiveMode &&
         (!IsParallelCoordinatorMode() || coordinatorProduces) && workerOwnsSymbol)
      {
         CChartFactory *f = new CChartFactory();
         if(MBP_InitFactoryForDataMode(f, baseSym, activeDataMode))
         {
            if(!IsParallelWorkerMode() && activeDataMode == MBP_DATA_RENKO_V3)
               MBP_ClearRenkoV3OwnerChartId(f.GetCustomSymbol());
            SymbolData[i].ChartFactories.Add(f);
            MBP_AddBaseSymbolSeen(seenInitBase, baseSym);
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("[MasterRuntime] Startup factory created for ", baseSym, " in mode ", MBP_DataModeToText(activeDataMode), ".");
         }
         else
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("[MasterRuntime] WARNING: Failed to create startup factory for ", baseSym, " in mode ", MBP_DataModeToText(activeDataMode), ".");
            delete f;
         }
      }
      else
      {
         // LIVE mode analyzes the base symbol directly.
      }
   }

   ENUM_MBP_DATA_MODE effectiveMode = MBP_EffectiveDataMode();
   if(!IsParallelWorkerMode() && !IsParallelCoordinatorMode() &&
      MBP_IsSyntheticDataMode(effectiveMode))
   {
      BatchOpenSyntheticChartWindows(effectiveMode);
      BatchPrepareSyntheticCharts(effectiveMode);
   }

   return INIT_SUCCEEDED;
}

#endif // __MULTIBOTPRO_MASTERRUNTIME_MQH__

