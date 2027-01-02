//+------------------------------------------------------------------+
//|                                                  MultiBotPro.mq5 |
//|                               Copyright 2023, Expert Advisor Pro |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, Expert Advisor Pro"
#property link      "https://discord.com/channels/929723953415589918/929723953415589920"
#property version   "1.00"
#property icon      "romeo.ico"
#property description "Advanced Multi-Timeframe Multi-Symbol Trading Bot"
#property description "Features: MA Cascade, VWAP Bands, Grid/Stack Modes"
#property description "Multi-Symbol: Trade multiple symbols concurrently"
#property description "Risk Management: Global TP/SL, Dynamic Stake, Box Stops"
#resource "\\Experts\\MultiBotPro\\romeo.bmp"
#resource "\\Experts\\MultiBotPro\\romeo_panel.bmp"
//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+

// --- MODIFICATION PANEL GLOBALS ---

bool  ShowManualSection       = false;      // Toggle for Secondary Panel
bool  ShowTradeList           = false;      // Toggled by "L" (New)
bool   Panel_IsModifying      = false;      // Are we currently editing a specific trade?
ulong  Panel_SelectedTicket   = 0;          // The ticket currently being edited
double Panel_ManualLot        = 0.01;       // Current Manual Lot Size
int    Panel_SlowPts          = 10;         // Modification step slow
int    Panel_FastPts          = 100;        // Modification step fast


// Global Authorization Flags
bool   G_LicenseValid = false;
bool   G_LicenseExpiredExplicit = false;
string G_LicenseMsg   = "Unverified";
// --- HANDSHAKE STATE LOCKS ---
bool  G_HandshakePending   = false;
ulong G_HandshakeStartTime = 0;
ulong G_PendingProposalTicket = 0;

// --- HEDGE MASTER GLOBALS ---
double MasterStartEquity = 0;
double g_HighWaterMark = 0.0;
double g_TrailingStopLevel = 0.0;
double m_day_start_equity = 0.0;
int    m_current_day_of_year = -1;
bool   m_daily_stop_hit = false;
bool   m_total_stop_hit = false;
string m_stop_reason = "";
long   CurrentResetID = 0;
double EffectiveMasterRisk = 0;

// ==================================================================
// --- CACHED STATE GLOBALS (Updated via OnTimer) ---
// ==================================================================
bool   G_Cache_SystemBlocked = false;
bool   G_Cache_IsTradingTime = true;
bool   G_Cache_IsNewsTime    = false;
bool   G_Cache_IsHardBlock   = false;
string G_Cache_BlockReason   = "";
ulong  G_LastShadowConfigPollMs = 0;
ulong  G_LastShadowSupervisorCheckMs = 0;
ulong  G_LastShadowRuntimeWriteMs = 0;
ulong  G_LastShadowLaunchAttemptMs = 0;
string G_LastShadowRuntimeSignature = "";

// Add these two new globals:
bool   G_Cache_IsDailyCloseBlock = false;
bool   G_SLTP_Hidden = false;

bool   G_IS_DEINIT = false;
bool   G_InitInProgress = false;

//+------------------------------------------------------------------+
//|                                                                  |
//+------------------------------------------------------------------+

// Include libraries
#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\AccountInfo.mqh>
#include <Trade\HistoryOrderInfo.mqh>
#include <Arrays\ArrayObj.mqh>
bool MBP_ShouldAllowBlockingTradeWait(const string reason = "");
double MBP_NormalizeBankAmount(const double amount);

// FILE_COMMON is shared by every MT5 terminal installation on this machine.
// Use the terminal data directory as an instance identity for bot-owned IPC.
string MBP_TerminalInstanceToken()
{
   string dataPath = TerminalInfoString(TERMINAL_DATA_PATH);
   uint hash = 2166136261;
   for(int i = 0; i < StringLen(dataPath); i++)
      hash = (hash ^ (uint)StringGetCharacter(dataPath, i)) * 16777619;
   return StringFormat("%08X", hash);
}

string MBP_TerminalUiPriorityGVName()
{
   static string s_key = "";
   if(s_key == "")
      s_key = "MBP_UI_PRIO_" + MBP_TerminalInstanceToken();
   return s_key;
}

void MBP_Gov_RaiseUiLease(const int durationMs);

void MBP_RaiseTerminalUiPriority(const ulong holdMs = 1500)
{
   MBP_Gov_RaiseUiLease((int)holdMs);
   const ulong nowMs = GetTickCount64();
   const ulong untilMs = nowMs + holdMs;
   static ulong s_lastPublishedUntilMs = 0;
   if(s_lastPublishedUntilMs > nowMs && untilMs <= s_lastPublishedUntilMs + 150)
      return;
   if(GlobalVariableSet(MBP_TerminalUiPriorityGVName(), (double)untilMs) != 0)
      s_lastPublishedUntilMs = untilMs;
}

void MBP_SetTerminalUiPriorityTail(const ulong tailMs = 300)
{
   const ulong untilMs = GetTickCount64() + tailMs;
   GlobalVariableSet(MBP_TerminalUiPriorityGVName(), (double)untilMs);
}

bool MBP_IsTerminalUiPriorityActive()
{
   static ulong s_lastCheckMs = 0;
   static bool  s_cachedActive = false;
   const ulong nowMs = GetTickCount64();
   if(s_lastCheckMs > 0 && nowMs >= s_lastCheckMs && (nowMs - s_lastCheckMs) < 25)
      return s_cachedActive;
   s_lastCheckMs = nowMs;
   double rawUntil = 0.0;
   if(!GlobalVariableGet(MBP_TerminalUiPriorityGVName(), rawUntil) || rawUntil <= 0.0)
   {
      s_cachedActive = false;
      return false;
   }
   const ulong untilMs = (ulong)rawUntil;
   // Guard against stale/corrupt timestamps (>10s in the future).
   s_cachedActive = (nowMs < untilMs && (untilMs - nowMs) <= 10000);
   return s_cachedActive;
}

string MBP_TerminalCustomSymbolToken()
{
   string identity = TerminalInfoString(TERMINAL_PATH) + "|" +
                     TerminalInfoString(TERMINAL_DATA_PATH);
   uint hash = 2166136261;
   for(int i = 0; i < StringLen(identity); i++)
      hash = (hash ^ (uint)StringGetCharacter(identity, i)) * 16777619;
   return StringFormat("%08X", hash);
}

string MBP_TerminalSymbolAlphaToken()
{
   string identity = TerminalInfoString(TERMINAL_PATH) + "|" +
                     TerminalInfoString(TERMINAL_DATA_PATH);
   uint hash = 2166136261;
   for(int i = 0; i < StringLen(identity); i++)
      hash = (hash ^ (uint)StringGetCharacter(identity, i)) * 16777619;
   string alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
   string token = "";
   // Seven letters encode the full 32-bit fingerprint without visible digits.
   for(int i = 0; i < 7; i++)
   {
      int letter = (int)(hash % 26);
      token += StringSubstr(alphabet, letter, 1);
      hash /= 26;
   }
   return token;
}

string MBP_TerminalCustomSymbolGroup()
{
   return "SynaptixPrime\\Terminal_" + MBP_TerminalSymbolAlphaToken();
}

string MBP_TerminalScopedCustomSymbolName(const string baseSymbol, string suffix)
{
   if(suffix == "")
      suffix = "_Custom";
   else if(StringSubstr(suffix, 0, 1) != "_" && StringSubstr(suffix, 0, 1) != ".")
      suffix = "_" + suffix;

   // Keep the terminal fingerprint in the group, never in the display name.
   return baseSymbol + suffix;
}

bool MBP_OwnsCustomSymbol(const string name)
{
   if(!SymbolInfoInteger(name, SYMBOL_CUSTOM)) return false;
   const string path = "\\" + SymbolInfoString(name, SYMBOL_PATH) + "\\";
   return StringFind(path, "\\" + MBP_TerminalCustomSymbolGroup() + "\\") >= 0;
}

#define MBP_WORKER_MAGIC_STRIDE 1000
#define MBP_WORKER_MAGIC_MAX_OFFSETS 100

#include "PositionTool.mqh"
CPositionTool G_PositionTool;

long MBP_GetPositionToolMagic()
{
   long m = InpPositionToolMagic;
   if(m <= 0 ||
      (m >= (long)MagicNumber &&
       m < (long)MagicNumber + (long)MBP_WORKER_MAGIC_MAX_OFFSETS * MBP_WORKER_MAGIC_STRIDE))
   {
      return (long)MagicNumber + 900000;
   }
   return m;
}

void SyncPosToolDashboardButton()
{
   if(ObjectFind(0, "Btn_TogglePosTool") >= 0)
   {
      ObjectSetInteger(0, "Btn_TogglePosTool", OBJPROP_STATE, false);
      ObjectSetInteger(0, "Btn_TogglePosTool", OBJPROP_BGCOLOR,
                       G_PositionTool.IsVisible() ? clrForestGreen : clrMidnightBlue);
   }
}

#include "hedgeBridge.mqh" // Ensure Bridge definitions exist
// --- BRIDGE DECOUPLING QUEUE ---
HedgeSignal G_SignalQueue[];

struct SBridgeSignalStamp
{
   ulong    masterTicket;
   int      action;
   datetime seenAt;
};

SBridgeSignalStamp G_BridgeSignalStamps[];

struct SSmartHedgeProtectedTrade
{
   ulong    masterTicket;
   string   baseSymbol;
   int      basketId;
   double   totalBaselinePnl;
   double   dailyBaselinePnl;
   double   lastSeenPnl;
   datetime releasedAt;
};

SSmartHedgeProtectedTrade G_SmartHedgeProtectedTrades[];
double G_SmartHedgeClosedTotalAdjustment = 0.0;
double G_SmartHedgeClosedDailyAdjustment = 0.0;

#define MBP_MAX_FEEDBACK_ROWS_PER_TIMER 4
#define MBP_MAX_FILE_FEEDBACK_PER_TIMER 4
#define MBP_MAX_SIGNAL_FLUSH_PER_TIMER  4

bool SmartHedge_IsEnabled();
double SmartHedge_GetTicketNetPnl(const ulong masterTicket);
int SmartHedge_FindProtectedTicketIndex(const ulong masterTicket);
bool SmartHedge_IsProtectedTicket(const ulong masterTicket);
void SmartHedge_RegisterProtectedTicket(const int symbolIndex, const ulong masterTicket, const double baselinePnl = EMPTY_VALUE);
void SmartHedge_ReconcileProtectedTrades();
void SmartHedge_ResetDailyBaselines();
void SmartHedge_RebaselineAllBaselines();
void SmartHedge_ResetAll();
void SmartHedge_ResetSymbol(const int symbolIndex);
int Master_FindSymbolIndexForBridgeTrade(const string baseSymbol, const string comment, const int fallbackIndex = -1);
void SmartHedge_QueueSlaveClose(const ulong masterTicket, const string baseSymbol);
void SmartHedge_ReleaseSequence(const int symbolIndex, const string reason);
void SmartHedge_OnProtectedStopMove(const int symbolIndex, const bool isBasket);
bool SmartHedge_ShouldBypassSlaveForSymbol(const int symbolIndex);
void SmartHedge_ApplyPnLAdjustments(double &totalPnL, double &dailyPnL);
bool Master_HasRecentBridgeSignal(const ulong masterTicket, const int action, const int ttlSec);
void Master_RememberBridgeSignal(const ulong masterTicket, const int action);
void TouchLicenseReloadGrace(const long account, const int reason);

datetime MBP_RuntimeServerNow()
{
   datetime tradeServerTime = TimeTradeServer();
   if(tradeServerTime > 0)
      return tradeServerTime;

   datetime quoteTime = TimeCurrent();
   if(quoteTime > 0)
      return quoteTime;

   return TimeGMT();
}

bool MBP_DetectServerGMTOffset(int &outOffsetHours, string &outReason)
{
   outOffsetHours = MathMax(-12, MathMin(14, InpServerGMTOffset));
   outReason = "";

   datetime gmt = TimeGMT();
   datetime quoteTime = TimeCurrent();
   datetime tradeServerTime = TimeTradeServer();
   datetime srv = (tradeServerTime > 0) ? tradeServerTime : quoteTime;
   if(gmt <= 0 || srv <= 0)
   {
      outReason = "clock unavailable";
      return false;
   }

   long diffSeconds = (long)srv - (long)gmt;
   double diffHours = (double)diffSeconds / 3600.0;
   int roundedOffset = (int)MathRound(diffHours);
   double roundingError = MathAbs(diffHours - (double)roundedOffset);

   if(tradeServerTime <= 0 && quoteTime > 0)
      outReason = "TimeTradeServer unavailable; used last quote time";
   else if(quoteTime > 0 && MathAbs((long)tradeServerTime - (long)quoteTime) > 3600)
      outReason = StringFormat("last quote time differs from trade-server time by %.2fh",
                               MathAbs((double)((long)tradeServerTime - (long)quoteTime)) / 3600.0);

   if(roundedOffset < -12 || roundedOffset > 14)
   {
      string detail = StringFormat("raw offset %.2fh is outside valid UTC offset range", diffHours);
      outReason = (outReason == "") ? detail : (outReason + "; " + detail);
      return false;
   }

   if(roundingError > 0.25)
   {
      string detail = StringFormat("raw offset %.2fh is not close to a whole-hour broker offset", diffHours);
      outReason = (outReason == "") ? detail : (outReason + "; " + detail);
      return false;
   }

   outOffsetHours = roundedOffset;
   return true;
}

// 1. INCLUDE DEFINITIONS (Enums & Structs)
#include "MultiBotPro_Defines.mqh"
void MBP_Gov_RaiseSlaveExecLease(const int durationMs);
#include "MultiBotPro_RenkoV3Sizing.mqh"
#include "MultiBotPro_SlaveRuntime.mqh" // RESTORED

// Global trade object shared by Master and embedded Slave runtimes.
CTrade Trade;

// --- NEW GLOBAL ---
class CChartFactory;
string RealSymbol; // The actual symbol we trade (e.g. "USTEC")
long MyChartIDs[]; // We will store the ID of every chart we open here
SystemSnapshot G_SystemSnapshot;
SymbolRuntime  G_RuntimeSymbols[];
RuntimeServiceManager G_ServiceManager;
ENUM_COMPUTE_BACKEND G_ActiveComputeBackend = COMPUTE_BACKEND_NATIVE;
ENUM_MBP_CHART_MODE ChartMode = MBP_CHART_STANDARD;
SFilterData FilterTracker[];
string G_DashboardFocusBaseSymbol = "";
double Dash_Scale = 1.0;
CChartFactory *G_ChartFactory = NULL;
ulong G_MasterUiPriorityUntilMs = 0;
int   G_RuntimePumpCursor = 0;
int   G_TimerPumpCursor = 0;
int   G_TickPumpCursor = 0;
ENUM_MBP_RUNTIME_ROLE G_RuntimeRole = MBP_RUNTIME_LEGACY;

// Per-worker magic-number isolation (Fix #13).
// Workers stamp their trades with MagicNumber + workerIndex*MBP_WORKER_MAGIC_STRIDE
// so a "close-by-magic" emergency on worker N doesn't kill worker M's positions.
// Coordinator's IsAppTrade still recognises every offset for system-wide enforcement.
int  G_RuntimeWorkerIndex     = -1;
long G_EffectiveMagicNumber   = 0;
ulong G_LastWorkerHeartbeatPublishMs = 0;
ulong G_LastWorkerEnsureMs = 0;
ulong G_LastWorkerTemplateSaveMs = 0;
bool  G_WorkerBootstrapCompleted = false;
bool  G_WorkerDeferredInitialVisuals = false;
bool  G_CoordinatorReloading = false;
bool  G_CoordWorkersClosedThisDeinit = false;
bool  G_InTimerCycle = false;
string G_WorkerHeartbeatStateOverride = "";
string G_LastWorkerTemplateSignature = "";
string G_RuntimeCoordinatorKey = "";
int G_RuntimeCoordinatorLeaseHandle = INVALID_HANDLE;
bool G_WorkerCoordinatorDegraded = false;
bool G_AbortDuplicateDirectBoot = false;
ulong G_WorkerBootMs = 0;
ulong G_LastRealTickMs = 0;
bool G_WorkerDetachingForShutdown = false;
long G_RuntimeAssignedCoordinatorChartId = 0;
string G_RuntimeAssignedWorkerSymbol = "";
string G_RuntimeAssignedChartSymbol = "";
string G_RuntimeAssignedSymbolsCsv = "";
string G_RuntimeAssignedWorkerSignature = "";
bool   G_WorkerConfigSignatureMismatch = false;
string G_RuntimeAssignedSymbols[];

#define MBP_WORKER_LAUNCH_GRACE_SEC      600
#define MBP_WORKER_NO_EA_GRACE_SEC       20
#define MBP_WORKER_TEMPLATE_RETRY_MS     120000
#define MBP_WORKER_CHART_OPEN_COOLDOWN_MS 30000
#define MBP_WORKER_ENSURE_INTERVAL_MS    2500
#define MBP_WORKER_READY_STALE_SEC       90
#define MBP_WORKER_GRACE_STALE_SEC       900
#define MBP_WORKER_HEARTBEAT_TIME_SKEW_SEC 300

#define MBP_UI_COMMAND_QUEUE_CAPACITY 16

struct SMbpWorkerSlot
{
   string symbol;
   string symbolsCsv;
   string chartSymbol;
   string assignmentSignature;
   int    assignedCount;
   long   chartId;
   ulong  lastLaunchAttemptMs;
   ulong  lastNoHeartbeatWarningMs;
   datetime lastHeartbeat;
   long   lastLoggedChartId;
   string lastLoggedHeartbeatState;
   bool   adoptedExternalChart;
   string restoreTemplate;
   bool   warmupShellPendingTemplate;
};

SMbpWorkerSlot G_WorkerSlots[];

enum ENUM_MBP_UI_COMMAND
{
   MBP_UI_CMD_NONE = 0,
   MBP_UI_CMD_MASTER_RESET,
   MBP_UI_CMD_TOGGLE_PAUSE,
   MBP_UI_CMD_TOGGLE_COLLAPSE,
   MBP_UI_CMD_DASH_SCALE_UP,
   MBP_UI_CMD_DASH_SCALE_DOWN,
   MBP_UI_CMD_TOGGLE_MANUAL_SECTION,
   MBP_UI_CMD_TOGGLE_TRADE_LIST,
   MBP_UI_CMD_CLOSE_ALL,
   MBP_UI_CMD_CLOSE_SYMBOL,
   MBP_UI_CMD_OPEN_SETTINGS_PANEL,
   MBP_UI_CMD_CLOSE_SETTINGS_PANEL,
   MBP_UI_CMD_SETTINGS_SCALE_UP,
   MBP_UI_CMD_SETTINGS_SCALE_DOWN,
   MBP_UI_CMD_SETTINGS_MODE_NEXT,
   MBP_UI_CMD_SETTINGS_APPLY_MODE,
   MBP_UI_CMD_SETTINGS_GOV_MODE_CYCLE,
   MBP_UI_CMD_TOGGLE_POS_TOOL
};

enum ENUM_MBP_CONTROL_JOB_TYPE
{
   MBP_CONTROL_JOB_NONE = 0,
   MBP_CONTROL_JOB_RESET,
   MBP_CONTROL_JOB_CLOSE_ALL,
   MBP_CONTROL_JOB_CLOSE_SYMBOL
};

enum ENUM_MBP_CONTROL_JOB_PHASE
{
   MBP_CONTROL_PHASE_IDLE = 0,
   MBP_CONTROL_PHASE_PREPARE,
   MBP_CONTROL_PHASE_CLOSE_SYMBOLS,
   MBP_CONTROL_PHASE_CLOSE_GLOBALS,
   MBP_CONTROL_PHASE_WIPE_SYMBOLS,
   MBP_CONTROL_PHASE_FINALIZE
};

struct SMasterUiCommand
{
   int    type;
   int    symbolIndex;
   string buttonName;
};

// --- FORWARD DECLARATIONS ---
void ResetSystemSnapshot();
void RefreshSystemSnapshot(bool blocked, bool tradeTime, bool newsTime, bool hardBlock, string reason);
void TouchMasterAnalysisEngineOnTimer();
void RefreshIndicatorOverlay(bool force);
bool G_GridGuideDirty=true;
void RefreshCurrentChartBoxLines(bool force);
bool InitializeMasterAnalysisEngine();
bool MBP_IsChartAlive(const long chartId);
bool MBP_IsSyntheticChartMode(ENUM_MBP_CHART_MODE mode);
string ResolveSyntheticChartSymbolName(string baseSymbol, ENUM_MBP_DATA_MODE mode);
bool PrepareSymbolStartupChart(int symbolIndex, ENUM_MBP_DATA_MODE requestedMode, string &analysisSymbol);
bool EnsureAssociatedChartVisibleForSymbol(const int symbolIndex, const ENUM_MBP_DATA_MODE requestedMode, string &outChartSymbol);
void RestoreMasterHostChartFocus();
void Master_RefreshChartVisualPackages(const bool allowFullRedraw);
void MasterPumpRuntimeServices();
void MasterPumpSyntheticLiveFeeds();
void MasterPumpRenkoV3LiveFeeds();
bool Worker_EnsureRenkoV3CustomSymbolOnly(const string baseSym, const string customSym);
bool Worker_EnsureSyntheticCustomSymbolOnly(const string baseSym, const string customSym, const ENUM_MBP_DATA_MODE mode);
void Worker_InitSyntheticStandbyFactories();
void Worker_InitRenkoV3StandbyFactories();
void MasterPumpWorkerSyntheticLiveTick();
void MasterPumpWorkerRenkoV3LiveTick();
void MasterPumpWorkerSyntheticFeeds();
void MasterPumpWorkerRenkoV3Feeds();
long MBP_ResolveWorkerVisualChartId(const int symbolIndex, string &outSymbol, ENUM_TIMEFRAMES &outPeriod);
void MasterHandoffRenkoV3ProducerToWorker(const string baseSym, const string customSym, const long workerChartId);
void MasterReclaimRenkoV3ProducerFromWorker(const string baseSym, const string customSym);
void MasterReclaimDeadWorkerRenkoV3Feeds();
bool MasterPublishWorkerHeartbeatState(const string runtimeState, const bool forcePublish = false);
void MasterPublishWorkerHeartbeat();
void MasterPumpTimerServices();
int  Master_OnInit_Runtime();
void ShutdownMasterRuntime();
void EnsureMasterDashboardReady(const bool forceRebuild = false);
void ResetDashboardHeartbeat();
void UpdateDashboard(long chart_id);
void CreateDashboard();
void DestroyDashboard();
void InitReferenceEquity(const bool clearLossLocks = false);
void ResetPerSymbolAccountLossBaselines(const bool clearLossLocks = false);
void RecordPerSymbolAccountLossDeal(const string symbol, const double netProfit);
int  MBP_BankOwnerIndex(const int idx);
void MBP_SyncBanksToSameBaseClones(const int ownerIdx);
void MBP_MarkPositionBankAccounted(const ulong posId);
bool MBP_IsPositionBankAccounted(const ulong posId);
bool MBP_PromoteCriticalBankIfReady(const int symbolIndex, const string contextTag);
void MBP_ApplyClosedSequenceToBanks(const int symbolIndex, const double sequenceNetProfit, const bool isPruneTriggered, const string contextTag);
void MBP_ExecuteGridPruningIfNeeded(int symbolIndex);
void SaveBankState(int idx);
void WipeBankState(int idx);
string ShadowMaster_BuildRuntimeConfigJson();
string ShadowMaster_BuildRuntimeSignature();
bool ShadowMaster_WriteRuntimeConfig(const bool forceWrite = false);
bool ShadowMaster_ReadHeartbeat(datetime &outHeartbeat, string &outState);
bool ShadowMaster_IsAiRuntimeEnabled();
void ShadowMaster_Supervise(const bool forceLaunch = false);
void ShadowMaster_PollConfigUpdates(const bool forcePoll = false);
ENUM_MBP_RUNTIME_ROLE ResolveRuntimeRoleForCurrentChart();
string MBP_SanitizeRuntimeToken(string value);
int    MBP_StableStringHash(const string value);
string MBP_DefaultCoordinatorKey();
string MBP_GetActiveCoordinatorKey();
bool IsParallelLegacyMode();
bool IsParallelCoordinatorMode();
bool IsParallelWorkerMode();
string MBP_CoordPausedGVName(const string coordinatorKey);
string MBP_CoordResetGVName(const string coordinatorKey);
void MBP_SetCoordinatorPaused(const string coordinatorKey, const bool paused);
void MBP_SetCoordinatorResetting(const string coordinatorKey, const bool resetting);
bool MBP_IsCoordinatorPaused(const string coordinatorKey);
bool MBP_IsCoordinatorResetting(const string coordinatorKey);
bool IsBotPaused();
bool DashboardEnabledForThisChart();
string RuntimeRoleToText(const ENUM_MBP_RUNTIME_ROLE role);
bool ShadowMaster_ShouldOwnRuntime();
void MasterEnsureRuntimeWorkers();
void WipeAllTerminalGlobalVariables();
bool CloseAllGridPositions(int symbolIndex, string reason);
bool CloseAllGlobalPositions(string reason);
bool CloseAllBotPositionsForSymbol(const string symbol, const string reason);
void MarkIndicatorOverlayDirty();
int  ResolveDashboardFocusSymbolIndex();
bool MasterIsUiPriorityWindowActive();
bool MasterHasQueuedUiCommands();
bool MasterHasPendingTradeControlJob();
bool MasterEnqueueUiCommand(const int commandType, const int symbolIndex = -1, const string buttonName = "");
void MasterConsumeUiCommands();
void MasterPollDashboardButtons();
void MasterProcessTradeControlLane();
bool StartAsyncControlJob(const int jobType, const int symbolIndex = -1, const string reason = "");
void MasterRefreshDashboardActionFeedback();
ENUM_MBP_CHART_MODE MBP_DataModeToChartMode(ENUM_MBP_DATA_MODE mode);
bool MBP_IsSyntheticDataMode(ENUM_MBP_DATA_MODE mode);
string MBP_DataModeToText(ENUM_MBP_DATA_MODE mode);
string ResolveManagedAnalysisSymbol(const int symbolIndex);
bool IsBridgeRuntimeEnabled();
void MasterProcessBridgeFeedback();
void MasterPublishBridgeState(const bool forcePublish = false);
void MasterCheckDailyEquityRollover();
void MasterConsumeSlaveCounterResetRequests();
bool MasterApplyCounterResetFromSlave(const string channel, const string requestId);
uint MasterCounterResetRequestHash(const string requestId);
string MBP_SanitizeChannelToken(string value);
int    MBP_ParseMasterBridgeChannels(string &outChannels[]);
string MBP_GetPrimaryBridgeChannel();
uint   MBP_AccountServerHash();
string MBP_MasterAccountGVKeyForChannel(const string channel, const string suffix);
string MBP_MasterAccountGVKey(const string suffix);
string MBP_MasterBaselineFile(const string channel);
bool   MBP_WriteMasterStateFileAtomic(const string channel, HedgeState &state);
int    Master_GetNySessionDayOfYear();
double Master_ComputeEffectiveRiskForStartEquity(const double startEquity);
void   Master_SaveChannelBaseline(const string channel, SMbpEquityBaseline &b);
bool   Master_ReconcileBalanceDealsForBaseline(SMbpEquityBaseline &b);
bool   Master_LoadOrInitChannelBaseline(const string channel, SMbpEquityBaseline &outBase);
void   Master_InitAllChannelBaselines();
int    Master_EnsureChannelBaselineSlot(const string channel);
void   Master_AdjustAllChannelBaselinesForBalanceDeal(const ulong dealTicket, const double balanceDelta);
void   Master_RolloverAllChannelBaselines(const int newDayOfYear, const double currentEquity);
bool   IsHedgeStopFlagActive();
bool   IsMasterRiskStopActive();
bool   Master_CheckFreshSlaveTargetReached(string &outReason);
double Master_GetTrailBasisValue(const double eq, const double bal);
void   Master_SyncStopFlagGVs();
void   Master_SavePersistedStopState();
void   Master_LoadPersistedStopState();
void   Master_UpdateTrailingHighWaterMark(const double currentEquity, const double currentBalance);
void   Master_ClosePositionsForRiskStop(const string reason);
void   Master_EnforceRiskStopThresholds();
bool   MBP_IsCoordinatorShutdownActiveForWorker();
bool IsSlaveModeSelected();
void SaveFastChartSwitchDashboardState();
void RestoreFastChartSwitchDashboardState();

//+------------------------------------------------------------------+
//| INPUT PARAMETERS                                                 |
//+------------------------------------------------------------------+
// NOTE: BotSystemMode controls external terminal-to-terminal behavior only.
// Standalone trades local signals directly. Master requires slave agreement through IPC.
// InpEnableCoordinator controls internal coordinator/worker execution topology.
// Internal worker charts ignore inputs and receive configuration from the coordinator chart.

// === 01. License & Core Mode ===
// ============================================================================
input group "01. License & Core Mode"

sinput string DIV_LICENSE = "--- License ---";
input string InpLicenseKey = "testkey1"; // License Key

sinput string DIV_CORE_MODES = "--- Operating Modes ---";
input ENUM_BOT_MODE BotSystemMode = BOT_MODE_MASTER; // Bridge Role (Standalone / Master / Slave)
input ENUM_OP_MODE OperationMode = MODE_MIXED; // Trading Control (Auto / Manual / Mixed)
input ENUM_RISK_MODE RiskMode = RISK_MODE_GRID; // Recovery Mode (Normal / Grid / Zone)
input bool ReverseStrategy = false; // Invert Signals (Buy <-> Sell)

sinput string DIV_TRADE_IDENTITY = "--- Identity & Execution ---";
input int    MagicNumber = 12345; // Base Magic Number (Workers Add Offset)
input string TradeComment = "MultiBotPro"; // Order Comment Prefix
input int    Slippage = 3; // Max Order Slippage (Points)


// ============================================================================
// === 02. Markets, Timeframes & Multi-Basket ===
// ============================================================================
input group "02. Markets, Timeframes & Baskets"

sinput string DIV_SYMBOLS = "--- Traded Symbols ---";
input string ManualSymbols = "BTCUSD,ETHUSD"; // Symbols List (Comma-Separated)
input bool   TradeAllMarketWatch = false; // Trade All Market Watch Symbols
input bool   UseChartSymbol = false; // Include Current Chart Symbol
input string ExcludeSymbols = ""; // Symbols to Exclude (Comma-Separated)

sinput string DIV_TIMEFRAMES = "--- Signal Timeframes ---";
input bool InpCustomChartUseBaseMTF = false; // Custom Chart MTF (ON=Base Higher TFs, OFF=Custom Only)
input bool UseM1 = true; // Analyze M1 Timeframe
input bool UseM3 = false; // Analyze M3 Timeframe
input bool UseM15 = true; // Analyze M15 Timeframe
input bool UseH1 = false; // Analyze H1 Timeframe
input bool UseH4 = false; // Analyze H4 Timeframe
input bool UseD1 = false; // Analyze D1 Timeframe
input bool UseW1 = false; // Analyze W1 Timeframe

sinput string DIV_SIGNAL_TIMING = "--- Signal Cadence ---";
input bool InpProcessSignalsPerBar = true; // Evaluate Once Per Closed Bar (Off = Every Tick)

sinput string DIV_MULTI_BASKET = "--- Multi-Basket Controls ---";
input bool   InpEnableMultiBaskets = true; // Allow Multiple Baskets Per Symbol
input int    InpMaxBasketsPerSymbol = 3; // Max Concurrent Baskets Per Symbol
input double InpMinBasketDistanceATR = 5.0; // Min Price Gap Between Baskets (x ATR)
input bool   InpAllowOppositeDirectionBaskets = false; // Allow Both Buy & Sell Baskets Per Symbol


// ============================================================================
// === 03. Entry Strategies & Filters ===
// ============================================================================
input group "03. Entry Strategies & Filters"

sinput string DIV_MA_1 = "--- Moving Average 1 (Fastest) ---";
input ENUM_MY_MA_SOURCE MA1_Source = MY_SRC_CLOSE; // MA1 Applied Price
input int               MA1_Period = 5; // MA1 Period (Bars)
input ENUM_MY_MA_METHOD MA1_Method = MY_MODE_EMA; // MA1 Smoothing Method

sinput string DIV_MA_2 = "--- Moving Average 2 ---";
input ENUM_MY_MA_SOURCE MA2_Source = MY_SRC_CLOSE; // MA2 Applied Price
input int               MA2_Period = 10; // MA2 Period (Bars)
input ENUM_MY_MA_METHOD MA2_Method = MY_MODE_EMA; // MA2 Smoothing Method

sinput string DIV_MA_3 = "--- Moving Average 3 ---";
input ENUM_MY_MA_SOURCE MA3_Source = MY_SRC_CLOSE; // MA3 Applied Price
input int               MA3_Period = 20; // MA3 Period (Bars)
input ENUM_MY_MA_METHOD MA3_Method = MY_MODE_EMA; // MA3 Smoothing Method

sinput string DIV_MA_4 = "--- Moving Average 4 ---";
input ENUM_MY_MA_SOURCE MA4_Source = MY_SRC_CLOSE; // MA4 Applied Price
input int               MA4_Period = 50; // MA4 Period (Bars)
input ENUM_MY_MA_METHOD MA4_Method = MY_MODE_EMA; // MA4 Smoothing Method

sinput string DIV_MA_5 = "--- Moving Average 5 (Trend) ---";
input ENUM_MY_MA_SOURCE MA5_Source = MY_SRC_CLOSE; // MA5 Applied Price
input int               MA5_Period = 200; // MA5 Period (Bars)
input ENUM_MY_MA_METHOD MA5_Method = MY_MODE_EMA; // MA5 Smoothing Method

sinput string DIV_VWAP_MAIN = "--- VWAP Entry & Confirmation ---";
input bool UseVWAP = false; // Enable VWAP Entry Signals
input bool RequireVWAPConfirmation = true; // Require MA Signals to Match VWAP Bias

sinput string DIV_VWAP_CONT = "--- Continuous VWAP (VWAP1) ---";
input bool               UseVWAP1 = true; // Enable Continuous Daily VWAP
input ENUM_APPLIED_PRICE VWAP1_PriceSource = PRICE_WEIGHTED; // Continuous VWAP Price Source
input int                VWAP1_ResetHour = 18; // Continuous VWAP Reset Hour (NY Time)
input int                VWAP1_ResetMinute = 0; // Continuous VWAP Reset Minute (NY Time)

sinput string DIV_VWAP_ANCH = "--- Anchored High/Low VWAP (VWAP2) ---";
input bool               UseVWAP2 = true; // Enable Day High/Low VWAP Bands
input ENUM_APPLIED_PRICE VH_Source = PRICE_LOW; // High-Anchor VWAP Price Source
input ENUM_APPLIED_PRICE VL_Source = PRICE_MEDIAN; // Low-Anchor VWAP Price Source

sinput string DIV_VWAP_SESS = "--- Session VWAP (VWAP3) ---";
input bool               UseVWAP3 = false; // Enable Session-Start Anchored VWAP
input ENUM_APPLIED_PRICE VWAP3_PriceSource = PRICE_WEIGHTED; // Session VWAP Price Source
input int                VWAP3_StartHour = 9; // Session VWAP Start Hour (NY Time)
input int                VWAP3_StartMinute = 30; // Session VWAP Start Minute (NY Time)

sinput string DIV_OR_REVERSAL = "--- Opening Range Reversal ---";
input bool            UseORReversal = false; // Trade Opening Range Reversal Only
input ENUM_TIMEFRAMES OR_EntryTF = PERIOD_M5; // Entry Confirmation Candle Timeframe
input int             OR_StartHour = 9; // Opening Range Start Hour (NY Time)
input int             OR_StartMinute = 30; // Opening Range Start Minute (NY Time)
input int             OR_WindowMinutes = 60; // Opening Range Trading Window (Minutes)
input double          OR_ATR_Threshold = 0.2; // Min Range Width vs Daily ATR (x ATR)

sinput string DIV_ADX = "--- ADX Trend Filter ---";
input bool   UseADX = false; // Filter Entries Using ADX
input int    ADX_Period = 14; // ADX Period (Bars)
input double ADX_MinLevel = 25.0; // ADX Threshold Level
input bool   ADX_TradeAbove = true; // Trade When ADX Is Above Threshold (Off = Below)

sinput string DIV_MACRO = "--- Currency Strength Matrix ---";
input bool   UseCurrencyStrength = false; // Filter FX Entries by Currency Strength
input double CurrencyStrengthDelta = 5.0; // Min Base vs Quote Strength Spread

sinput string DIV_BOX_TREND = "--- Box Structure Trend Filter ---";
input bool UseBoxTrendFilter = false; // Require Swing Box Trend Alignment
input int  BoxTrend_TFs_Count = 2; // Active Timeframes Needed to Align
input bool BoxTrend_ReqBreakout = false; // Require Breakout on Lowest Active TF


// ============================================================================
// === 04. Position Sizing & Order Safety ===
// ============================================================================
input group "04. Position Sizing & Safety"

sinput string DIV_BASE_RISK = "--- Base Lot Sizing (Normal Mode) ---";
input ENUM_RISK_TYPE RiskType = RISK_FIXED_MONEY; // Normal-Mode Lot Sizing Method
input double RiskPercent = 2.0; // Risk Per Trade (% Balance/Equity)
input double RiskMoney = 50.0; // Risk Per Trade (Account Currency)
input double FixedLot = 0.01; // Fixed Lot Size (Normal Mode)

sinput string DIV_DYN_STAKE = "--- Dynamic Equity Staking ---";
input bool   UseDynamicStake = false; // Scale Lots as Account Equity Changes
input double EquityThreshold = 2.0; // Equity Change Step (%) Per Scale Tier
input double StakeMultiplier = 2.0; // Lot Multiplier Per Equity Step
input double MaxStakeMultiplier = 20.0; // Max Dynamic Stake Multiplier
input double lotCap = 50.0; // Max Lot Cap Multiplier vs Base Size

sinput string DIV_SAFETY_CAPS = "--- Order & Spread Limits ---";
input double MaxLotSizePerTrade = 50.0; // Max Lot Volume Per Single Order Ticket
input int    MaxSplitTrades = 10; // Max Split Tickets Per Logical Order
input double MaxSpreadATR = 2.0; // Max Spread Allowed (x ATR, 0 = Off)


// ============================================================================
// === 05. Stop Loss, Take Profit & Trailing ===
// ============================================================================
input group "05. SL, TP & Trailing"

sinput string DIV_SHARED_ATR = "--- Shared ATR Reference ---";
input ENUM_TIMEFRAMES ATR_Timeframe = PERIOD_M1; // Shared ATR Timeframe (Stops/Grid/Zone/Stack)
input int             ATR_Period = 100; // Shared ATR Period (Bars)

sinput string DIV_SL_MAIN = "--- Initial Stop Loss (Normal Mode) ---";
input ENUM_SL_TYPE          StopLossType = SL_ATR; // Initial Stop Loss Type (Normal Mode)
input double                ATR_Multiplier = 5.0; // Stop Loss Distance (x ATR)
input int                   Box_Lookback = 2; // Swing Pivot Lookback Bars Per Side
input int                   Box_SL_Levels = 2; // Recent Swing Levels Scanned for Box SL
input ENUM_BOX_BREAKOUT_SRC BoxBreakoutMethod = BOX_BREAK_HIGHLOW; // Swing Box Price Source (Close / High-Low)
input int                   MA_SL_Period = 20; // MA Stop Loss Period (Bars)
input ENUM_MY_MA_METHOD     MA_SL_Method = MY_MODE_EMA; // MA Stop Loss Smoothing Method
input ENUM_MY_MA_SOURCE     MA_SL_Source = MY_SRC_CLOSE; // MA Stop Loss Applied Price

sinput string DIV_TP = "--- Initial Take Profit (Normal Mode) ---";
input ENUM_TP_TYPE TakeProfitType = TP_ATR; // Initial Take Profit Type (Normal Mode)
input double       TP_ATR_Multiplier = 5.0; // Take Profit Distance (x ATR)
input double       TP_Ratio = 1.5; // Take Profit Risk:Reward Ratio
input double       FixedTP = 100.0; // Fixed Take Profit Distance (Points)

sinput string DIV_TRAIL_STOP = "--- Trailing Stop (All Modes) ---";
input bool            UseTrailing = true; // Enable Trailing Stop (Normal & Phase 2)
input ENUM_TRAIL_TYPE TrailType = TRAIL_ATR; // Trailing Mode (ATR, Box, or Points)
input ENUM_LOCK_TRAIL LockTrail = LOCK_TRAIL_TP_HIT; // Normal Trail Lock (Immediate / BE / TP Hit)
input double          TrailATR_Multiplier = 0.4; // Trail Distance & Tight Floor (x ATR)
input double          TrailATR_Update = 1.2; // Trail Step & Starting Gap (x ATR)
input double          TrailPoints = 500.0; // Fixed Trail Distance (Points, Normal Only)
input double          TrailPointsStep = 250.0; // Fixed Trail Update Step (Points, Normal)


// ============================================================================
// === 06. Stacking (Pyramiding Winners) ===
// ============================================================================
input group "06. Stacking (Pyramiding)"

sinput string DIV_STACK_CORE = "--- Stack Trigger & Spacing ---";
input bool   StackMode = true; // Add Stack Orders in Winning Trends
input int    StackStart = 1; // Profitable SL Moves Before 1st Stack
input bool   UseStackMinSpacing = true; // Require Min Travel Between Stack Entries
input double StackMinSpacingATR = 1.8; // Min Gap Between Stacks (x ATR)

sinput string DIV_STACK_LOTS = "--- Stack Lot Progression ---";
input double StackInitial = 1.0; // 1st Stack Lot (x Initial Basket Lot)
input double StackBoost = 0.25; // Extra Growth Per Stack (0.25 = x1.25)
input double MinStackMultiplier = 0.1; // Min Stack Lot vs Initial Basket Lot
input double MaxStackMultiplier = 64.0; // Max Stack Lot vs Initial Basket Lot

sinput string DIV_STACK_TRAIL = "--- Progressive Trail Tightening ---";
input bool UseProgressiveStackTrail = false; // Tighten Phase 2 Trail 25% Per Stack
input int  StackTrailTightenStartLevel = 3; // Stack Level Where Trail Tightens


// ============================================================================
// === 07. Grid Recovery Mode ===
// ============================================================================
input group "07. Grid Recovery"

sinput string DIV_GRID_CORE = "--- Strategy & Phase 2 Transition ---";
input ENUM_GRID_STRATEGY      GridStrategy = GRID_STRAT_CONSERVATIVE; // Grid Math (Conservative / Aggressive)
input bool                    GridCloseOnTP = false; // Close Grid at Target (Off = Lock & Trail)
input ENUM_TARGET_PROFIT_TYPE GridTargetType = TARGET_PROFIT_ATR; // Multi-Leg Phase 1 Target Unit ($ / ATR)
input double                  GridTP_Amount = 10.0; // Multi-Leg Profit Target ($)
input double                  GridTargetATR = 4.0; // Phase 1 Target Move (x ATR)
input bool                    UseDynamicProfitScaling = true; // Scale Dollar Target by Grid Level Count
input double                  GridImpulseATR = 4.0; // Single-Leg Impulse Target (x ATR)
input ENUM_GRID_DISTANCE_TYPE GridTransitionType = GRID_DIST_ATR; // Phase 2 Buffer Unit (ATR / Points)
input double                  GridTransitionDist = 1.0; // Extra Buffer Past Target Before Phase 2

sinput string DIV_GRID_LOTS = "--- Opening Grid Leg Sizing ---";
input bool           UseGridLotPerEquity = false; // Scale Opening Grid Lot by Balance Step
input double         GridLot_Per_Equity_Size = 0.01; // Lot Size Per Balance Step
input double         GridLot_Per_Equity_Step = 10000.0; // Account Balance Step Size ($)
input ENUM_RISK_TYPE GridRiskType = RISK_FIXED_MONEY; // Grid Leg Sizing Method (Fallback/Default)
input double         GridRiskMoney = 20.0; // Risk Per Opening Grid Leg ($)
input double         GridRiskPercent = 0.2; // Risk Per Opening Grid Leg (% Account)
input double         GridFixedLot = 0.01; // Fixed Lot For Opening Grid Leg

sinput string DIV_GRID_DIST = "--- Grid Level Spacing & Caps ---";
input ENUM_GRID_DISTANCE_TYPE GridDistanceType = GRID_DIST_ATR; // Grid Level Spacing Unit (ATR / Points)
input double                  GridDistance = 3.6; // Base Distance Between Grid Levels
input double                  GridMultiplier = 1.5; // Spacing Multiplier Per Grid Level
input int                     GridDistanceStartLevel = 2; // Grid Level Where Spacing Scaling Starts
input double                  MinGridDistance = 20.0; // Min Floor Between Grid Levels (Points)
input int                     MaxGridDistanceATRPeriod = 14; // Daily (D1) ATR Period For Spacing Cap
input double                  MaxGridDistanceDailyATR = 5.0; // Max Grid Spacing Cap (x D1 ATR, 0 = Off)

sinput string DIV_GRID_AGGR = "--- Aggressive Grid Target ---";
input ENUM_GRID_DISTANCE_TYPE GridAggressiveDistType = GRID_DIST_ATR; // Aggressive Recovery Target Unit
input double                  GridAggressiveRecovDist = 4.0; // Assumed Retrace Solved by Aggressive Lots
input double                  GridAggressiveRecovMult = 1.2; // Recovery Distance Multiplier Per Level

sinput string DIV_GRID_CONS = "--- Conservative Grid Multiplier ---";
input double GridStakeMultiplier = 1.25; // Lot Multiplier Per Conservative Level
input int    GridStakeStartLevel = 2; // Level Where Stake Multiplier Starts
input double GridMaxStake = 0.0; // Max Lot Cap Per Grid/Stack Order (0 = Off)


// ============================================================================
// === 08. Zone Recovery Mode ===
// ============================================================================
input group "08. Zone Recovery"

sinput string DIV_ZONE_GEOM = "--- Zone Geometry ---";
input ENUM_ZONE_GAP_TYPE ZoneGapType = ZONE_GAP_ATR; // Zone Width Unit (ATR / Points)
input double             ZoneGapATR = 5.0; // Hedge Zone Width (x ATR)
input double             ZoneGapPoints = 50.0; // Fixed Hedge Zone Width (Points)
input double             ZoneTargetMult = 2.0; // Breakout Distance Used to Solve Hedge Lots

sinput string DIV_ZONE_TARGET = "--- Zone Target & Phase 2 ---";
input bool                    ZoneCloseOnTP = false; // Close Zone at Target (Off = Lock & Trail)
input ENUM_TARGET_PROFIT_TYPE ZoneTargetType = TARGET_PROFIT_DOLLARS; // Multi-Leg Zone Target Unit ($ / ATR)
input double                  ZoneTP_Amount = 2.0; // Multi-Leg Zone Profit Target ($)
input double                  ZoneTargetATR = 1.0; // Zone Phase 1 Target Move (x ATR)
input double                  ZoneImpulseATR = 2.0; // Single-Leg Impulse Target (x ATR)
input double                  ZoneTransitionDist = 2.0; // Extra Buffer Past Target Before Phase 2


// ============================================================================
// === 09. Pruning & Loss Debt Recovery ===
// ============================================================================
input group "09. Pruning & Debt Recovery"

sinput string DIV_PRUNE_CORE = "--- Pruning & Recovery Bank ---";
input bool               UseGridPruning = false; // Prune Legs Above PruningLevel Depth
input ENUM_PRUNING_STYLE PruningStyle = PRUNING_SOFT; // Soft = Oldest FIFO Leg, Hard = Full Close
input int                PruningLevel = 5; // Leg Depth That Triggers Pruning
input bool               UsePruningRecovery = false; // Bank Closed Losses for Later Recovery
input double             PruningRecovPercent = 25.0; // Share (%) of Debt Targeted Per Cycle


// ============================================================================
// === 10. Sessions, Schedule & News Filter ===
// ============================================================================
input group "10. Sessions & News Filter"

sinput string DIV_TIMEZONE = "--- Clock Calibration ---";
input int InpServerGMTOffset = 2; // Fallback Broker UTC Offset (Hours)
input int InpNYManualShift = 0; // Manual NY Clock Offset (Hours)

sinput string DIV_SESSION_MAIN = "--- Trading Sessions ---";
input bool UseTimeFilter = false; // Restrict New Trades to Active Sessions
input bool CloseTradesOnSessionExit = false; // Close Open Trades When Session Ends

sinput string DIV_SESS_1 = "--- Session 1 ---";
input bool UseSession1 = true; // Enable Session 1
input int  Session1_StartHour = 8; // Session 1 Start Hour
input int  Session1_StartMinute = 0; // Session 1 Start Minute
input int  Session1_EndHour = 12; // Session 1 End Hour
input int  Session1_EndMinute = 0; // Session 1 End Minute

sinput string DIV_SESS_2 = "--- Session 2 ---";
input bool UseSession2 = false; // Enable Session 2
input int  Session2_StartHour = 13; // Session 2 Start Hour
input int  Session2_StartMinute = 0; // Session 2 Start Minute
input int  Session2_EndHour = 16; // Session 2 End Hour
input int  Session2_EndMinute = 0; // Session 2 End Minute

sinput string DIV_SESS_3 = "--- Session 3 ---";
input bool UseSession3 = false; // Enable Session 3
input int  Session3_StartHour = 19; // Session 3 Start Hour
input int  Session3_StartMinute = 0; // Session 3 Start Minute
input int  Session3_EndHour = 23; // Session 3 End Hour
input int  Session3_EndMinute = 0; // Session 3 End Minute

sinput string DIV_DAYS = "--- Allowed Trading Days ---";
input bool TradeMonday = true; // Allow Monday Trading
input bool TradeTuesday = true; // Allow Tuesday Trading
input bool TradeWednesday = true; // Allow Wednesday Trading
input bool TradeThursday = true; // Allow Thursday Trading
input bool TradeFriday = true; // Allow Friday Trading
input bool TradeSaturday = true; // Allow Saturday Trading
input bool TradeSunday = true; // Allow Sunday Trading

sinput string DIV_HARD_STOPS = "--- Hard-Stop Windows ---";
input bool ClosePositionsAtBlockStart = false; // Close Open Trades at Blackout Start
input bool UseCloseBlock = false; // Enable Daily Blackout Window
input bool HideSLTPDuringCloseBlock = false; // Pause SL/TP Updates During Daily Blackout
input int  CloseBlock_StartHour = 16; // Daily Blackout Start Hour
input int  CloseBlock_StartMinute = 30; // Daily Blackout Start Minute
input int  CloseBlock_EndHour = 18; // Daily Blackout End Hour
input int  CloseBlock_EndMinute = 0; // Daily Blackout End Minute
input bool UseFridayHardStop = false; // Enable Friday Blackout Window
input int  FridayStop_StartHour = 16; // Friday Blackout Start Hour
input int  FridayStop_StartMinute = 30; // Friday Blackout Start Minute
input int  FridayStop_EndHour = 18; // Friday Blackout End Hour
input int  FridayStop_EndMinute = 0; // Friday Blackout End Minute

sinput string DIV_NEWS_MAIN = "--- Economic News Filter ---";
input bool UseNewsFilter = true; // Pause New Trades Around News Events
input bool NewsIncludeHigh = true; // Filter High-Impact News
input bool NewsIncludeMedium = true; // Filter Medium-Impact News
input bool NewsIncludeLow = false; // Filter Low-Impact News
input bool NewsIncludeHolidays = true; // Filter Bank & Market Holidays
input bool NewsFilterSymbolCurrency = true; // Match News Only to Traded Pair Currencies
input int  NewsMinutesBefore = 5; // Pause Minutes Before News Event
input int  NewsMinutesAfter = 5; // Pause Minutes After News Event
input bool CloseOnNews = false; // Close Open Trades at News Window Start


// ============================================================================
// === 11. Account Limits & Circuit Breakers ===
// ============================================================================
input group "11. Account Limits & Breakers"

sinput string DIV_MONEY_LIMITS = "--- Money & Equity Limits ---";
input double                  GlobalTP_Amount = 0.0; // Close All at Floating Profit ($, 0 = Off)
input double                  GlobalSL_Amount = 0.0; // Close All at Floating Loss ($, 0 = Off)
input bool                    UseAccountLimits = true; // Enable % Equity Profit/Loss Breakers
input double                  AccountProfitLimitPct = 10.0; // Equity Gain Limit % to Close & Pause
input double                  AccountLossLimitPct = 1.0; // Equity Loss Limit % to Close & Pause
input ENUM_ACCOUNT_LOSS_SCOPE AccountLossScope = ACCOUNT_LOSS_PER_SYMBOL; // Loss Cap Scope (Account / Per Symbol)
input bool                    RestartAfterLimit = true; // Auto-Resume Trading After Cooldown
input int                     AccountLimitCooldownMinutes = 2; // Cooldown Before Auto-Resume (Minutes)

sinput string DIV_PERF_FILTER = "--- Trade Count & Streaks ---";
input ENUM_FILTER_RESET FilterResetMode = FILTER_RESET_DAILY; // Counter Reset Mode (Daily / Session)
input int               Filter_MaxOpenTrades = 0; // Max Concurrent Open Trades (0 = Unlimited)
input bool              Filter_GlobalTradeCount = true; // Count Max Trades Account-Wide (Off=Pair)
input bool              InpGridZoneRecycleSmallestAtMaxTrades = false; // Recycle Smallest Leg When at Max Trades
input int               Filter_MaxWins = 0; // Stop After N Wins in Period (0 = Off)
input int               Filter_MaxLosses = 0; // Stop After N Losses in Period (0 = Off)
input int               Filter_MaxWinStreak = 0; // Stop After N Win Streak (0 = Off)
input int               Filter_MaxLossStreak = 0; // Stop After N Loss Streak (0 = Off)
input double            Filter_MaxPctLoss = 0.0; // Stop at Session Drawdown % (0 = Off)
input double            Filter_MaxPctGain = 0.0; // Stop at Session Gain % (0 = Off)


// ============================================================================
// === 12. Hedge Bridge: Master Settings ===
// ============================================================================
input group "12. Hedge Bridge: Master"

sinput string DIV_BRIDGE_COMMS = "--- Master Channel & IPC ---";
input string InpHedgeChannel = "HEDGE_A"; // Bridge Channel IDs (Comma-Separated)
input string InpSignalPrefix = "Signal"; // Legacy File-Bridge Signal Prefix
input bool   InpV3_EnableSQLiteBridge = true; // Use SQLite DB for Master<->Slave IPC
input string InpV3_SQLitePath = "MultiBotPro_v3.db"; // SQLite DB Filename (Shared by Channel)
input bool   InpV3_AsyncHandshake = true; // Require Async Slave Approval Before Entry
input int    InpV3_HandshakeTimeoutMs = 3000; // Max Wait for Slave Approval (ms)
input int    InpV3_AsyncExecTimeoutSec = 5; // Async Execution Timeout (Seconds)
input int    InpV3_PauseCooldownMinutes = 2; // Cooldown After Bridge Stop Event (Minutes)

sinput string DIV_HEDGE_MAIN = "--- Master Risk & Targets ---";
input ENUM_RISK_MODE_MASTER InpMasterRiskMode = RISK_TRAILING; // Master Risk Mode (Static / Trailing)
input double                InpStartingBalance = 5000.0; // Starting Base Balance (0 = Auto Equity)
input double                InpMasterRisk = 1000.0; // Max Master Risk ($) in Static Mode
input double                InpTrailPercent = 10.0; // Max Master Risk (%) in Trailing Mode
input ENUM_TRAIL_BASE       InpTrailBase = TRAIL_EQUITY; // Trailing HWM Basis (Balance / Equity / Max)
input double                InpMasterTargetProfit = 800.0; // Master Total Profit Target ($)
input double                InpMasterDailyLoss = 300.0; // Master Daily Loss Limit ($)
input double                InpMasterDailyProfit = 400.0; // Master Daily Profit Target ($)
input double                InpSlaveGain = 100.0; // Slave Target Gain ($) For Lot Ratio

sinput string DIV_SMART_HEDGE = "--- Smart Hedge Auto-Release ---";
input bool InpEnableSmartHedge = false; // Close Slave Hedge After 2nd Master SL Move


// ============================================================================
// === 13. Hedge Bridge: Slave Settings ===
// ============================================================================
input group "13. Hedge Bridge: Slave"

sinput string DIV_SLAVE_CORE = "--- Slave Channel & Clock ---";
input string Slave_InpChannelName = "HEDGE_A"; // Bridge Channel ID (Matches Master)
input string Slave_InpSymbolMap = ""; // Symbol Map (e.g. USTEC=NAS100)
input long   Slave_InpSlaveMagic = 123456; // Slave Hedge Order Magic Number
input int    Slave_FailsafeTimeoutSeconds = 30; // Stale Master Heartbeat Timeout (Seconds)
input int    Slave_InpNYManualShift = 2; // Slave New York Clock Shift (Hours)

sinput string DIV_SLAVE_SQLITE = "--- Slave IPC Bridge ---";
input bool   Slave_InpV3_EnableSQLiteBridge = true; // Read Master Signals via SQLite Bridge
input bool   Slave_InpV3_EnableFileFallback = true; // Fallback to File IPC if SQLite Down
input string Slave_InpV3_SQLitePath = "MultiBotPro_v3.db"; // SQLite DB Filename (Matches Master)

sinput string DIV_SLAVE_HEDGE = "--- Slave Sizing & Caps ---";
input double Slave_InpEstCommCost = 8.0; // Estimated Commission Per Lot ($)
input double Slave_InpTargetGain = 0.0; // Slave Target Gain ($, 0=Master Default)
input int    Slave_InpMaxConcurrentSymbols = 0; // Max Concurrent Slave Symbols (0 = No Cap)
input bool   Slave_InpEnableLateStageSingleSymbolLock = false; // Lock Slave to 1 Symbol Near Risk Limit
input bool   Slave_InpUseExposureParity = true; // Size by Exact $/Point Exposure Parity (All Modes)
input bool   Slave_InpCopyStopsToBroker = false; // Copy Master SL/TP to Slave Broker Orders (Opt-In; Off = Close With Master Only)
input bool   Slave_InpUseNetExposureHedge = true; // Net-Exposure Hedging (Eliminates Zone/Grid Double Friction)
input double Slave_InpMaxSyncAdjustPct = 20.0; // Max Dynamic Sync Lot Adjustment (+/- %)


// ============================================================================
// === 14. Price Engine & Synthetic Charts ===
// ============================================================================
input group "14. Price Engine & Custom Charts"

sinput string DIV_DATA_ENGINE = "--- Price Feed Mode ---";
input ENUM_MBP_DATA_MODE InpDataMode = MBP_DATA_RENKO_V3; // Price Feed (Live / HA / Custom Time / Renko)

sinput string DIV_DATA_CUSTOM_TIME = "--- Custom Time Bars ---";
input int    InpCustomTimeValue = 20; // Custom Bar Duration Value
input bool   InpCustomTimeUseSeconds = true; // Bar Duration in Seconds (Off = Minutes)
input int    InpCustomTimeHistoryDays = 5; // Custom-Time History Depth (Days)
input datetime InpCustomTimeFixedStart = 0; // Custom-Time Fixed Start Date (0 = Use Days Back)
input string InpCustomTimeSuffix = "CT"; // Custom-Time Symbol Suffix
input group "14B. Renko Settings"
input ENUM_MBP_RENKO_V3_SIZE InpRenkoV3Sizing = MBP_RENKO_V3_ATR_PERCENT; // Brick Size Mode (% ATR / Points / Pips)
input double InpRenkoV3Size = 2.5; // Brick Size Value (% ATR / Points / Pips)
input ENUM_TIMEFRAMES InpRenkoV3ATRTimeframe = PERIOD_D1; // ATR Timeframe For Dynamic Brick Sizing
input int InpRenkoV3ATRPeriod = 14; // ATR Period For Dynamic Brick Sizing (Bars)
input int InpRenkoV3HistoryDays = 3; // Renko History Lookback (Days)
input datetime InpRenkoV3FixedStart = 0; // Fixed History Start Date (0 = Use Days Back)
input bool InpRenkoV3TickHistory = false; // Build History From Broker Ticks (Off=M1)
input bool InpRenkoV3ForceRebuild = false; // Force Full Brick Rebuild on Startup
input bool InpRenkoV3Wicks = false; // Show Price Wicks on Renko Bricks
input bool InpRenkoV3Preview = true; // Show Live Forming Brick Preview

string MBP_RenkoV3CheckpointPath(const string output, const int history_days)
{
   string server = AccountInfoString(ACCOUNT_SERVER);
   for(int i = 0; i < StringLen(server); ++i)
   {
      const ushort ch = StringGetCharacter(server, i);
      if(!((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
           (ch >= '0' && ch <= '9') || ch == '-'))
         StringSetCharacter(server, i, '_');
   }
   return StringFormat("RenkoV3_%I64d_%s_%s_%d_%s_%d_%d_%d_%d_%d_%I64d.bin",
                       AccountInfoInteger(ACCOUNT_LOGIN), server, output,
                       (int)InpRenkoV3Sizing, DoubleToString(InpRenkoV3Size, 8),
                       (int)InpRenkoV3ATRTimeframe, InpRenkoV3ATRPeriod,
                       history_days, (int)InpRenkoV3TickHistory, (int)InpRenkoV3Wicks,
                       (long)InpRenkoV3FixedStart);
}

sinput string DIV_DATA_HEIKEN_ASHI = "--- Heiken Ashi ---";
input string InpHeikenAshiSuffix = "HA"; // Heiken Ashi Custom Symbol Suffix
input int    InpHeikenAshiHistoryDays = 5; // Heiken Ashi History Depth (Days)
input datetime InpHeikenAshiFixedStart = 0; // Heiken Ashi Fixed Start Date (0 = Use Days Back)


// ============================================================================
// === 15. Visuals, Dashboard & Chart Overlays ===
// ============================================================================
input group "15. Dashboard & Visuals"

sinput string DIV_DASHBOARD = "--- Dashboard & Refresh ---";
input bool ShowDashboard = true; // Show Interactive EA Panel on Chart
input bool InpShowWorkerPanels = false; // Show Panels on Spawned Worker Charts
input bool InpLiveDragging = true; // Move Full Panel Live While Dragging
input bool InpRefreshVisualsPerBar = true; // Refresh Overlays Once Per Bar (Saves CPU)
sinput string DIV_POS_TOOL = "--- Interactive Position Tool ---";
input long InpPositionToolMagic = 991234; // Position Tool Dedicated Magic Number (Isolated)

sinput string DIV_BOX_VISUALS = "--- Swing Box Lines ---";
input bool            ShowBoxLines = true; // Draw Swing High/Low Box Lines
input int             BoxLines_History = 2000; // Max Historical Bars for Box Lines
input color           BoxLines_ColorHigh = 32768; // Swing Box Upper Line Color
input color           BoxLines_ColorLow = 255; // Swing Box Lower Line Color
input int             BoxLines_Width = 1; // Swing Box Line Width
input ENUM_LINE_STYLE BoxLines_Style = STYLE_DASHDOTDOT; // Swing Box Line Style

sinput string DIV_NEWS_VISUAL = "--- News Chart Visuals ---";
input bool            ShowNewsLines = true; // Draw Vertical Lines for News Events
input color           NewsColorHigh = 255; // High-Impact News Line Color
input color           NewsColorMed = 42495; // Medium-Impact News Line Color
input color           NewsColorLow = 65535; // Low-Impact News Line Color
input color           NewsColorHoliday = 16777215; // Bank Holiday Line Color
input ENUM_LINE_STYLE NewsLineStyle = STYLE_DASHDOTDOT; // News Event Line Style
input bool            NewsWindowColorEnable = true; // Shade Background During News Pause
input color           NewsWindowColor = 16711935; // News Pause Background Shade Color

sinput string DIV_OVERLAY_GENERAL = "--- Overlay General & Labels ---";
input bool InpShowIndicatorOverlay = false; // Show MA and VWAP Chart Overlays
input bool InpOverlayUseChartSymbol = true; // Draw Overlays Using Chart Symbol
input bool InpShowIndicatorOverlayLabels = true; // Show Text Labels Next to Overlays
input int  InpIndicatorOverlayLabelOffsetPts = 100; // Overlay Label Vertical Offset (Points)
input int  InpIndicatorOverlayLabelShiftBars = 3; // Overlay Label Shift Past Last Bar (Bars)
input int  InpIndicatorOverlayLabelFontSize = 9; // Overlay Label Font Size

sinput string DIV_OVERLAY_MA = "--- Moving Average Overlays ---";
input bool            InpShowMA1Overlay = false; // Show MA1 Line on Chart
input color           InpMA1OverlayColor = 65280; // MA1 Line Color
input ENUM_LINE_STYLE InpMA1OverlayStyle = STYLE_SOLID; // MA1 Line Style
input int             InpMA1OverlayWidth = 1; // MA1 Line Width
input bool            InpShowMA2Overlay = false; // Show MA2 Line on Chart
input color           InpMA2OverlayColor = 32768; // MA2 Line Color
input ENUM_LINE_STYLE InpMA2OverlayStyle = STYLE_SOLID; // MA2 Line Style
input int             InpMA2OverlayWidth = 1; // MA2 Line Width
input bool            InpShowMA3Overlay = true; // Show MA3 Line on Chart
input color           InpMA3OverlayColor = 16711680; // MA3 Line Color
input ENUM_LINE_STYLE InpMA3OverlayStyle = STYLE_SOLID; // MA3 Line Style
input int             InpMA3OverlayWidth = 1; // MA3 Line Width
input bool            InpShowMA4Overlay = true; // Show MA4 Line on Chart
input color           InpMA4OverlayColor = 2330219; // MA4 Line Color
input ENUM_LINE_STYLE InpMA4OverlayStyle = STYLE_SOLID; // MA4 Line Style
input int             InpMA4OverlayWidth = 2; // MA4 Line Width
input bool            InpShowMA5Overlay = false; // Show MA5 Line on Chart
input color           InpMA5OverlayColor = 255; // MA5 Line Color
input ENUM_LINE_STYLE InpMA5OverlayStyle = STYLE_SOLID; // MA5 Line Style
input int             InpMA5OverlayWidth = 2; // MA5 Line Width

sinput string DIV_OVERLAY_VWAP = "--- VWAP & Cloud Overlays ---";
input bool            InpShowVWAP1Overlay = false; // Show Continuous VWAP (VWAP1) Line
input color           InpVWAP1OverlayColor = 16776960; // VWAP1 Line Color
input ENUM_LINE_STYLE InpVWAP1OverlayStyle = STYLE_DASHDOT; // VWAP1 Line Style
input int             InpVWAP1OverlayWidth = 2; // VWAP1 Line Width
input bool            InpShowVWAP3Overlay = true; // Show Session VWAP (VWAP3) Line
input color           InpVWAP3OverlayColor = 55295; // VWAP3 Line Color
input ENUM_LINE_STYLE InpVWAP3OverlayStyle = STYLE_SOLID; // VWAP3 Line Style
input int             InpVWAP3OverlayWidth = 2; // VWAP3 Line Width
input bool            InpShowVWAPHighOverlay = true; // Show Anchored High VWAP Line
input color           InpVWAPHighOverlayColor = 16711935; // Anchored High VWAP Line Color
input ENUM_LINE_STYLE InpVWAPHighOverlayStyle = STYLE_DOT; // Anchored High VWAP Line Style
input int             InpVWAPHighOverlayWidth = 1; // Anchored High VWAP Line Width
input bool            InpShowVWAPLowOverlay = true; // Show Anchored Low VWAP Line
input color           InpVWAPLowOverlayColor = 16711935; // Anchored Low VWAP Line Color
input ENUM_LINE_STYLE InpVWAPLowOverlayStyle = STYLE_DOT; // Anchored Low VWAP Line Style
input int             InpVWAPLowOverlayWidth = 1; // Anchored Low VWAP Line Width
input bool            InpShowVWAPCloud = false; // Shade Cloud Between High & Low VWAPs
input color           InpVWAPCloudColor = 16775408; // Anchored VWAP Cloud Color


// ============================================================================
// === 16. Alerts, Logging & System Engine ===
// ============================================================================
input group "16. Alerts, Logging & System"

sinput string DIV_NOTIFICATIONS = "--- Notifications ---";
input bool EnableAlerts = true; // Show MT5 Popup Alerts on Trade Events
input bool EnableEmailAlerts = true; // Send Email Alerts (Requires MT5 Setup)
input bool EnablePushAlerts = true; // Send Mobile Push Alerts (MetaQuotes ID)

sinput string DIV_LOG_TIERS = "--- Logging & Diagnostics ---";
input bool InpLogCritical = false; // Log Tier 1: Errors, Stops & Failures
input bool InpLogImportant = false; // Log Tier 2: Trades & Phase Transitions
input bool InpLogDebug = false; // Log Tier 3: Debug & Trace Details
input bool InpLogEntrySignalDiagnostics = false; // Log Per-Bar Indicators & Pass/Fail Reasons

sinput string DIV_COORDINATOR_BACKEND = "--- Coordinator & Compute Engine ---";
input bool                 InpEnableCoordinator = true; // Run as Coordinator & Spawn Worker Charts
input int                  InpParallelMaxWorkerCharts = 8; // Max Spawned Worker Charts Per Terminal
input ENUM_COMPUTE_BACKEND InpPrimaryComputeBackend = COMPUTE_BACKEND_DLL; // Compute Backend (C++ DLL / Python / MQL5)
input bool                 ForceTimerExecution = true; // Run Trading Loop on Timer (Low-Tick Mode)

sinput string DIV_SHADOW_AI = "--- Shadow Master AI Engine ---";
input bool   InpEnableShadowMaster = true; // Enable Shadow Master AI Optimization
input int    InpShadowMasterCycleHours = 6; // Shadow Master Re-Optimization Cycle (Hours)
input string InpShadowConfigName = "ShadowConfig"; // Shadow Master Config Filename Prefix

input group "17. Performance & Resource Governor"
input int    InpBotSpeed = 3; // Bot Speed (1=Ultra-Eco, 3=Light, 4=Balanced, 7=Max)
input bool   InpEnableResourceGovernor = true; // Enable Smart Resource & Priority Governor
input int    InpGovShadowMasterMemCapMB = 1024; // Max ShadowMaster RAM Cap (MB)
input int    InpGovCpuYellowPct = 65; // CPU % Threshold For YELLOW Throttling
input int    InpGovCpuOrangePct = 82; // CPU % Threshold For ORANGE Throttling
input int    InpGovCpuRedPct = 94; // CPU % Threshold For RED Throttling
input int    InpGovRamYellowPct = 78; // RAM % Threshold For YELLOW Throttling
input int    InpGovRamOrangePct = 88; // RAM % Threshold For ORANGE Throttling
input int    InpGovRamRedPct = 95; // RAM % Threshold For RED Throttling
input bool   InpGovCrossTerminalSync = true; // Pause Master Background During Slave Trades

// Derived/internal aliases retained outside the user-facing input layout.
#define InpCustomTimeSeconds ((InpCustomTimeUseSeconds) ? (InpCustomTimeValue) : ((InpCustomTimeValue) * 60))
#define InpShowSyntheticVisuals false
#define InpCustomNameTag ""

// --- NEW RESET GLOBALS ---
bool IsPaused = false;
bool  G_ResetPending   = false;
bool  G_MasterDeferredBaselineReset = false;
int   G_ResetCycleCount = 0;
ulong G_ResetTimestamp = 0;
ulong G_LastLossTime   = 0;
ulong G_ResetTickets[];
bool  G_FastChartSwitchMode = false;
bool  G_ForceDashboardRefresh = false;
SMasterUiCommand G_MasterUiCommandQueue[];
int   G_MasterUiCommandHead = 0;
int   G_MasterUiCommandTail = 0;
int   G_MasterUiCommandCount = 0;
int   G_TradeControlJobType = MBP_CONTROL_JOB_NONE;
int   G_TradeControlJobPhase = MBP_CONTROL_PHASE_IDLE;
int   G_TradeControlJobCursor = 0;
int   G_TradeControlJobSymbolIndex = -1;
string G_TradeControlJobReason = "";
string G_TradeControlJobTargetSymbol = "";
bool   G_TradeControlJobPriorPaused = false;
bool   G_ResetLeftOpenPositions = false;
// -------------------------
// --- THE REAL SYSTEM VARIABLES ---
// The bot will use these G_ variables for all logic.
int    G_MA1_Period;
int    G_MA2_Period;
int    G_Box_Lookback;
int    G_ADX_Period;
double G_ADX_MinLevel;
double G_CurrencyStrengthDelta;
double G_GridMultiplier;

// --- DASHBOARD GLOBALS ---
bool DashboardCollapsed = false;
bool TemplatesApplied = false;
int  DashboardX = 10;
int  DashboardY = 50;
bool G_DashboardSettingsOpen = false;
int  G_DashboardSettingsModeCursor = 0;
bool G_DataModeOverrideEnabled = false;
ENUM_MBP_DATA_MODE G_DataModeOverride = MBP_DATA_LIVE;
bool IsDragging = false;
int  DragInteractionX = 0;
int  DragInteractionY = 0;
uint G_DashboardHeartbeatStartMs = 0;
bool G_DashboardHeartbeatWasEligible = false;
int G_EntryGateReason[];
string G_EntryGateMessage[];

bool G_DashboardDragArmed = false;
int  G_DashboardDragStartX = 0;
int  G_DashboardDragStartY = 0;
string G_LastDashboardButtonHandled = "";
ulong  G_LastDashboardButtonHandledMs = 0;
bool ConsumeDashboardButtonState(const string btnName);
void RememberDashboardButtonHandled(const string btnName);
bool WasDashboardButtonHandledRecently(const string btnName);
ENUM_MBP_DATA_MODE MBP_EffectiveDataMode();
ENUM_MBP_DATA_MODE MBP_DashboardModeAtCursor(const int cursor);
string MBP_DashboardModeCursorText(const int cursor);
void MasterApplyDashboardDataModeSelection();

// Enum for signal types
enum ENUM_SIGNAL_TYPE
  {
   SIGNAL_NONE,
   SIGNAL_BUY,
   SIGNAL_SELL
  };

// Enum for price position relative to VWAP
enum ENUM_PRICE_POSITION
  {
   POSITION_ABOVE_HIGH,
   POSITION_BELOW_LOW,
   POSITION_ABOVE_VWAP,
   POSITION_BELOW_VWAP,
   POSITION_AT_VWAP
  };

double ReferenceEquity = 0.0;

void InitReferenceEquity(const bool clearLossLocks)
{
   ReferenceEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   ResetPerSymbolAccountLossBaselines(clearLossLocks);
}

string GetFastChartSwitchMarkerName()
{
   return StringFormat("MBP_FastSwitch_%I64d", ChartID());
}

void MarkFastChartSwitchPending()
{
   GlobalVariableSet(GetFastChartSwitchMarkerName(), (double)TimeLocal());
}

bool ConsumeFastChartSwitchPending()
{
   string marker = GetFastChartSwitchMarkerName();
   if(!GlobalVariableCheck(marker))
      return false;

   datetime stamp = (datetime)GlobalVariableGet(marker);
   GlobalVariableDel(marker);
   return (stamp > 0 && (TimeLocal() - stamp) <= 10);
}

string GetFastChartSwitchStateFileName()
{
   return StringFormat("MBP_FastSwitch_State_%I64d.bin", ChartID());
}

ENUM_MBP_CHART_MODE MBP_DataModeToChartMode(ENUM_MBP_DATA_MODE mode)
{
   switch(mode)
   {
      case MBP_DATA_HEIKEN_ASHI:
         return MBP_CHART_HEIKEN_ASHI;
      case MBP_DATA_CUSTOM_TIME:
         return MBP_CHART_CUSTOM_TIME;
      case MBP_DATA_RENKO_V3:
         return MBP_CHART_RENKO_V3;
      default:
         return MBP_CHART_STANDARD;
   }
}

bool MBP_IsSyntheticDataMode(ENUM_MBP_DATA_MODE mode)
{
   return (mode != MBP_DATA_LIVE);
}

string MBP_DataModeToText(ENUM_MBP_DATA_MODE mode)
{
   switch(mode)
   {
      case MBP_DATA_HEIKEN_ASHI:  return "HEIKEN_ASHI";
      case MBP_DATA_CUSTOM_TIME:  return "CUSTOM_TIME";
      case MBP_DATA_RENKO_V3:     return "RENKO";
      default:                    return "LIVE";
   }
}

ENUM_MBP_DATA_MODE MBP_EffectiveDataMode()
{
   return G_DataModeOverrideEnabled ? G_DataModeOverride : InpDataMode;
}

ENUM_MBP_DATA_MODE MBP_DashboardModeAtCursor(const int cursor)
{
   switch(cursor)
   {
      case 1: return MBP_DATA_LIVE;
      case 2: return MBP_DATA_HEIKEN_ASHI;
      case 3: return MBP_DATA_CUSTOM_TIME;
      case 4: return MBP_DATA_RENKO_V3;
      default: return InpDataMode;
   }
}

string MBP_DashboardModeCursorText(const int cursor)
{
   if(cursor <= 0)
      return "DEFAULT (" + MBP_DataModeToText(InpDataMode) + ")";

   return MBP_DataModeToText(MBP_DashboardModeAtCursor(cursor));
}

bool IsBridgeRuntimeEnabled()
{
   return (BotSystemMode == BOT_MODE_MASTER);
}

// ==================================================================
// --- MULTI-CHANNEL BRIDGE & DURABLE BASELINE HELPERS ---
// ==================================================================
SMbpEquityBaseline G_MasterChannelBaselines[MBP_MAX_BRIDGE_CHANNELS];
string             G_MasterChannelBaselineNames[MBP_MAX_BRIDGE_CHANNELS];
int                G_MasterChannelBaselineCount = 0;

string MBP_SanitizeChannelToken(string value)
{
   StringTrimLeft(value);
   StringTrimRight(value);
   string badChars[] = {"\\", "/", ":", "*", "?", "\"", "<", ">", "|", ",", ";", " ", "\t", "\r", "\n"};
   for(int i = 0; i < ArraySize(badChars); i++)
      StringReplace(value, badChars[i], "_");
   return value;
}

int MBP_ParseMasterBridgeChannels(string &outChannels[])
{
   ArrayResize(outChannels, 0);
   string raw = InpHedgeChannel;
   StringReplace(raw, ";", ",");
   string parts[];
   int count = StringSplit(raw, ',', parts);
   for(int i = 0; i < count; i++)
   {
      string ch = parts[i];
      StringTrimLeft(ch);
      StringTrimRight(ch);
      if(ch == "")
         continue;
      bool dup = false;
      for(int j = 0; j < ArraySize(outChannels); j++)
      {
         if(StringCompare(outChannels[j], ch, false) == 0)
         {
            dup = true;
            break;
         }
      }
      if(dup)
         continue;
      int n = ArraySize(outChannels);
      if(n >= MBP_MAX_BRIDGE_CHANNELS)
         break;
      ArrayResize(outChannels, n + 1);
      outChannels[n] = ch;
   }
   if(ArraySize(outChannels) == 0)
   {
      ArrayResize(outChannels, 1);
      outChannels[0] = "HEDGE_A";
   }
   return ArraySize(outChannels);
}

string MBP_GetPrimaryBridgeChannel()
{
   string channels[];
   MBP_ParseMasterBridgeChannels(channels);
   return channels[0];
}

uint MBP_AccountServerHash()
{
   string server = AccountInfoString(ACCOUNT_SERVER);
   if(server == "")
      server = TerminalInfoString(TERMINAL_COMPANY);
   uint hash = 2166136261;
   for(int i = 0; i < StringLen(server); i++)
      hash = (hash ^ (uint)StringGetCharacter(server, i)) * 16777619;
   return hash;
}

string MBP_MasterAccountGVKeyForChannel(const string channel, const string suffix)
{
   string ch = MBP_SanitizeChannelToken(channel);
   if(StringLen(ch) > 16)
      ch = StringSubstr(ch, 0, 16);
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login > 0)
      return StringFormat("%s_%I64d_%s", ch, login, suffix);
   return ch + "_" + suffix;
}

string MBP_MasterAccountGVKey(const string suffix)
{
   return MBP_MasterAccountGVKeyForChannel(MBP_GetPrimaryBridgeChannel(), suffix);
}

string MBP_MasterBaselineFile(const string channel)
{
   return StringFormat("MBP_MasterBase_%I64d_%08X_%s.bin",
                       AccountInfoInteger(ACCOUNT_LOGIN),
                       MBP_AccountServerHash(),
                       MBP_SanitizeChannelToken(channel));
}

bool MBP_WriteMasterStateFileAtomic(const string channel, HedgeState &state)
{
   string finalFile = GetMasterFile(channel);
   string tmpFile = "HedgeMaster_" + channel + ".tmp";
   int hTmp = FileOpen(tmpFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(hTmp != INVALID_HANDLE)
   {
      uint written = FileWriteStruct(hTmp, state);
      FileFlush(hTmp);
      FileClose(hTmp);
      if(written > 0 && FileMove(tmpFile, FILE_COMMON, finalFile, FILE_COMMON | FILE_REWRITE))
         return true;
      if(FileIsExist(tmpFile, FILE_COMMON))
         FileDelete(tmpFile, FILE_COMMON);
   }

   int hMaster = FileOpenRobust(finalFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(hMaster == INVALID_HANDLE)
      return false;
   uint writtenFallback = FileWriteStruct(hMaster, state);
   FileClose(hMaster);
   return (writtenFallback > 0);
}

int Master_GetNySessionDayOfYear()
{
   datetime gmtTime = TimeGMT();
   int nyOffset = (-5 + InpNYManualShift) * 3600;
   datetime sessionTime = gmtTime + nyOffset + (7 * 3600);
   MqlDateTime dt;
   TimeToStruct(sessionTime, dt);
   return dt.day_of_year;
}

double Master_GetTrailBasisValue(const double eq, const double bal)
{
   if(InpTrailBase == TRAIL_BALANCE)
      return (bal > 0.0 ? bal : eq);
   if(InpTrailBase == TRAIL_MAX_BAL_EQ)
      return MathMax(bal, eq);
   return (eq > 0.0 ? eq : bal);
}

double Master_ComputeEffectiveRiskForStartEquity(const double startEquity)
{
   if(InpMasterRiskMode == RISK_TRAILING)
   {
      double base = (InpStartingBalance > 0.0) ? InpStartingBalance : startEquity;
      return base * (InpTrailPercent / 100.0);
   }
   return InpMasterRisk;
}

void Master_SaveChannelBaseline(const string channel, SMbpEquityBaseline &b)
{
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login <= 0 || b.start_equity <= 0.0)
      return;

   b.version = 1;
   b.account_login = login;
   b.updated_gmt = TimeGMT();

   string finalFile = MBP_MasterBaselineFile(channel);
   string tmpFile = finalFile + ".tmp";
   int h = FileOpen(tmpFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(h != INVALID_HANDLE)
   {
      uint written = FileWriteStruct(h, b);
      FileFlush(h);
      FileClose(h);
      if(written > 0)
      {
         if(!FileMove(tmpFile, FILE_COMMON, finalFile, FILE_COMMON | FILE_REWRITE))
         {
            int hf = FileOpenRobust(finalFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
            if(hf != INVALID_HANDLE)
            {
               FileWriteStruct(hf, b);
               FileClose(hf);
            }
            if(FileIsExist(tmpFile, FILE_COMMON))
               FileDelete(tmpFile, FILE_COMMON);
         }
      }
   }

   GlobalVariableSet(MBP_MasterAccountGVKeyForChannel(channel, "MasterStartEq"), b.start_equity);
   GlobalVariableSet(MBP_MasterAccountGVKeyForChannel(channel, "MasterDayEq"), b.day_start_equity);
   GlobalVariableSet(MBP_MasterAccountGVKeyForChannel(channel, "MasterDayOfYear"), (double)b.day_of_year);
   GlobalVariableSet(MBP_MasterAccountGVKeyForChannel(channel, "MasterResetID"), (double)b.reset_id);
}

bool Master_ReconcileBalanceDealsForBaseline(SMbpEquityBaseline &b)
{
   if(b.updated_gmt <= 0)
      return false;
   datetime fromTime = (datetime)MathMax((long)0, (long)b.updated_gmt - 60);
   datetime toTime = TimeCurrent() + 60;
   if(!HistorySelect(fromTime, toTime))
      return false;

   bool adjusted = false;
   ulong maxDeal = b.last_balance_deal;
   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0 || deal <= b.last_balance_deal)
         continue;
      ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(deal, DEAL_TYPE);
      if(dealType != DEAL_TYPE_BALANCE && dealType != DEAL_TYPE_CREDIT && dealType != DEAL_TYPE_CORRECTION)
         continue;
      double delta = HistoryDealGetDouble(deal, DEAL_PROFIT);
      if(MathAbs(delta) > 0.0)
      {
         b.start_equity += delta;
         b.day_start_equity += delta;
         if(b.high_water_mark > 0.0)
            b.high_water_mark = MathMax(0.0, b.high_water_mark + delta);
         adjusted = true;
      }
      if(deal > maxDeal)
         maxDeal = deal;
   }
   if(maxDeal > b.last_balance_deal)
   {
      b.last_balance_deal = maxDeal;
      adjusted = true;
   }
   return adjusted;
}

bool Master_LoadOrInitChannelBaseline(const string channel, SMbpEquityBaseline &outBase)
{
   ZeroMemory(outBase);
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   double currentEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   double currentBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   if(login <= 0 || currentEquity <= 0.0)
      return false;

   int nyDay = Master_GetNySessionDayOfYear();
   bool loaded = false;
   bool dirty = false;

   string baseFile = MBP_MasterBaselineFile(channel);
   if(FileIsExist(baseFile, FILE_COMMON))
   {
      int h = FileOpenRobust(baseFile, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h != INVALID_HANDLE)
      {
         SMbpEquityBaseline disk;
         ZeroMemory(disk);
         if(FileSize(h) >= (ulong)sizeof(SMbpEquityBaseline) && FileReadStruct(h, disk) > 0)
         {
            if(disk.version == 1 && disk.account_login == login && disk.start_equity > 0.0)
            {
               outBase = disk;
               loaded = true;
            }
         }
         FileClose(h);
      }
   }

   if(!loaded)
   {
      string gvStart = MBP_MasterAccountGVKeyForChannel(channel, "MasterStartEq");
      string gvDayEq = MBP_MasterAccountGVKeyForChannel(channel, "MasterDayEq");
      string gvDay = MBP_MasterAccountGVKeyForChannel(channel, "MasterDayOfYear");
      string gvRst = MBP_MasterAccountGVKeyForChannel(channel, "MasterResetID");
      if(GlobalVariableCheck(gvStart))
      {
         double savedEq = GlobalVariableGet(gvStart);
         if(savedEq > 0.0)
         {
            outBase.version = 1;
            outBase.account_login = login;
            outBase.start_equity = savedEq;
            outBase.start_balance = (currentBalance > 0.0 ? currentBalance : savedEq);
            outBase.day_start_equity = currentEquity;
            outBase.day_of_year = nyDay;
            if(GlobalVariableCheck(gvDayEq) && GlobalVariableCheck(gvDay))
            {
               int savedDay = (int)GlobalVariableGet(gvDay);
               double savedDayEq = GlobalVariableGet(gvDayEq);
               if(savedDay == nyDay && savedDayEq > 0.0)
               {
                  outBase.day_start_equity = savedDayEq;
                  outBase.day_of_year = savedDay;
               }
            }
            if(GlobalVariableCheck(gvRst))
               outBase.reset_id = (long)GlobalVariableGet(gvRst);
            else
               outBase.reset_id = 0;
            loaded = true;
            dirty = true;
         }
      }
   }

   if(!loaded)
   {
      outBase.version = 1;
      outBase.account_login = login;
      outBase.start_equity = currentEquity;
      outBase.start_balance = (currentBalance > 0.0 ? currentBalance : currentEquity);
      outBase.day_start_equity = currentEquity;
      outBase.day_of_year = nyDay;
      outBase.reset_id = 0; // Fresh boot must never trigger a spurious Slave reset
      outBase.last_balance_deal = 0;
      outBase.high_water_mark = Master_GetTrailBasisValue(currentEquity, currentBalance);
      if(HistorySelect(0, TimeCurrent() + 60))
      {
         int total = HistoryDealsTotal();
         for(int i = total - 1; i >= 0; i--)
         {
            ulong deal = HistoryDealGetTicket(i);
            if(deal == 0)
               continue;
            ENUM_DEAL_TYPE dt = (ENUM_DEAL_TYPE)HistoryDealGetInteger(deal, DEAL_TYPE);
            if(dt == DEAL_TYPE_BALANCE || dt == DEAL_TYPE_CREDIT || dt == DEAL_TYPE_CORRECTION)
            {
               outBase.last_balance_deal = deal;
               break;
            }
         }
      }
      dirty = true;
   }
   else
   {
      if(outBase.day_of_year != nyDay)
      {
         outBase.day_of_year = nyDay;
         outBase.day_start_equity = currentEquity;
         dirty = true;
      }
      if(Master_ReconcileBalanceDealsForBaseline(outBase))
         dirty = true;
   }

   if(outBase.day_start_equity <= 0.0)
   {
      outBase.day_start_equity = currentEquity;
      dirty = true;
   }
   double trailBasis = Master_GetTrailBasisValue(currentEquity, currentBalance);
   if(outBase.high_water_mark <= 0.0)
   {
      outBase.high_water_mark = MathMax(outBase.start_equity, trailBasis);
      dirty = true;
   }
   else if(trailBasis > outBase.high_water_mark)
   {
      outBase.high_water_mark = trailBasis;
      dirty = true;
   }

   if(dirty)
      Master_SaveChannelBaseline(channel, outBase);
   return true;
}

int Master_EnsureChannelBaselineSlot(const string channel)
{
   for(int i = 0; i < G_MasterChannelBaselineCount; i++)
   {
      if(StringCompare(G_MasterChannelBaselineNames[i], channel, false) == 0)
         return i;
   }
   if(G_MasterChannelBaselineCount >= MBP_MAX_BRIDGE_CHANNELS)
      return -1;

   SMbpEquityBaseline base;
   if(!Master_LoadOrInitChannelBaseline(channel, base))
      return -1;

   int idx = G_MasterChannelBaselineCount;
   G_MasterChannelBaselineNames[idx] = channel;
   G_MasterChannelBaselines[idx] = base;
   G_MasterChannelBaselineCount++;
   return idx;
}

void Master_InitAllChannelBaselines()
{
   if(IsParallelWorkerMode())
      return;
   G_MasterChannelBaselineCount = 0;
   string channels[];
   int count = MBP_ParseMasterBridgeChannels(channels);
   for(int i = 0; i < count; i++)
      Master_EnsureChannelBaselineSlot(channels[i]);

   if(G_MasterChannelBaselineCount > 0)
   {
      MasterStartEquity = G_MasterChannelBaselines[0].start_equity;
      m_day_start_equity = G_MasterChannelBaselines[0].day_start_equity;
      m_current_day_of_year = G_MasterChannelBaselines[0].day_of_year;
      CurrentResetID = G_MasterChannelBaselines[0].reset_id;
      EffectiveMasterRisk = Master_ComputeEffectiveRiskForStartEquity(MasterStartEquity);
      g_HighWaterMark = G_MasterChannelBaselines[0].high_water_mark;
      if(g_HighWaterMark <= 0.0)
         g_HighWaterMark = Master_GetTrailBasisValue(AccountInfoDouble(ACCOUNT_EQUITY), AccountInfoDouble(ACCOUNT_BALANCE));
      g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk;
   }
}

void Master_AdjustAllChannelBaselinesForBalanceDeal(const ulong dealTicket, const double balanceDelta)
{
   string channels[];
   int count = MBP_ParseMasterBridgeChannels(channels);
   bool anyAdjusted = false;
   for(int i = 0; i < count; i++)
   {
      int slot = Master_EnsureChannelBaselineSlot(channels[i]);
      if(slot < 0)
         continue;
      if(dealTicket > 0 && dealTicket <= G_MasterChannelBaselines[slot].last_balance_deal)
         continue;
      G_MasterChannelBaselines[slot].start_equity += balanceDelta;
      G_MasterChannelBaselines[slot].start_balance += balanceDelta;
      G_MasterChannelBaselines[slot].day_start_equity += balanceDelta;
      if(G_MasterChannelBaselines[slot].high_water_mark > 0.0)
         G_MasterChannelBaselines[slot].high_water_mark = MathMax(0.0, G_MasterChannelBaselines[slot].high_water_mark + balanceDelta);
      if(dealTicket > G_MasterChannelBaselines[slot].last_balance_deal)
         G_MasterChannelBaselines[slot].last_balance_deal = dealTicket;
      Master_SaveChannelBaseline(channels[i], G_MasterChannelBaselines[slot]);
      anyAdjusted = true;
      if(i == 0)
      {
         MasterStartEquity = G_MasterChannelBaselines[slot].start_equity;
         m_day_start_equity = G_MasterChannelBaselines[slot].day_start_equity;
         g_HighWaterMark = G_MasterChannelBaselines[slot].high_water_mark;
         g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk;
      }
   }
   if(anyAdjusted)
   {
      MasterPublishBridgeState(true);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("[Bridge] Master balance deal adjusted baselines: deal=%I64u delta=%.2f startEq=%.2f dayEq=%.2f",
                     dealTicket, balanceDelta, MasterStartEquity, m_day_start_equity);
   }
}

void Master_RolloverAllChannelBaselines(const int newDayOfYear, const double currentEquity)
{
   string channels[];
   int count = MBP_ParseMasterBridgeChannels(channels);
   for(int i = 0; i < count; i++)
   {
      int slot = Master_EnsureChannelBaselineSlot(channels[i]);
      if(slot < 0)
         continue;
      G_MasterChannelBaselines[slot].day_of_year = newDayOfYear;
      G_MasterChannelBaselines[slot].day_start_equity = currentEquity;
      Master_SaveChannelBaseline(channels[i], G_MasterChannelBaselines[slot]);
   }
}

string ResolveManagedAnalysisSymbol(const int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return "";

   // An explicitly selected third-party custom chart is the signal feed even
   // when the global mode is Renko/Heiken/etc. DataMode=LIVE is also used for
   // these feeds, so resolving LIVE through the global synthetic mode would
   // otherwise silently switch indicators and entry checks to our own chart.
   string explicitAnalysis = SymbolData[symbolIndex].AnalysisSymbol;
   if(explicitAnalysis != "" && MBP_IsExternalCustomAnalysisSymbol(explicitAnalysis))
      return explicitAnalysis;

   ENUM_MBP_DATA_MODE effectiveMode = SymbolData[symbolIndex].DataMode;
   if(effectiveMode == MBP_DATA_LIVE)
      effectiveMode = MBP_EffectiveDataMode();

   string baseSym = SymbolData[symbolIndex].BaseSymbol;
   if(baseSym == "")
      baseSym = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   if(baseSym == "")
      baseSym = SymbolData[symbolIndex].symbol;

   if(MBP_IsSyntheticDataMode(effectiveMode))
   {
      string syntheticSym = ResolveSyntheticChartSymbolName(baseSym, effectiveMode);
      if(syntheticSym != "")
         return syntheticSym;
   }

   if(SymbolData[symbolIndex].AnalysisSymbol != "")
      return SymbolData[symbolIndex].AnalysisSymbol;

   if(SymbolData[symbolIndex].symbol != "")
      return SymbolData[symbolIndex].symbol;

   return baseSym;
}

void SaveFastChartSwitchDashboardState()
{
   int handle = FileOpen(GetFastChartSwitchStateFileName(), FILE_WRITE|FILE_BIN);
   if(handle == INVALID_HANDLE)
      return;

   FileWriteInteger(handle, DashboardX, INT_VALUE);
   FileWriteInteger(handle, DashboardY, INT_VALUE);
   FileWriteDouble(handle, Dash_Scale);
   FileWriteInteger(handle, DashboardCollapsed ? 1 : 0, INT_VALUE);
   FileWriteInteger(handle, ShowManualSection ? 1 : 0, INT_VALUE);
   FileWriteInteger(handle, ShowTradeList ? 1 : 0, INT_VALUE);
   FileWriteDouble(handle, Panel_ManualLot);
   FileWriteString(handle, G_DashboardFocusBaseSymbol);
   FileClose(handle);
}

void RestoreFastChartSwitchDashboardState()
{
   string fileName = GetFastChartSwitchStateFileName();
   if(!FileIsExist(fileName))
      return;

   int handle = FileOpen(fileName, FILE_READ|FILE_BIN);
   if(handle == INVALID_HANDLE)
      return;

   DashboardX = FileReadInteger(handle, INT_VALUE);
   DashboardY = FileReadInteger(handle, INT_VALUE);
   Dash_Scale = FileReadDouble(handle);
   DashboardCollapsed = (FileReadInteger(handle, INT_VALUE) != 0);
   ShowManualSection = (FileReadInteger(handle, INT_VALUE) != 0);
   ShowTradeList = (FileReadInteger(handle, INT_VALUE) != 0);
   Panel_ManualLot = FileReadDouble(handle);
   G_DashboardFocusBaseSymbol = FileReadString(handle);
   FileClose(handle);

   G_DashboardDragArmed = false;
   IsDragging = false;
   DragInteractionX = 0;
   DragInteractionY = 0;
   G_LastDashboardButtonHandled = "";
   G_LastDashboardButtonHandledMs = 0;
   Panel_IsModifying = false;
   Panel_SelectedTicket = 0;

   FileDelete(fileName);
}

void ResetDashboardHeartbeat()
{
   G_DashboardHeartbeatStartMs = GetTickCount();
   G_DashboardHeartbeatWasEligible = false;
}

void EnsureMasterDashboardReady(const bool forceRebuild = false)
{
   if(!DashboardEnabledForThisChart())
      return;

   ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);

   if(IsDragging || G_DashboardDragArmed)
      return;

   bool missingCorePanel = (ObjectFind(0, "Dash_BG") < 0);
   if(forceRebuild || missingCorePanel)
   {
      if(missingCorePanel && !forceRebuild)
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Dashboard core objects missing on the EA chart. Recreating dashboard.");

      DestroyDashboard();
      CreateDashboard();
   }

   UpdateDashboard(0);
}

bool HasManagedBotPositionsGlobal()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      if(IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
         return true;
   }

   return false;
}

bool CloseAllBotPositionsForSymbol(const string symbol, const string reason)
{
   if(symbol == "")
      return true;

   string targetSymbol = GetBaseSymbol(symbol);
   int closeRequests = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(GetBaseSymbol(PositionGetString(POSITION_SYMBOL)) != targetSymbol ||
         !IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;

      string execSymbol = PositionGetString(POSITION_SYMBOL);
      bool protectedTicket = SmartHedge_IsProtectedTicket(ticket);
      if(Trade.PositionClose(ticket))
      {
         closeRequests++;
         if(!protectedTicket && IsBridgeRuntimeEnabled())
            SmartHedge_QueueSlaveClose(ticket, execSymbol);
      }
   }

   bool remaining = false;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket > 0 && PositionSelectByTicket(ticket) &&
         GetBaseSymbol(PositionGetString(POSITION_SYMBOL)) == targetSymbol &&
         IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
      {
         remaining = true;
         break;
      }
   }

   if(remaining && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print("Close job pending for ", targetSymbol, ": bot positions remain after ", closeRequests,
            " close requests (", reason, "). Will retry.");
   return !remaining;
}

bool IsDashboardEligibleToSearch()
{
   if(IsPaused || G_Cache_SystemBlocked || G_Cache_IsHardBlock ||
      m_daily_stop_hit || m_total_stop_hit || IsHedgeStopFlagActive())
      return false;

   if(!G_Cache_IsTradingTime || G_Cache_IsNewsTime)
      return false;

   return true;
}

bool IsDashboardHeartbeatVisibleNow()
{
   bool eligibleToSearch = IsDashboardEligibleToSearch();

   if(!eligibleToSearch)
   {
      G_DashboardHeartbeatWasEligible = false;
      return false;
   }

   if(HasManagedBotPositionsGlobal())
   {
      G_DashboardHeartbeatWasEligible = false;
      return false;
   }

   uint nowMs = GetTickCount();
   if(G_DashboardHeartbeatStartMs == 0 || !G_DashboardHeartbeatWasEligible)
      G_DashboardHeartbeatStartMs = nowMs;

   G_DashboardHeartbeatWasEligible = true;

   uint cycleOffset = (nowMs - G_DashboardHeartbeatStartMs) % DASH_HEARTBEAT_CYCLE_MS;
   if(cycleOffset >= DASH_HEARTBEAT_ACTIVE_MS)
      return false;

   uint blinkMs = MBP_Speed_HeartbeatBlinkMs();
   if(blinkMs < 100) blinkMs = 100;
   uint blinkPhase = cycleOffset / blinkMs;
   return ((blinkPhase % 2) == 0);
}

// Global variables
CPositionInfo PositionInfo;
CAccountInfo AccountInfo;
CHistoryOrderInfo HistoryOrder;

// Arrays for timeframes
ENUM_TIMEFRAMES Timeframes[7];
bool TimeframeEnabled[7];

// Multi-symbol management
SSymbolData SymbolData[];
string TradingSymbols[];
int TradingSymbolsCount = 0;
string ExcludedSymbols[];
bool GlobalTradingEnabled = true;
double GlobalTotalProfit = 0;
double GlobalTotalLoss = 0;
datetime LastGlobalCheck = 0;
double DailyGlobalProfit = 0;
double DailyGlobalLoss = 0;
datetime LastGlobalDailyReset = 0;

enum ENUM_MBP_LOG_TIER
{
   MBP_LOG_TIER_CRITICAL = 1,
   MBP_LOG_TIER_IMPORTANT = 2,
   MBP_LOG_TIER_DEBUG = 3
};

bool MBP_LogTierEnabled(const ENUM_MBP_LOG_TIER tier)
{
   if(tier == MBP_LOG_TIER_CRITICAL)
      return InpLogCritical;
   if(tier == MBP_LOG_TIER_IMPORTANT)
      return InpLogImportant;
   if(tier == MBP_LOG_TIER_DEBUG)
      return InpLogDebug;
   return true;
}


// 2. INCLUDE DASHBOARD ELEMENTS
#include "MultiBotPro_SymbolContext.mqh"
#include "MultiBotPro_SpeedProfile.mqh"
#include "MultiBotPro_Scheduler.mqh"
#include "MultiBotPro_BundleHelpers.mqh"
#include "MultiBotPro_AIBridge.mqh"
#include "MultiBotPro_Dashboard.mqh"
#include "MultiBotPro_Helpers.mqh"
#include "MultiBotPro_Indicators.mqh"
#include "MultiBotPro_VisualOverlay.mqh"
#include "MultiBotPro_Risk.mqh"
#include "MultiBotPro_TradeEntry.mqh"
#include "MultiBotPro_GridZone_State.mqh"
#include "MultiBotPro_GridZone_Positions.mqh"
#include "MultiBotPro_GridZone_Analysis.mqh"
#include "MultiBotPro_GridZone_Recovery.mqh"
#include "MultiBotPro_GUI.mqh"
#include "MultiBotPro_MasterRuntime.mqh"
#include "MultiBotPro_ChartFactory.mqh"
#include "MultiBotPro_TradeVisuals.mqh"
#include "MultiBotPro_HeikenAshi.mqh"
#include "MultiBotPro_CustomTime.mqh"

// === NEW MODULAR COMPONENTS ===
#include "MultiBotPro_SystemState.mqh"
#include "MultiBotPro_MessageQueue.mqh"
#include "MultiBotPro_RiskEngine.mqh"
#include "MultiBotPro_BoundsChecking.mqh"
#include "MultiBotPro_SystemTests.mqh"
#include "MultiBotPro_Coordinator.mqh"

// Global System State Instance
CSystemState G_SystemState;

// Global Message Queue for Coordinator↔Worker Communication
CMbpMessageQueue G_CoordinatorQueue;
CMbpMessageQueue G_WorkerQueue;

// Global Risk Engine Instance
CRiskEngine G_RiskEngine(&G_SystemState);

// Global Coordinator Instance (Master orchestration)
CCoordinator G_Coordinator(&G_SystemState, &G_CoordinatorQueue, &G_WorkerQueue, &G_RiskEngine);

string MBP_PathJoin(string leftPath, string rightPath)
{
   if(leftPath == "")
      return rightPath;
   if(rightPath == "")
      return leftPath;

   string tail = StringSubstr(leftPath, StringLen(leftPath) - 1, 1);
   if(tail == "\\" || tail == "/")
      return leftPath + rightPath;

   return leftPath + "\\" + rightPath;
}

string ShadowMaster_JsonEscape(string value)
{
   string escaped = value;
   StringReplace(escaped, "\\", "\\\\");
   StringReplace(escaped, "\"", "\\\"");
   StringReplace(escaped, "\r", "");
   StringReplace(escaped, "\n", "\\n");
   StringReplace(escaped, "\t", "\\t");
   return escaped;
}

bool ShadowMaster_IsAiRuntimeEnabled()
{
   return InpEnableShadowMaster;
}

string MBP_GetTerminalFilesPath()
{
   return TerminalInfoString(TERMINAL_DATA_PATH) + "\\MQL5\\Files";
}

string MBP_DefaultCoordinatorKey()
{
   string serverName = AccountInfoString(ACCOUNT_SERVER);
   if(serverName == "")
      serverName = TerminalInfoString(TERMINAL_COMPANY);

   string channel = MBP_SanitizeRuntimeToken(MBP_GetPrimaryBridgeChannel());
   if(StringLen(channel) > 12)
      channel = StringSubstr(channel, 0, 12);

   string identity = serverName + "|" + TerminalInfoString(TERMINAL_DATA_PATH);
   uint serverHash = (uint)MBP_StableStringHash(identity);

   // Keep the key short enough for MetaTrader's 63-character global-variable
   // name limit after the MBP_COORD_* prefixes are added.
   return StringFormat("%s_%I64d_%08X",
                       channel,
                       (long)AccountInfoInteger(ACCOUNT_LOGIN),
                       serverHash);
}

string MBP_GetActiveCoordinatorKey()
{
   if(G_RuntimeCoordinatorKey != "")
      return G_RuntimeCoordinatorKey;

   return MBP_DefaultCoordinatorKey();
}

bool MBP_CoordinatorKeyMatchesRuntime(const string assignedKey, const string activeKey)
{
   if(activeKey == "" || assignedKey == "")
      return false;
   return (StringCompare(assignedKey, activeKey, false) == 0);
}

string MBP_WorkerLaunchMarkerName(const long chartId)
{
   return StringFormat("MBP_WorkerToken_%I64d", chartId);
}

void MBP_WriteWorkerLaunchMarker(const long workerChartId)
{
   if(workerChartId <= 0)
      return;

   string tokenName = MBP_WorkerLaunchMarkerName(workerChartId);
   GlobalVariableSet(tokenName, (double)ChartID());
   GlobalVariableSet(tokenName + "_exp", (double)(MBP_RuntimeServerNow() + MBP_WORKER_LAUNCH_GRACE_SEC));
}

void MBP_ClearWorkerLaunchMarker(const long workerChartId)
{
   if(workerChartId <= 0)
      return;

   string tokenName = MBP_WorkerLaunchMarkerName(workerChartId);
   if(GlobalVariableCheck(tokenName))
      GlobalVariableDel(tokenName);
   if(GlobalVariableCheck(tokenName + "_exp"))
      GlobalVariableDel(tokenName + "_exp");
}

// Non-consuming check used by chart-reuse logic: returns true if the marker exists
// AND has not yet expired. Does not delete the marker.
bool MBP_HasWorkerLaunchMarker(const long workerChartId)
{
   if(workerChartId <= 0)
      return false;

   string tokenName = MBP_WorkerLaunchMarkerName(workerChartId);
   if(!GlobalVariableCheck(tokenName))
      return false;

   double expiry = GlobalVariableCheck(tokenName + "_exp") ? GlobalVariableGet(tokenName + "_exp") : 0.0;
   if(expiry <= 0.0 || (double)MBP_RuntimeServerNow() >= expiry)
      return false;

   return true;
}

bool MBP_ConsumeWorkerLaunchMarker(const long workerChartId, double &coordinatorChartId)
{
   string tokenName = MBP_WorkerLaunchMarkerName(workerChartId);
   if(!GlobalVariableCheck(tokenName))
      return false;

   coordinatorChartId = GlobalVariableGet(tokenName);
   double expiry = GlobalVariableCheck(tokenName + "_exp") ? GlobalVariableGet(tokenName + "_exp") : 0.0;
   if(coordinatorChartId <= 0.0 || expiry <= 0.0 || (double)MBP_RuntimeServerNow() >= expiry)
   {
      MBP_ClearWorkerLaunchMarker(workerChartId);
      return false;
   }

   MBP_ClearWorkerLaunchMarker(workerChartId);
   return true;
}

void MBP_PurgeWorkerLaunchMarkers()
{
   string prefix = "MBP_WorkerToken_";
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string name = GlobalVariableName(i);
      if(StringFind(name, prefix) == 0)
         GlobalVariableDel(name);
   }
}

string ShadowMaster_GetRuntimeConfigPath()
{
   return TerminalInfoString(TERMINAL_COMMONDATA_PATH) + "\\Files\\" +
          ShadowMaster_RuntimeConfigRelativePath();
}

string ShadowMaster_RuntimeConfigRelativePath()
{
   return "SynaptixPrime\\" + MBP_TerminalInstanceToken() + "\\runtime_v3.json";
}

string ShadowMaster_RuntimeStatusFileName()
{
   return "ShadowMasterRuntime.json";
}

string MBP_SanitizeRuntimeToken(string value)
{
   string cleaned = value;
   string badChars[] = {"\\", "/", ":", "*", "?", "\"", "<", ">", "|", ",", ";", " ", "\t", "\r", "\n"};
   for(int i = 0; i < ArraySize(badChars); i++)
      StringReplace(cleaned, badChars[i], "_");

   return cleaned;
}

string MBP_WorkerTemplateName()
{
   return "MultiBotPro_Worker_" + MBP_SanitizeRuntimeToken(MBP_GetActiveCoordinatorKey()) + ".tpl";
}

string MBP_WorkerAssignmentFile(const long chartId)
{
   return StringFormat("MBP_WorkerAssign_%s_%s_%I64d.txt",
                       MBP_TerminalInstanceToken(),
                       MBP_SanitizeRuntimeToken(MBP_GetPrimaryBridgeChannel()),
                       chartId);
}

string MBP_WorkerHeartbeatFile(const string symbol, const string coordinatorKey = "")
{
   string activeKey = coordinatorKey;
   if(activeKey == "")
      activeKey = MBP_GetActiveCoordinatorKey();

   return StringFormat("MBP_WorkerHeartbeat_%s_%s.txt",
                       MBP_SanitizeRuntimeToken(activeKey),
                       MBP_SanitizeRuntimeToken(symbol));
}

string MBP_WorkerHeartbeatGlobalBase(const string symbol, const string coordinatorKey = "")
{
   string activeKey = coordinatorKey;
   if(activeKey == "")
      activeKey = MBP_GetActiveCoordinatorKey();

   return StringFormat("MBP_WH_%08X",
                       (uint)MBP_StableStringHash(activeKey + "|" + symbol));
}

int MBP_StableStringHash(const string value)
{
   long hash = 2166136261;
   for(int i = 0; i < StringLen(value); i++)
   {
      hash = (hash ^ StringGetCharacter(value, i)) * 16777619;
      hash = MathAbs(hash % 1000000007);
   }

   return (int)MathAbs(hash);
}

string MBP_WorkerHeartbeatSignatureHashMarker(const string assignmentSignature)
{
   if(assignmentSignature == "")
      return "";

   return "hash:" + IntegerToString(MBP_StableStringHash(assignmentSignature));
}

bool MBP_WorkerHeartbeatSignatureMatches(const string heartbeatSignature,
                                         const string assignmentSignature)
{
   if(assignmentSignature == "")
      return true;
   if(heartbeatSignature == "")
      return false;

   if(StringCompare(heartbeatSignature, assignmentSignature, false) == 0)
      return true;

   string expectedHash = MBP_WorkerHeartbeatSignatureHashMarker(assignmentSignature);
   return (expectedHash != "" && StringCompare(heartbeatSignature, expectedHash, false) == 0);
}

int MBP_WorkerHeartbeatStateCode(const string state)
{
   if(StringCompare(state, "RUNNING", false) == 0)
      return 1;
   if(StringCompare(state, "RELOADING", false) == 0)
      return 2;
   if(StringCompare(state, "STOPPED", false) == 0)
      return 3;
   if(StringCompare(state, "BUILDING_CUSTOM_CHART", false) == 0)
      return 4;
   if(StringCompare(state, "SYNCING_HISTORY", false) == 0)
      return 5;
   if(StringCompare(state, "STOPPING", false) == 0)
      return 6;
   if(StringCompare(state, "ERROR", false) == 0)
      return 7;
   return 0;
}

string MBP_WorkerHeartbeatStateFromCode(const int stateCode)
{
   if(stateCode == 1)
      return "RUNNING";
   if(stateCode == 2)
      return "RELOADING";
   if(stateCode == 3)
      return "STOPPED";
   if(stateCode == 4)
      return "BUILDING_CUSTOM_CHART";
   if(stateCode == 5)
      return "SYNCING_HISTORY";
   if(stateCode == 6)
      return "STOPPING";
   if(stateCode == 7)
      return "ERROR";
   return "BOOTING";
}

bool MBP_IsWorkerHeartbeatGraceState(const string state)
{
   return (StringCompare(state, "RELOADING", false) == 0 ||
           StringCompare(state, "BOOTING", false) == 0 ||
            StringCompare(state, "BUILDING_CUSTOM_CHART", false) == 0 ||
           StringCompare(state, "SYNCING_HISTORY", false) == 0);
}

bool MBP_IsWorkerCustomChartBuildState(const string state)
{
   return (StringCompare(state, "BUILDING_CUSTOM_CHART", false) == 0);
}

int MBP_WorkerHeartbeatAgeSeconds(const datetime heartbeat)
{
   if(heartbeat <= 0)
      return 2147483647;

   datetime now = MBP_RuntimeServerNow();
   if(now <= 0 || now < heartbeat)
      return 0;

   return (int)(now - heartbeat);
}

bool MBP_IsWorkerHeartbeatFreshForState(const datetime heartbeat, const string state)
{
   if(heartbeat <= 0)
      return false;

   datetime now = MBP_RuntimeServerNow();
   if(now <= 0)
      return true;

   // A broker/server clock can move backwards or temporarily lag while the worker
   // continues publishing. Do not reject a future heartbeat as stale; only reject
   // genuinely old records. The bounded skew also prevents corrupt timestamps from
   // being treated as permanently fresh.
   if(heartbeat > now)
      return ((heartbeat - now) <= MBP_WORKER_HEARTBEAT_TIME_SKEW_SEC);

   int ageSec = (int)(now - heartbeat);
   int maxAgeSec = MBP_IsWorkerHeartbeatGraceState(state) ? MBP_WORKER_GRACE_STALE_SEC : MBP_WORKER_READY_STALE_SEC;
   return (ageSec <= maxAgeSec);
}

string MBP_ReadTextFileCommon(const string fileName)
{
   int handle = FileOpen(fileName, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
   if(handle == INVALID_HANDLE)
      return "";

   int payloadSize = (int)FileSize(handle);
   if(payloadSize <= 0)
   {
      FileClose(handle);
      return "";
   }

   uchar payloadBytes[];
   ArrayResize(payloadBytes, payloadSize);
   int bytesRead = (int)FileReadArray(handle, payloadBytes, 0, payloadSize);
   FileClose(handle);
   if(bytesRead <= 0)
      return "";

   return CharArrayToString(payloadBytes, 0, bytesRead, CP_ACP);
}

string MBP_ReadKeyValue(const string payload, const string key)
{
   string needle = key + "=";
   int start = StringFind(payload, needle);
   if(start < 0)
      return "";

   start += StringLen(needle);
   int end = StringFind(payload, "\n", start);
   if(end < 0)
      end = StringLen(payload);

   string value = StringSubstr(payload, start, end - start);
   StringReplace(value, "\r", "");
   return value;
}

bool MBP_IsChartAlive(const long chartId)
{
   if(chartId <= 0)
      return false;

   // ChartSymbol can be temporarily empty while MT5 is changing the symbol or
   // reloading a chart. Chart identity is the chart id, so determine liveness
   // by enumerating open chart windows instead of inferring it from a symbol.
   for(long openChart = ChartFirst(); openChart >= 0; openChart = ChartNext(openChart))
      if(openChart == chartId)
         return true;
   return false;
}

string MBP_CoordAliveGVName(const string coordinatorKey)
{
   return "MBP_COORD_ALIVE_" + coordinatorKey;
}

string MBP_CoordinatorLeaseFileName(const string coordinatorKey)
{
   // MQL5\Files is terminal-local, so terminals on the same PC cannot take
   // each other's coordinator lease. The token also keeps lease names stable
   // and distinct when several bot channels run in one terminal.
   return "MBP_Coordinator_" + MBP_TerminalInstanceToken() + "_" +
          MBP_SanitizeRuntimeToken(coordinatorKey) + ".lock";
}

bool MBP_HasCoordinatorLease()
{
   return G_RuntimeCoordinatorLeaseHandle != INVALID_HANDLE;
}

bool MBP_AcquireCoordinatorLease(const string coordinatorKey)
{
   if(coordinatorKey == "")
      return false;
   if(MBP_HasCoordinatorLease())
      return true;

   const string leaseFile = MBP_CoordinatorLeaseFileName(coordinatorKey);
   ResetLastError();
   // Omitting FILE_SHARE_READ/FILE_SHARE_WRITE makes this an exclusive
   // process-level lease. Unlike the former heartbeat check + write sequence,
   // two charts cannot both pass the election concurrently.
   int leaseHandle = FileOpen(leaseFile, FILE_BIN | FILE_READ | FILE_WRITE);
   if(leaseHandle == INVALID_HANDLE)
      return false;

   G_RuntimeCoordinatorLeaseHandle = leaseHandle;
   FileSeek(leaseHandle, 0, SEEK_SET);
   FileWriteLong(leaseHandle, (long)ChartID());
   FileWriteLong(leaseHandle, (long)TimeLocal());
   FileFlush(leaseHandle);
   return true;
}

void MBP_ReleaseCoordinatorLease()
{
   if(G_RuntimeCoordinatorLeaseHandle == INVALID_HANDLE)
      return;
   FileClose(G_RuntimeCoordinatorLeaseHandle);
   G_RuntimeCoordinatorLeaseHandle = INVALID_HANDLE;
}

bool MBP_IsCoordinatorLeaseHeldByAnother(const string coordinatorKey)
{
   if(coordinatorKey == "" || MBP_HasCoordinatorLease())
      return false;

   const string leaseFile = MBP_CoordinatorLeaseFileName(coordinatorKey);
   ResetLastError();
   int probe = FileOpen(leaseFile, FILE_BIN | FILE_READ | FILE_WRITE);
   if(probe == INVALID_HANDLE)
      return true;

   FileClose(probe);
   return false;
}

string MBP_CoordOwnerGVName(const string coordinatorKey)
{
   return "MBP_COORD_OWNER_" + coordinatorKey;
}

string MBP_CoordOwnerHighGVName(const string coordinatorKey)
{
   return "MBP_COORD_OWNER_HI_" + coordinatorKey;
}

string MBP_CoordOwnerLowGVName(const string coordinatorKey)
{
   return "MBP_COORD_OWNER_LO_" + coordinatorKey;
}

string MBP_CoordPausedGVName(const string coordinatorKey)
{
   return "MBP_COORD_PAUSED_" + coordinatorKey;
}

string MBP_CoordResetGVName(const string coordinatorKey)
{
   return "MBP_COORD_RESET_" + coordinatorKey;
}

string MBP_CoordShutdownGVName(const string coordinatorKey)
{
   return "MBP_COORD_SHUTDOWN_" + MBP_SanitizeRuntimeToken(coordinatorKey);
}

string MBP_CoordReloadingGVName(const string coordinatorKey)
{
   return "MBP_COORD_RELOADING_" + MBP_SanitizeRuntimeToken(coordinatorKey);
}

void MBP_MarkCoordinatorReloading(const string coordinatorKey)
{
   if(coordinatorKey == "")
      return;
   GlobalVariableSet(MBP_CoordReloadingGVName(coordinatorKey), (double)GetTickCount64());
   GlobalVariablesFlush();
}

void MBP_ClearCoordinatorReloading(const string coordinatorKey)
{
   if(coordinatorKey == "")
      return;
   string gvName = MBP_CoordReloadingGVName(coordinatorKey);
   if(GlobalVariableCheck(gvName))
      GlobalVariableDel(gvName);
}

bool MBP_IsCoordinatorReloadingActive(const string coordinatorKey)
{
   if(coordinatorKey == "")
      return false;
   string gvName = MBP_CoordReloadingGVName(coordinatorKey);
   if(!GlobalVariableCheck(gvName))
      return false;
   ulong reloadMs = (ulong)GlobalVariableGet(gvName);
   ulong nowMs = GetTickCount64();
   return (reloadMs > 0 && nowMs >= reloadMs && (nowMs - reloadMs) <= 15000);
}

void MBP_SetCoordinatorPaused(const string coordinatorKey, const bool paused)
{
   if(coordinatorKey == "")
      return;

   GlobalVariableSet(MBP_CoordPausedGVName(coordinatorKey), paused ? 1.0 : 0.0);
}

void MBP_SetCoordinatorResetting(const string coordinatorKey, const bool resetting)
{
   if(coordinatorKey == "")
      return;

   GlobalVariableSet(MBP_CoordResetGVName(coordinatorKey), resetting ? 1.0 : 0.0);
}

bool MBP_IsCoordinatorPaused(const string coordinatorKey)
{
   if(coordinatorKey == "")
      return false;

   string gvName = MBP_CoordPausedGVName(coordinatorKey);
   if(!GlobalVariableCheck(gvName))
      return false;

   return (GlobalVariableGet(gvName) > 0.5);
}

bool MBP_IsCoordinatorResetting(const string coordinatorKey)
{
   if(coordinatorKey == "")
      return false;

   string gvName = MBP_CoordResetGVName(coordinatorKey);
   if(!GlobalVariableCheck(gvName))
      return false;

   return (GlobalVariableGet(gvName) > 0.5);
}

bool IsBotPaused()
{
   if(IsPaused)
      return true;

   if(IsParallelWorkerMode() && G_RuntimeCoordinatorKey != "")
   {
      if(MBP_IsCoordinatorPaused(G_RuntimeCoordinatorKey) || MBP_IsCoordinatorResetting(G_RuntimeCoordinatorKey))
         return true;
   }

   return false;
}

bool DashboardEnabledForThisChart()
{
   return ShowDashboard && (!IsParallelWorkerMode() || InpShowWorkerPanels);
}

void MBP_WriteCoordinatorAliveHeartbeat(const string coordinatorKey, const long chartId)
{
   if(coordinatorKey == "" || chartId <= 0 || !MBP_HasCoordinatorLease())
      return;

   static ulong lastCoordHbMs = 0;
   ulong now = GetTickCount64();
   if(lastCoordHbMs > 0 && (now - lastCoordHbMs) < 250)
      return;
   lastCoordHbMs = now;

   GlobalVariableSet(MBP_CoordAliveGVName(coordinatorKey), (double)now);

   // Keep the legacy owner GV for diagnostics, but store an exact split id too:
   // MT5 chart ids exceed double's exact integer range and otherwise round-trip
   // to a different id, making ChartSymbol(ownerChart) fail spuriously.
   GlobalVariableSet(MBP_CoordOwnerGVName(coordinatorKey), (double)chartId);
   long high = chartId / 1000000;
   long low = chartId - (high * 1000000);
   GlobalVariableSet(MBP_CoordOwnerHighGVName(coordinatorKey), (double)high);
   GlobalVariableSet(MBP_CoordOwnerLowGVName(coordinatorKey), (double)low);
}

long MBP_ReadCoordinatorOwnerChartId(const string coordinatorKey)
{
   if(coordinatorKey == "")
      return 0;

   string highName = MBP_CoordOwnerHighGVName(coordinatorKey);
   string lowName = MBP_CoordOwnerLowGVName(coordinatorKey);
   if(GlobalVariableCheck(highName) && GlobalVariableCheck(lowName))
   {
      long high = (long)GlobalVariableGet(highName);
      long low = (long)GlobalVariableGet(lowName);
      if(high > 0 || low > 0)
         return (high * 1000000) + low;
   }

   string legacyName = MBP_CoordOwnerGVName(coordinatorKey);
   return GlobalVariableCheck(legacyName) ? (long)GlobalVariableGet(legacyName) : 0;
}

void MBP_DeleteCoordinatorAliveHeartbeat(const string coordinatorKey)
{
   if(coordinatorKey == "" || !IsParallelCoordinatorMode() || !MBP_HasCoordinatorLease())
      return;

   string names[6];
   names[0] = MBP_CoordAliveGVName(coordinatorKey);
   names[1] = MBP_CoordOwnerGVName(coordinatorKey);
   names[2] = MBP_CoordOwnerHighGVName(coordinatorKey);
   names[3] = MBP_CoordOwnerLowGVName(coordinatorKey);
   names[4] = MBP_CoordPausedGVName(coordinatorKey);
   names[5] = MBP_CoordResetGVName(coordinatorKey);
   for(int i = 0; i < 6; i++)
      if(GlobalVariableCheck(names[i]))
         GlobalVariableDel(names[i]);
}

bool MBP_WaitForChartTargetReady(const long chartId,
                                 const string expectedSymbol,
                                 const uint timeoutMs = 4000)
{
   if(chartId <= 0)
      return false;

   // ChartOpen/ChartApplyTemplate settle through the target chart's own queue.
   // Keep coordinator timers non-blocking and let later ensure passes observe readiness.
   if(!MBP_IsChartAlive(chartId))
      return false;

   string chartSymbol = ChartSymbol(chartId);
   return (expectedSymbol == "" || StringCompare(chartSymbol, expectedSymbol, false) == 0);
}

bool MBP_WriteWorkerHeartbeatRecord(const string workerSymbol,
                                    const string coordinatorKey,
                                    const string assignedChartSymbol,
                                    const string assignedSymbolsCsv,
                                    const string assignmentSignature,
                                    const string state,
                                    const int linkedPositions,
                                    const datetime heartbeatTime,
                                    const long chartId)
{
   if(workerSymbol == "" || chartId <= 0)
      return false;

   datetime effectiveHeartbeat = (heartbeatTime > 0) ? heartbeatTime : MBP_RuntimeServerNow();
   static ulong s_lastSqliteHbMs = 0;
   static string s_lastSqliteHbState = "";
   const ulong sqliteNowMs = GetTickCount64();
   const bool sqliteStateChanged = (state != s_lastSqliteHbState);
   static int s_lastSqliteHbPos = -1;
   const bool sqlitePosChanged = (linkedPositions != s_lastSqliteHbPos);
   const bool sqliteDue = (sqliteStateChanged || sqlitePosChanged || s_lastSqliteHbMs == 0 ||
                           sqliteNowMs < s_lastSqliteHbMs ||
                           (sqliteNowMs - s_lastSqliteHbMs) >= MBP_Speed_WorkerHbSqliteMs());
   bool sqlitePublished = false;
   if(sqliteDue && (sqliteStateChanged || !MBP_IsTerminalUiPriorityActive()) &&
      InpV3_EnableSQLiteBridge && V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath))
   {
      sqlitePublished = V3_UpsertWorkerStatus(InpV3_SQLitePath,
                                              coordinatorKey,
                                              workerSymbol,
                                              chartId,
                                              assignedChartSymbol,
                                              assignedSymbolsCsv,
                                              assignmentSignature,
                                              state,
                                              linkedPositions,
                                              effectiveHeartbeat);
      if(sqlitePublished)
      {
         s_lastSqliteHbMs = sqliteNowMs;
         s_lastSqliteHbState = state;
         s_lastSqliteHbPos = linkedPositions;
      }
   }

   string globalBase = MBP_WorkerHeartbeatGlobalBase(workerSymbol, coordinatorKey);
   bool globalPublished = (GlobalVariableSet(globalBase + "_ts", (double)effectiveHeartbeat) != 0);
   GlobalVariableSet(globalBase + "_chart", (double)chartId);
   long chartHigh = chartId / 1000000;
   long chartLow = chartId - (chartHigh * 1000000);
   GlobalVariableSet(globalBase + "_chart_hi", (double)chartHigh);
   GlobalVariableSet(globalBase + "_chart_lo", (double)chartLow);
   GlobalVariableSet(globalBase + "_state", (double)MBP_WorkerHeartbeatStateCode(state));
   if(assignmentSignature != "")
      GlobalVariableSet(globalBase + "_sig", (double)MBP_StableStringHash(assignmentSignature));

   static ulong lastWorkerFileWriteMs = 0;
   static string lastWorkerFileState = "";
   ulong nowMs = GetTickCount();
   bool stateChanged = (state != lastWorkerFileState);
   bool fileCadenceDue = (lastWorkerFileWriteMs == 0 || (nowMs - lastWorkerFileWriteMs) >= MBP_Speed_WorkerHbFileMs());

   if(!stateChanged && !fileCadenceDue)
      return (sqlitePublished || globalPublished);

   lastWorkerFileWriteMs = nowMs;
   lastWorkerFileState = state;

   int handle = FileOpen(MBP_WorkerHeartbeatFile(workerSymbol, coordinatorKey), FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
   if(handle == INVALID_HANDLE)
   {
      static ulong lastHeartbeatWriteFailLogMs = 0;
      ulong nowMs = GetTickCount();
      if(lastHeartbeatWriteFailLogMs == 0 || (nowMs - lastHeartbeatWriteFailLogMs) >= 10000)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Worker heartbeat file write failed for ", workerSymbol,
               " key=", coordinatorKey, " Error=", _LastError,
               ". Global heartbeat fallback is ", (globalPublished ? "active" : "unavailable"), ".");
         lastHeartbeatWriteFailLogMs = nowMs;
      }
      return (sqlitePublished || globalPublished);
   }

   FileWriteString(handle, "symbol=" + workerSymbol + "\r\n");
   if(assignedChartSymbol != "")
      FileWriteString(handle, "chart_symbol=" + assignedChartSymbol + "\r\n");
   if(assignedSymbolsCsv != "")
      FileWriteString(handle, "symbols=" + assignedSymbolsCsv + "\r\n");
   if(assignmentSignature != "")
      FileWriteString(handle, "signature=" + assignmentSignature + "\r\n");
   FileWriteString(handle, StringFormat("chart_id=%I64d\r\n", chartId));
   FileWriteString(handle, "heartbeat=" + IntegerToString((int)effectiveHeartbeat) + "\r\n");
   FileWriteString(handle, "state=" + state + "\r\n");
   FileWriteString(handle, "positions=" + IntegerToString(MathMax(0, linkedPositions)) + "\r\n");
   FileWriteString(handle, "role=WORKER\r\n");
   FileClose(handle);
   return true;
}

bool MBP_ShouldMarkWorkerReloadingOnDeinit(const int reason)
{
   return (reason == REASON_TEMPLATE ||
           reason == REASON_PARAMETERS ||
           reason == REASON_CHARTCHANGE ||
           reason == REASON_RECOMPILE);
}

string MBP_ExternalChartRestoreTemplateName(const long chartId)
{
   return StringFormat("SynaptixPrime_PreAdoption_%I64d.tpl", chartId);
}

string MBP_ReadWorkerRestoreTemplate(const long chartId)
{
   string payload = MBP_ReadTextFileCommon(MBP_WorkerAssignmentFile(chartId));
   return MBP_ReadKeyValue(payload, "restore_template");
}

bool MBP_RestoreAdoptedExternalChart(const long chartId, const bool deleteAssignment = true)
{
   string restoreTemplate = MBP_ReadWorkerRestoreTemplate(chartId);
   if(restoreTemplate == "" || !MBP_IsChartAlive(chartId))
      return false;

   ResetLastError();
   if(!ChartApplyTemplate(chartId, restoreTemplate))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         Print(EmojiWarning(), " Could not restore adopted custom chart ", chartId,
               " from ", restoreTemplate, " Error=", _LastError, ". Leaving chart open.");
      return false;
   }

   if(deleteAssignment)
   {
      string assignmentFile = MBP_WorkerAssignmentFile(chartId);
      if(FileIsExist(assignmentFile, FILE_COMMON))
         FileDelete(assignmentFile, FILE_COMMON);
      MBP_ClearWorkerLaunchMarker(chartId);
   }
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print(EmojiBrain(), " Detached worker and restored pre-existing custom chart ", chartId,
            " from ", restoreTemplate, ".");
   return true;
}

string MBP_GetCleanChartExpertName(const long chartId)
{
   if(chartId <= 0 || !MBP_IsChartAlive(chartId))
      return "";

   string activeExpertRaw = ChartGetString(chartId, CHART_EXPERT_NAME);
   string activeExpert = "";
   for(int expertChar = 0; expertChar < StringLen(activeExpertRaw); expertChar++)
   {
      ushort ch = (ushort)StringGetCharacter(activeExpertRaw, expertChar);
      bool invisibleFormat = (ch == 0 || ch == 127 || ch == 160 ||
                              ch == 0xFEFF || (ch >= 0x200B && ch <= 0x200F) ||
                              (ch >= 0x202A && ch <= 0x202E) ||
                              (ch >= 0x2060 && ch <= 0x206F));
      if(ch <= 32 || invisibleFormat)
         continue;
      activeExpert += StringSubstr(activeExpertRaw, expertChar, 1);
   }
   return activeExpert;
}

bool MBP_ChartHasOwnExpertAttached(const long chartId)
{
   string activeExpert = MBP_GetCleanChartExpertName(chartId);
   if(activeExpert == "")
      return false;

   string ownName = MQLInfoString(MQL_PROGRAM_NAME);
   return (StringCompare(activeExpert, ownName, false) == 0 ||
           StringCompare(activeExpert, "SynaptixPrime", false) == 0 ||
           StringCompare(activeExpert, "MultiBotPro", false) == 0);
}

long MBP_FindOpenExternalCustomChart(const string symbol,
                                    const long excludedChartId,
                                    bool &outHasBusyChart,
                                    bool &outHasOwnEA,
                                    const string coordinatorKey = "",
                                    const string assignmentSignature = "")
{
   outHasBusyChart = false;
   outHasOwnEA = false;
   if(symbol == "" || !(bool)SymbolInfoInteger(symbol, SYMBOL_CUSTOM))
      return 0;

   string sourceSymbol = GetBaseSymbol(symbol);
   if(sourceSymbol == "" || StringCompare(sourceSymbol, symbol, false) == 0)
      return 0;

   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      if(chartId != excludedChartId && StringCompare(ChartSymbol(chartId), symbol, false) == 0)
      {
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string assignedSignature = "";
         datetime assignedAt = 0;
         bool hasAssignment = MBP_ReadWorkerAssignment(chartId,
                                                       assignedSymbol,
                                                       assignedSymbolsCsv,
                                                       assignedChartSymbol,
                                                       assignedCoordinatorKey,
                                                       assignedCoordinatorChartId,
                                                       assignedSignature,
                                                       assignedAt);
         string activeExpert = MBP_GetCleanChartExpertName(chartId);
         bool chartHasAttachedEA = (activeExpert != "");

         bool launchGrace = false;
         datetime nowServer = MBP_RuntimeServerNow();
         if(hasAssignment && StringCompare(assignedChartSymbol, symbol, false) == 0 &&
            MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, coordinatorKey) &&
            assignedCoordinatorChartId == ChartID() && assignedAt > 0 &&
            nowServer >= assignedAt && (nowServer - assignedAt) <= 20)
            launchGrace = true;

         if(chartHasAttachedEA)
         {
            string ownName = MQLInfoString(MQL_PROGRAM_NAME);
            bool isOwnExpert = (StringCompare(activeExpert, ownName, false) == 0 ||
                                StringCompare(activeExpert, "SynaptixPrime", false) == 0 ||
                                StringCompare(activeExpert, "MultiBotPro", false) == 0);
            if(isOwnExpert)
            {
               if(!launchGrace)
               {
                  outHasOwnEA = true;
                  return chartId;
               }
               outHasBusyChart = true;
            }
            else
            {
               outHasBusyChart = true;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
                  Print("[Coordinator] External custom chart ", symbol, " chart=", chartId,
                        " has attached EA '", activeExpert, "'.");
            }
            chartId = ChartNext(chartId);
            continue;
         }

         if(!launchGrace)
            return chartId;

         outHasBusyChart = true;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
            Print("[Coordinator] External custom chart ", symbol, " chart=", chartId,
                  " is within the current coordinator's template-apply grace period.");
      }
      chartId = ChartNext(chartId);
   }
   return 0;
}

long MBP_FindReusableChartBySymbol(const string symbol, const long excludedChartId = 0)
{
   // SAFETY: Only reuse charts that already carry a worker launch marker — i.e. charts
   // we previously spawned and lost track of. Reusing arbitrary charts with a matching
   // symbol could hijack the user's analysis charts (overwrite their template and turn
   // them into workers).
   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      if(chartId != excludedChartId && StringCompare(ChartSymbol(chartId), symbol, false) == 0)
      {
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string assignedSignature = "";
         datetime assignedAt = 0;
         bool hasAssignment = MBP_ReadWorkerAssignment(chartId,
                                                       assignedSymbol,
                                                       assignedSymbolsCsv,
                                                       assignedChartSymbol,
                                                       assignedCoordinatorKey,
                                                       assignedCoordinatorChartId,
                                                       assignedSignature,
                                                       assignedAt);
         // Only reuse if the chart carries our launch marker (i.e. we created it).
         // User-opened charts with a matching symbol but no marker are skipped.
         bool botGeneratedCustomChart =
            (bool)SymbolInfoInteger(symbol, SYMBOL_CUSTOM) &&
            StringFind(SymbolInfoString(symbol, SYMBOL_PATH), "SynaptixPrime") >= 0 &&
            ChartGetString(chartId, CHART_EXPERT_NAME) == "";
         if(!hasAssignment && (MBP_HasWorkerLaunchMarker(chartId) || botGeneratedCustomChart))
            return chartId;
      }
      chartId = ChartNext(chartId);
   }

   return 0;
}

long MBP_FindProtectedWorkerChartBySymbol(const string chartSymbol,
                                          const string workerSymbol,
                                          const string coordinatorKey,
                                          const string assignmentSignature,
                                          const long excludedChartId = 0)
{
   if(chartSymbol == "")
      return 0;

   string targetBase = GetBaseSymbol(workerSymbol);
   if(targetBase == "")
      targetBase = workerSymbol;
   if(targetBase == "")
      targetBase = GetBaseSymbol(chartSymbol);
   if(targetBase == "")
      targetBase = chartSymbol;

   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      if(chartId != excludedChartId &&
         StringCompare(ChartSymbol(chartId), chartSymbol, false) == 0)
      {
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string chartAssignedSignature = "";
         datetime assignedAt = 0;
         bool hasAssignment = MBP_ReadWorkerAssignment(chartId,
                                                       assignedSymbol,
                                                       assignedSymbolsCsv,
                                                       assignedChartSymbol,
                                                       assignedCoordinatorKey,
                                                       assignedCoordinatorChartId,
                                                       chartAssignedSignature,
                                                       assignedAt);

         if(hasAssignment &&
            MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, coordinatorKey))
         {
            bool signatureMatches = (assignmentSignature != "" &&
                                     chartAssignedSignature != "" &&
                                     StringCompare(chartAssignedSignature, assignmentSignature, false) == 0);
            string assignedBase = GetBaseSymbol(assignedSymbol);
            if(assignedBase == "")
               assignedBase = assignedSymbol;
            bool symbolMatches = (targetBase != "" &&
                                  StringCompare(assignedBase, targetBase, false) == 0);
            bool chartSymbolMatches = (assignedChartSymbol == "" ||
                                       StringCompare(assignedChartSymbol, chartSymbol, false) == 0);

            if(chartSymbolMatches && (signatureMatches || symbolMatches) &&
               MBP_IsWorkerAssignmentInLaunchGrace(assignedAt, 0))
               return chartId;
         }

         datetime heartbeat = 0;
         long heartbeatChartId = 0;
         string heartbeatSymbolsCsv = "";
         string heartbeatSignature = "";
         string heartbeatState = "";
         if(MBP_ReadWorkerHeartbeat(targetBase,
                                    coordinatorKey,
                                    heartbeat,
                                    heartbeatChartId,
                                    heartbeatSymbolsCsv,
                                    heartbeatSignature,
                                    heartbeatState) &&
            heartbeatChartId == chartId &&
            MBP_WorkerHeartbeatSignatureMatches(heartbeatSignature, assignmentSignature) &&
            MBP_IsWorkerHeartbeatFreshForState(heartbeat, heartbeatState) &&
            MBP_ChartHasOwnExpertAttached(chartId))
         {
            return chartId;
         }

         if(!hasAssignment && MBP_HasWorkerLaunchMarker(chartId))
            return chartId;
      }

      chartId = ChartNext(chartId);
   }

   return 0;
}

long MBP_FindAssignedWorkerChart(const string symbol,
                                 const string coordinatorKey,
                                 const string assignmentSignature,
                                 const long excludedChartId = 0)
{
   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "")
      targetBase = symbol;

   datetime heartbeat = 0;
   long heartbeatChartId = 0;
   string heartbeatSymbolsCsv = "";
   string heartbeatSignature = "";
   string heartbeatState = "";
   if(MBP_ReadWorkerHeartbeat(symbol,
                              coordinatorKey,
                              heartbeat,
                              heartbeatChartId,
                              heartbeatSymbolsCsv,
                              heartbeatSignature,
                              heartbeatState))
   {
      bool heartbeatSignatureOk = MBP_WorkerHeartbeatSignatureMatches(heartbeatSignature,
                                                                      assignmentSignature);
      bool heartbeatFresh = MBP_IsWorkerHeartbeatFreshForState(heartbeat, heartbeatState);
      bool chartHasOwnEA = (heartbeatChartId > 0 && heartbeatChartId != excludedChartId)
                           ? MBP_ChartHasOwnExpertAttached(heartbeatChartId)
                           : false;
      bool inOwnLaunchGrace = false;
      if(heartbeatChartId > 0 && heartbeatChartId != excludedChartId && !chartHasOwnEA)
      {
         string hbSym = "", hbCsv = "", hbChartSym = "", hbCoordKey = "", hbSig = "";
         long hbCoordChartId = 0;
         datetime hbAssignedAt = 0;
         if(MBP_ReadWorkerAssignment(heartbeatChartId, hbSym, hbCsv, hbChartSym,
                                     hbCoordKey, hbCoordChartId, hbSig, hbAssignedAt) &&
            hbCoordChartId == ChartID() &&
            MBP_IsWorkerAssignmentInLaunchGrace(hbAssignedAt, 0))
         {
            inOwnLaunchGrace = true;
         }
         else if(heartbeatFresh)
         {
            string staleHbFile = MBP_WorkerHeartbeatFile(symbol, coordinatorKey);
            if(FileIsExist(staleHbFile, FILE_COMMON) &&
               MBP_IsHeartbeatOwnedByChart(symbol, coordinatorKey, assignmentSignature, heartbeatChartId))
               FileDelete(staleHbFile, FILE_COMMON);
            if(InpV3_EnableSQLiteBridge && V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath))
               V3_DeleteWorkerStatus(InpV3_SQLitePath, coordinatorKey, targetBase, heartbeatChartId);
            heartbeatFresh = false;
         }
      }

      if(heartbeatChartId > 0 &&
         heartbeatChartId != excludedChartId &&
         heartbeatSignatureOk &&
         heartbeatFresh &&
         (chartHasOwnEA || inOwnLaunchGrace) &&
         MBP_IsAssignedWorkerChart(heartbeatChartId, symbol, coordinatorKey, assignmentSignature))
      {
         return heartbeatChartId;
      }

      // During template apply/reload, the heartbeat can be newer than the
      // assignment file. A fresh heartbeat from a live worker chart is a valid
      // ownership signal; the coordinator will restamp the assignment below.
      if(heartbeatChartId > 0 &&
         heartbeatChartId != excludedChartId &&
         heartbeatSignatureOk &&
         heartbeatFresh &&
         (chartHasOwnEA || inOwnLaunchGrace) &&
         MBP_IsChartAlive(heartbeatChartId))
      {
         string heartbeatChartSymbol = ChartSymbol(heartbeatChartId);
         string expectedChartSymbol = MBP_IsSyntheticDataMode(MBP_EffectiveDataMode())
                                      ? ResolveSyntheticChartSymbolName(targetBase, MBP_EffectiveDataMode())
                                      : targetBase;
         if(expectedChartSymbol == "" ||
            StringCompare(heartbeatChartSymbol, expectedChartSymbol, false) == 0)
         {
            return heartbeatChartId;
         }
      }
   }

   long bestChartId = 0;
   int bestRank = -1;
   datetime bestAssignedAt = 0;

   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      if(chartId != excludedChartId)
      {
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string chartAssignedSignature = "";
         datetime assignedAt = 0;
         if(MBP_ReadWorkerAssignment(chartId,
                                     assignedSymbol,
                                     assignedSymbolsCsv,
                                     assignedChartSymbol,
                                     assignedCoordinatorKey,
                                     assignedCoordinatorChartId,
                                     chartAssignedSignature,
                                     assignedAt))
         {
            string assignedBase = GetBaseSymbol(assignedSymbol);
            if(assignedBase == "")
               assignedBase = assignedSymbol;

            bool coordinatorMatches = MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, coordinatorKey);
            int rank = -1;
            if(coordinatorMatches && assignmentSignature != "" &&
               chartAssignedSignature != "" &&
               StringCompare(chartAssignedSignature, assignmentSignature, false) == 0)
            {
               rank = 2;
            }
            else if(coordinatorMatches &&
                    targetBase != "" &&
                    StringCompare(assignedBase, targetBase, false) == 0)
            {
               rank = 1;
            }

             if(rank >= 0)
             {
                bool betterCandidate = (rank > bestRank);
                if(rank == bestRank)
                {
                   if(bestChartId <= 0)
                      betterCandidate = true;
                   else if(assignedAt > 0 && (bestAssignedAt <= 0 || assignedAt < bestAssignedAt))
                      betterCandidate = true;
                }

                if(betterCandidate)
                {
                   bestRank = rank;
                   bestAssignedAt = assignedAt;
                   bestChartId = chartId;
                }
            }
         }
      }

      chartId = ChartNext(chartId);
   }

   return bestChartId;
}

int MBP_CloseDuplicateAssignedWorkerCharts(const string symbol,
                                           const string coordinatorKey,
                                           const string assignmentSignature,
                                           const long keepChartId,
                                           const long excludedChartId = 0)
{
   if(keepChartId <= 0 || assignmentSignature == "")
      return 0;

   int closed = 0;
   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      if(IsStopped() || G_IS_DEINIT)
         return closed;
      long nextChartId = ChartNext(chartId);
      if(chartId != keepChartId && chartId != excludedChartId)
      {
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string chartAssignedSignature = "";
         datetime assignedAt = 0;
         if(MBP_ReadWorkerAssignment(chartId,
                                     assignedSymbol,
                                     assignedSymbolsCsv,
                                     assignedChartSymbol,
                                     assignedCoordinatorKey,
                                     assignedCoordinatorChartId,
                                     chartAssignedSignature,
                                     assignedAt))
         {
            bool coordinatorMatches = MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, coordinatorKey);
            bool sameAssignment = (chartAssignedSignature != "" &&
                                   assignmentSignature != "" &&
                                   StringCompare(chartAssignedSignature, assignmentSignature, false) == 0);
            if(coordinatorMatches && sameAssignment)
            {
               datetime heartbeat = 0;
               long heartbeatChartId = 0;
               string heartbeatSymbolsCsv = "";
               string heartbeatSignature = "";
               string heartbeatState = "";
               if(MBP_ReadWorkerHeartbeat(symbol,
                                          coordinatorKey,
                                          heartbeat,
                                          heartbeatChartId,
                                          heartbeatSymbolsCsv,
                                          heartbeatSignature,
                                          heartbeatState) &&
                  heartbeatChartId == chartId &&
                  MBP_IsWorkerHeartbeatFreshForState(heartbeat, heartbeatState))
               {
                  chartId = nextChartId;
                  continue;
               }

               if(MBP_IsHeartbeatOwnedByChart(symbol, coordinatorKey, assignmentSignature, chartId) &&
                  !MBP_IsHeartbeatOwnedByChart(symbol, coordinatorKey, assignmentSignature, keepChartId))
               {
                  string heartbeatFile = MBP_WorkerHeartbeatFile(symbol, coordinatorKey);
                  if(FileIsExist(heartbeatFile, FILE_COMMON))
                     FileDelete(heartbeatFile, FILE_COMMON);
               }

               ResetLastError();
               if(ChartClose(chartId))
               {
                  string assignmentFile = MBP_WorkerAssignmentFile(chartId);
                  if(FileIsExist(assignmentFile, FILE_COMMON))
                     FileDelete(assignmentFile, FILE_COMMON);
                  closed++;
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Closed duplicate worker chart for ", symbol,
                        " on chart ", chartId, "; keeping chart ", keepChartId, ".");
               }
               else
               {
                  int closeError = _LastError;
                  if(closeError == 4102)
                  {
                     string assignmentFile = MBP_WorkerAssignmentFile(chartId);
                     if(FileIsExist(assignmentFile, FILE_COMMON))
                        FileDelete(assignmentFile, FILE_COMMON);
                     closed++;
                     if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Cleared stale duplicate worker assignment for ", symbol,
                           " on missing chart ", chartId, ".");
                  }
                  else
                  {
                     if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Duplicate worker chart close failed for ", symbol,
                           " on chart ", chartId, " Error=", closeError);
                  }
               }
            }
         }
      }

      chartId = nextChartId;
   }

   return closed;
}

int MBP_CloseDuplicateWorkerChartsForChartSymbol(const string chartSymbol,
                                                 const string coordinatorKey,
                                                 const long keepChartId,
                                                 const long excludedChartId = 0)
{
   if(chartSymbol == "" || keepChartId <= 0)
      return 0;

   int closed = 0;
   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      if(IsStopped() || G_IS_DEINIT)
         return closed;
      long nextChartId = ChartNext(chartId);
      if(chartId != keepChartId && chartId != excludedChartId &&
         StringCompare(ChartSymbol(chartId), chartSymbol, false) == 0)
      {
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string chartAssignedSignature = "";
         datetime assignedAt = 0;
         bool hasAssignment = MBP_ReadWorkerAssignment(chartId,
                                                       assignedSymbol,
                                                       assignedSymbolsCsv,
                                                       assignedChartSymbol,
                                                       assignedCoordinatorKey,
                                                       assignedCoordinatorChartId,
                                                       chartAssignedSignature,
                                                       assignedAt);
         bool ours = false;
         if(hasAssignment)
         {
            ours = MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, coordinatorKey);
            if(assignedChartSymbol != "" && StringCompare(assignedChartSymbol, chartSymbol, false) != 0)
               ours = false;
         }
         else
         {
            bool botGeneratedCustomChart =
               (bool)SymbolInfoInteger(chartSymbol, SYMBOL_CUSTOM) &&
               StringFind(SymbolInfoString(chartSymbol, SYMBOL_PATH), "SynaptixPrime") >= 0;
            ours = MBP_HasWorkerLaunchMarker(chartId) || botGeneratedCustomChart;
         }

         if(ours)
         {
             if(MBP_ReadWorkerRestoreTemplate(chartId) != "")
             {
                // This chart belongs to another chart generator. Restore its
                // pre-worker template instead of closing the user's chart.
                MBP_RestoreAdoptedExternalChart(chartId);
                chartId = nextChartId;
                continue;
             }

            string heartbeatSymbol = assignedSymbol;
            if(heartbeatSymbol == "")
               heartbeatSymbol = GetBaseSymbol(chartSymbol);
            if(heartbeatSymbol == "")
               heartbeatSymbol = chartSymbol;

            datetime heartbeat = 0;
            long heartbeatChartId = 0;
            string heartbeatSymbolsCsv = "";
            string heartbeatSignature = "";
            string heartbeatState = "";
            if(MBP_ReadWorkerHeartbeat(heartbeatSymbol,
                                       coordinatorKey,
                                       heartbeat,
                                       heartbeatChartId,
                                       heartbeatSymbolsCsv,
                                       heartbeatSignature,
                                       heartbeatState) &&
               heartbeatChartId == chartId &&
               MBP_IsWorkerHeartbeatFreshForState(heartbeat, heartbeatState))
            {
               chartId = nextChartId;
               continue;
            }

            ResetLastError();
            if(ChartClose(chartId))
            {
               string assignmentFile = MBP_WorkerAssignmentFile(chartId);
               if(FileIsExist(assignmentFile, FILE_COMMON))
                  FileDelete(assignmentFile, FILE_COMMON);
               MBP_ClearWorkerLaunchMarker(chartId);
               closed++;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Closed duplicate worker chart for ", chartSymbol,
                     " on chart ", chartId, "; keeping chart ", keepChartId, ".");
            }
            else if(_LastError == 4102)
            {
               string assignmentFile = MBP_WorkerAssignmentFile(chartId);
               if(FileIsExist(assignmentFile, FILE_COMMON))
                  FileDelete(assignmentFile, FILE_COMMON);
               MBP_ClearWorkerLaunchMarker(chartId);
               closed++;
            }
            else
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Duplicate worker chart close failed for ", chartSymbol,
                     " on chart ", chartId, " Error=", _LastError);
            }
         }
      }

      chartId = nextChartId;
   }

   return closed;
}

bool MBP_IsAssignedWorkerChart(const long chartId,
                               const string symbol,
                               const string coordinatorKey,
                               const string assignmentSignature)
{
   if(!MBP_IsChartAlive(chartId))
      return false;

   string assignedSymbol = "";
   string assignedSymbolsCsv = "";
   string assignedChartSymbol = "";
   string assignedCoordinatorKey = "";
   long assignedCoordinatorChartId = 0;
   string chartAssignedSignature = "";
   datetime assignedAt = 0;
   if(!MBP_ReadWorkerAssignment(chartId,
                                assignedSymbol,
                                assignedSymbolsCsv,
                                assignedChartSymbol,
                                assignedCoordinatorKey,
                                assignedCoordinatorChartId,
                                chartAssignedSignature,
                                assignedAt))
   {
      return false;
   }

   bool coordinatorMatches = MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, coordinatorKey);
   if(!coordinatorMatches)
      return false;

   if(assignmentSignature != "" &&
      chartAssignedSignature != "" &&
      StringCompare(chartAssignedSignature, assignmentSignature, false) == 0)
      return true;

   string assignedBase = GetBaseSymbol(assignedSymbol);
   if(assignedBase == "")
      assignedBase = assignedSymbol;

   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "")
      targetBase = symbol;

   return (targetBase != "" && StringCompare(assignedBase, targetBase, false) == 0);
}

int MBP_GetParallelWorkerCap()
{
   return MathMax(1, InpParallelMaxWorkerCharts);
}

int MBP_ParseSymbolCsv(const string csv, string &outSymbols[])
{
   ArrayResize(outSymbols, 0);

   if(csv == "")
      return 0;

   string parts[];
   int count = StringSplit(csv, ',', parts);
   for(int i = 0; i < count; i++)
   {
      string symbol = TrimString(parts[i]);
      if(symbol == "")
         continue;

      bool duplicate = false;
      for(int j = 0; j < ArraySize(outSymbols); j++)
      {
         if(StringCompare(outSymbols[j], symbol, false) == 0)
         {
            duplicate = true;
            break;
         }
      }
      if(duplicate)
         continue;

      int next = ArraySize(outSymbols);
      ArrayResize(outSymbols, next + 1);
      outSymbols[next] = symbol;
   }

   return ArraySize(outSymbols);
}

string MBP_JoinSymbolSlice(string &symbols[], const int startIndex, const int endIndex)
{
   string csv = "";
   int total = ArraySize(symbols);
   if(total <= 0)
      return csv;

   int safeStart = MathMax(0, startIndex);
   int safeEnd = MathMin(total - 1, endIndex);
   for(int i = safeStart; i <= safeEnd; i++)
   {
      string symbol = TrimString(symbols[i]);
      if(symbol == "")
         continue;

      if(csv != "")
         csv += ",";
      csv += symbol;
   }

   return csv;
}

string MBP_GetAssignedWorkerHeartbeatSymbol()
{
   string workerSymbol = G_RuntimeAssignedWorkerSymbol;
   if(workerSymbol == "" && ArraySize(G_RuntimeAssignedSymbols) > 0)
      workerSymbol = G_RuntimeAssignedSymbols[0];
   if(workerSymbol == "")
      workerSymbol = GetBaseSymbol(G_RuntimeAssignedChartSymbol);
   if(workerSymbol == "")
      workerSymbol = GetBaseSymbol(_Symbol);
   if(workerSymbol == "")
      workerSymbol = _Symbol;

   return workerSymbol;
}

string MBP_GetAssignedWorkerSymbolsCsv()
{
   if(G_RuntimeAssignedSymbolsCsv != "")
      return G_RuntimeAssignedSymbolsCsv;

   string workerSymbol = MBP_GetAssignedWorkerHeartbeatSymbol();
   return workerSymbol;
}

bool MBP_RuntimeWorkerOwnsSymbol(const string symbol)
{
   string target = GetBaseSymbol(symbol);
   if(target == "")
      target = symbol;
   if(target == "")
      return false;

   if(ArraySize(G_RuntimeAssignedSymbols) > 0)
   {
      for(int i = 0; i < ArraySize(G_RuntimeAssignedSymbols); i++)
      {
         string owned = GetBaseSymbol(G_RuntimeAssignedSymbols[i]);
         if(owned == "")
            owned = G_RuntimeAssignedSymbols[i];
         if(StringCompare(owned, target, false) == 0)
            return true;
      }
      return false;
   }

   string workerSymbol = MBP_GetAssignedWorkerHeartbeatSymbol();
   return (StringCompare(workerSymbol, target, false) == 0);
}

void MBP_HashFeed(ulong &h, const string token)
{
   const ulong prime = 1099511628211;
   const int len = StringLen(token);
   for(int i = 0; i < len; i++)
   {
      h ^= (ulong)StringGetCharacter(token, i);
      h *= prime;
   }
   h ^= (ulong)0x1F;
   h *= prime;
}

string MBP_BuildTradingConfigFingerprint()
{
   ulong h = 14695981039346656037;

   // Group 01: License & Core Mode
   MBP_HashFeed(h, IntegerToString((int)BotSystemMode));
   MBP_HashFeed(h, IntegerToString((int)OperationMode));
   MBP_HashFeed(h, IntegerToString((int)RiskMode));
   MBP_HashFeed(h, IntegerToString((int)ReverseStrategy));
   MBP_HashFeed(h, IntegerToString(MagicNumber));
   MBP_HashFeed(h, TradeComment);
   MBP_HashFeed(h, IntegerToString(Slippage));

   // Group 02: Markets, Timeframes & Multi-Basket
   MBP_HashFeed(h, IntegerToString((int)InpCustomChartUseBaseMTF));
   MBP_HashFeed(h, IntegerToString((int)UseM1));
   MBP_HashFeed(h, IntegerToString((int)UseM3));
   MBP_HashFeed(h, IntegerToString((int)UseM15));
   MBP_HashFeed(h, IntegerToString((int)UseH1));
   MBP_HashFeed(h, IntegerToString((int)UseH4));
   MBP_HashFeed(h, IntegerToString((int)UseD1));
   MBP_HashFeed(h, IntegerToString((int)UseW1));
   MBP_HashFeed(h, IntegerToString((int)InpProcessSignalsPerBar));
   MBP_HashFeed(h, IntegerToString((int)InpEnableMultiBaskets));
   MBP_HashFeed(h, IntegerToString(InpMaxBasketsPerSymbol));
   MBP_HashFeed(h, DoubleToString(InpMinBasketDistanceATR, 4));
   MBP_HashFeed(h, IntegerToString((int)InpAllowOppositeDirectionBaskets));

   // Group 03: Entry Strategies & Filters
   MBP_HashFeed(h, IntegerToString((int)MA1_Source));
   MBP_HashFeed(h, IntegerToString(MA1_Period));
   MBP_HashFeed(h, IntegerToString((int)MA1_Method));
   MBP_HashFeed(h, IntegerToString((int)MA2_Source));
   MBP_HashFeed(h, IntegerToString(MA2_Period));
   MBP_HashFeed(h, IntegerToString((int)MA2_Method));
   MBP_HashFeed(h, IntegerToString((int)MA3_Source));
   MBP_HashFeed(h, IntegerToString(MA3_Period));
   MBP_HashFeed(h, IntegerToString((int)MA3_Method));
   MBP_HashFeed(h, IntegerToString((int)MA4_Source));
   MBP_HashFeed(h, IntegerToString(MA4_Period));
   MBP_HashFeed(h, IntegerToString((int)MA4_Method));
   MBP_HashFeed(h, IntegerToString((int)MA5_Source));
   MBP_HashFeed(h, IntegerToString(MA5_Period));
   MBP_HashFeed(h, IntegerToString((int)MA5_Method));
   MBP_HashFeed(h, IntegerToString((int)UseVWAP));
   MBP_HashFeed(h, IntegerToString((int)RequireVWAPConfirmation));
   MBP_HashFeed(h, IntegerToString((int)UseVWAP1));
   MBP_HashFeed(h, IntegerToString((int)VWAP1_PriceSource));
   MBP_HashFeed(h, IntegerToString(VWAP1_ResetHour));
   MBP_HashFeed(h, IntegerToString(VWAP1_ResetMinute));
   MBP_HashFeed(h, IntegerToString((int)UseVWAP2));
   MBP_HashFeed(h, IntegerToString((int)VH_Source));
   MBP_HashFeed(h, IntegerToString((int)VL_Source));
   MBP_HashFeed(h, IntegerToString((int)UseVWAP3));
   MBP_HashFeed(h, IntegerToString((int)VWAP3_PriceSource));
   MBP_HashFeed(h, IntegerToString(VWAP3_StartHour));
   MBP_HashFeed(h, IntegerToString(VWAP3_StartMinute));
   MBP_HashFeed(h, IntegerToString((int)UseORReversal));
   MBP_HashFeed(h, IntegerToString((int)OR_EntryTF));
   MBP_HashFeed(h, IntegerToString(OR_StartHour));
   MBP_HashFeed(h, IntegerToString(OR_StartMinute));
   MBP_HashFeed(h, IntegerToString(OR_WindowMinutes));
   MBP_HashFeed(h, DoubleToString(OR_ATR_Threshold, 4));
   MBP_HashFeed(h, IntegerToString((int)UseADX));
   MBP_HashFeed(h, IntegerToString(ADX_Period));
   MBP_HashFeed(h, DoubleToString(ADX_MinLevel, 4));
   MBP_HashFeed(h, IntegerToString((int)ADX_TradeAbove));
   MBP_HashFeed(h, IntegerToString((int)UseCurrencyStrength));
   MBP_HashFeed(h, DoubleToString(CurrencyStrengthDelta, 4));
   MBP_HashFeed(h, IntegerToString((int)UseBoxTrendFilter));
   MBP_HashFeed(h, IntegerToString(BoxTrend_TFs_Count));
   MBP_HashFeed(h, IntegerToString((int)BoxTrend_ReqBreakout));

   // Group 04: Position Sizing & Safety
   MBP_HashFeed(h, IntegerToString((int)RiskType));
   MBP_HashFeed(h, DoubleToString(RiskPercent, 4));
   MBP_HashFeed(h, DoubleToString(RiskMoney, 4));
   MBP_HashFeed(h, DoubleToString(FixedLot, 6));
   MBP_HashFeed(h, IntegerToString((int)UseDynamicStake));
   MBP_HashFeed(h, DoubleToString(EquityThreshold, 4));
   MBP_HashFeed(h, DoubleToString(StakeMultiplier, 4));
   MBP_HashFeed(h, DoubleToString(MaxStakeMultiplier, 4));
   MBP_HashFeed(h, DoubleToString(lotCap, 4));
   MBP_HashFeed(h, DoubleToString(MaxLotSizePerTrade, 6));
   MBP_HashFeed(h, IntegerToString(MaxSplitTrades));
   MBP_HashFeed(h, DoubleToString(MaxSpreadATR, 4));

   // Group 05: SL, TP & Trailing
   MBP_HashFeed(h, IntegerToString((int)ATR_Timeframe));
   MBP_HashFeed(h, IntegerToString(ATR_Period));
   MBP_HashFeed(h, IntegerToString((int)StopLossType));
   MBP_HashFeed(h, DoubleToString(ATR_Multiplier, 4));
   MBP_HashFeed(h, IntegerToString(Box_Lookback));
   MBP_HashFeed(h, IntegerToString(Box_SL_Levels));
   MBP_HashFeed(h, IntegerToString((int)BoxBreakoutMethod));
   MBP_HashFeed(h, IntegerToString(MA_SL_Period));
   MBP_HashFeed(h, IntegerToString((int)MA_SL_Method));
   MBP_HashFeed(h, IntegerToString((int)MA_SL_Source));
   MBP_HashFeed(h, IntegerToString((int)TakeProfitType));
   MBP_HashFeed(h, DoubleToString(TP_ATR_Multiplier, 4));
   MBP_HashFeed(h, DoubleToString(TP_Ratio, 4));
   MBP_HashFeed(h, DoubleToString(FixedTP, 4));
   MBP_HashFeed(h, IntegerToString((int)UseTrailing));
   MBP_HashFeed(h, IntegerToString((int)TrailType));
   MBP_HashFeed(h, IntegerToString((int)LockTrail));
   MBP_HashFeed(h, DoubleToString(TrailATR_Multiplier, 4));
   MBP_HashFeed(h, DoubleToString(TrailATR_Update, 4));
   MBP_HashFeed(h, DoubleToString(TrailPoints, 4));
   MBP_HashFeed(h, DoubleToString(TrailPointsStep, 4));

   // Group 06: Stacking (Pyramiding)
   MBP_HashFeed(h, IntegerToString((int)StackMode));
   MBP_HashFeed(h, IntegerToString(StackStart));
   MBP_HashFeed(h, IntegerToString((int)UseStackMinSpacing));
   MBP_HashFeed(h, DoubleToString(StackMinSpacingATR, 4));
   MBP_HashFeed(h, DoubleToString(StackInitial, 4));
   MBP_HashFeed(h, DoubleToString(StackBoost, 4));
   MBP_HashFeed(h, DoubleToString(MinStackMultiplier, 4));
   MBP_HashFeed(h, DoubleToString(MaxStackMultiplier, 4));
   MBP_HashFeed(h, IntegerToString((int)UseProgressiveStackTrail));
   MBP_HashFeed(h, IntegerToString(StackTrailTightenStartLevel));

   // Group 07: Grid Recovery
   MBP_HashFeed(h, IntegerToString((int)GridStrategy));
   MBP_HashFeed(h, IntegerToString((int)GridCloseOnTP));
   MBP_HashFeed(h, IntegerToString((int)GridTargetType));
   MBP_HashFeed(h, DoubleToString(GridTP_Amount, 4));
   MBP_HashFeed(h, DoubleToString(GridTargetATR, 4));
   MBP_HashFeed(h, IntegerToString((int)UseDynamicProfitScaling));
   MBP_HashFeed(h, DoubleToString(GridImpulseATR, 4));
   MBP_HashFeed(h, IntegerToString((int)GridTransitionType));
   MBP_HashFeed(h, DoubleToString(GridTransitionDist, 4));
   MBP_HashFeed(h, IntegerToString((int)UseGridLotPerEquity));
   MBP_HashFeed(h, DoubleToString(GridLot_Per_Equity_Size, 6));
   MBP_HashFeed(h, DoubleToString(GridLot_Per_Equity_Step, 4));
   MBP_HashFeed(h, IntegerToString((int)GridRiskType));
   MBP_HashFeed(h, DoubleToString(GridRiskMoney, 4));
   MBP_HashFeed(h, DoubleToString(GridRiskPercent, 4));
   MBP_HashFeed(h, DoubleToString(GridFixedLot, 6));
   MBP_HashFeed(h, IntegerToString((int)GridDistanceType));
   MBP_HashFeed(h, DoubleToString(GridDistance, 4));
   MBP_HashFeed(h, DoubleToString(GridMultiplier, 4));
   MBP_HashFeed(h, IntegerToString(GridDistanceStartLevel));
   MBP_HashFeed(h, DoubleToString(MinGridDistance, 4));
   MBP_HashFeed(h, IntegerToString(MaxGridDistanceATRPeriod));
   MBP_HashFeed(h, DoubleToString(MaxGridDistanceDailyATR, 4));
   MBP_HashFeed(h, IntegerToString((int)GridAggressiveDistType));
   MBP_HashFeed(h, DoubleToString(GridAggressiveRecovDist, 4));
   MBP_HashFeed(h, DoubleToString(GridAggressiveRecovMult, 4));
   MBP_HashFeed(h, DoubleToString(GridStakeMultiplier, 4));
   MBP_HashFeed(h, IntegerToString(GridStakeStartLevel));
   MBP_HashFeed(h, DoubleToString(GridMaxStake, 6));

   // Group 08: Zone Recovery
   MBP_HashFeed(h, IntegerToString((int)ZoneGapType));
   MBP_HashFeed(h, DoubleToString(ZoneGapATR, 4));
   MBP_HashFeed(h, DoubleToString(ZoneGapPoints, 4));
   MBP_HashFeed(h, DoubleToString(ZoneTargetMult, 4));
   MBP_HashFeed(h, IntegerToString((int)ZoneCloseOnTP));
   MBP_HashFeed(h, IntegerToString((int)ZoneTargetType));
   MBP_HashFeed(h, DoubleToString(ZoneTP_Amount, 4));
   MBP_HashFeed(h, DoubleToString(ZoneTargetATR, 4));
   MBP_HashFeed(h, DoubleToString(ZoneImpulseATR, 4));
   MBP_HashFeed(h, DoubleToString(ZoneTransitionDist, 4));

   // Group 09: Pruning & Debt Recovery
   MBP_HashFeed(h, IntegerToString((int)UseGridPruning));
   MBP_HashFeed(h, IntegerToString((int)PruningStyle));
   MBP_HashFeed(h, IntegerToString(PruningLevel));
   MBP_HashFeed(h, IntegerToString((int)UsePruningRecovery));
   MBP_HashFeed(h, DoubleToString(PruningRecovPercent, 4));

   // Group 10: Sessions & News Filter
   MBP_HashFeed(h, IntegerToString(InpServerGMTOffset));
   MBP_HashFeed(h, IntegerToString(InpNYManualShift));
   MBP_HashFeed(h, IntegerToString((int)UseTimeFilter));
   MBP_HashFeed(h, IntegerToString((int)CloseTradesOnSessionExit));
   MBP_HashFeed(h, IntegerToString((int)UseSession1));
   MBP_HashFeed(h, IntegerToString(Session1_StartHour));
   MBP_HashFeed(h, IntegerToString(Session1_StartMinute));
   MBP_HashFeed(h, IntegerToString(Session1_EndHour));
   MBP_HashFeed(h, IntegerToString(Session1_EndMinute));
   MBP_HashFeed(h, IntegerToString((int)UseSession2));
   MBP_HashFeed(h, IntegerToString(Session2_StartHour));
   MBP_HashFeed(h, IntegerToString(Session2_StartMinute));
   MBP_HashFeed(h, IntegerToString(Session2_EndHour));
   MBP_HashFeed(h, IntegerToString(Session2_EndMinute));
   MBP_HashFeed(h, IntegerToString((int)UseSession3));
   MBP_HashFeed(h, IntegerToString(Session3_StartHour));
   MBP_HashFeed(h, IntegerToString(Session3_StartMinute));
   MBP_HashFeed(h, IntegerToString(Session3_EndHour));
   MBP_HashFeed(h, IntegerToString(Session3_EndMinute));
   MBP_HashFeed(h, IntegerToString((int)TradeMonday));
   MBP_HashFeed(h, IntegerToString((int)TradeTuesday));
   MBP_HashFeed(h, IntegerToString((int)TradeWednesday));
   MBP_HashFeed(h, IntegerToString((int)TradeThursday));
   MBP_HashFeed(h, IntegerToString((int)TradeFriday));
   MBP_HashFeed(h, IntegerToString((int)TradeSaturday));
   MBP_HashFeed(h, IntegerToString((int)TradeSunday));
   MBP_HashFeed(h, IntegerToString((int)ClosePositionsAtBlockStart));
   MBP_HashFeed(h, IntegerToString((int)UseCloseBlock));
   MBP_HashFeed(h, IntegerToString((int)HideSLTPDuringCloseBlock));
   MBP_HashFeed(h, IntegerToString(CloseBlock_StartHour));
   MBP_HashFeed(h, IntegerToString(CloseBlock_StartMinute));
   MBP_HashFeed(h, IntegerToString(CloseBlock_EndHour));
   MBP_HashFeed(h, IntegerToString(CloseBlock_EndMinute));
   MBP_HashFeed(h, IntegerToString((int)UseFridayHardStop));
   MBP_HashFeed(h, IntegerToString(FridayStop_StartHour));
   MBP_HashFeed(h, IntegerToString(FridayStop_StartMinute));
   MBP_HashFeed(h, IntegerToString(FridayStop_EndHour));
   MBP_HashFeed(h, IntegerToString(FridayStop_EndMinute));
   MBP_HashFeed(h, IntegerToString((int)UseNewsFilter));
   MBP_HashFeed(h, IntegerToString((int)NewsIncludeHigh));
   MBP_HashFeed(h, IntegerToString((int)NewsIncludeMedium));
   MBP_HashFeed(h, IntegerToString((int)NewsIncludeLow));
   MBP_HashFeed(h, IntegerToString((int)NewsIncludeHolidays));
   MBP_HashFeed(h, IntegerToString((int)NewsFilterSymbolCurrency));
   MBP_HashFeed(h, IntegerToString(NewsMinutesBefore));
   MBP_HashFeed(h, IntegerToString(NewsMinutesAfter));
   MBP_HashFeed(h, IntegerToString((int)CloseOnNews));

   // Group 11: Trade Count & Streaks
   MBP_HashFeed(h, IntegerToString((int)FilterResetMode));
   MBP_HashFeed(h, IntegerToString(Filter_MaxOpenTrades));
   MBP_HashFeed(h, IntegerToString((int)Filter_GlobalTradeCount));
   MBP_HashFeed(h, IntegerToString((int)InpGridZoneRecycleSmallestAtMaxTrades));
   MBP_HashFeed(h, IntegerToString(Filter_MaxWins));
   MBP_HashFeed(h, IntegerToString(Filter_MaxLosses));
   MBP_HashFeed(h, IntegerToString(Filter_MaxWinStreak));
   MBP_HashFeed(h, IntegerToString(Filter_MaxLossStreak));
   MBP_HashFeed(h, DoubleToString(Filter_MaxPctLoss, 4));
   MBP_HashFeed(h, DoubleToString(Filter_MaxPctGain, 4));

   // Group 12: Bridge Execution
   MBP_HashFeed(h, InpV3_SQLitePath);
   MBP_HashFeed(h, IntegerToString(InpV3_HandshakeTimeoutMs));
   MBP_HashFeed(h, IntegerToString(InpV3_AsyncExecTimeoutSec));
   MBP_HashFeed(h, IntegerToString(InpV3_PauseCooldownMinutes));
   MBP_HashFeed(h, IntegerToString((int)InpEnableSmartHedge));

   // Group 14: Chart Engine
   MBP_HashFeed(h, IntegerToString(InpCustomTimeHistoryDays));
   MBP_HashFeed(h, InpCustomTimeSuffix);
   MBP_HashFeed(h, IntegerToString((int)InpRenkoV3Sizing));
   MBP_HashFeed(h, DoubleToString(InpRenkoV3Size, 6));
   MBP_HashFeed(h, IntegerToString((int)InpRenkoV3ATRTimeframe));
   MBP_HashFeed(h, IntegerToString(InpRenkoV3ATRPeriod));
   MBP_HashFeed(h, IntegerToString(InpRenkoV3HistoryDays));
   MBP_HashFeed(h, IntegerToString((long)InpRenkoV3FixedStart));
   MBP_HashFeed(h, IntegerToString((int)InpRenkoV3TickHistory));
   MBP_HashFeed(h, IntegerToString((int)InpRenkoV3ForceRebuild));
   MBP_HashFeed(h, IntegerToString((int)InpRenkoV3Wicks));
   MBP_HashFeed(h, IntegerToString((int)InpRenkoV3Preview));
   MBP_HashFeed(h, InpHeikenAshiSuffix);
   MBP_HashFeed(h, IntegerToString(InpHeikenAshiHistoryDays));

   // Groups 15-17: Worker Visuals, Logging, Engine & Speed
   MBP_HashFeed(h, IntegerToString((int)InpShowWorkerPanels));
   MBP_HashFeed(h, IntegerToString((int)InpRefreshVisualsPerBar));
   MBP_HashFeed(h, IntegerToString((int)ShowBoxLines));
   MBP_HashFeed(h, IntegerToString(BoxLines_History));
   MBP_HashFeed(h, IntegerToString((int)ShowNewsLines));
   MBP_HashFeed(h, IntegerToString((int)InpShowIndicatorOverlay));
   MBP_HashFeed(h, IntegerToString((int)InpOverlayUseChartSymbol));
   MBP_HashFeed(h, IntegerToString((int)InpShowIndicatorOverlayLabels));
   MBP_HashFeed(h, IntegerToString((int)InpLogCritical));
   MBP_HashFeed(h, IntegerToString((int)InpLogImportant));
   MBP_HashFeed(h, IntegerToString((int)InpLogDebug));
   MBP_HashFeed(h, IntegerToString((int)InpLogEntrySignalDiagnostics));
   MBP_HashFeed(h, IntegerToString((int)InpPrimaryComputeBackend));
   MBP_HashFeed(h, IntegerToString((int)ForceTimerExecution));
   MBP_HashFeed(h, IntegerToString((int)InpEnableShadowMaster));
   MBP_HashFeed(h, InpShadowConfigName);
   MBP_HashFeed(h, IntegerToString(InpBotSpeed));
   MBP_HashFeed(h, IntegerToString((int)InpEnableResourceGovernor));

   return StringFormat("%016I64X", h);
}

string MBP_BuildWorkerAssignmentSignature(const string primarySymbol,
                                         const string chartSymbol,
                                         const string symbolsCsv)
{
   string modeExtra = "";
   if(MBP_EffectiveDataMode() == MBP_DATA_CUSTOM_TIME)
      modeExtra = "|" + IntegerToString(InpCustomTimeValue) + "|" + IntegerToString((int)InpCustomTimeUseSeconds) + "|" + IntegerToString((long)InpCustomTimeFixedStart);
   else if(MBP_EffectiveDataMode() == MBP_DATA_HEIKEN_ASHI)
      modeExtra = "|" + IntegerToString((long)InpHeikenAshiFixedStart);
   return MBP_SanitizeRuntimeToken(primarySymbol) + "|" +
          MBP_SanitizeRuntimeToken(chartSymbol) + "|" +
          MBP_SanitizeRuntimeToken(symbolsCsv) + "|" +
          IntegerToString((int)MBP_EffectiveDataMode()) + modeExtra + "|" +
          IntegerToString((int)BotSystemMode) + "|" +
          MBP_SanitizeRuntimeToken(InpHedgeChannel) + "|" +
          IntegerToString((int)InpV3_EnableSQLiteBridge) + "|" +
          IntegerToString((int)InpV3_AsyncHandshake) + "|R" +
          IntegerToString((int)RiskMode) + "|C" +
          MBP_BuildTradingConfigFingerprint();
}

int MBP_FindWorkerSlot(const string symbol)
{
   string target = GetBaseSymbol(symbol);
   if(target == "")
      target = symbol;

   for(int i = 0; i < ArraySize(G_WorkerSlots); i++)
   {
      if(StringCompare(G_WorkerSlots[i].symbol, target, false) == 0)
         return i;
   }

   return -1;
}

void MBP_EnsureWorkerSlots()
{
   string requestedSymbols[];
   ArrayResize(requestedSymbols, 0);

   if(ArraySize(TradingSymbols) <= 0)
   {
      ArrayResize(G_WorkerSlots, 0);
      return;
   }

   for(int i = 0; i < ArraySize(TradingSymbols); i++)
   {
      string baseSymbol = GetBaseSymbol(TradingSymbols[i]);
      if(baseSymbol == "")
         baseSymbol = TradingSymbols[i];
      if(baseSymbol == "")
         continue;

      bool duplicate = false;
      for(int j = 0; j < ArraySize(requestedSymbols); j++)
      {
         if(StringCompare(requestedSymbols[j], baseSymbol, false) == 0)
         {
            duplicate = true;
            break;
         }
      }
      if(duplicate)
         continue;

      int next = ArraySize(requestedSymbols);
      ArrayResize(requestedSymbols, next + 1);
      requestedSymbols[next] = baseSymbol;
   }

   int requestedCount = ArraySize(requestedSymbols);
   if(requestedCount <= 0)
   {
      ArrayResize(G_WorkerSlots, 0);
      return;
   }

   SMbpWorkerSlot previousSlots[];
   ArrayResize(previousSlots, ArraySize(G_WorkerSlots));
   for(int i = 0; i < ArraySize(G_WorkerSlots); i++)
      previousSlots[i] = G_WorkerSlots[i];

   int maxWorkerCharts = MBP_GetParallelWorkerCap();
   bool syntheticMode = MBP_IsSyntheticDataMode(MBP_EffectiveDataMode());
   bool hasExternalAnalysisFeed = false;
   for(int i = 0; i < ArraySize(TradingSymbols); i++)
      if(MBP_IsExternalCustomAnalysisSymbol(TradingSymbols[i]))
      {
         hasExternalAnalysisFeed = true;
         break;
      }
   // A synthetic worker owns its custom chart and DLL session. Do not pack
   // several generated custom symbols into one worker: that leaves chart feeds
   // without their own EA and makes renderer ownership ambiguous.
   // An externally supplied analysis feed also needs its own chart-bound worker,
   // even when the selected bot mode is LIVE or another synthetic mode.
   int slotCount = (syntheticMode || hasExternalAnalysisFeed)
                   ? requestedCount : MathMin(requestedCount, maxWorkerCharts);
   if(syntheticMode && requestedCount > maxWorkerCharts &&
      MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print("[Coordinator] Synthetic mode needs one worker per symbol; worker cap ",
            maxWorkerCharts, " expanded to ", requestedCount, ".");
   ArrayResize(G_WorkerSlots, slotCount);

   for(int slotIndex = 0; slotIndex < slotCount; slotIndex++)
   {
      int startIndex = slotIndex;
      int endIndex = slotIndex;
      if(slotIndex == slotCount - 1)
         endIndex = requestedCount - 1;

      string primarySymbol = requestedSymbols[startIndex];
      string symbolsCsv = MBP_JoinSymbolSlice(requestedSymbols, startIndex, endIndex);
      ENUM_MBP_DATA_MODE effectiveMode = MBP_EffectiveDataMode();
      string chartSymbol = primarySymbol;
      bool hasExternalFeedForSymbol = false;
      for(int t = 0; t < ArraySize(TradingSymbols); t++)
      {
         if(!MBP_IsExternalCustomAnalysisSymbol(TradingSymbols[t]))
            continue;
         if(StringCompare(GetBaseSymbol(TradingSymbols[t]), primarySymbol, false) == 0)
         {
            chartSymbol = TradingSymbols[t];
            hasExternalFeedForSymbol = true;
            break;
         }
      }
      if(!hasExternalFeedForSymbol && MBP_IsSyntheticDataMode(effectiveMode))
         chartSymbol = ResolveSyntheticChartSymbolName(primarySymbol, effectiveMode);
      string signature = MBP_BuildWorkerAssignmentSignature(primarySymbol, chartSymbol, symbolsCsv);

      int previousIndex = -1;
      for(int j = 0; j < ArraySize(previousSlots); j++)
      {
         if(previousSlots[j].assignmentSignature == signature)
         {
            previousIndex = j;
            break;
         }
      }
      if(previousIndex < 0)
      {
         for(int j = 0; j < ArraySize(previousSlots); j++)
         {
            if(previousSlots[j].chartSymbol == chartSymbol && StringCompare(previousSlots[j].symbol, primarySymbol, false) == 0)
            {
               previousIndex = j;
               break;
            }
         }
      }

      G_WorkerSlots[slotIndex].symbol = primarySymbol;
      G_WorkerSlots[slotIndex].symbolsCsv = symbolsCsv;
      G_WorkerSlots[slotIndex].chartSymbol = chartSymbol;
      G_WorkerSlots[slotIndex].assignmentSignature = signature;
      G_WorkerSlots[slotIndex].assignedCount = (endIndex - startIndex + 1);

      if(previousIndex >= 0)
      {
         G_WorkerSlots[slotIndex].chartId = previousSlots[previousIndex].chartId;
         G_WorkerSlots[slotIndex].lastLaunchAttemptMs = previousSlots[previousIndex].lastLaunchAttemptMs;
      G_WorkerSlots[slotIndex].lastNoHeartbeatWarningMs = previousSlots[previousIndex].lastNoHeartbeatWarningMs;
         G_WorkerSlots[slotIndex].lastHeartbeat = previousSlots[previousIndex].lastHeartbeat;
         G_WorkerSlots[slotIndex].lastLoggedChartId = previousSlots[previousIndex].lastLoggedChartId;
         G_WorkerSlots[slotIndex].lastLoggedHeartbeatState = previousSlots[previousIndex].lastLoggedHeartbeatState;
         G_WorkerSlots[slotIndex].adoptedExternalChart = previousSlots[previousIndex].adoptedExternalChart;
         G_WorkerSlots[slotIndex].restoreTemplate = previousSlots[previousIndex].restoreTemplate;
         G_WorkerSlots[slotIndex].warmupShellPendingTemplate = previousSlots[previousIndex].warmupShellPendingTemplate;
      }
      else
      {
         G_WorkerSlots[slotIndex].chartId = 0;
         G_WorkerSlots[slotIndex].lastLaunchAttemptMs = 0;
      G_WorkerSlots[slotIndex].lastNoHeartbeatWarningMs = 0;
         G_WorkerSlots[slotIndex].lastHeartbeat = 0;
         G_WorkerSlots[slotIndex].lastLoggedChartId = 0;
         G_WorkerSlots[slotIndex].lastLoggedHeartbeatState = "";
         G_WorkerSlots[slotIndex].adoptedExternalChart = false;
         G_WorkerSlots[slotIndex].restoreTemplate = "";
         G_WorkerSlots[slotIndex].warmupShellPendingTemplate = false;
      }
   }
}

bool MBP_WriteWorkerAssignment(const long chartId,
                              const string symbol,
                              const string symbolsCsv,
                              const string chartSymbol,
                              const string coordinatorKey,
                              const string assignmentSignature,
                              const int workerIndex = 0,
                              const string restoreTemplate = "")
{
   // Note: an earlier "atomic rename" experiment broke worker boot — MT5's FileMove
   // can fail silently when a reader holds the destination open (no FILE_SHARE_DELETE).
   // Direct overwrite with shared-read is the safe path; partial-read race is mitigated
   // by the launch marker fallback in ResolveRuntimeRoleForCurrentChart.
   int handle = FileOpen(MBP_WorkerAssignmentFile(chartId), FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
   if(handle == INVALID_HANDLE)
      return false;

   FileWriteString(handle, "symbol=" + symbol + "\r\n");
   FileWriteString(handle, "symbols=" + symbolsCsv + "\r\n");
   FileWriteString(handle, "chart_symbol=" + chartSymbol + "\r\n");
   FileWriteString(handle, "signature=" + assignmentSignature + "\r\n");
   FileWriteString(handle, StringFormat("chart_id=%I64d\r\n", chartId));
   FileWriteString(handle, StringFormat("coordinator_chart=%I64d\r\n", ChartID()));
   FileWriteString(handle, "coordinator_key=" + coordinatorKey + "\r\n");
   FileWriteString(handle, "assigned_at=" + IntegerToString((int)MBP_RuntimeServerNow()) + "\r\n");
   FileWriteString(handle, "worker_index=" + IntegerToString(workerIndex) + "\r\n");
    if(restoreTemplate != "")
       FileWriteString(handle, "restore_template=" + restoreTemplate + "\r\n");
   FileClose(handle);
   return true;
}

// Lightweight helper to read just the worker index from the assignment file.
// Returns -1 if not assigned or the index is missing/invalid.
int MBP_ReadWorkerIndexFromAssignment(const long chartId)
{
   string payload = MBP_ReadTextFileCommon(MBP_WorkerAssignmentFile(chartId));
   if(payload == "")
      return -1;
   string indexValue = MBP_ReadKeyValue(payload, "worker_index");
   if(indexValue == "")
      return -1;
   int parsed = (int)StringToInteger(indexValue);
   if(parsed < 0 || parsed >= MBP_WORKER_MAGIC_MAX_OFFSETS)
      return -1;
   return parsed;
}

bool MBP_ReadWorkerAssignment(const long chartId,
                              string &outSymbol,
                              string &outSymbolsCsv,
                              string &outChartSymbol,
                              string &outCoordinatorKey,
                              long &outCoordinatorChartId,
                              string &outAssignmentSignature,
                              datetime &outAssignedAt)
{
   outSymbol = "";
   outSymbolsCsv = "";
   outChartSymbol = "";
   outCoordinatorKey = "";
   outCoordinatorChartId = 0;
   outAssignmentSignature = "";
   outAssignedAt = 0;
   string payload = MBP_ReadTextFileCommon(MBP_WorkerAssignmentFile(chartId));
   if(payload == "")
      return false;

   outSymbol = MBP_ReadKeyValue(payload, "symbol");
   outSymbolsCsv = MBP_ReadKeyValue(payload, "symbols");
   if(outSymbolsCsv == "")
      outSymbolsCsv = outSymbol;
   outChartSymbol = MBP_ReadKeyValue(payload, "chart_symbol");
   outAssignmentSignature = MBP_ReadKeyValue(payload, "signature");
   outCoordinatorKey = MBP_ReadKeyValue(payload, "coordinator_key");
   string coordinatorChartValue = MBP_ReadKeyValue(payload, "coordinator_chart");
   if(coordinatorChartValue != "")
      outCoordinatorChartId = (long)StringToInteger(coordinatorChartValue);
   string assignedAtValue = MBP_ReadKeyValue(payload, "assigned_at");
   if(assignedAtValue != "")
      outAssignedAt = (datetime)StringToInteger(assignedAtValue);

   if(outAssignmentSignature == "")
      outAssignmentSignature = MBP_BuildWorkerAssignmentSignature(outSymbol, outChartSymbol, outSymbolsCsv);

   return (outSymbol != "");
}

bool MBP_ReadWorkerHeartbeat(const string symbol,
                             const string coordinatorKey,
                             datetime &outHeartbeat,
                             long &outChartId,
                             string &outSymbolsCsv,
                             string &outAssignmentSignature,
                             string &outState)
{
   outHeartbeat = 0;
   outChartId = 0;
   outSymbolsCsv = "";
   outAssignmentSignature = "";
   outState = "";

   datetime sqliteHeartbeat = 0;
   long sqliteChartId = 0;
   string sqliteSymbolsCsv = "";
   string sqliteAssignmentSignature = "";
   string sqliteState = "";
   bool haveSqlite = false;
   if(InpV3_EnableSQLiteBridge && V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath))
   {
      haveSqlite = V3_ReadWorkerStatus(InpV3_SQLitePath,
                                       coordinatorKey,
                                       symbol,
                                       sqliteHeartbeat,
                                       sqliteChartId,
                                       sqliteSymbolsCsv,
                                       sqliteAssignmentSignature,
                                       sqliteState);
   }

   datetime fileHeartbeat = 0;
   long fileChartId = 0;
   string fileSymbolsCsv = "";
   string fileAssignmentSignature = "";
   string fileState = "";
   string payload = MBP_ReadTextFileCommon(MBP_WorkerHeartbeatFile(symbol, coordinatorKey));
   if(payload != "")
   {
      string heartbeatValue = MBP_ReadKeyValue(payload, "heartbeat");
      string chartIdValue = MBP_ReadKeyValue(payload, "chart_id");
      if(heartbeatValue != "" && chartIdValue != "")
      {
         fileHeartbeat = (datetime)StringToInteger(heartbeatValue);
         fileChartId = (long)StringToInteger(chartIdValue);
         fileSymbolsCsv = MBP_ReadKeyValue(payload, "symbols");
         fileAssignmentSignature = MBP_ReadKeyValue(payload, "signature");
         fileState = MBP_ReadKeyValue(payload, "state");
      }
   }

   string globalBase = MBP_WorkerHeartbeatGlobalBase(symbol, coordinatorKey);
   datetime globalHeartbeat = 0;
   long globalChartId = 0;
   string globalState = "";
   string globalAssignmentSignature = "";
   if(GlobalVariableCheck(globalBase + "_ts") && GlobalVariableCheck(globalBase + "_chart"))
   {
      globalHeartbeat = (datetime)(long)GlobalVariableGet(globalBase + "_ts");
      string chartHighName = globalBase + "_chart_hi";
      string chartLowName = globalBase + "_chart_lo";
      if(GlobalVariableCheck(chartHighName) && GlobalVariableCheck(chartLowName))
      {
         long high = (long)GlobalVariableGet(chartHighName);
         long low = (long)GlobalVariableGet(chartLowName);
         globalChartId = (high * 1000000) + low;
      }
      else
      {
         globalChartId = (long)GlobalVariableGet(globalBase + "_chart");
      }
      int stateCode = GlobalVariableCheck(globalBase + "_state") ? (int)GlobalVariableGet(globalBase + "_state") : 0;
      globalState = MBP_WorkerHeartbeatStateFromCode(stateCode);
      if(GlobalVariableCheck(globalBase + "_sig"))
         globalAssignmentSignature = "hash:" + IntegerToString((int)GlobalVariableGet(globalBase + "_sig"));
   }

   // SQLite can retain an old worker row after a chart reload. Compare every
   // transport by timestamp instead of letting any database row mask a newer
   // file/global heartbeat.
   datetime bestHeartbeat = 0;
   long bestChartId = 0;
   string bestSymbolsCsv = "";
   string bestSignature = "";
   string bestState = "";
   if(fileHeartbeat > 0 && fileChartId > 0)
   {
      bestHeartbeat = fileHeartbeat;
      bestChartId = fileChartId;
      bestSymbolsCsv = fileSymbolsCsv;
      bestSignature = fileAssignmentSignature;
      bestState = fileState;
   }

   if(haveSqlite && sqliteHeartbeat > bestHeartbeat && sqliteChartId > 0)
   {
      bestHeartbeat = sqliteHeartbeat;
      bestChartId = sqliteChartId;
      bestSymbolsCsv = sqliteSymbolsCsv;
      bestSignature = sqliteAssignmentSignature;
      bestState = sqliteState;
   }

   if(globalHeartbeat > 0 && globalChartId > 0 && globalHeartbeat >= bestHeartbeat)
   {
      bestHeartbeat = globalHeartbeat;
      bestChartId = globalChartId;
      bestState = globalState;
      // Global variables publish fastest, while file/SQLite records carry the
      // complete signature. Reuse that metadata only when it belongs to the
      // same chart and validates against the global signature hash.
      if(fileChartId == globalChartId &&
         MBP_WorkerHeartbeatSignatureMatches(globalAssignmentSignature, fileAssignmentSignature))
      {
         bestSymbolsCsv = fileSymbolsCsv;
         bestSignature = fileAssignmentSignature;
      }
      else if(haveSqlite && sqliteChartId == globalChartId &&
              MBP_WorkerHeartbeatSignatureMatches(globalAssignmentSignature, sqliteAssignmentSignature))
      {
         bestSymbolsCsv = sqliteSymbolsCsv;
         bestSignature = sqliteAssignmentSignature;
      }
      else
      {
         bestSymbolsCsv = "";
         bestSignature = globalAssignmentSignature;
      }
   }

   outHeartbeat = bestHeartbeat;
   outChartId = bestChartId;
   outSymbolsCsv = bestSymbolsCsv;
   outAssignmentSignature = bestSignature;
   outState = bestState;
   return (outHeartbeat > 0 && outChartId > 0);
}

bool MBP_IsHeartbeatOwnedByChart(const string symbol,
                                 const string coordinatorKey,
                                 const string assignmentSignature,
                                 const long chartId)
{
   if(chartId <= 0)
      return false;

   datetime heartbeat = 0;
   long heartbeatChartId = 0;
   string heartbeatSymbolsCsv = "";
   string heartbeatSignature = "";
   string heartbeatState = "";
   if(!MBP_ReadWorkerHeartbeat(symbol,
                               coordinatorKey,
                               heartbeat,
                               heartbeatChartId,
                               heartbeatSymbolsCsv,
                               heartbeatSignature,
                               heartbeatState))
   {
      return false;
   }

   if(heartbeatChartId > 0 && heartbeatChartId != chartId)
      return false;

   if(!MBP_WorkerHeartbeatSignatureMatches(heartbeatSignature, assignmentSignature))
   {
      return false;
   }

   return true;
}

bool MBP_IsWorkerAssignmentInLaunchGrace(const datetime assignedAt,
                                         const ulong launchAttemptMs)
{
   datetime nowServer = MBP_RuntimeServerNow();
   if(assignedAt > 0 && nowServer > 0 && nowServer >= assignedAt &&
      (nowServer - assignedAt) <= MBP_WORKER_LAUNCH_GRACE_SEC)
   {
      return true;
   }

   ulong nowMs = GetTickCount();
   return (launchAttemptMs > 0 &&
           nowMs >= launchAttemptMs &&
           (nowMs - launchAttemptMs) <= MBP_WORKER_TEMPLATE_RETRY_MS);
}

bool MBP_IsWorkerNoEaInGrace(const datetime assignedAt, const ulong launchAttemptMs)
{
   datetime nowServer = MBP_RuntimeServerNow();
   if(assignedAt > 0 && nowServer > 0 && nowServer >= assignedAt &&
      (nowServer - assignedAt) <= MBP_WORKER_NO_EA_GRACE_SEC)
      return true;
   ulong nowMs = GetTickCount();
   return (launchAttemptMs > 0 && nowMs >= launchAttemptMs &&
           (nowMs - launchAttemptMs) <= (ulong)(MBP_WORKER_NO_EA_GRACE_SEC * 1000));
}

void MBP_RefreshWorkerAssignment()
{
   if(!IsParallelWorkerMode())
      return;

   string assignedSymbol = "";
   string assignedSymbolsCsv = "";
   string assignedChartSymbol = "";
   string assignedCoordinatorKey = "";
   long assignedCoordinatorChartId = 0;
   string assignedSignature = "";
   datetime assignedAt = 0;
   bool hasAssignment = MBP_ReadWorkerAssignment(ChartID(),
                                                 assignedSymbol,
                                                 assignedSymbolsCsv,
                                                 assignedChartSymbol,
                                                 assignedCoordinatorKey,
                                                 assignedCoordinatorChartId,
                                                 assignedSignature,
                                                 assignedAt);

   if(!hasAssignment)
      return;

   if(!MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, G_RuntimeCoordinatorKey))
      return;

   bool changed = false;
   if(assignedSymbol != "" && StringCompare(G_RuntimeAssignedWorkerSymbol, assignedSymbol, false) != 0)
   {
      G_RuntimeAssignedWorkerSymbol = assignedSymbol;
      changed = true;
   }
   if(assignedSymbolsCsv != "" && StringCompare(G_RuntimeAssignedSymbolsCsv, assignedSymbolsCsv, false) != 0)
   {
      G_RuntimeAssignedSymbolsCsv = assignedSymbolsCsv;
      MBP_ParseSymbolCsv(G_RuntimeAssignedSymbolsCsv, G_RuntimeAssignedSymbols);
      changed = true;
   }
   if(assignedChartSymbol != "" && StringCompare(G_RuntimeAssignedChartSymbol, assignedChartSymbol, false) != 0)
   {
      G_RuntimeAssignedChartSymbol = assignedChartSymbol;
      changed = true;
   }
   if(assignedCoordinatorChartId > 0 &&
      assignedCoordinatorChartId != G_RuntimeAssignedCoordinatorChartId)
   {
      G_RuntimeAssignedCoordinatorChartId = assignedCoordinatorChartId;
      changed = true;
   }
   string ownRuntimeSignature = MBP_BuildWorkerAssignmentSignature(G_RuntimeAssignedWorkerSymbol,
                                                                   G_RuntimeAssignedChartSymbol,
                                                                   G_RuntimeAssignedSymbolsCsv);
   G_RuntimeAssignedWorkerSignature = ownRuntimeSignature;
   bool sigMismatch = (assignedSignature != "" &&
                       StringCompare(ownRuntimeSignature, assignedSignature, false) != 0);
   if(sigMismatch && !G_WorkerConfigSignatureMismatch && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("%s Worker config signature mismatch (worker=%s coordinator=%s); blocking entries until template reload.",
                  EmojiWarning(), ownRuntimeSignature, assignedSignature);
   G_WorkerConfigSignatureMismatch = sigMismatch;

   int refreshedIndex = MBP_ReadWorkerIndexFromAssignment(ChartID());
   if(refreshedIndex >= 0 && refreshedIndex != G_RuntimeWorkerIndex)
   {
      bool wasInitialised = (G_RuntimeWorkerIndex >= 0);
      G_RuntimeWorkerIndex = refreshedIndex;

      // CRITICAL: First learning (boot via launch marker → file becomes readable later)
      // is NOT a reassignment. Updating the magic in place is enough; a full reapply
      // here would loop forever because OnInit ran before the file was visible.
      if(!wasInitialised)
      {
         if(refreshedIndex < MBP_WORKER_MAGIC_MAX_OFFSETS)
         {
            G_EffectiveMagicNumber = (long)MagicNumber + (long)refreshedIndex * MBP_WORKER_MAGIC_STRIDE;
            Trade.SetExpertMagicNumber(G_EffectiveMagicNumber);
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Worker ", refreshedIndex,
                  " learned its slot — magic updated in-place to ", G_EffectiveMagicNumber, ".");
         }
      }
      else
      {
         changed = true;
      }
   }

   if(changed)
   {
      if(G_InitInProgress || !G_WorkerBootstrapCompleted)
         return;

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Worker assignment refreshed in-place: ",
            G_RuntimeAssignedSymbolsCsv, " on ", G_RuntimeAssignedChartSymbol, ".");

      if(DashboardEnabledForThisChart())
      {
         UpdateDashboard(0);
      }
   }
}

void MBP_LockWorkerChartSymbol()
{
   if(!IsParallelWorkerMode() || G_WorkerCoordinatorDegraded)
      return;

   if(G_RuntimeCoordinatorKey != "" &&
      MBP_ReadCoordinatorOwnerChartId(G_RuntimeCoordinatorKey) == ChartID())
      return;

   string targetSymbol = G_RuntimeAssignedChartSymbol;
   if(targetSymbol == "")
      return;

   string currentSymbol = ChartSymbol(0);
   if(StringCompare(currentSymbol, targetSymbol, false) == 0)
      return;

   static ulong lastLockAttemptMs = 0;
   ulong nowMs = GetTickCount();
   if(lastLockAttemptMs > 0 && (nowMs - lastLockAttemptMs) < 5000)
      return;
   lastLockAttemptMs = nowMs;

   ResetLastError();
   if(!ChartSetSymbolPeriod(0, targetSymbol, (ENUM_TIMEFRAMES)ChartPeriod(0)))
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Worker chart symbol lock failed. Expected ", targetSymbol,
            ", current ", currentSymbol, " Error=", _LastError);
}

ENUM_MBP_RUNTIME_ROLE ResolveRuntimeRoleForCurrentChart()
{
   G_AbortDuplicateDirectBoot = false;
   G_WorkerBootMs = 0;
   G_WorkerDetachingForShutdown = false;
   G_RuntimeCoordinatorKey = "";
   G_RuntimeAssignedCoordinatorChartId = 0;
   G_RuntimeAssignedWorkerSymbol = "";
   G_RuntimeAssignedChartSymbol = "";
   G_RuntimeAssignedSymbolsCsv = "";
   G_RuntimeAssignedWorkerSignature = "";
   G_WorkerConfigSignatureMismatch = false;
   G_RuntimeWorkerIndex = -1;
   ArrayResize(G_RuntimeAssignedSymbols, 0);

   // External slave mode is a hard runtime role. Do not let stale worker
   // assignments or coordinator inputs route this chart into signal/trading
   // discovery services; it only consumes master IPC messages.
   if(BotSystemMode == BOT_MODE_SLAVE)
      return MBP_RUNTIME_LEGACY;

   // The first coordinator chart owns this runtime identity for its lifetime.
   // A symbol/period change can restart the EA on the same chart id, and that
   // chart may also have a leftover worker-assignment file from an earlier
   // use. Reclaim the chart-pinned coordinator lease before consulting that
   // assignment so changing the displayed symbol cannot demote the coordinator.
   {
      string pinnedCoordinatorKey = MBP_DefaultCoordinatorKey();
      long pinnedOwnerChart = MBP_ReadCoordinatorOwnerChartId(pinnedCoordinatorKey);
      if(pinnedOwnerChart == ChartID())
      {
         G_RuntimeCoordinatorKey = pinnedCoordinatorKey;
         if(MBP_AcquireCoordinatorLease(pinnedCoordinatorKey))
         {
            string shutdownGV = MBP_CoordShutdownGVName(pinnedCoordinatorKey);
            if(GlobalVariableCheck(shutdownGV))
               GlobalVariableDel(shutdownGV);
            string stalePinnedAssign = MBP_WorkerAssignmentFile(ChartID());
            if(FileIsExist(stalePinnedAssign, FILE_COMMON))
               FileDelete(stalePinnedAssign, FILE_COMMON);
            MBP_ClearWorkerLaunchMarker(ChartID());
            MBP_WriteCoordinatorAliveHeartbeat(pinnedCoordinatorKey, ChartID());
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print("[Coordinator] Reclaimed pinned coordinator role on chart ", ChartID(),
                     " after chart/symbol change; display symbol=", ChartSymbol(0), ".");
            return MBP_RUNTIME_COORDINATOR;
         }

         // Never interpret a stale worker assignment on the pinned home chart
         // as a live worker when another chart currently owns the lease.
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print(EmojiWarning(), " Pinned coordinator chart ", ChartID(),
                  " could not reclaim its lease; another coordinator remains authoritative.");
         return MBP_RUNTIME_LEGACY;
      }
   }

   string assignedSymbol = "";
   string assignedSymbolsCsv = "";
   string assignedChartSymbol = "";
   string assignedCoordinatorKey = "";
   long assignedCoordinatorChartId = 0;
   string assignedSignature = "";
   datetime assignedAt = 0;
   if(MBP_ReadWorkerAssignment(ChartID(),
                               assignedSymbol,
                               assignedSymbolsCsv,
                               assignedChartSymbol,
                               assignedCoordinatorKey,
                               assignedCoordinatorChartId,
                               assignedSignature,
                               assignedAt))
   {
      string ownerKey = assignedCoordinatorKey == "" ? MBP_DefaultCoordinatorKey() : assignedCoordinatorKey;
      string aliveName = MBP_CoordAliveGVName(ownerKey);
      ulong nowMs = GetTickCount64();
      ulong ownerBeat = GlobalVariableCheck(aliveName) ? (ulong)GlobalVariableGet(aliveName) : 0;
      long liveOwnerChart = MBP_ReadCoordinatorOwnerChartId(ownerKey);
      bool coordinatorFresh = (ownerBeat > 0 && nowMs >= ownerBeat &&
                               nowMs-ownerBeat <= 15000 && liveOwnerChart > 0 &&
                               MBP_IsChartAlive(liveOwnerChart));
      bool assignmentOwnerMatches = (assignedCoordinatorChartId <= 0 ||
                                     assignedCoordinatorChartId == liveOwnerChart);
      string expectedCoordinatorKey = MBP_DefaultCoordinatorKey();
      bool assignmentBelongsToThisTerminal =
         (assignedCoordinatorKey == "" ||
          MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, expectedCoordinatorKey));
      if(!assignmentBelongsToThisTerminal)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print(EmojiWarning(), " Ignoring worker assignment from another terminal/channel for chart ",
                  ChartID(), ": assignment coordinator=", ownerKey,
                  " expected=", expectedCoordinatorKey, ".");
      }
      else
      {
         bool hasLaunchMarker = MBP_HasWorkerLaunchMarker(ChartID());
         bool liveCoordinatorAlive = (liveOwnerChart > 0 &&
                                      liveOwnerChart != ChartID() &&
                                      MBP_IsChartAlive(liveOwnerChart));
         bool leaseHeldByAnother = MBP_IsCoordinatorLeaseHeldByAnother(ownerKey);
         bool selfAssigned = (assignedCoordinatorChartId == ChartID());
         bool assignmentBackedByCoordinator = (!selfAssigned &&
                                               (hasLaunchMarker || liveCoordinatorAlive || leaseHeldByAnother));
         if(!assignmentBackedByCoordinator)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print(EmojiWarning(), " Clearing stale worker assignment for chart ", ChartID(),
                     "; no active coordinator found (assigned_symbol=", assignedSymbol,
                     ", assigned_chart=", assignedChartSymbol, ").");
            string staleAssignFile = MBP_WorkerAssignmentFile(ChartID());
            if(FileIsExist(staleAssignFile, FILE_COMMON))
               FileDelete(staleAssignFile, FILE_COMMON);
            MBP_ClearWorkerLaunchMarker(ChartID());
         }
         else
         {
            string currentChartSymbol = ChartSymbol(0);
            G_RuntimeAssignedWorkerSymbol = assignedSymbol;
            G_RuntimeAssignedSymbolsCsv = assignedSymbolsCsv;
            G_RuntimeAssignedChartSymbol = assignedChartSymbol;
            G_RuntimeAssignedCoordinatorChartId = assignedCoordinatorChartId;
            MBP_ParseSymbolCsv(G_RuntimeAssignedSymbolsCsv, G_RuntimeAssignedSymbols);
            if(G_RuntimeAssignedWorkerSymbol == "" && ArraySize(G_RuntimeAssignedSymbols) > 0)
               G_RuntimeAssignedWorkerSymbol = G_RuntimeAssignedSymbols[0];
            if(G_RuntimeAssignedChartSymbol == "")
               G_RuntimeAssignedChartSymbol = currentChartSymbol;
            if(ArraySize(G_RuntimeAssignedSymbols) <= 0 && G_RuntimeAssignedWorkerSymbol != "")
            {
               ArrayResize(G_RuntimeAssignedSymbols, 1);
               G_RuntimeAssignedSymbols[0] = G_RuntimeAssignedWorkerSymbol;
            }
            string ownRuntimeSignature = MBP_BuildWorkerAssignmentSignature(G_RuntimeAssignedWorkerSymbol,
                                                                            G_RuntimeAssignedChartSymbol,
                                                                            G_RuntimeAssignedSymbolsCsv);
            G_RuntimeAssignedWorkerSignature = ownRuntimeSignature;
            G_WorkerConfigSignatureMismatch = (assignedSignature != "" &&
                                               StringCompare(ownRuntimeSignature, assignedSignature, false) != 0);
            G_RuntimeCoordinatorKey = ownerKey;
            G_RuntimeWorkerIndex = MBP_ReadWorkerIndexFromAssignment(ChartID());
            // Assignment is authoritative for role. Heartbeat/owner freshness is
            // checked separately by degraded-mode logic; using it to decide role
            // let a slow-starting worker promote itself and start a second producer.
            G_WorkerCoordinatorDegraded = (!coordinatorFresh || !assignmentOwnerMatches);
            G_WorkerBootMs = GetTickCount64();
            return MBP_RUNTIME_WORKER;
         }
      }
   }

   double coordinatorChartId = 0.0;
   // The coordinator writes this one-shot marker immediately before applying
   // the worker template. During chart startup, its heartbeat can briefly be
   // older than the normal freshness window while MT5 is busy opening charts.
   // A valid launch marker is stronger evidence of worker intent than a
   // transiently stale assignment heartbeat; consuming it prevents the chart
   // from falling through and starting a second coordinator/producer.
   if(MBP_ConsumeWorkerLaunchMarker(ChartID(), coordinatorChartId))
   {
      string currentChartSymbol = ChartSymbol(0);
      string workerSymbol = GetBaseSymbol(currentChartSymbol);
      if(workerSymbol == "")
         workerSymbol = currentChartSymbol;

      G_RuntimeCoordinatorKey = assignedCoordinatorKey != ""
                                ? assignedCoordinatorKey
                                : MBP_DefaultCoordinatorKey();
      G_RuntimeAssignedWorkerSymbol = workerSymbol;
      G_RuntimeAssignedChartSymbol = currentChartSymbol;
      G_RuntimeAssignedSymbolsCsv = workerSymbol;
      G_RuntimeAssignedWorkerSignature = MBP_BuildWorkerAssignmentSignature(workerSymbol,
                                                                            currentChartSymbol,
                                                                            workerSymbol);
      G_RuntimeAssignedCoordinatorChartId = MBP_ReadCoordinatorOwnerChartId(G_RuntimeCoordinatorKey);
      if(workerSymbol != "")
      {
         ArrayResize(G_RuntimeAssignedSymbols, 1);
         G_RuntimeAssignedSymbols[0] = workerSymbol;
      }

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("[WorkerLaunchMarker] Assumed WORKER role via coordinator launch marker for chart ", ChartID());
      G_WorkerBootMs = GetTickCount64();
      return MBP_RUNTIME_WORKER;
   }

   if(!InpEnableCoordinator || BotSystemMode == BOT_MODE_SLAVE)
   {
      G_RuntimeCoordinatorKey = MBP_DefaultCoordinatorKey();
      return MBP_RUNTIME_LEGACY;
   }

   if(InpEnableCoordinator && BotSystemMode != BOT_MODE_SLAVE)
   {
      G_RuntimeCoordinatorKey = MBP_DefaultCoordinatorKey();
      long myChartId = ChartID();
      if(MBP_ReadWorkerRestoreTemplate(myChartId) != "")
      {
         string currentChartSymbol = ChartSymbol(0);
         string baseSym = GetBaseSymbol(currentChartSymbol);
         if(baseSym == "") baseSym = currentChartSymbol;
         G_RuntimeAssignedWorkerSymbol = baseSym;
         G_RuntimeAssignedChartSymbol = currentChartSymbol;
         G_RuntimeAssignedSymbolsCsv = baseSym;
         G_RuntimeAssignedCoordinatorChartId = MBP_ReadCoordinatorOwnerChartId(G_RuntimeCoordinatorKey);
         G_RuntimeAssignedWorkerSignature = MBP_BuildWorkerAssignmentSignature(baseSym, currentChartSymbol, baseSym);
         if(baseSym != "")
         {
            ArrayResize(G_RuntimeAssignedSymbols, 1);
            G_RuntimeAssignedSymbols[0] = baseSym;
         }
         G_WorkerCoordinatorDegraded = true;
         G_WorkerBootMs = GetTickCount64();
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print("[Coordinator] Previously adopted chart ", myChartId,
                  " (", currentChartSymbol, ") kept in WORKER role pending coordinator reclaim.");
         return MBP_RUNTIME_WORKER;
      }
      if(!MBP_AcquireCoordinatorLease(G_RuntimeCoordinatorKey))
      {
         long ownerChartId = MBP_ReadCoordinatorOwnerChartId(G_RuntimeCoordinatorKey);
         string currentChartSymbol = ChartSymbol(0);
         string baseSym = GetBaseSymbol(currentChartSymbol);
         if(baseSym == "") baseSym = currentChartSymbol;

         bool ownerAlive = (ownerChartId > 0 && ownerChartId != myChartId && MBP_IsChartAlive(ownerChartId));
         bool isManagedCustomOrSymbol = ((bool)SymbolInfoInteger(currentChartSymbol, SYMBOL_CUSTOM) ||
                                         StringFind(ManualSymbols, baseSym) >= 0);

         if(ownerAlive && isManagedCustomOrSymbol && baseSym != "")
         {
            G_RuntimeAssignedWorkerSymbol = baseSym;
            G_RuntimeAssignedChartSymbol = currentChartSymbol;
            G_RuntimeAssignedSymbolsCsv = baseSym;
            G_RuntimeAssignedCoordinatorChartId = ownerChartId;
            G_RuntimeAssignedWorkerSignature = MBP_BuildWorkerAssignmentSignature(baseSym, currentChartSymbol, baseSym);
            ArrayResize(G_RuntimeAssignedSymbols, 1);
            G_RuntimeAssignedSymbols[0] = baseSym;
            G_WorkerCoordinatorDegraded = false;
            G_WorkerBootMs = GetTickCount64();
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print("[Coordinator] Lease held by chart ", ownerChartId, "; chart ", myChartId,
                     " (", currentChartSymbol, ") self-demoted to single-symbol WORKER for ", baseSym, ".");
            return MBP_RUNTIME_WORKER;
         }

         G_AbortDuplicateDirectBoot = true;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print(EmojiWarning(), " Coordinator lease is already held for key '", G_RuntimeCoordinatorKey,
                  "' (owner chart ", ownerChartId, ", this chart ", myChartId,
                  "). Detaching duplicate instance to prevent multi-symbol DIRECT conflict.");
         return MBP_RUNTIME_LEGACY;
      }

      string shutdownGV = MBP_CoordShutdownGVName(G_RuntimeCoordinatorKey);
      if(GlobalVariableCheck(shutdownGV))
         GlobalVariableDel(shutdownGV);
      MBP_ClearCoordinatorReloading(G_RuntimeCoordinatorKey);

      // The exclusive lease is acquired before the public owner/heartbeat state
      // is published, so workers and sibling charts never see a half-claimed owner.
      string staleOwnAssign = MBP_WorkerAssignmentFile(myChartId);
      if(FileIsExist(staleOwnAssign, FILE_COMMON))
         FileDelete(staleOwnAssign, FILE_COMMON);
      MBP_ClearWorkerLaunchMarker(myChartId);
      MBP_WriteCoordinatorAliveHeartbeat(G_RuntimeCoordinatorKey, myChartId);
      return MBP_RUNTIME_COORDINATOR;
   }

   G_RuntimeCoordinatorKey = MBP_DefaultCoordinatorKey();
   return MBP_RUNTIME_LEGACY;
}

bool IsParallelLegacyMode()
{
   return (G_RuntimeRole == MBP_RUNTIME_LEGACY);
}

bool IsParallelCoordinatorMode()
{
   return (G_RuntimeRole == MBP_RUNTIME_COORDINATOR);
}

bool IsParallelWorkerMode()
{
   return (G_RuntimeRole == MBP_RUNTIME_WORKER);
}

string RuntimeRoleToText(const ENUM_MBP_RUNTIME_ROLE role)
{
   if(role == MBP_RUNTIME_LEGACY) return "DIRECT";
   if(role == MBP_RUNTIME_COORDINATOR) return "COORDINATOR";
   if(role == MBP_RUNTIME_WORKER) return "WORKER";
   return "UNKNOWN";
}

bool ShadowMaster_ShouldOwnRuntime()
{
   return (IsParallelCoordinatorMode() || IsParallelLegacyMode());
}

bool ShadowMaster_IsAnalysisSuffix(const string suffix)
{
   string s = suffix;
   StringToUpper(s);
   return (s == "R" ||
           s == "ATR" ||
           s == "RENKO" ||
           s == "V3" ||
           s == "MEDIANRENKO" ||
           s == "TURBORENKO" ||
           s == "HEIKENRENKO" ||
           s == "HA" ||
           s == "CUSTOM");
}

string ShadowMaster_NormalizeOptimizerSymbol(string symbolName)
{
   StringTrimLeft(symbolName);
   StringTrimRight(symbolName);
   if(symbolName == "")
      return "";

   string baseSymbol = GetBaseSymbol(symbolName);
   if(baseSymbol != "" && StringCompare(baseSymbol, symbolName, false) != 0)
      return baseSymbol;

   string parts[];
   if(StringSplit(symbolName, '_', parts) > 1 && ShadowMaster_IsAnalysisSuffix(parts[1]))
      return parts[0];

   return symbolName;
}

string ShadowMaster_RuntimeSymbolForIndex(const int index)
{
   string symbolName = "";
   if(index >= 0 && index < ArraySize(SymbolData))
   {
      symbolName = SymbolData[index].symbol;
      if(SymbolData[index].BaseSymbol != "")
         symbolName = SymbolData[index].BaseSymbol;
   }

   if(symbolName == "" && index >= 0 && index < ArraySize(TradingSymbols))
      symbolName = TradingSymbols[index];

   return ShadowMaster_NormalizeOptimizerSymbol(symbolName);
}

bool ShadowMaster_SymbolSeen(const string &seen[], const string symbolName)
{
   for(int i = 0; i < ArraySize(seen); i++)
   {
      if(StringCompare(seen[i], symbolName, false) == 0)
         return true;
   }
   return false;
}

int ShadowMaster_CountRuntimeSymbols()
{
   string seen[];

   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(!SymbolData[i].active)
         continue;

      string symbolName = ShadowMaster_RuntimeSymbolForIndex(i);
      if(symbolName == "" || ShadowMaster_SymbolSeen(seen, symbolName))
         continue;

      int next = ArraySize(seen);
      ArrayResize(seen, next + 1);
      seen[next] = symbolName;
   }

   return ArraySize(seen);
}

string ShadowMaster_BuildRuntimeSymbolsJson()
{
   string parts = "";
   string seen[];

   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(!SymbolData[i].active)
         continue;

      string symbolName = ShadowMaster_RuntimeSymbolForIndex(i);
      if(symbolName == "")
         continue;

      if(ShadowMaster_SymbolSeen(seen, symbolName))
         continue;

      int next = ArraySize(seen);
      ArrayResize(seen, next + 1);
      seen[next] = symbolName;

      if(parts != "")
         parts += ",";
      parts += "\"" + ShadowMaster_JsonEscape(symbolName) + "\"";
   }

   return "[" + parts + "]";
}

string ShadowMaster_BuildRuntimeSignature()
{
   return IntegerToString((int)ShadowMaster_IsAiRuntimeEnabled()) + "|" +
          IntegerToString(MathMax(1, InpShadowMasterCycleHours)) + "|" +
          InpShadowConfigName + "|" +
          ShadowMaster_BuildRuntimeSymbolsJson();
}

string ShadowMaster_BuildRuntimeConfigJson()
{
   // Match the terminal-scoped DATABASE_OPEN_COMMON file used by the EA.
   string sqlitePath = TerminalInfoString(TERMINAL_COMMONDATA_PATH) + "\\Files\\" +
                       V3_GetDbFileName(InpV3_SQLitePath);

   string mt5FilesPath = TerminalInfoString(TERMINAL_DATA_PATH) + "\\MQL5\\Files";
   string symbolsJson = ShadowMaster_BuildRuntimeSymbolsJson();
   int cycleHours = MathMax(1, InpShadowMasterCycleHours);
   int runtimeSymbolCount = MathMax(1, ShadowMaster_CountRuntimeSymbols());
   int maxWorkers = MathMax(1, MathMin(MBP_GetParallelWorkerCap(), runtimeSymbolCount));

   string json = "{\r\n";
   json += "  \"version\": \"1.1\",\r\n";
   json += "  \"runtime_contract\": {\r\n";
   json += "    \"name\": \"MultiBotPro.ShadowMaster\",\r\n";
   json += "    \"version\": \"1.0\",\r\n";
   json += "    \"transport\": \"file-json\",\r\n";
   json += "    \"command_file\": \"" + ShadowMaster_JsonEscape(ShadowMaster_RuntimeConfigRelativePath()) + "\",\r\n";
   json += "    \"status_file\": \"ShadowMasterRuntime.json\",\r\n";
   json += "    \"shadow_config_prefix\": \"" + ShadowMaster_JsonEscape(InpShadowConfigName) + "\"\r\n";
   json += "  },\r\n";
   json += "  \"sqlite_path\": \"" + ShadowMaster_JsonEscape(sqlitePath) + "\",\r\n";
   json += "  \"mt5_data_dir\": \"" + ShadowMaster_JsonEscape(mt5FilesPath) + "\",\r\n";
   json += "  \"network\": {\r\n";
   json += "    \"channel\": \"" + ShadowMaster_JsonEscape(MBP_GetPrimaryBridgeChannel()) + "\",\r\n";
   json += "    \"port\": 5555\r\n";
   json += "  },\r\n";
   json += "  \"ai_engine\": {\r\n";
   json += "    \"enabled\": " + (ShadowMaster_IsAiRuntimeEnabled() ? "true" : "false") + ",\r\n";
   json += "    \"mode\": \"SHADOW_MASTER\",\r\n";
   json += "    \"model_path\": \"models/v3_main.h5\"\r\n";
   json += "  },\r\n";
   json += "  \"shadowmaster\": {\r\n";
   json += "    \"enabled\": " + (ShadowMaster_IsAiRuntimeEnabled() ? "true" : "false") + ",\r\n";
   json += "    \"cycle_hours\": " + IntegerToString(cycleHours) + ",\r\n";
   json += "    \"lookback_days\": 7,\r\n";
   json += "    \"max_workers\": " + IntegerToString(maxWorkers) + ",\r\n";
   json += "    \"transaction_cost_bps\": 2.0,\r\n";
   json += "    \"shadow_config_prefix\": \"" + ShadowMaster_JsonEscape(InpShadowConfigName) + "\",\r\n";
   json += "    \"mt5_data_dir\": \"" + ShadowMaster_JsonEscape(mt5FilesPath) + "\",\r\n";
   json += "    \"symbols\": " + symbolsJson + "\r\n";
   json += "  },\r\n";
   json += "  \"logging\": {\r\n";
   json += "    \"level\": \"INFO\",\r\n";
   json += "    \"file\": \"logs/runtime.log\"\r\n";
   json += "  }\r\n";
   json += "}\r\n";

   return json;
}

bool ShadowMaster_WriteRuntimeConfig(const bool forceWrite = false)
{
   if(!ShadowMaster_IsAiRuntimeEnabled() || !ShadowMaster_ShouldOwnRuntime())
      return false;

   string signature = ShadowMaster_BuildRuntimeSignature();
   ulong nowMs = GetTickCount();
   if(!forceWrite && signature == G_LastShadowRuntimeSignature && (nowMs - G_LastShadowRuntimeWriteMs) < 900000)
      return true;

   string payloadText = ShadowMaster_BuildRuntimeConfigJson();
   ResetLastError();
   FolderCreate("SynaptixPrime", FILE_COMMON);
   FolderCreate("SynaptixPrime\\" + MBP_TerminalInstanceToken(), FILE_COMMON);
   if(!forceWrite && MBP_Gov_QueueCoalescedFileWrite("shadow_runtime_v3", ShadowMaster_GetRuntimeConfigPath(), payloadText))
   {
      G_LastShadowRuntimeSignature = signature;
      G_LastShadowRuntimeWriteMs = nowMs;
      return true;
   }
   string relativeConfigPath = ShadowMaster_RuntimeConfigRelativePath();
   int handle = FileOpen(relativeConfigPath, FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
   if(handle == INVALID_HANDLE)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Failed to write ShadowMaster runtime config: ", relativeConfigPath, " | error=", GetLastError());
      return false;
   }

   uint written = FileWriteString(handle, payloadText);
   FileClose(handle);
   if(written != (uint)StringLen(payloadText))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " ShadowMaster runtime config write incomplete: ", relativeConfigPath);
      return false;
   }

   G_LastShadowRuntimeSignature = signature;
   G_LastShadowRuntimeWriteMs = nowMs;
   return true;
}

bool ShadowMaster_ReadHeartbeat(datetime &outHeartbeat, string &outState)
{
   outHeartbeat = 0;
   outState = "";

   string json = "";
   string statusFile = ShadowMaster_RuntimeStatusFileName();
   if(FileIsExist(statusFile))
   {
      int handle = FileOpen(statusFile, FILE_READ|FILE_TXT|FILE_ANSI|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(handle != INVALID_HANDLE)
      {
         while(!FileIsEnding(handle))
            json += FileReadString(handle);
         FileClose(handle);
      }
   }

   if(json != "")
   {
      string heartbeatRaw = V3_ExtractJSONValue(json, "last_heartbeat");
      if(heartbeatRaw != "")
         outHeartbeat = (datetime)StringToInteger(heartbeatRaw);

      outState = V3_ExtractJSONValue(json, "state");
      if(outHeartbeat > 0)
         return true;
   }

   return false;
}

void ShadowMaster_PollConfigUpdates(const bool forcePoll)
{
   // All trading roles read results; only the runtime owner supervises Python.
   if(!ShadowMaster_IsAiRuntimeEnabled())
      return;

   ulong nowMs = GetTickCount64();
   if(!forcePoll && G_LastShadowConfigPollMs > 0 && (nowMs - G_LastShadowConfigPollMs) < MBP_Speed_ShadowPollMs())
      return;
   G_LastShadowConfigPollMs = nowMs;

   int activeCount = 0;
   string seen[];
   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(!SymbolData[i].active)
         continue;

      string symbolName = ShadowMaster_RuntimeSymbolForIndex(i);
      if(symbolName == "" || ShadowMaster_SymbolSeen(seen, symbolName))
         continue;

      int next = ArraySize(seen);
      ArrayResize(seen, next + 1);
      seen[next] = symbolName;

      activeCount++;
      datetime previousUpdate = SymbolData[i].LastShadowUpdate;
      LoadShadowConfig(i);
      if(SymbolData[i].LastShadowUpdate > 0 && SymbolData[i].LastShadowUpdate >= previousUpdate)
      {
         for(int j = 0; j < ArraySize(SymbolData); j++)
         {
            if(j == i || !SymbolData[j].active)
               continue;

            string duplicateSymbol = ShadowMaster_RuntimeSymbolForIndex(j);
            if(StringCompare(duplicateSymbol, symbolName, false) == 0)
               CopyShadowTuningState(i, j, true);
         }
      }
   }

   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print(EmojiBrain(), " ShadowMaster config poll complete. Unique symbols checked=", activeCount, ".");
}

string MasterBuildWorkerTemplateSignature()
{
   string renkoSettings = "";
   if(MBP_EffectiveDataMode() == MBP_DATA_RENKO_V3)
      renkoSettings = MBP_RenkoV3CheckpointPath("worker", MathMax(1, InpRenkoV3HistoryDays));
   return RuntimeRoleToText(G_RuntimeRole) + "|" +
          IntegerToString((int)MBP_EffectiveDataMode()) + "|" +
          IntegerToString((int)BotSystemMode) + "|" +
          MBP_SanitizeRuntimeToken(InpHedgeChannel) + "|" +
          IntegerToString((int)InpV3_EnableSQLiteBridge) + "|" +
          IntegerToString((int)InpV3_AsyncHandshake) + "|" +
          IntegerToString(InpCustomTimeValue) + "|" +
          IntegerToString((int)InpCustomTimeUseSeconds) + "|" +
          IntegerToString(InpCustomTimeHistoryDays) + "|" +
          IntegerToString((long)InpCustomTimeFixedStart) + "|" +
          IntegerToString(InpHeikenAshiHistoryDays) + "|" +
          IntegerToString((long)InpHeikenAshiFixedStart) + "|" +
          renkoSettings + "|" +
          IntegerToString((int)InpPrimaryComputeBackend) + "|" +
          IntegerToString(MBP_Speed_BaseGear()) + "|" +
          ManualSymbols + "|" +
          IntegerToString((int)TradeAllMarketWatch) + "|" +
          IntegerToString((int)UseChartSymbol) + "|" +
          IntegerToString((int)InpEnableShadowMaster) + "|" +
          InpShadowConfigName + "|" +
          ShadowMaster_BuildRuntimeSignature() + "|R" +
          IntegerToString((int)RiskMode) + "|C" +
          MBP_BuildTradingConfigFingerprint();
}

bool MasterSaveWorkerTemplate(const bool forceSave = false)
{
   if(!IsParallelCoordinatorMode())
      return false;

   ulong nowMs = GetTickCount();
   string signature = MasterBuildWorkerTemplateSignature();
   string templateName = MBP_WorkerTemplateName();
   if(!forceSave &&
      G_LastWorkerTemplateSignature != "" &&
      signature == G_LastWorkerTemplateSignature)
   {
      return true;
   }

   if(!ChartSaveTemplate(0, templateName))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Failed to save worker template: ", templateName);
      return false;
   }

   G_LastWorkerTemplateSignature = signature;
   G_LastWorkerTemplateSaveMs = nowMs;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Worker EA template ready: ", templateName, ".");
   return true;
}

bool MasterApplyWorkerTemplateWithRecovery(const long chartId,
                                           const string baseSymbol,
                                           string &templateName)
{
   if(chartId <= 0 || chartId == ChartID())
      return false;

   if(templateName == "")
      templateName = MBP_WorkerTemplateName();

   // Allow newly opened chart a brief moment to settle in MT5 GUI queue
   for(int attempt = 0; attempt < 2; attempt++)
   {
      if(IsStopped() || G_IS_DEINIT)
         return false;
      ResetLastError();
      if(ChartApplyTemplate(chartId, templateName))
         return true;
      if(attempt < 1)
         Sleep(25);
   }

   int firstErr = _LastError;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Failed to apply worker template to ", baseSymbol,
         " on chart ", chartId, " (error=", firstErr,
         "). Rebuilding template and retrying.");

   if(!MasterSaveWorkerTemplate(true))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Worker template rebuild failed; cannot launch ", baseSymbol,
            " on chart ", chartId, ".");
      return false;
   }

   templateName = MBP_WorkerTemplateName();
   ResetLastError();
   if(ChartApplyTemplate(chartId, templateName))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Worker template reapplied after rebuild for ", baseSymbol,
            " on chart ", chartId, ".");
      return true;
   }

   if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Failed to apply rebuilt worker template to ", baseSymbol,
         " on chart ", chartId, " (error=", _LastError, ").");
   return false;
}

bool MasterPublishWorkerHeartbeatState(const string runtimeState, const bool forcePublish)
{
   if(!IsParallelWorkerMode())
      return false;

   ulong nowMs = GetTickCount();
   uint heartbeatIntervalMs = MBP_Speed_WorkerHeartbeatMs();
   if(!forcePublish &&
      G_WorkerBootstrapCompleted &&
      (nowMs - G_LastWorkerHeartbeatPublishMs) < heartbeatIntervalMs)
      return false;

   MBP_RefreshWorkerAssignment();
   MBP_LockWorkerChartSymbol();

   string workerSymbol = G_RuntimeAssignedWorkerSymbol;
   if(workerSymbol == "")
      workerSymbol = GetBaseSymbol(_Symbol);
   if(workerSymbol == "")
      workerSymbol = _Symbol;

   int linkedPositions = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket))
         continue;
      if(!IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;

      string posSymbol = GetBaseSymbol(PositionGetString(POSITION_SYMBOL));
      if(posSymbol == "")
         posSymbol = PositionGetString(POSITION_SYMBOL);
      if(StringCompare(posSymbol, workerSymbol, false) != 0)
         continue;

      linkedPositions++;
   }

   string assignedSymbolsCsv = MBP_GetAssignedWorkerSymbolsCsv();
   string assignedChartSymbol = G_RuntimeAssignedChartSymbol;
   if(assignedChartSymbol == "")
      assignedChartSymbol = ChartSymbol(0);
   string assignmentSignature = G_RuntimeAssignedWorkerSignature;
   if(assignmentSignature == "")
      assignmentSignature = MBP_BuildWorkerAssignmentSignature(workerSymbol, assignedChartSymbol, assignedSymbolsCsv);
   string effectiveState = runtimeState;
   if(effectiveState == "")
      effectiveState = (G_WorkerBootstrapCompleted ? "RUNNING" : "BOOTING");

   bool heartbeatPublished = MBP_WriteWorkerHeartbeatRecord(workerSymbol,
                                                            G_RuntimeCoordinatorKey,
                                                            assignedChartSymbol,
                                                            assignedSymbolsCsv,
                                                            assignmentSignature,
                                                            effectiveState,
                                                            linkedPositions,
                                                            MBP_RuntimeServerNow(),
                                                            ChartID());
   if(!heartbeatPublished)
      return false;

   G_LastWorkerHeartbeatPublishMs = nowMs;
   return true;
}

void MasterPublishWorkerHeartbeat()
{
   string overrideState = G_WorkerHeartbeatStateOverride;
   MasterPublishWorkerHeartbeatState(overrideState, false);
}

bool MasterRuntimeShouldHandleTradeSymbol(const string symbol)
{
   if(IsParallelCoordinatorMode())
      return false;

   if(!IsParallelWorkerMode())
      return true;

   return MBP_RuntimeWorkerOwnsSymbol(symbol);
}

bool MBP_WorkerTradingPausedForCustomChartBuild()
{
   return (IsParallelWorkerMode() &&
           MBP_IsWorkerCustomChartBuildState(G_WorkerHeartbeatStateOverride));
}

bool MBP_IsActiveWorkerSlotSignature(const string signature)
{
   if(signature == "")
      return false;

   for(int i = 0; i < ArraySize(G_WorkerSlots); i++)
   {
      if(StringCompare(G_WorkerSlots[i].assignmentSignature, signature, false) == 0)
         return true;
   }
   return false;
}

void MBP_CloseInactiveWorkerCharts(const string coordinatorKey)
{
   // Reimagined worker ownership rule:
   // the coordinator may clean up charts whose assignment signature is no
   // longer part of the desired worker set, but an active worker is never
   // closed here just because its heartbeat is stale. Synthetic builders can
   // legitimately go quiet while rebuilding or while MT5 is hydrating history.
   // Recovery/replacement is handled by MasterEnsureRuntimeWorkers after the
   // slot lease expires; this function is only a stale-signature janitor.
   long chartId = ChartFirst();
   while(chartId >= 0)
   {
      if(IsStopped() || G_IS_DEINIT)
         return;
      long nextChartId = ChartNext(chartId);
      if(chartId != ChartID())
      {
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string assignedSignature = "";
         datetime assignedAt = 0;
         bool hasAssignment = MBP_ReadWorkerAssignment(chartId,
                                                       assignedSymbol,
                                                       assignedSymbolsCsv,
                                                       assignedChartSymbol,
                                                       assignedCoordinatorKey,
                                                       assignedCoordinatorChartId,
                                                       assignedSignature,
                                                       assignedAt);

         if(hasAssignment && MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, coordinatorKey))
         {
            string closeReason = "";
            bool shouldClose = false;

            // Stale signature: coordinator's slot list no longer contains this assignment
            if(!MBP_IsActiveWorkerSlotSignature(assignedSignature))
            {
               shouldClose = true;
               closeReason = "stale signature " + assignedSignature;
            }

            if(shouldClose)
            {
                if(MBP_ReadWorkerRestoreTemplate(chartId) != "")
                {
                   MBP_RestoreAdoptedExternalChart(chartId);
                   chartId = nextChartId;
                   continue;
                }

               ResetLastError();
               if(ChartClose(chartId))
               {
                  string assignmentFile = MBP_WorkerAssignmentFile(chartId);
                  if(FileIsExist(assignmentFile, FILE_COMMON))
                     FileDelete(assignmentFile, FILE_COMMON);
                  string workerHbFile = MBP_WorkerHeartbeatFile(assignedSymbol, coordinatorKey);
                  if(FileIsExist(workerHbFile, FILE_COMMON))
                     FileDelete(workerHbFile, FILE_COMMON);
                  if(InpV3_EnableSQLiteBridge && V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath))
                     V3_DeleteWorkerStatus(InpV3_SQLitePath, coordinatorKey, assignedSymbol, chartId);
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Closed worker chart ", chartId,
                        " — reason: ", closeReason, ".");
               }
               else if(_LastError == 4102)
               {
                  string assignmentFile = MBP_WorkerAssignmentFile(chartId);
                  if(FileIsExist(assignmentFile, FILE_COMMON))
                     FileDelete(assignmentFile, FILE_COMMON);
                  string workerHbFile = MBP_WorkerHeartbeatFile(assignedSymbol, coordinatorKey);
                  if(FileIsExist(workerHbFile, FILE_COMMON))
                     FileDelete(workerHbFile, FILE_COMMON);
                  if(InpV3_EnableSQLiteBridge && V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath))
                     V3_DeleteWorkerStatus(InpV3_SQLitePath, coordinatorKey, assignedSymbol, chartId);
               }
            }
         }
      }
      chartId = nextChartId;
   }
}

void MasterEnsureRuntimeWorkers()
{
   if(!IsParallelCoordinatorMode() || !MBP_HasCoordinatorLease())
      return;

   ulong nowMs = GetTickCount();
   bool allSlotsHealthy = (ArraySize(G_WorkerSlots) > 0);
   for(int h = 0; h < ArraySize(G_WorkerSlots); h++)
   {
      if(G_WorkerSlots[h].chartId <= 0 || G_WorkerSlots[h].lastHeartbeat <= 0 || G_WorkerSlots[h].warmupShellPendingTemplate)
      {
         allSlotsHealthy = false;
         break;
      }
   }
   uint ensureIntervalMs = allSlotsHealthy
                           ? ((MBP_Gov_PressureState() >= MBP_GOV_PRESSURE_ORANGE) ? 15000 : 8000)
                           : (MBP_EffectiveDataMode() == MBP_DATA_RENKO_V3 ? 1000 : MBP_WORKER_ENSURE_INTERVAL_MS);
   if(G_LastWorkerEnsureMs > 0 && nowMs >= G_LastWorkerEnsureMs && (nowMs - G_LastWorkerEnsureMs) < ensureIntervalMs)
      return;

   G_LastWorkerEnsureMs = nowMs;
   MBP_EnsureWorkerSlots();
   if(ArraySize(G_WorkerSlots) <= 0)
      return;

   string coordinatorKey = MBP_GetActiveCoordinatorKey();
   static ulong s_lastWorkerHousekeepingMs = 0;
   bool runHousekeeping = (!allSlotsHealthy || s_lastWorkerHousekeepingMs == 0 ||
                           nowMs < s_lastWorkerHousekeepingMs ||
                           (nowMs - s_lastWorkerHousekeepingMs) >= 30000);
   if(runHousekeeping)
   {
      s_lastWorkerHousekeepingMs = nowMs;
      MasterReclaimDeadWorkerRenkoV3Feeds();
   }

   if(!MasterSaveWorkerTemplate(false))
      return;

   string templateName = MBP_WorkerTemplateName();
   ENUM_TIMEFRAMES targetPeriod = MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()) ? PERIOD_M1 : (ENUM_TIMEFRAMES)ChartPeriod(0);
   if(runHousekeeping)
      MBP_CloseInactiveWorkerCharts(coordinatorKey);

   // After the close pass, invalidate any slot whose tracked chart is no longer
   // alive. This prevents the ensure loop below from "re-assigning" to a chart
   // that was just closed (it can remain MBP_IsChartAlive for a few seconds
   // while its EA is still deinitializing), which would block opening a fresh one.
   for(int j = 0; j < ArraySize(G_WorkerSlots); j++)
   {
      long tracked = G_WorkerSlots[j].chartId;
      if(tracked > 0 && !MBP_IsChartAlive(tracked))
      {
         string trackedAssignedSymbol = "";
         string trackedAssignedSymbolsCsv = "";
         string trackedAssignedChartSymbol = "";
         string trackedAssignedCoordinatorKey = "";
         long trackedAssignedCoordinatorChartId = 0;
         string trackedAssignedSignature = "";
         datetime trackedAssignedAt = 0;
         bool trackedHasAssignment = MBP_ReadWorkerAssignment(tracked,
                                                              trackedAssignedSymbol,
                                                              trackedAssignedSymbolsCsv,
                                                              trackedAssignedChartSymbol,
                                                              trackedAssignedCoordinatorKey,
                                                              trackedAssignedCoordinatorChartId,
                                                              trackedAssignedSignature,
                                                              trackedAssignedAt);
         bool protectedByLaunchGrace = (trackedHasAssignment &&
                                        MBP_CoordinatorKeyMatchesRuntime(trackedAssignedCoordinatorKey, coordinatorKey) &&
                                        StringCompare(trackedAssignedSignature,
                                                      G_WorkerSlots[j].assignmentSignature,
                                                      false) == 0 &&
                                        MBP_IsWorkerAssignmentInLaunchGrace(trackedAssignedAt,
                                                                           G_WorkerSlots[j].lastLaunchAttemptMs));
         if(!protectedByLaunchGrace)
         {
            bool hadLiveHeartbeat = (G_WorkerSlots[j].lastHeartbeat > 0);
            G_WorkerSlots[j].chartId = 0;
            G_WorkerSlots[j].warmupShellPendingTemplate = false;
            G_WorkerSlots[j].lastHeartbeat = 0;
            if(hadLiveHeartbeat)
               G_WorkerSlots[j].lastLaunchAttemptMs = 0;
         }
      }
   }

   bool refreshedTemplateForSigChange = false;
   for(int i = 0; i < ArraySize(G_WorkerSlots); i++)
   {
      if(IsStopped() || G_IS_DEINIT)
         return;
      string baseSymbol = G_WorkerSlots[i].symbol;
      if(baseSymbol == "")
         continue;

      string workerChartSymbol = G_WorkerSlots[i].chartSymbol;
      if(workerChartSymbol == "")
         workerChartSymbol = baseSymbol;
      const ENUM_MBP_DATA_MODE workerDataMode = MBP_EffectiveDataMode();
      const bool externalAnalysisFeed = MBP_IsExternalCustomAnalysisSymbol(workerChartSymbol);
      if(workerDataMode == MBP_DATA_RENKO_V3 && !externalAnalysisFeed)
      {
         // Create and select the custom analysis symbol only (<1ms; no history
         // build on the Coordinator). The Worker attached directly onto this
         // custom chart builds and pumps its own Renko V3 feed on its thread.
         if(!Worker_EnsureRenkoV3CustomSymbolOnly(baseSymbol, workerChartSymbol))
         {
            G_WorkerSlots[i].lastLaunchAttemptMs = nowMs;
            continue;
         }
      }
      else if(MBP_IsSyntheticDataMode(workerDataMode) && workerDataMode != MBP_DATA_RENKO_V3 && !externalAnalysisFeed)
      {
         // Create and select the custom analysis symbol only (<1ms; no history
         // seed dumped on the Coordinator). The Worker attached to this custom
         // chart builds and pumps its own synthetic feed on its thread.
         if(!Worker_EnsureSyntheticCustomSymbolOnly(baseSymbol, workerChartSymbol, workerDataMode))
         {
            G_WorkerSlots[i].lastLaunchAttemptMs = nowMs;
            continue;
         }
      }

      if(!SymbolSelect(baseSymbol, true))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Worker base symbol selection failed for ", baseSymbol);
         continue;
      }
      if(!SymbolSelect(workerChartSymbol, true))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Worker chart symbol selection failed for ", workerChartSymbol);
         continue;
      }

      long targetChartId = 0;
      bool newlyAssigned = false;
      bool templateRequired = false;
      bool adoptedExternalChart = false;
      string restoreTemplate = "";

      long trackedChartId = G_WorkerSlots[i].chartId;
      if(trackedChartId > 0 && trackedChartId != ChartID() && MBP_IsChartAlive(trackedChartId))
      {
         string trackedChartSymbol = ChartSymbol(trackedChartId);
         if(workerChartSymbol == "" || StringCompare(trackedChartSymbol, workerChartSymbol, false) == 0)
         {
            targetChartId = trackedChartId;
            if(G_WorkerSlots[i].warmupShellPendingTemplate)
               templateRequired = true;
         }
      }

      if(targetChartId <= 0 && trackedChartId > 0 && trackedChartId != ChartID())
      {
         datetime trackedHeartbeat = 0;
         long trackedHeartbeatChartId = 0;
         string trackedHeartbeatSymbolsCsv = "";
         string trackedHeartbeatSignature = "";
         string trackedHeartbeatState = "";
         if(MBP_ReadWorkerHeartbeat(baseSymbol,
                                    coordinatorKey,
                                    trackedHeartbeat,
                                    trackedHeartbeatChartId,
                                    trackedHeartbeatSymbolsCsv,
                                    trackedHeartbeatSignature,
                                    trackedHeartbeatState) &&
            trackedHeartbeatChartId == trackedChartId &&
            MBP_WorkerHeartbeatSignatureMatches(trackedHeartbeatSignature, G_WorkerSlots[i].assignmentSignature) &&
            MBP_IsWorkerHeartbeatFreshForState(trackedHeartbeat, trackedHeartbeatState) &&
            MBP_IsWorkerHeartbeatGraceState(trackedHeartbeatState))
         {
            G_WorkerSlots[i].lastHeartbeat = trackedHeartbeat;
            if(StringCompare(G_WorkerSlots[i].lastLoggedHeartbeatState, trackedHeartbeatState, false) != 0)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Coordinator holding worker slot ", i,
                     " for ", G_WorkerSlots[i].symbolsCsv,
                     " on chart ", trackedChartId,
                     " while heartbeat=", trackedHeartbeatState, ".");
               G_WorkerSlots[i].lastLoggedChartId = trackedChartId;
               G_WorkerSlots[i].lastLoggedHeartbeatState = trackedHeartbeatState;
            }
            continue;
         }

         string trackedAssignedSymbol = "";
         string trackedAssignedSymbolsCsv = "";
         string trackedAssignedChartSymbol = "";
         string trackedAssignedCoordinatorKey = "";
         long trackedAssignedCoordinatorChartId = 0;
         string trackedAssignedSignature = "";
         datetime trackedAssignedAt = 0;
         bool trackedHasAssignment = MBP_ReadWorkerAssignment(trackedChartId,
                                                              trackedAssignedSymbol,
                                                              trackedAssignedSymbolsCsv,
                                                              trackedAssignedChartSymbol,
                                                              trackedAssignedCoordinatorKey,
                                                              trackedAssignedCoordinatorChartId,
                                                              trackedAssignedSignature,
                                                              trackedAssignedAt);
         if(trackedHasAssignment &&
            MBP_CoordinatorKeyMatchesRuntime(trackedAssignedCoordinatorKey, coordinatorKey) &&
            StringCompare(trackedAssignedSignature, G_WorkerSlots[i].assignmentSignature, false) == 0 &&
            MBP_IsWorkerAssignmentInLaunchGrace(trackedAssignedAt, G_WorkerSlots[i].lastLaunchAttemptMs))
         {
            if(StringCompare(G_WorkerSlots[i].lastLoggedHeartbeatState, "LAUNCH_GRACE", false) != 0)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Coordinator holding worker slot ", i,
                     " for ", G_WorkerSlots[i].symbolsCsv,
                     " on chart ", trackedChartId,
                     " during launch grace.");
               G_WorkerSlots[i].lastLoggedChartId = trackedChartId;
               G_WorkerSlots[i].lastLoggedHeartbeatState = "LAUNCH_GRACE";
            }
            continue;
         }
      }

      if(targetChartId <= 0)
      {
         long assignedChartId = MBP_FindAssignedWorkerChart(baseSymbol,
                                                            coordinatorKey,
                                                            G_WorkerSlots[i].assignmentSignature,
                                                            ChartID());
         if(assignedChartId > 0 && assignedChartId != ChartID() && MBP_IsChartAlive(assignedChartId))
            targetChartId = assignedChartId;
      }

      if(targetChartId <= 0)
      {
         long protectedChartId = MBP_FindProtectedWorkerChartBySymbol(workerChartSymbol,
                                                                      baseSymbol,
                                                                      coordinatorKey,
                                                                      G_WorkerSlots[i].assignmentSignature,
                                                                      ChartID());
         if(protectedChartId > 0 && MBP_IsChartAlive(protectedChartId))
            targetChartId = protectedChartId;
      }

      if(targetChartId <= 0)
      {
         // If the live analysis feed is an external custom symbol and its chart
         // is already open, attach or reclaim the worker on that exact chart
         // instead of opening a duplicate. Skip rapid re-probing on busy charts.
         if((workerDataMode == MBP_DATA_LIVE || externalAnalysisFeed ||
             (workerDataMode == MBP_DATA_RENKO_V3 && MBP_RenkoV3ExternalSymbol(workerChartSymbol))) &&
            workerChartSymbol != baseSymbol &&
            (bool)SymbolInfoInteger(workerChartSymbol, SYMBOL_CUSTOM))
         {
            if(G_WorkerSlots[i].lastLaunchAttemptMs > 0 &&
               nowMs >= G_WorkerSlots[i].lastLaunchAttemptMs &&
               (nowMs - G_WorkerSlots[i].lastLaunchAttemptMs) < 8000)
               continue;

            bool hasBusyExternalChart = false;
            bool hasOwnEAOnExternal = false;
            long existingExternalChart = MBP_FindOpenExternalCustomChart(workerChartSymbol,
                                                                         ChartID(),
                                                                         hasBusyExternalChart,
                                                                         hasOwnEAOnExternal,
                                                                         coordinatorKey,
                                                                         G_WorkerSlots[i].assignmentSignature);
            if(existingExternalChart > 0)
            {
               string existingRestore = MBP_ReadWorkerRestoreTemplate(existingExternalChart);
               string backupTemplate = (existingRestore != "")
                                       ? existingRestore
                                       : MBP_ExternalChartRestoreTemplateName(existingExternalChart);
               if(hasOwnEAOnExternal)
               {
                  targetChartId = existingExternalChart;
                  templateRequired = true;
                  adoptedExternalChart = true;
                  restoreTemplate = backupTemplate;
                  G_WorkerSlots[i].adoptedExternalChart = true;
                  G_WorkerSlots[i].restoreTemplate = backupTemplate;
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                     Print(EmojiBrain(), " Coordinator reclaiming external custom chart ",
                           workerChartSymbol, " chart=", targetChartId,
                           " carrying leftover SynaptixPrime instance (restore_tpl=", backupTemplate, ").");
               }
               else
               {
                  ResetLastError();
                  if(ChartSaveTemplate(existingExternalChart, backupTemplate))
                  {
                     targetChartId = existingExternalChart;
                     templateRequired = true;
                     adoptedExternalChart = true;
                     restoreTemplate = backupTemplate;
                     G_WorkerSlots[i].adoptedExternalChart = true;
                     G_WorkerSlots[i].restoreTemplate = backupTemplate;
                     if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                        Print(EmojiBrain(), " Coordinator adopting existing external custom chart ",
                              workerChartSymbol, " chart=", targetChartId,
                              "; saved chart template=", backupTemplate, ".");
                  }
                  else if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                     Print(EmojiWarning(), " Existing custom chart ", workerChartSymbol,
                           " found on chart ", existingExternalChart,
                           " but its template could not be saved (error=", _LastError,
                           "); refusing to overwrite it.");
                  if(existingExternalChart > 0 && restoreTemplate == "")
                     continue;
               }
            }
            else if(hasBusyExternalChart)
            {
               G_WorkerSlots[i].lastLaunchAttemptMs = nowMs;
               bool logBusy = (G_WorkerSlots[i].lastNoHeartbeatWarningMs == 0 ||
                               nowMs < G_WorkerSlots[i].lastNoHeartbeatWarningMs ||
                               nowMs - G_WorkerSlots[i].lastNoHeartbeatWarningMs >= 30000);
               if(logBusy && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               {
                  G_WorkerSlots[i].lastNoHeartbeatWarningMs = nowMs;
                  Print(EmojiWarning(), " Existing custom chart ", workerChartSymbol,
                        " is temporarily unavailable because an external EA is attached to that exact chart.");
               }
               continue;
            }
         }
      }

      if(targetChartId <= 0)
      {
         long reusableChartId = MBP_FindReusableChartBySymbol(workerChartSymbol, ChartID());
         if(reusableChartId > 0 && MBP_IsChartAlive(reusableChartId))
         {
            targetChartId = reusableChartId;
            templateRequired = true;
         }
      }

      if(targetChartId <= 0)
      {
         // Throttle: don't open a new chart within the launch grace window.
         // This prevents rapid open/close churn when a worker is repeatedly killed
         // before it can publish its first heartbeat (e.g. during history replay).
         if(G_WorkerSlots[i].lastLaunchAttemptMs > 0 &&
            (nowMs - G_WorkerSlots[i].lastLaunchAttemptMs) < MBP_WORKER_CHART_OPEN_COOLDOWN_MS)
         {
            continue;
         }

         // The template was saved once for the current signature above. Reuse
         // it for each worker instead of serializing the same coordinator chart
         // again before every ChartOpen. A missing file still triggers a rebuild.
         if(!MasterSaveWorkerTemplate(false))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Worker launch skipped for ", baseSymbol,
                  " because the worker template could not be rebuilt.");
            G_WorkerSlots[i].lastLaunchAttemptMs = nowMs;
            continue;
         }
         templateName = MBP_WorkerTemplateName();

         ENUM_TIMEFRAMES workerTargetPeriod = externalAnalysisFeed ? PERIOD_M1 : targetPeriod;
         targetChartId = ChartOpen(workerChartSymbol, workerTargetPeriod);
         newlyAssigned = true;
         templateRequired = true;
      }

      if(targetChartId <= 0 || targetChartId == ChartID())
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Worker launch skipped for ", baseSymbol, " because no safe chart target was available.");
         continue;
      }

      if(newlyAssigned && !MBP_WaitForChartTargetReady(targetChartId, workerChartSymbol, 1500))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Worker chart target is still settling for ", baseSymbol,
               " on chart ", targetChartId, ". Keeping this chart assigned.");
      }

      if(newlyAssigned || templateRequired)
         ApplyChartStyles(targetChartId);

      string targetAssignedSymbol = "";
      string targetAssignedSymbolsCsv = "";
      string targetAssignedChartSymbol = "";
      string targetAssignedCoordinatorKey = "";
      long targetAssignedCoordinatorChartId = 0;
      string targetAssignedSignature = "";
      datetime targetAssignedAt = 0;
      bool targetHadAssignment = MBP_ReadWorkerAssignment(targetChartId,
                                                          targetAssignedSymbol,
                                                          targetAssignedSymbolsCsv,
                                                          targetAssignedChartSymbol,
                                                          targetAssignedCoordinatorKey,
                                                          targetAssignedCoordinatorChartId,
                                                          targetAssignedSignature,
                                                          targetAssignedAt);
      bool targetCoordinatorMatches = (targetHadAssignment &&
                                       MBP_CoordinatorKeyMatchesRuntime(targetAssignedCoordinatorKey, coordinatorKey));
      // A worker assignment is scoped to the coordinator chart lease as well
      // as its channel. If the coordinator chart was reinitialized or recovered,
      // restamp the existing worker instead of leaving it permanently in
      // basket-management-only mode against the previous chart id.
      bool targetCoordinatorChartMatches = (targetHadAssignment &&
                                            targetAssignedCoordinatorChartId == ChartID());
      bool targetSignatureMatches = (targetHadAssignment &&
                                     targetAssignedSignature != "" &&
                                     StringCompare(targetAssignedSignature,
                                                   G_WorkerSlots[i].assignmentSignature,
                                                   false) == 0);
      bool targetSymbolsMatch = (targetHadAssignment &&
                                 StringCompare(targetAssignedSymbolsCsv,
                                               G_WorkerSlots[i].symbolsCsv,
                                               false) == 0);
      bool targetChartSymbolMatches = (targetHadAssignment &&
                                       StringCompare(targetAssignedChartSymbol,
                                                     workerChartSymbol,
                                                     false) == 0);
      bool needsAssignmentStamp = (newlyAssigned ||
                                   !targetHadAssignment ||
                                   !targetCoordinatorMatches ||
                                   !targetCoordinatorChartMatches ||
                                   !targetSignatureMatches ||
                                   !targetSymbolsMatch ||
                                   !targetChartSymbolMatches);

      if(needsAssignmentStamp &&
         !MBP_WriteWorkerAssignment(targetChartId,
                                    G_WorkerSlots[i].symbol,
                                    G_WorkerSlots[i].symbolsCsv,
                                    workerChartSymbol,
                                    coordinatorKey,
                                    G_WorkerSlots[i].assignmentSignature,
                                     i,
                                     restoreTemplate != "" ? restoreTemplate : MBP_ReadWorkerRestoreTemplate(targetChartId)))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Failed to stamp worker assignment for ", baseSymbol, " on chart ", targetChartId);
         continue;
      }

      if(targetHadAssignment && !targetSignatureMatches)
      {
         if(!refreshedTemplateForSigChange)
         {
            if(MasterSaveWorkerTemplate(true))
               templateName = MBP_WorkerTemplateName();
            refreshedTemplateForSigChange = true;
         }
         templateRequired = true;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("%s Worker chart %I64d for %s config signature changed (%s -> %s); reapplying worker template.",
                        EmojiBrain(), targetChartId, baseSymbol, targetAssignedSignature, G_WorkerSlots[i].assignmentSignature);
      }

      bool cachedTargetHbValid = false;
      datetime cachedHbTime = 0;
      string cachedHbState = "";
      if(!templateRequired)
      {
         datetime targetHeartbeat = 0;
         long targetHeartbeatChartId = 0;
         string targetHeartbeatSymbolsCsv = "";
         string targetHeartbeatSignature = "";
         string targetHeartbeatState = "";
         bool targetHeartbeatOk = MBP_ReadWorkerHeartbeat(baseSymbol,
                                                          coordinatorKey,
                                                          targetHeartbeat,
                                                          targetHeartbeatChartId,
                                                          targetHeartbeatSymbolsCsv,
                                                          targetHeartbeatSignature,
                                                          targetHeartbeatState) &&
                                  targetHeartbeatChartId == targetChartId &&
                                  MBP_WorkerHeartbeatSignatureMatches(targetHeartbeatSignature,
                                                                      G_WorkerSlots[i].assignmentSignature) &&
                                  MBP_IsWorkerHeartbeatFreshForState(targetHeartbeat, targetHeartbeatState);
         if(targetHeartbeatOk)
         {
            cachedTargetHbValid = true;
            cachedHbTime = targetHeartbeat;
            cachedHbState = targetHeartbeatState;
         }
         bool targetInLaunchGrace = targetHadAssignment &&
                                    MBP_IsWorkerAssignmentInLaunchGrace(targetAssignedAt,
                                                                        G_WorkerSlots[i].lastLaunchAttemptMs);
         bool targetNoEaInGrace = targetHadAssignment &&
                                  MBP_IsWorkerNoEaInGrace(targetAssignedAt,
                                                          G_WorkerSlots[i].lastLaunchAttemptMs);
         bool hasOwnEaOnTarget = (targetHeartbeatOk || targetNoEaInGrace)
                                 ? true
                                 : MBP_ChartHasOwnExpertAttached(targetChartId);

         if(!hasOwnEaOnTarget && !targetHeartbeatOk && !targetNoEaInGrace)
         {
            if(workerChartSymbol != baseSymbol &&
               (bool)SymbolInfoInteger(workerChartSymbol, SYMBOL_CUSTOM) &&
               (externalAnalysisFeed || MBP_RenkoV3ExternalSymbol(workerChartSymbol)) &&
               restoreTemplate == "" && MBP_ReadWorkerRestoreTemplate(targetChartId) == "")
            {
               string backupTpl = MBP_ExternalChartRestoreTemplateName(targetChartId);
               ResetLastError();
               if(ChartSaveTemplate(targetChartId, backupTpl))
               {
                  restoreTemplate = backupTpl;
                  adoptedExternalChart = true;
                  G_WorkerSlots[i].adoptedExternalChart = true;
                  G_WorkerSlots[i].restoreTemplate = backupTpl;
               }
               else
               {
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                     Print(EmojiWarning(), " Worker chart ", targetChartId, " for ", baseSymbol,
                           " has no attached EA and its template could not be saved (error=", _LastError, "); skipping.");
                  continue;
               }
            }
            templateRequired = true;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print(EmojiWarning(), " Worker chart ", targetChartId,
                     " for ", baseSymbol,
                     " has no attached EA; applying worker template.");
         }
         else if(targetHeartbeatOk)
            G_WorkerSlots[i].lastNoHeartbeatWarningMs = 0;
         else if(!targetInLaunchGrace)
         {
            bool retryDue = (G_WorkerSlots[i].lastLaunchAttemptMs == 0 ||
                             nowMs < G_WorkerSlots[i].lastLaunchAttemptMs ||
                             (nowMs - G_WorkerSlots[i].lastLaunchAttemptMs) >= MBP_WORKER_TEMPLATE_RETRY_MS);
            if(retryDue)
            {
               // An assignment with no heartbeat past launch grace is an
               // orphaned worker lease. Reapply the current worker template,
               // with a five-minute retry interval, instead of waiting forever.
               templateRequired = true;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Worker chart ", targetChartId,
                     " for ", baseSymbol,
                     " has a stale assignment with no heartbeat; reapplying worker template.");
            }
            else if(G_WorkerSlots[i].lastNoHeartbeatWarningMs == 0 ||
                    nowMs < G_WorkerSlots[i].lastNoHeartbeatWarningMs ||
                    (nowMs - G_WorkerSlots[i].lastNoHeartbeatWarningMs) >= 30000)
            {
               G_WorkerSlots[i].lastNoHeartbeatWarningMs = nowMs;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Worker chart ", targetChartId,
                     " for ", baseSymbol,
                     " has no live heartbeat; waiting for recovery retry cooldown.");
            }
         }
      }

      if(templateRequired)
      {
         MBP_WriteWorkerLaunchMarker(targetChartId);
         if(!MasterApplyWorkerTemplateWithRecovery(targetChartId, baseSymbol, templateName))
         {
            MBP_ClearWorkerLaunchMarker(targetChartId);
            string assignmentFile = MBP_WorkerAssignmentFile(targetChartId);
            if(FileIsExist(assignmentFile, FILE_COMMON))
               FileDelete(assignmentFile, FILE_COMMON);
            if(adoptedExternalChart)
               ChartApplyTemplate(targetChartId, restoreTemplate);
            else if(newlyAssigned && MBP_IsChartAlive(targetChartId))
               ChartClose(targetChartId);
            G_WorkerSlots[i].lastLaunchAttemptMs = nowMs;
            continue;
         }
         G_WorkerSlots[i].warmupShellPendingTemplate = false;
      }

      G_WorkerSlots[i].chartId = targetChartId;
      if(restoreTemplate == "")
         restoreTemplate = MBP_ReadWorkerRestoreTemplate(targetChartId);
      G_WorkerSlots[i].adoptedExternalChart = (restoreTemplate != "");
      G_WorkerSlots[i].restoreTemplate = restoreTemplate;
      if(newlyAssigned || templateRequired)
      {
         G_WorkerSlots[i].lastLaunchAttemptMs = nowMs;
         ScheduleMasterHostVisibilityHeal(5000);
         RestoreMasterHostChartFocus();
      }

      datetime heartbeat = 0;
      long heartbeatChartId = 0;
      string heartbeatSymbolsCsv = "";
      string heartbeatSignature = "";
      string heartbeatState = "";
      bool hasHeartbeat = false;
      if(cachedTargetHbValid)
      {
         hasHeartbeat = true;
         heartbeat = cachedHbTime;
         heartbeatChartId = targetChartId;
         heartbeatState = cachedHbState;
      }
      else
      {
         hasHeartbeat = MBP_ReadWorkerHeartbeat(baseSymbol,
                                                coordinatorKey,
                                                heartbeat,
                                                heartbeatChartId,
                                                heartbeatSymbolsCsv,
                                                heartbeatSignature,
                                                heartbeatState);
         if(hasHeartbeat && heartbeatChartId > 0 && heartbeatChartId != targetChartId)
            hasHeartbeat = false;
         if(hasHeartbeat &&
            !MBP_WorkerHeartbeatSignatureMatches(heartbeatSignature, G_WorkerSlots[i].assignmentSignature))
            hasHeartbeat = false;
         if(hasHeartbeat && !MBP_IsWorkerHeartbeatFreshForState(heartbeat, heartbeatState))
            hasHeartbeat = false;
      }
      if(hasHeartbeat)
      {
         G_WorkerSlots[i].warmupShellPendingTemplate = false;
         G_WorkerSlots[i].lastHeartbeat = heartbeat;
         if(StringCompare(heartbeatState, "RUNNING", false) == 0 &&
            (newlyAssigned || templateRequired ||
             StringCompare(G_WorkerSlots[i].lastLoggedHeartbeatState, "RUNNING", false) != 0))
         {
            MBP_CloseDuplicateWorkerChartsForChartSymbol(workerChartSymbol,
                                                         coordinatorKey,
                                                         targetChartId,
                                                         ChartID());
         }
      }

      string loggedHeartbeatState = hasHeartbeat ? heartbeatState : "";
      bool shouldLogAssignment = (newlyAssigned ||
                                  templateRequired ||
                                  needsAssignmentStamp ||
                                  G_WorkerSlots[i].lastLoggedChartId != targetChartId ||
                                  StringCompare(G_WorkerSlots[i].lastLoggedHeartbeatState,
                                                loggedHeartbeatState,
                                                false) != 0);
      if(shouldLogAssignment)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         {
            string workerStatus = "chart assigned; waiting for worker heartbeat";
            if(hasHeartbeat)
               workerStatus = "worker heartbeat=" + heartbeatState;
            Print(EmojiBrain(), " Coordinator worker slot ", i,
                  " target=", G_WorkerSlots[i].symbolsCsv,
                  " chart=", targetChartId, " (", workerChartSymbol,
                  ") status=", workerStatus, ".");
         }
         G_WorkerSlots[i].lastLoggedChartId = targetChartId;
         G_WorkerSlots[i].lastLoggedHeartbeatState = loggedHeartbeatState;
      }
   }
}

void ShadowMaster_Supervise(const bool forceLaunch = false)
{
   if(!ShadowMaster_IsAiRuntimeEnabled() || !ShadowMaster_ShouldOwnRuntime())
      return;

   ulong nowMs = GetTickCount();
   if(!forceLaunch && (nowMs - G_LastShadowSupervisorCheckMs) < 30000)
      return;

   G_LastShadowSupervisorCheckMs = nowMs;
   ShadowMaster_WriteRuntimeConfig(forceLaunch);

   datetime heartbeat = 0;
   string state = "";
   bool hasHeartbeat = ShadowMaster_ReadHeartbeat(heartbeat, state);
   datetime nowGmt = TimeGMT();
   int heartbeatAgeSec = (hasHeartbeat && nowGmt >= heartbeat) ? (int)(nowGmt - heartbeat) : 0;
   bool heartbeatFresh = (hasHeartbeat && heartbeat > 0 && nowGmt > 0 &&
                          nowGmt >= heartbeat && heartbeatAgeSec <= 180);

   static string lastLoggedState = "";
   static bool lastLoggedFresh = false;
   static ulong lastShadowStatusLogMs = 0;
   bool stateChanged = (StringCompare(lastLoggedState, state, false) != 0 ||
                        lastLoggedFresh != heartbeatFresh);
   if(stateChanged || nowMs - lastShadowStatusLogMs >= 60000)
   {
      if(hasHeartbeat)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " ShadowMaster monitor: state=", (state != "" ? state : "UNKNOWN"),
               " heartbeat_age=", heartbeatAgeSec, "s fresh=", (heartbeatFresh ? "true" : "false"), ".");
      }
      else
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " ShadowMaster monitor: no runtime status yet. Waiting for ",
               ShadowMaster_RuntimeStatusFileName(), ".");
      }
      lastLoggedState = state;
      lastLoggedFresh = heartbeatFresh;
      lastShadowStatusLogMs = nowMs;
   }

   if(heartbeatFresh)
   {
      MarkShadowMasterPulse(true, "Shadow runtime: " + ((state != "") ? state : "alive"));
      return;
   }

   const ulong shadowLaunchCooldownMs = 900000;
   if(!forceLaunch && G_LastShadowLaunchAttemptMs > 0 &&
      (nowMs - G_LastShadowLaunchAttemptMs) < shadowLaunchCooldownMs)
   {
      MarkShadowMasterPulse(false, "Shadow runtime boot pending");
      return;
   }

   string runtimePath = ShadowMaster_GetRuntimeConfigPath();
   if(!ShadowMaster_WriteRuntimeConfig(true))
      return;

   // CRITICAL: stamp the launch attempt BEFORE invoking the launcher. Whether the
   // .exe is healthy or not, we should engage the 15-min cooldown so a broken
   // binary (LFS pointer, stub, etc.) doesn't trigger relaunch every 30 seconds.
   // Previously this was set only on success, so any persistent launch failure
   // produced a continuous spam of "Starting standalone ShadowMaster..." lines.
   G_LastShadowLaunchAttemptMs = nowMs;

   ulong launchStart=GetTickCount64();
   if(G_AIBridge.BootShadowMaster(runtimePath))
      MarkShadowMasterPulse(false, "Shadow runtime launch requested");
   else
      MarkShadowMasterPulse(false, "Shadow runtime launch failed (see log for details)");
   RecordEventDuration(4,launchStart);
}

bool SmartHedge_IsEnabled()
{
   return (InpEnableSmartHedge && UseTrailing && IsBridgeRuntimeEnabled());
}

double SmartHedge_GetTicketNetPnl(const ulong masterTicket)
{
   if(masterTicket == 0 || !PositionSelectByTicket(masterTicket))
      return 0.0;

   return PositionGetDouble(POSITION_PROFIT) +
          PositionGetDouble(POSITION_SWAP) +
          GetPositionCommission(PositionGetInteger(POSITION_IDENTIFIER));
}

int SmartHedge_FindProtectedTicketIndex(const ulong masterTicket)
{
   for(int i = 0; i < ArraySize(G_SmartHedgeProtectedTrades); i++)
   {
      if(G_SmartHedgeProtectedTrades[i].masterTicket == masterTicket)
         return i;
   }

   return -1;
}

bool SmartHedge_IsProtectedTicket(const ulong masterTicket)
{
   return (SmartHedge_FindProtectedTicketIndex(masterTicket) >= 0);
}

void SmartHedge_RegisterProtectedTicket(const int symbolIndex, const ulong masterTicket, const double baselinePnl = EMPTY_VALUE)
{
   if(masterTicket == 0)
      return;

   double currentPnl = baselinePnl;
   if(currentPnl == EMPTY_VALUE)
      currentPnl = SmartHedge_GetTicketNetPnl(masterTicket);

   int idx = SmartHedge_FindProtectedTicketIndex(masterTicket);
   if(idx < 0)
   {
      idx = ArraySize(G_SmartHedgeProtectedTrades);
      ArrayResize(G_SmartHedgeProtectedTrades, idx + 1);
      G_SmartHedgeProtectedTrades[idx].masterTicket = masterTicket;
      G_SmartHedgeProtectedTrades[idx].totalBaselinePnl = currentPnl;
      G_SmartHedgeProtectedTrades[idx].dailyBaselinePnl = currentPnl;
      G_SmartHedgeProtectedTrades[idx].lastSeenPnl = currentPnl;
      G_SmartHedgeProtectedTrades[idx].releasedAt = TimeCurrent();
      G_SmartHedgeProtectedTrades[idx].basketId = 0;
      G_SmartHedgeProtectedTrades[idx].baseSymbol = "";
   }
   else
   {
      G_SmartHedgeProtectedTrades[idx].lastSeenPnl = currentPnl;
   }

   if(symbolIndex >= 0 && symbolIndex < ArraySize(SymbolData))
   {
      G_SmartHedgeProtectedTrades[idx].basketId = SymbolData[symbolIndex].BasketId;
      G_SmartHedgeProtectedTrades[idx].baseSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   }
   else if(PositionSelectByTicket(masterTicket))
   {
      G_SmartHedgeProtectedTrades[idx].baseSymbol = PositionGetString(POSITION_SYMBOL);
   }
}

void SmartHedge_ReconcileProtectedTrades()
{
   for(int i = ArraySize(G_SmartHedgeProtectedTrades) - 1; i >= 0; i--)
   {
      ulong masterTicket = G_SmartHedgeProtectedTrades[i].masterTicket;
      if(masterTicket > 0 && PositionSelectByTicket(masterTicket))
      {
         G_SmartHedgeProtectedTrades[i].lastSeenPnl = SmartHedge_GetTicketNetPnl(masterTicket);
         continue;
      }

      G_SmartHedgeClosedTotalAdjustment += (G_SmartHedgeProtectedTrades[i].lastSeenPnl - G_SmartHedgeProtectedTrades[i].totalBaselinePnl);
      G_SmartHedgeClosedDailyAdjustment += (G_SmartHedgeProtectedTrades[i].lastSeenPnl - G_SmartHedgeProtectedTrades[i].dailyBaselinePnl);

      int size = ArraySize(G_SmartHedgeProtectedTrades);
      for(int j = i; j < size - 1; j++)
         G_SmartHedgeProtectedTrades[j] = G_SmartHedgeProtectedTrades[j + 1];
      ArrayResize(G_SmartHedgeProtectedTrades, size - 1);
   }
}

void SmartHedge_ResetDailyBaselines()
{
   G_SmartHedgeClosedDailyAdjustment = 0.0;

   for(int i = 0; i < ArraySize(G_SmartHedgeProtectedTrades); i++)
   {
      double currentPnl = SmartHedge_GetTicketNetPnl(G_SmartHedgeProtectedTrades[i].masterTicket);
      G_SmartHedgeProtectedTrades[i].dailyBaselinePnl = currentPnl;
      G_SmartHedgeProtectedTrades[i].lastSeenPnl = currentPnl;
   }
}

void SmartHedge_RebaselineAllBaselines()
{
   G_SmartHedgeClosedTotalAdjustment = 0.0;
   G_SmartHedgeClosedDailyAdjustment = 0.0;

   for(int i = 0; i < ArraySize(G_SmartHedgeProtectedTrades); i++)
   {
      double currentPnl = SmartHedge_GetTicketNetPnl(G_SmartHedgeProtectedTrades[i].masterTicket);
      G_SmartHedgeProtectedTrades[i].totalBaselinePnl = currentPnl;
      G_SmartHedgeProtectedTrades[i].dailyBaselinePnl = currentPnl;
      G_SmartHedgeProtectedTrades[i].lastSeenPnl = currentPnl;
   }
}

void SmartHedge_ResetAll()
{
   ArrayResize(G_SmartHedgeProtectedTrades, 0);
   G_SmartHedgeClosedTotalAdjustment = 0.0;
   G_SmartHedgeClosedDailyAdjustment = 0.0;

   for(int i = 0; i < ArraySize(SymbolData); i++)
      SmartHedge_ResetSymbol(i);
}

void SmartHedge_ResetSymbol(const int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;

   SymbolData[symbolIndex].SmartHedgeFirstLockSeen = false;
   SymbolData[symbolIndex].SmartHedgeReleased = false;
   SymbolData[symbolIndex].SmartHedgeReleasedAt = 0;
}

int Master_FindSymbolIndexForBridgeTrade(const string baseSymbol, const string comment, const int fallbackIndex = -1)
{
   int basketId = ExtractBasketId(comment);
   if(basketId >= 0)
   {
      for(int i = 0; i < ArraySize(SymbolData); i++)
      {
         if(StringCompare(GetBaseSymbol(SymbolData[i].symbol), baseSymbol, false) != 0)
            continue;
         if(SymbolData[i].BasketId == basketId)
            return i;
      }
   }

   if(fallbackIndex >= 0 && fallbackIndex < ArraySize(SymbolData))
   {
      if(StringCompare(GetBaseSymbol(SymbolData[fallbackIndex].symbol), baseSymbol, false) == 0)
         return fallbackIndex;
   }

   return GetPrimarySymbolIndexByBase(baseSymbol, false);
}

void SmartHedge_QueueSlaveClose(const ulong masterTicket, const string baseSymbol)
{
   if(!IsBridgeRuntimeEnabled())
      return;

   if(masterTicket == 0)
      return;

   if(Master_HasRecentBridgeSignal(masterTicket, 2))
      return;

   HedgeSignal signal;
   ZeroMemory(signal);
   signal.time_msc = GetTickCount();
   signal.ticket = masterTicket;
   signal.action = 2;
   StringToCharArray(baseSymbol, signal.symbol);

   Master_RememberBridgeSignal(masterTicket, signal.action);

   int qSize = ArraySize(G_SignalQueue);
   ArrayResize(G_SignalQueue, qSize + 1);
   G_SignalQueue[qSize] = signal;
}

bool SmartHedge_ShouldBypassSlaveForSymbol(const int symbolIndex)
{
   return (SmartHedge_IsEnabled() &&
           symbolIndex >= 0 &&
           symbolIndex < ArraySize(SymbolData) &&
           SymbolData[symbolIndex].SmartHedgeReleased);
}

void SmartHedge_ReleaseSequence(const int symbolIndex, const string reason)
{
   if(!SmartHedge_IsEnabled() || symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(SymbolData[symbolIndex].SmartHedgeReleased)
      return;

   string baseSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   int protectedCount = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong masterTicket = PositionGetTicket(i);
      if(!PositionSelectByTicket(masterTicket))
         continue;
      if(!IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(StringCompare(PositionGetString(POSITION_SYMBOL), baseSymbol, false) != 0)
         continue;

      string comment = PositionGetString(POSITION_COMMENT);
      if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
         continue;

      double baselinePnl = SmartHedge_GetTicketNetPnl(masterTicket);
      SmartHedge_RegisterProtectedTicket(symbolIndex, masterTicket, baselinePnl);
      SmartHedge_QueueSlaveClose(masterTicket, baseSymbol);
      protectedCount++;
   }

   SymbolData[symbolIndex].SmartHedgeFirstLockSeen = true;
   SymbolData[symbolIndex].SmartHedgeReleased = true;
   SymbolData[symbolIndex].SmartHedgeReleasedAt = TimeCurrent();

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Smart hedge released for %s | basket=%d | scope=%s | protected_tickets=%d",
               baseSymbol,
               MathMax(1, SymbolData[symbolIndex].BasketId),
               reason,
               protectedCount);
}

void SmartHedge_OnProtectedStopMove(const int symbolIndex, const bool isBasket)
{
   if(!SmartHedge_IsEnabled() || symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(SymbolData[symbolIndex].SmartHedgeReleased)
      return;

   if(!SymbolData[symbolIndex].SmartHedgeFirstLockSeen)
   {
      SymbolData[symbolIndex].SmartHedgeFirstLockSeen = true;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Smart hedge armed for %s after the first protected %s SL move.",
                  GetBaseSymbol(SymbolData[symbolIndex].symbol),
                  (isBasket ? "basket" : "master"));
      return;
   }

   SmartHedge_ReleaseSequence(symbolIndex, (isBasket ? "basket" : "master"));
}

void SmartHedge_ApplyPnLAdjustments(double &totalPnL, double &dailyPnL)
{
   if(ArraySize(G_SmartHedgeProtectedTrades) == 0 &&
      G_SmartHedgeClosedTotalAdjustment == 0.0 &&
      G_SmartHedgeClosedDailyAdjustment == 0.0)
      return;

   double liveTotalAdjustment = 0.0;
   double liveDailyAdjustment = 0.0;

   for(int i = 0; i < ArraySize(G_SmartHedgeProtectedTrades); i++)
   {
      ulong masterTicket = G_SmartHedgeProtectedTrades[i].masterTicket;
      if(masterTicket == 0 || !PositionSelectByTicket(masterTicket))
         continue;

      double currentPnl = SmartHedge_GetTicketNetPnl(masterTicket);
      G_SmartHedgeProtectedTrades[i].lastSeenPnl = currentPnl;
      liveTotalAdjustment += (currentPnl - G_SmartHedgeProtectedTrades[i].totalBaselinePnl);
      liveDailyAdjustment += (currentPnl - G_SmartHedgeProtectedTrades[i].dailyBaselinePnl);
   }

   totalPnL -= (G_SmartHedgeClosedTotalAdjustment + liveTotalAdjustment);
   dailyPnL -= (G_SmartHedgeClosedDailyAdjustment + liveDailyAdjustment);
}

void EnsureEntryGateDiagnosticCapacity(int requiredSize = -1)
{
   int targetSize = requiredSize;
   if(targetSize < 0)
      targetSize = ArraySize(SymbolData);
   if(targetSize < 0)
      targetSize = 0;

   int currentSize = ArraySize(G_EntryGateReason);
   if(currentSize >= targetSize)
      return;

   ArrayResize(G_EntryGateReason, targetSize);
   ArrayResize(G_EntryGateMessage, targetSize);

   for(int i = currentSize; i < targetSize; i++)
   {
      G_EntryGateReason[i] = ENTRY_GATE_UNKNOWN;
      G_EntryGateMessage[i] = "Waiting for setup";
   }
}

void ResetEntryGateDiagnostics()
{
   ArrayResize(G_EntryGateReason, 0);
   ArrayResize(G_EntryGateMessage, 0);
   EnsureEntryGateDiagnosticCapacity();
}

string EntryGateReasonToText(ENUM_ENTRY_GATE_REASON reason)
{
   switch(reason)
   {
      case ENTRY_GATE_READY: return "Ready to trade";
      case ENTRY_GATE_NO_SYMBOLS: return "No symbols configured";
      case ENTRY_GATE_NOT_TRACKED: return "Chart symbol not tracked";
      case ENTRY_GATE_SYSTEM_BLOCKED: return "System block active";
      case ENTRY_GATE_HARD_BLOCK: return "Hard block active";
      case ENTRY_GATE_SESSION_BLOCKED: return "Outside trading session";
      case ENTRY_GATE_NEWS_BLOCKED: return "News filter active";
      case ENTRY_GATE_SEMI_AUTO: return "Semi-auto mode";
      case ENTRY_GATE_BRIDGE_PENDING: return "Bridge approval pending";
      case ENTRY_GATE_HEDGE_BLOCKED: return "Hedge block active";
      case ENTRY_GATE_GLOBAL_COOLDOWN: return "Global cooldown active";
      case ENTRY_GATE_FILTER_STOP: return "Performance filter stopped";
      case ENTRY_GATE_MAX_OPEN_TRADES: return "Max open trades reached";
      case ENTRY_GATE_PAUSED: return "Bot paused";
      case ENTRY_GATE_NLP_BLOCK: return "Shadow NLP halt";
      case ENTRY_GATE_POSITION_ACTIVE: return "Existing position active";
      case ENTRY_GATE_NOT_PRIMARY_BASKET: return "Primary basket routes new signals";
      case ENTRY_GATE_SPREAD_BLOCKED: return "Spread filter blocked";
      case ENTRY_GATE_MA_SIGNAL: return "MA cascade not aligned";
      case ENTRY_GATE_VWAP_SIGNAL: return "VWAP confirmation missing";
      case ENTRY_GATE_ADX_FILTER: return "ADX filter blocked";
      case ENTRY_GATE_BOX_FILTER: return "Box trend blocked";
      case ENTRY_GATE_MACRO_FILTER: return "Currency strength blocked";
      case ENTRY_GATE_SIGNAL_STACK: return "Signal stack incomplete";
      case ENTRY_GATE_BASKET_LIMIT: return "Basket limit reached";
      case ENTRY_GATE_BASKET_DIRECTION: return "Basket direction blocked";
      case ENTRY_GATE_BASKET_DISTANCE: return "Basket spacing blocked";
      default: return "Waiting for setup";
   }
}

string FormatEntryGateMessage(ENUM_ENTRY_GATE_REASON reason, string detail = "")
{
   string base = EntryGateReasonToText(reason);
   if(detail == "" || detail == base)
      return base;

   return base + " - " + detail;
}

void SetEntryGateDiagnostic(int symbolIndex, ENUM_ENTRY_GATE_REASON reason, string detail = "", bool writeLog = true)
{
   if(symbolIndex < 0)
      return;

   EnsureEntryGateDiagnosticCapacity(symbolIndex + 1);

   string message = FormatEntryGateMessage(reason, detail);
   bool changed = (G_EntryGateReason[symbolIndex] != (int)reason || G_EntryGateMessage[symbolIndex] != message);

   G_EntryGateReason[symbolIndex] = (int)reason;
   G_EntryGateMessage[symbolIndex] = message;

   if(writeLog && changed && symbolIndex < ArraySize(SymbolData))
   {
      bool loggableBasket = (!InpEnableMultiBaskets || SymbolData[symbolIndex].IsPrimaryBasket);
      if(loggableBasket)
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(GetBaseSymbol(SymbolData[symbolIndex].symbol), " entry gate: ", message);
   }
}

ENUM_ENTRY_GATE_REASON GetEntryGateDiagnosticReason(int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(G_EntryGateReason))
      return ENTRY_GATE_UNKNOWN;

   return (ENUM_ENTRY_GATE_REASON)G_EntryGateReason[symbolIndex];
}

string GetEntryGateDiagnosticMessage(int symbolIndex)
{
   if(symbolIndex < 0)
      return EntryGateReasonToText(ENTRY_GATE_NOT_TRACKED);

   EnsureEntryGateDiagnosticCapacity(symbolIndex + 1);
   return G_EntryGateMessage[symbolIndex];
}

color GetEntryGateDiagnosticColor(int symbolIndex)
{
   switch(GetEntryGateDiagnosticReason(symbolIndex))
   {
      case ENTRY_GATE_READY:
         return clrLime;
      case ENTRY_GATE_MA_SIGNAL:
      case ENTRY_GATE_VWAP_SIGNAL:
      case ENTRY_GATE_ADX_FILTER:
      case ENTRY_GATE_BOX_FILTER:
      case ENTRY_GATE_MACRO_FILTER:
      case ENTRY_GATE_SIGNAL_STACK:
         return clrSilver;
      case ENTRY_GATE_NOT_PRIMARY_BASKET:
         return clrAqua;
      case ENTRY_GATE_UNKNOWN:
         return clrGray;
      default:
         return clrOrange;
   }
}

string GetDashboardEntryGateMessage(int symbolIndex)
{
   if(TradingSymbolsCount == 0)
      return "Entry: " + EntryGateReasonToText(ENTRY_GATE_NO_SYMBOLS);
   if(symbolIndex < 0)
      return "Entry: " + EntryGateReasonToText(ENTRY_GATE_NOT_TRACKED);

   return "Entry: " + GetEntryGateDiagnosticMessage(symbolIndex);
}

//+------------------------------------------------------------------+
//| Convert custom MA method to built-in MA method                   |
//+------------------------------------------------------------------+
ENUM_MA_METHOD GetMAMethod(ENUM_MY_MA_METHOD my_method)
  {
   switch(my_method)
     {
      case MY_MODE_EMA:
        {
         return MODE_EMA;
        }
      case MY_MODE_SMA:
        {
         return MODE_SMA;
        }
      case MY_MODE_SMMA:
        {
         return MODE_SMMA;
        }
      case MY_MODE_LWMA:
        {
         return MODE_LWMA;
        }
      case MY_MODE_VWMA:
        {
         return MODE_LWMA; // Fallback for VWMA (not built-in)
        }
      default:
        {
         return MODE_EMA;
        }
     }
  }

//+------------------------------------------------------------------+
//| Convert custom MA source to applied price                        |
//+------------------------------------------------------------------+
ENUM_APPLIED_PRICE GetMASource(ENUM_MY_MA_SOURCE my_source)
  {
   switch(my_source)
     {
      case MY_SRC_CLOSE:
        {
         return PRICE_CLOSE;
        }
      case MY_SRC_OPEN:
        {
         return PRICE_OPEN;
        }
      case MY_SRC_HIGH:
        {
         return PRICE_HIGH;
        }
      case MY_SRC_LOW:
        {
         return PRICE_LOW;
        }
      case MY_SRC_HL2:
        {
         return PRICE_MEDIAN;
        }
      case MY_SRC_HLC3:
        {
         return PRICE_TYPICAL;
        }
      case MY_SRC_OHLC4:
        {
         return PRICE_WEIGHTED;
        }
      default:
        {
         return PRICE_CLOSE;
        }
     }
  }



bool WasDashboardButtonHandledRecently(const string btnName)
{
   if(btnName == "" || G_LastDashboardButtonHandled != btnName)
      return false;

   ulong nowMs = GetTickCount();
   return (nowMs >= G_LastDashboardButtonHandledMs) && ((nowMs - G_LastDashboardButtonHandledMs) <= DASH_BUTTON_HANDOFF_MS);
}

void RememberDashboardButtonHandled(const string btnName)
{
   if(btnName == "")
      return;

   G_LastDashboardButtonHandled = btnName;
   G_LastDashboardButtonHandledMs = GetTickCount();

   if(ObjectFind(0, btnName) >= 0)
      ObjectSetInteger(0, btnName, OBJPROP_STATE, false);
}

bool ConsumeDashboardButtonState(const string btnName)
{
   if(btnName == "" || ObjectFind(0, btnName) < 0)
      return false;

   if(WasDashboardButtonHandledRecently(btnName))
   {
      ObjectSetInteger(0, btnName, OBJPROP_STATE, false);
      return false;
   }

   if(!ObjectGetInteger(0, btnName, OBJPROP_STATE))
      return false;

   ObjectSetInteger(0, btnName, OBJPROP_STATE, false);
   return true;
}

void MasterPollDashboardButtons()
{
   if(ConsumeDashboardButtonState("Btn_MasterReset"))
      MasterEnqueueUiCommand(MBP_UI_CMD_MASTER_RESET, -1, "Btn_MasterReset");

   if(ConsumeDashboardButtonState("Btn_Pause"))
      MasterEnqueueUiCommand(MBP_UI_CMD_TOGGLE_PAUSE, -1, "Btn_Pause");

   if(ConsumeDashboardButtonState("Btn_Collapse"))
      MasterEnqueueUiCommand(MBP_UI_CMD_TOGGLE_COLLAPSE, -1, "Btn_Collapse");

   if(ConsumeDashboardButtonState("Btn_Dash_Scale_P"))
      MasterEnqueueUiCommand(MBP_UI_CMD_DASH_SCALE_UP, -1, "Btn_Dash_Scale_P");

   if(ConsumeDashboardButtonState("Btn_Dash_Scale_M"))
      MasterEnqueueUiCommand(MBP_UI_CMD_DASH_SCALE_DOWN, -1, "Btn_Dash_Scale_M");

   if(ConsumeDashboardButtonState("Btn_ToggleMan"))
      MasterEnqueueUiCommand(MBP_UI_CMD_TOGGLE_MANUAL_SECTION, -1, "Btn_ToggleMan");

   if(ConsumeDashboardButtonState("Btn_ToggleList"))
      MasterEnqueueUiCommand(MBP_UI_CMD_TOGGLE_TRADE_LIST, -1, "Btn_ToggleList");

   if(ConsumeDashboardButtonState("Btn_CloseAll"))
      MasterEnqueueUiCommand(MBP_UI_CMD_CLOSE_ALL, -1, "Btn_CloseAll");

   if(ConsumeDashboardButtonState("Btn_CloseChart"))
   {
      // Close Chart is bound to the EA chart symbol, independent of which
      // dashboard row currently has focus.
      int symbolIndex = GetSymbolIndex(_Symbol);
      if(symbolIndex < 0)
      {
         symbolIndex = GetSymbolIndex(RealSymbol);
      }

      MasterEnqueueUiCommand(MBP_UI_CMD_CLOSE_SYMBOL, symbolIndex, "Btn_CloseChart");
   }

   if(ConsumeDashboardButtonState("Btn_Settings_Open"))
      MasterEnqueueUiCommand(MBP_UI_CMD_OPEN_SETTINGS_PANEL, -1, "Btn_Settings_Open");

   if(ConsumeDashboardButtonState("Btn_Settings_Close"))
      MasterEnqueueUiCommand(MBP_UI_CMD_CLOSE_SETTINGS_PANEL, -1, "Btn_Settings_Close");

   if(ConsumeDashboardButtonState("Btn_Settings_Scale_P"))
      MasterEnqueueUiCommand(MBP_UI_CMD_SETTINGS_SCALE_UP, -1, "Btn_Settings_Scale_P");

   if(ConsumeDashboardButtonState("Btn_Settings_Scale_M"))
      MasterEnqueueUiCommand(MBP_UI_CMD_SETTINGS_SCALE_DOWN, -1, "Btn_Settings_Scale_M");

   if(ConsumeDashboardButtonState("Btn_Settings_Mode_Select"))
      MasterEnqueueUiCommand(MBP_UI_CMD_SETTINGS_MODE_NEXT, -1, "Btn_Settings_Mode_Select");

   if(ConsumeDashboardButtonState("Btn_Settings_Mode_OK"))
      MasterEnqueueUiCommand(MBP_UI_CMD_SETTINGS_APPLY_MODE, -1, "Btn_Settings_Mode_OK");

   if(ConsumeDashboardButtonState("Btn_Settings_GovMode"))
      MasterEnqueueUiCommand(MBP_UI_CMD_SETTINGS_GOV_MODE_CYCLE, -1, "Btn_Settings_GovMode");

   if(ConsumeDashboardButtonState("Btn_TogglePosTool"))
      MasterEnqueueUiCommand(MBP_UI_CMD_TOGGLE_POS_TOOL, -1, "Btn_TogglePosTool");
}

bool MasterHasQueuedUiCommands()
{
   return (G_MasterUiCommandCount > 0);
}

bool MasterHasPendingTradeControlJob()
{
   return (G_TradeControlJobType != MBP_CONTROL_JOB_NONE);
}

void MasterRaiseUiPriorityWindow(const ulong holdMs = 750)
{
   MBP_Gov_RaiseUiLease((int)holdMs);
   ulong untilMs = GetTickCount() + holdMs;
   if(untilMs > G_MasterUiPriorityUntilMs)
      G_MasterUiPriorityUntilMs = untilMs;
   if(!IsParallelWorkerMode())
      MBP_RaiseTerminalUiPriority(MathMax((ulong)1000, holdMs));
   G_ForceDashboardRefresh = true;
}

bool MasterDequeueUiCommand(SMasterUiCommand &cmd)
{
   if(G_MasterUiCommandCount <= 0)
      return false;

   cmd = G_MasterUiCommandQueue[G_MasterUiCommandHead];
   G_MasterUiCommandHead = (G_MasterUiCommandHead + 1) % MBP_UI_COMMAND_QUEUE_CAPACITY;
   G_MasterUiCommandCount--;
   return true;
}

bool MasterEnqueueUiCommand(const int commandType, const int symbolIndex, const string buttonName)
{
   if(commandType == MBP_UI_CMD_NONE)
      return false;

   if(ArraySize(G_MasterUiCommandQueue) != MBP_UI_COMMAND_QUEUE_CAPACITY)
      ArrayResize(G_MasterUiCommandQueue, MBP_UI_COMMAND_QUEUE_CAPACITY);

   if(buttonName != "")
      RememberDashboardButtonHandled(buttonName);

   if(G_MasterUiCommandCount >= MBP_UI_COMMAND_QUEUE_CAPACITY)
   {
      G_MasterUiCommandHead = (G_MasterUiCommandHead + 1) % MBP_UI_COMMAND_QUEUE_CAPACITY;
      G_MasterUiCommandCount--;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("[UI] Dashboard command queue full. Dropping oldest command.");
   }

   G_MasterUiCommandQueue[G_MasterUiCommandTail].type = commandType;
   G_MasterUiCommandQueue[G_MasterUiCommandTail].symbolIndex = symbolIndex;
   G_MasterUiCommandQueue[G_MasterUiCommandTail].buttonName = buttonName;
   G_MasterUiCommandTail = (G_MasterUiCommandTail + 1) % MBP_UI_COMMAND_QUEUE_CAPACITY;
   G_MasterUiCommandCount++;

   MasterRaiseUiPriorityWindow(1000);
   return true;
}

void MasterApplyDashboardDataModeSelection()
{
   bool useDefault = (G_DashboardSettingsModeCursor <= 0);
   ENUM_MBP_DATA_MODE selectedMode = MBP_DashboardModeAtCursor(G_DashboardSettingsModeCursor);
   ENUM_MBP_DATA_MODE previousMode = MBP_EffectiveDataMode();

   G_DataModeOverrideEnabled = !useDefault;
   G_DataModeOverride = selectedMode;
   ENUM_MBP_DATA_MODE effectiveMode = MBP_EffectiveDataMode();

   if(previousMode == effectiveMode)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Chart type unchanged: ", MBP_DataModeToText(effectiveMode), ".");
      return;
   }

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Applying dashboard chart type: ",
         MBP_DataModeToText(effectiveMode), useDefault ? " (default input)." : " (runtime override).");

   ChartMode = MBP_DataModeToChartMode(effectiveMode);
   ShutdownMasterRuntime();

   int total = MathMax(ArraySize(SymbolData), TradingSymbolsCount);
   if(ArraySize(SymbolData) < total)
      ArrayResize(SymbolData, total);

   for(int i = 0; i < total; i++)
   {
      string baseSymbol = GetManagedBaseSymbol(i);
      if(baseSymbol == "")
         baseSymbol = GetBaseSymbol(SymbolData[i].symbol);
      if(baseSymbol == "" && i < TradingSymbolsCount)
         baseSymbol = GetBaseSymbol(TradingSymbols[i]);
      if(baseSymbol == "" && i < TradingSymbolsCount)
         baseSymbol = TradingSymbols[i];
      if(baseSymbol == "")
         baseSymbol = SymbolData[i].symbol;
      if(baseSymbol == "")
         continue;

      int basketId = MathMax(1, SymbolData[i].BasketId);
      bool isPrimaryBasket = (SymbolData[i].IsPrimaryBasket || !InpEnableMultiBaskets);
      bool basketActive = SymbolData[i].BasketActive;
      double basketInitialEntry = SymbolData[i].BasketInitialEntry;
      ENUM_POSITION_TYPE basketDirection = SymbolData[i].BasketDirection;
      double pruningLoss = SymbolData[i].AccumulatedPruningLoss;
      double criticalLoss = SymbolData[i].AccumulatedCriticalLoss;

      bool ok = IsParallelCoordinatorMode()
                ? InitializeCoordinatorSymbolState(baseSymbol, i)
                : InitializeSymbolData(baseSymbol, i, effectiveMode);

      if(!ok)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Dashboard chart type switch failed for ", baseSymbol,
               " in mode ", MBP_DataModeToText(effectiveMode), ". Keeping symbol visible on base chart.");
         SymbolData[i].active = true;
         SymbolData[i].BaseSymbol = baseSymbol;
         SymbolData[i].AnalysisSymbol = baseSymbol;
         SymbolData[i].symbol = baseSymbol;
         SymbolData[i].DataMode = MBP_DATA_LIVE;
         SymbolData[i].BasketId = basketId;
         SymbolData[i].IsPrimaryBasket = isPrimaryBasket;
         SymbolData[i].BasketActive = basketActive;
         SymbolData[i].BasketInitialEntry = basketInitialEntry;
         SymbolData[i].BasketDirection = basketDirection;
         SymbolData[i].AccumulatedPruningLoss = pruningLoss;
         SymbolData[i].AccumulatedCriticalLoss = criticalLoss;
         continue;
      }

      SymbolData[i].BasketId = basketId;
      SymbolData[i].IsPrimaryBasket = isPrimaryBasket;
      SymbolData[i].BasketActive = basketActive;
      SymbolData[i].BasketInitialEntry = basketInitialEntry;
      SymbolData[i].BasketDirection = basketDirection;
      SymbolData[i].AccumulatedPruningLoss = pruningLoss;
      SymbolData[i].AccumulatedCriticalLoss = criticalLoss;
      SymbolData[i].DataMode = effectiveMode;
   }

   Master_OnInit_Runtime();
   if(ShadowMaster_IsAiRuntimeEnabled() && ShadowMaster_ShouldOwnRuntime())
      ShadowMaster_WriteRuntimeConfig(true);
}

bool MasterIsHeavyUiCommand(const int commandType)
{
   return (commandType == MBP_UI_CMD_MASTER_RESET ||
           commandType == MBP_UI_CMD_CLOSE_ALL ||
           commandType == MBP_UI_CMD_CLOSE_SYMBOL);
}

void ResetSymbolStateForMasterReset(const int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(!SymbolData[symbolIndex].active)
      return;

   WipeBankState(symbolIndex);

   SymbolData[symbolIndex].DailyProfitLoss = 0;
   SymbolData[symbolIndex].PositionCount = 0;
   SymbolData[symbolIndex].AccumulatedPruningLoss = 0.0;
   SymbolData[symbolIndex].AccumulatedCriticalLoss = 0.0;
   SymbolData[symbolIndex].CurrentRecoveryPortion = 0.0;
   SymbolData[symbolIndex].RecoveryIteration = 1;
   SymbolData[symbolIndex].PruningOccurredThisSequence = false;
   SymbolData[symbolIndex].GridTPHit = false;
   SymbolData[symbolIndex].GridTPHitPrice = 0.0;
   SymbolData[symbolIndex].LedgerPruningIn = 0.0;
   SymbolData[symbolIndex].LedgerPruningOut = 0.0;
   SymbolData[symbolIndex].LedgerCriticalIn = 0.0;
   SymbolData[symbolIndex].LedgerCriticalOut = 0.0;
   SymbolData[symbolIndex].LastDebtEventId = 0;

   if(ArraySize(FilterTracker) > symbolIndex)
   {
      FilterTracker[symbolIndex].DailyWins = 0;
      FilterTracker[symbolIndex].DailyLosses = 0;
      FilterTracker[symbolIndex].WinStreak = 0;
      FilterTracker[symbolIndex].LossStreak = 0;
      FilterTracker[symbolIndex].SessionNetProfit = 0;
      FilterTracker[symbolIndex].BlockWins = 0;
      FilterTracker[symbolIndex].BlockLosses = 0;
      FilterTracker[symbolIndex].StopTrading = false;
      FilterTracker[symbolIndex].StopReason = "";
      FilterTracker[symbolIndex].LastResetTime = TimeCurrent();
   }
}

void FinishAsyncControlJob()
{
   if(G_TradeControlJobType == MBP_CONTROL_JOB_RESET)
   {
      double resetEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      double resetBalance = AccountInfoDouble(ACCOUNT_BALANCE);
      bool hasLiveEquity = (AccountInfoInteger(ACCOUNT_LOGIN) > 0 && resetEquity > 0.0);
      if(!hasLiveEquity)
      {
         G_MasterDeferredBaselineReset = true;
         GlobalTotalProfit = 0.0;
         GlobalTotalLoss = 0.0;
         DailyGlobalProfit = 0.0;
         DailyGlobalLoss = 0.0;
         LastGlobalDailyReset = TimeCurrent();
         m_daily_stop_hit = false;
         m_total_stop_hit = false;
         m_stop_reason = "";
         SmartHedge_ResetAll();
         IsPaused = true;
         if(IsParallelCoordinatorMode())
         {
            MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, true);
            MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, false);
         }
         ResetBridgePendingRequest();
         GlobalTradingEnabled = true;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print(EmojiWarning(), " Master reset queued baseline snap until account equity syncs (> 0.0).");
      }
      else
      {
         G_MasterDeferredBaselineReset = false;
         double resetHwm = Master_GetTrailBasisValue(resetEquity, resetBalance);
         GlobalTotalProfit = 0.0;
         GlobalTotalLoss = 0.0;
         DailyGlobalProfit = 0.0;
         DailyGlobalLoss = 0.0;
         LastGlobalDailyReset = TimeCurrent();
         MasterStartEquity = resetEquity;
         m_day_start_equity = resetEquity;
         m_daily_stop_hit = false;
         m_total_stop_hit = false;
         m_stop_reason = "";
         g_HighWaterMark = resetHwm;
         EffectiveMasterRisk = Master_ComputeEffectiveRiskForStartEquity(resetEquity);
         g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk;
         SmartHedge_ResetAll();
         InitReferenceEquity(true);
         IsPaused = true;
         CurrentResetID = (long)MathMax((double)(CurrentResetID + 1), (double)TimeGMT() + 1.0);
         string resetChannels[];
         int resetChCount = MBP_ParseMasterBridgeChannels(resetChannels);
         for(int rc = 0; rc < resetChCount; rc++)
         {
            int rSlot = Master_EnsureChannelBaselineSlot(resetChannels[rc]);
            if(rSlot >= 0)
            {
               G_MasterChannelBaselines[rSlot].start_equity = resetEquity;
               double resetBal = AccountInfoDouble(ACCOUNT_BALANCE);
               G_MasterChannelBaselines[rSlot].start_balance = (resetBal > 0.0 ? resetBal : resetEquity);
               G_MasterChannelBaselines[rSlot].day_start_equity = resetEquity;
               G_MasterChannelBaselines[rSlot].day_of_year = m_current_day_of_year;
               G_MasterChannelBaselines[rSlot].high_water_mark = resetHwm;
               G_MasterChannelBaselines[rSlot].reset_id = (long)MathMax((double)(G_MasterChannelBaselines[rSlot].reset_id + 1), (double)CurrentResetID);
               CurrentResetID = G_MasterChannelBaselines[rSlot].reset_id;
               Master_SaveChannelBaseline(resetChannels[rc], G_MasterChannelBaselines[rSlot]);
            }
            if(GlobalVariableCheck(resetChannels[rc] + "_STOP_FLAG"))
               GlobalVariableDel(resetChannels[rc] + "_STOP_FLAG");
            if(GlobalVariableCheck(resetChannels[rc] + "_COOLDOWN_TIMER"))
               GlobalVariableDel(resetChannels[rc] + "_COOLDOWN_TIMER");
            if(GlobalVariableCheck(resetChannels[rc] + "_PAUSE_FLAG"))
               GlobalVariableDel(resetChannels[rc] + "_PAUSE_FLAG");
            GlobalVariablesDeleteAll(resetChannels[rc] + "_SYM_CD_");
         }
         Master_SavePersistedStopState();
         Master_SyncStopFlagGVs();
         G_SystemState.SetDailyStopHit(false);
         G_SystemState.SetTotalStopHit(false);
         G_SystemState.SetHighWaterMark(g_HighWaterMark);
         G_SystemState.SetTrailingStopLevel(g_TrailingStopLevel);
         G_SystemState.SetEffectiveMasterRisk(EffectiveMasterRisk);

         if(IsParallelCoordinatorMode())
         {
            MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, true);
            MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, false);
         }

         ResetBridgePendingRequest();
         GlobalTradingEnabled = true;
         MasterPublishBridgeState(true);
      }
      if(G_ResetLeftOpenPositions)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(),
               " Master Reset cleared counters, but one or more bot positions remain open because the broker could not close them (often market closed). They were left open; the bot remains paused until you resume it.");
      }
      else if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(EmojiCheck(), " Reset sequence finished asynchronously. System locked in pause until user resumes.");
   }
   else if(G_TradeControlJobType == MBP_CONTROL_JOB_CLOSE_ALL)
   {
      IsPaused = G_TradeControlJobPriorPaused;
      if(IsParallelCoordinatorMode())
      {
         MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, G_TradeControlJobPriorPaused);
         MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, false);
      }
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBroom(), " Manual global close finished.");
   }
   else if(G_TradeControlJobType == MBP_CONTROL_JOB_CLOSE_SYMBOL)
   {
      IsPaused = G_TradeControlJobPriorPaused;
      if(IsParallelCoordinatorMode())
      {
         MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, G_TradeControlJobPriorPaused);
         MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, false);
      }
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBroom(), " Manual chart close finished.");
   }

   G_TradeControlJobType = MBP_CONTROL_JOB_NONE;
   G_TradeControlJobPhase = MBP_CONTROL_PHASE_IDLE;
   G_TradeControlJobCursor = 0;
   G_TradeControlJobSymbolIndex = -1;
   G_TradeControlJobReason = "";
   G_TradeControlJobTargetSymbol = "";
   G_TradeControlJobPriorPaused = false;
   G_ResetLeftOpenPositions = false;
   G_ResetPending = false;
   G_ResetTimestamp = 0;
   MasterRefreshDashboardActionFeedback();
   MasterRaiseUiPriorityWindow(500);
   MarkIndicatorOverlayDirty();
   ChartRedraw(0);
}

void MasterRefreshDashboardActionFeedback()
{
   if(ObjectFind(0, "Btn_Pause") >= 0)
   {
      bool closeJob = (G_TradeControlJobType == MBP_CONTROL_JOB_CLOSE_ALL ||
                       G_TradeControlJobType == MBP_CONTROL_JOB_CLOSE_SYMBOL);
      ObjectSetString(0, "Btn_Pause", OBJPROP_TEXT,
                      closeJob ? "Closing..." : (IsPaused ? "Resume" : "Pause Bot"));
      ObjectSetInteger(0, "Btn_Pause", OBJPROP_BGCOLOR,
                       closeJob ? clrDarkOrange : (IsPaused ? clrGreen : clrOrange));
   }
   if(ObjectFind(0, "Btn_MasterReset") >= 0)
   {
      ObjectSetString(0, "Btn_MasterReset", OBJPROP_TEXT,
                      G_TradeControlJobType == MBP_CONTROL_JOB_RESET ? "Resetting..." : "Master Reset");
   }
   if(ObjectFind(0, "Btn_CloseAll") >= 0)
   {
      ObjectSetString(0, "Btn_CloseAll", OBJPROP_TEXT,
                      G_TradeControlJobType == MBP_CONTROL_JOB_CLOSE_ALL ? "Closing..." : "Close ALL");
   }
   if(ObjectFind(0, "Btn_CloseChart") >= 0)
   {
      ObjectSetString(0, "Btn_CloseChart", OBJPROP_TEXT,
                      G_TradeControlJobType == MBP_CONTROL_JOB_CLOSE_SYMBOL ? "Closing..." : "Close Chart");
   }
}

bool StartAsyncControlJob(const int jobType, const int symbolIndex, const string reason)
{
   if(jobType == MBP_CONTROL_JOB_NONE)
      return true;

   if(MasterHasPendingTradeControlJob())
      return false;

   G_TradeControlJobType = jobType;
   G_TradeControlJobPhase = MBP_CONTROL_PHASE_PREPARE;
   G_TradeControlJobCursor = 0;
   G_TradeControlJobSymbolIndex = symbolIndex;
   G_TradeControlJobReason = reason;
   G_TradeControlJobTargetSymbol = (jobType == MBP_CONTROL_JOB_CLOSE_SYMBOL &&
      symbolIndex >= 0 && symbolIndex < ArraySize(SymbolData) && SymbolData[symbolIndex].active)
      ? SymbolData[symbolIndex].symbol : (jobType == MBP_CONTROL_JOB_CLOSE_SYMBOL ? _Symbol : "");
   G_ResetPending = (jobType == MBP_CONTROL_JOB_RESET);
   G_TradeControlJobPriorPaused = IsPaused;
   G_ResetLeftOpenPositions = false;
   G_ResetTimestamp = GetTickCount();

   // Freeze entry processing while an asynchronous close job is in flight.
   // The saved pause state is restored for close-only jobs; reset remains paused.
   IsPaused = true;
   if(IsParallelCoordinatorMode())
      MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, true);
   MasterRefreshDashboardActionFeedback();

   if(jobType == MBP_CONTROL_JOB_RESET)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print(EmojiReset(), " Master reset queued. Processing asynchronously.");
      GlobalTradingEnabled = false;
      if(IsParallelCoordinatorMode())
      {
         MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, true);
         MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, true);
      }
   }
   else if(jobType == MBP_CONTROL_JOB_CLOSE_ALL)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print(EmojiBroom(), " Manual global close queued.");
   }
   else if(jobType == MBP_CONTROL_JOB_CLOSE_SYMBOL)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print(EmojiBroom(), " Manual chart close queued.");
   }

   MasterRaiseUiPriorityWindow(1500);
   return true;
}

void MasterExecuteUiCommand(const SMasterUiCommand &cmd)
{
   switch(cmd.type)
   {
      case MBP_UI_CMD_TOGGLE_PAUSE:
         if(G_TradeControlJobType == MBP_CONTROL_JOB_RESET)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiPause(), " Master Reset is running; bot remains paused until reset completes.");
            break;
         }
         if(G_TradeControlJobType != MBP_CONTROL_JOB_NONE)
         {
            G_TradeControlJobPriorPaused = !G_TradeControlJobPriorPaused;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Pause state will be ", G_TradeControlJobPriorPaused ? "ON" : "OFF", " after the close job completes.");
            break;
         }
         IsPaused = !IsPaused;
         if(IsParallelCoordinatorMode())
            MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, IsPaused);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         {
            Print(IsPaused ? (EmojiPause() + " Bot paused.") : (EmojiCheck() + " Bot resumed."));
            if(!IsPaused && (m_daily_stop_hit || m_total_stop_hit))
               Print(EmojiWarning(), " Note: Master stop remains active (",
                     (m_total_stop_hit ? "Total Stop — press Master Reset to clear" : "Daily Stop — auto-resumes at 5 PM NY rollover"),
                     "). New entries stay blocked.");
         }
         MasterRefreshDashboardActionFeedback();
         break;

      case MBP_UI_CMD_TOGGLE_COLLAPSE:
         DashboardCollapsed = !DashboardCollapsed;
         DestroyDashboard();
         CreateDashboard();
         break;

      case MBP_UI_CMD_DASH_SCALE_UP:
         if(Dash_Scale < 2.5)
            Dash_Scale += 0.1;
         DestroyDashboard();
         CreateDashboard();
         break;

      case MBP_UI_CMD_DASH_SCALE_DOWN:
         if(Dash_Scale > 0.5)
            Dash_Scale -= 0.1;
         DestroyDashboard();
         CreateDashboard();
         break;

      case MBP_UI_CMD_TOGGLE_MANUAL_SECTION:
         ShowManualSection = !ShowManualSection;
         if(ObjectFind(0, "Btn_ToggleMan") >= 0)
         {
            ObjectSetInteger(0, "Btn_ToggleMan", OBJPROP_STATE, false);
            ObjectSetInteger(0, "Btn_ToggleMan", OBJPROP_BGCOLOR, ShowManualSection ? clrRoyalBlue : clrMidnightBlue);
         }
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_TOGGLE_TRADE_LIST:
         ShowTradeList = !ShowTradeList;
         if(ObjectFind(0, "Btn_ToggleList") >= 0)
         {
            ObjectSetInteger(0, "Btn_ToggleList", OBJPROP_STATE, false);
            ObjectSetInteger(0, "Btn_ToggleList", OBJPROP_BGCOLOR, ShowTradeList ? clrRoyalBlue : clrMidnightBlue);
         }
         if(!ShowTradeList)
            ObjectsDeleteAll(0, BTN_PREFIX_LIST);
         DestroyDashboard();
         CreateDashboard();
         if(ShowTradeList && !DashboardCollapsed && !Panel_IsModifying)
            ManageTradeListMode();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_OPEN_SETTINGS_PANEL:
         G_DashboardSettingsOpen = true;
         DashboardCollapsed = false;
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_CLOSE_SETTINGS_PANEL:
         G_DashboardSettingsOpen = false;
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_SETTINGS_SCALE_UP:
         if(Dash_Scale < 2.5)
            Dash_Scale += 0.1;
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_SETTINGS_SCALE_DOWN:
         if(Dash_Scale > 0.5)
            Dash_Scale -= 0.1;
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_SETTINGS_MODE_NEXT:
         G_DashboardSettingsModeCursor++;
         if(G_DashboardSettingsModeCursor > 4)
            G_DashboardSettingsModeCursor = 0;
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_SETTINGS_APPLY_MODE:
         MasterApplyDashboardDataModeSelection();
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1500);
         break;

      case MBP_UI_CMD_SETTINGS_GOV_MODE_CYCLE:
         MBP_Gov_CycleManualMode();
         DestroyDashboard();
         CreateDashboard();
         MasterRaiseUiPriorityWindow(1000);
         break;

      case MBP_UI_CMD_TOGGLE_POS_TOOL:
         G_PositionTool.Toggle();
         SyncPosToolDashboardButton();
         MasterRaiseUiPriorityWindow(500);
         break;

      case MBP_UI_CMD_MASTER_RESET:
         if(!StartAsyncControlJob(MBP_CONTROL_JOB_RESET, -1, "Master Reset"))
            MasterEnqueueUiCommand(cmd.type, cmd.symbolIndex, cmd.buttonName);
         else
         {
            G_ForceDashboardRefresh = true;
            MasterRefreshDashboardActionFeedback();
            ChartRedraw(0);
            MasterProcessTradeControlLane();
         }
         break;

      case MBP_UI_CMD_CLOSE_ALL:
         if(!StartAsyncControlJob(MBP_CONTROL_JOB_CLOSE_ALL, -1, "Manual Global Close"))
            MasterEnqueueUiCommand(cmd.type, cmd.symbolIndex, cmd.buttonName);
         else
         {
            G_ForceDashboardRefresh = true;
            MasterRefreshDashboardActionFeedback();
            ChartRedraw(0);
            MasterProcessTradeControlLane();
         }
         break;

      case MBP_UI_CMD_CLOSE_SYMBOL:
         if(!StartAsyncControlJob(MBP_CONTROL_JOB_CLOSE_SYMBOL, cmd.symbolIndex, "Manual Chart Close"))
            MasterEnqueueUiCommand(cmd.type, cmd.symbolIndex, cmd.buttonName);
         else
         {
            G_ForceDashboardRefresh = true;
            MasterRefreshDashboardActionFeedback();
            ChartRedraw(0);
            MasterProcessTradeControlLane();
         }
         break;
   }

   G_ForceDashboardRefresh = true;
   MasterRefreshDashboardActionFeedback();
   ChartRedraw(0);
}

void MasterConsumeUiCommands()
{
   int budget = 4;
   while(budget-- > 0 && MasterHasQueuedUiCommands())
   {
      SMasterUiCommand cmd;
      if(!MasterDequeueUiCommand(cmd))
         break;

      if(MasterHasPendingTradeControlJob() && MasterIsHeavyUiCommand(cmd.type))
      {
         MasterEnqueueUiCommand(cmd.type, cmd.symbolIndex, cmd.buttonName);
         break;
      }

      MasterExecuteUiCommand(cmd);
      if(MasterIsHeavyUiCommand(cmd.type))
         break;
   }
}

void MasterProcessTradeControlLane()
{
   if(!MasterHasPendingTradeControlJob())
      return;

   MasterRaiseUiPriorityWindow(750);

   for(int step = 0; step < 16 && MasterHasPendingTradeControlJob(); ++step)
   {
      switch(G_TradeControlJobPhase)
      {
         case MBP_CONTROL_PHASE_PREPARE:
            if(G_TradeControlJobType == MBP_CONTROL_JOB_RESET)
            {
               WipeAllTerminalGlobalVariables();
               if(IsParallelCoordinatorMode())
               {
                  MBP_WriteCoordinatorAliveHeartbeat(G_RuntimeCoordinatorKey, ChartID());
                  MBP_SetCoordinatorPaused(G_RuntimeCoordinatorKey, true);
                  MBP_SetCoordinatorResetting(G_RuntimeCoordinatorKey, true);
               }
            }
            G_TradeControlJobCursor = 0;
            G_TradeControlJobPhase = MBP_CONTROL_PHASE_CLOSE_SYMBOLS;
            break;

         case MBP_CONTROL_PHASE_CLOSE_SYMBOLS:
         {
            // Master Reset has already paused entries. One global close pass is
            // enough; per-symbol grid close retries would loop while the market
            // is closed and prevent the reset counters from being wiped.
            if(G_TradeControlJobType == MBP_CONTROL_JOB_RESET)
            {
               G_TradeControlJobPhase = MBP_CONTROL_PHASE_CLOSE_GLOBALS;
               break;
            }
            if(G_TradeControlJobType == MBP_CONTROL_JOB_CLOSE_SYMBOL)
            {
               if(!CloseAllBotPositionsForSymbol(G_TradeControlJobTargetSymbol, G_TradeControlJobReason))
                  return;
               G_TradeControlJobPhase = MBP_CONTROL_PHASE_FINALIZE;
               break;
            }

            while(G_TradeControlJobCursor < ArraySize(SymbolData))
            {
               if(SymbolData[G_TradeControlJobCursor].active)
               {
                  if(!CloseAllGridPositions(G_TradeControlJobCursor, G_TradeControlJobReason))
                     return;
               }
               G_TradeControlJobCursor++;
            }

            G_TradeControlJobPhase = MBP_CONTROL_PHASE_CLOSE_GLOBALS;
            break;
         }

         case MBP_CONTROL_PHASE_CLOSE_GLOBALS:
         {
            bool allClosed = CloseAllGlobalPositions(G_TradeControlJobReason);
            if(!allClosed && G_TradeControlJobType == MBP_CONTROL_JOB_RESET)
            {
               G_ResetLeftOpenPositions = true;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                  Print(EmojiWarning(), " Master Reset could not close every bot position (retcode=",
                        Trade.ResultRetcode(), " ", Trade.ResultRetcodeDescription(),
                        "). Remaining positions are left open; counters will be cleared and trading stays paused.");
            }
            else if(!allClosed)
               return;
            if(G_TradeControlJobType == MBP_CONTROL_JOB_RESET)
            {
               G_TradeControlJobCursor = 0;
               G_TradeControlJobPhase = MBP_CONTROL_PHASE_WIPE_SYMBOLS;
            }
            else
            {
               G_TradeControlJobPhase = MBP_CONTROL_PHASE_FINALIZE;
            }
            break;
         }

         case MBP_CONTROL_PHASE_WIPE_SYMBOLS:
            while(G_TradeControlJobCursor < ArraySize(SymbolData))
            {
               if(SymbolData[G_TradeControlJobCursor].active)
                  ResetSymbolStateForMasterReset(G_TradeControlJobCursor);
               G_TradeControlJobCursor++;
            }

            G_TradeControlJobPhase = MBP_CONTROL_PHASE_FINALIZE;
            break;

         case MBP_CONTROL_PHASE_FINALIZE:
            FinishAsyncControlJob();
            return;

         default:
            return;
      }
   }
}

bool MBP_ShouldAllowBlockingTradeWait(const string reason)
{
   if(reason == "bridge_sqlite" || reason == "bridge_file")
      return false;

   if(G_InTimerCycle || IsStopped())
      return false;

   if(MasterHasQueuedUiCommands() || MasterHasPendingTradeControlJob())
      return false;

   if(MasterIsUiPriorityWindowActive())
      return false;

   if(reason != "")
   {
      if(StringFind(reason, "Master Reset") >= 0 ||
         StringFind(reason, "Manual Global Close") >= 0 ||
         StringFind(reason, "Manual Chart Close") >= 0 ||
         StringFind(reason, "Global Close") >= 0 ||
         StringFind(reason, "Limit Hit") >= 0)
         return false;
   }

   return true;
}


bool SelectOpenPositionByIdentifier(ulong positionId)
{
   if(positionId == 0)
      return false;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong positionTicket = PositionGetTicket(i);
      if(positionTicket == 0)
         continue;
      if(!PositionSelectByTicket(positionTicket))
         continue;
      if((ulong)PositionGetInteger(POSITION_IDENTIFIER) == positionId)
         return true;
   }

   return false;
}

int ResolveExecutedMasterSignalType(ulong dealTicket, ulong positionId, string &resolvedSource)
{
   resolvedSource = "unknown";

   if(SelectOpenPositionByIdentifier(positionId))
   {
      long positionType = PositionGetInteger(POSITION_TYPE);
      if(positionType == POSITION_TYPE_BUY)
      {
         resolvedSource = "position";
         return 0;
      }
      if(positionType == POSITION_TYPE_SELL)
      {
         resolvedSource = "position";
         return 1;
      }
   }

   ulong sourceOrder = (ulong)HistoryDealGetInteger(dealTicket, DEAL_ORDER);
   if(sourceOrder > 0 && HistoryOrderSelect(sourceOrder))
   {
      long orderType = HistoryOrderGetInteger(sourceOrder, ORDER_TYPE);
      if(orderType == ORDER_TYPE_BUY)
      {
         resolvedSource = "order";
         return 0;
      }
      if(orderType == ORDER_TYPE_SELL)
      {
         resolvedSource = "order";
         return 1;
      }
   }

   long dealType = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   if(dealType == DEAL_TYPE_BUY)
   {
      resolvedSource = "deal";
      return 0;
   }
   if(dealType == DEAL_TYPE_SELL)
   {
      resolvedSource = "deal";
      return 1;
   }

   return -1;
}

string GetMasterReinitFile()
{
   return "HedgeMasterReinit_" + MBP_SanitizeChannelToken(MBP_GetPrimaryBridgeChannel()) + ".bin";
}

void DeleteExpiredMasterReinitMarker()
{
   string reinitFile = GetMasterReinitFile();
   if(!FileIsExist(reinitFile, FILE_COMMON))
      return;

   int h = FileOpenRobust(reinitFile, FILE_READ|FILE_BIN|FILE_COMMON);
   if(h == INVALID_HANDLE)
      return;

   long expiresAt = FileReadLong(h);
   FileClose(h);

   ulong nowGmt = (ulong)TimeGMT();
   if(expiresAt <= 0 || nowGmt >= (ulong)expiresAt)
      FileDelete(reinitFile, FILE_COMMON);
}

void ClearMasterReinitMarker()
{
   string reinitFile = GetMasterReinitFile();
   if(FileIsExist(reinitFile, FILE_COMMON))
      FileDelete(reinitFile, FILE_COMMON);
}

bool InitializeCoordinatorSymbolState(const string symbol, const int index)
{
   string baseSymbol = GetBaseSymbol(symbol);
   if(baseSymbol == "")
      baseSymbol = symbol;

   if(!SymbolSelect(baseSymbol, true))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Error: Failed to select coordinator symbol ", baseSymbol, ". Removed from list.");
      return false;
   }

   SymbolData[index].active = true;
   SymbolData[index].BasketId = 1;
   SymbolData[index].IsPrimaryBasket = true;
   SymbolData[index].BasketActive = false;
   SymbolData[index].BasketInitialEntry = 0.0;
   SymbolData[index].BasketDirection = POSITION_TYPE_BUY;
   SymbolData[index].GridBasketBaseLot = 0.0;
   SymbolData[index].LastStackEntryPrice = 0.0;
   SymbolData[index].LastStackSpacingLogMs = 0;
   SymbolData[index].LastStackTime = 0;
   ENUM_MBP_DATA_MODE effectiveMode = MBP_EffectiveDataMode();
   const bool externalAnalysis = MBP_IsExternalCustomAnalysisSymbol(symbol);
   SymbolData[index].DataMode = externalAnalysis ? MBP_DATA_LIVE : effectiveMode;
   SymbolData[index].BaseSymbol = baseSymbol;
   SymbolData[index].AnalysisSymbol = externalAnalysis ? symbol :
                                     (MBP_IsSyntheticDataMode(effectiveMode)
                                      ? ResolveSyntheticChartSymbolName(baseSymbol, effectiveMode)
                                      : baseSymbol);
   SymbolData[index].symbol = SymbolData[index].AnalysisSymbol;

   if(externalAnalysis && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print("[Coordinator] External custom analysis feed selected: analysis=", symbol,
            " execution=", baseSymbol, "; no synthetic chart will be generated for this symbol.");

   for(int ma = 0; ma < 5; ma++)
      for(int tf = 0; tf < 7; tf++)
         SymbolData[index].MA_Handles[ma][tf] = INVALID_HANDLE;

   SymbolData[index].ATR_Handle = INVALID_HANDLE;
   SymbolData[index].ATR_ClosedValue = 0.0;
   SymbolData[index].ATR_ClosedBarTime = 0;
   SymbolData[index].ATR_LastAttemptMs = 0;
   SymbolData[index].ATR_LastWarnMs = 0;
   SymbolData[index].ATR_ClosedReady = false;
   SymbolData[index].BaseATR_Handle = INVALID_HANDLE;
   SymbolData[index].BaseATR_ClosedValue = 0.0;
   SymbolData[index].BaseATR_ClosedBarTime = 0;
   SymbolData[index].BaseATR_LastAttemptMs = 0;
   SymbolData[index].BaseATR_LastWarnMs = 0;
   SymbolData[index].BaseATR_ClosedReady = false;
   SymbolData[index].ADX_Handle = INVALID_HANDLE;
   SymbolData[index].MA_SL_Handle = INVALID_HANDLE;
   SymbolData[index].DailyATR_Handle = INVALID_HANDLE;
   SymbolData[index].DailyATR_ClosedValue = 0.0;
   SymbolData[index].DailyATR_ClosedBarTime = 0;
   SymbolData[index].DailyATR_LastAttemptMs = 0;
   SymbolData[index].DailyATR_LastWarnMs = 0;
   SymbolData[index].DailyATR_ClosedReady = false;
   SymbolData[index].AccountLossBaselineFloating = 0.0;
   SymbolData[index].AccountLossRealizedSinceBaseline = 0.0;
   SymbolData[index].AccountLossBaselineReady = false;
   SymbolData[index].AccountLossBlocked = false;
   SymbolData[index].AccountLossClosePending = false;
   SymbolData[index].AccountLossResumeTime = 0;
   SymbolData[index].PendingTrailMasterMoved = false;
   SymbolData[index].LastShadowUpdate = 0;

   return true;
}
//+------------------------------------------------------------------+
//| Expert initialization function                                  |
//+------------------------------------------------------------------+
int Master_OnInit()
  {
    if(G_AbortDuplicateDirectBoot)
      {
       if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
          Print(EmojiWarning(), " Detaching duplicate SynaptixPrime instance on chart ", ChartID(),
                " because an active Coordinator already owns this terminal.");
       ExpertRemove();
       return INIT_FAILED;
      }

    ResetSystemSnapshot();
    if(!IsParallelWorkerMode())
       Master_InitAllChannelBaselines();
    MasterTradeVisualsInit();
    G_WorkerBootstrapCompleted = false;
    if(IsParallelWorkerMode())
      {
       G_LicenseValid = true;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiLock(), " Worker runtime detected. Reusing coordinator license session.");
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Note: Input parameters on worker charts are ignored. Configuration is coordinated by the Coordinator/Master chart.");
     }
   else if(!VerifyLicense())
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("FATAL: MultiBotPro initialization aborted due to invalid license.");
      return INIT_FAILED;
   }
   G_IS_DEINIT = false;
   G_InitInProgress = true;
   Comment("... loading ...");
   SmartHedge_ResetAll();
  // FIX: Set a shorter timeout (e.g., 10 seconds)
   Trade.SetAsyncMode(false);
   Trade.SetDeviationInPoints(50); // Allow some slippage to avoid rejections
   Trade.SetTypeFilling(ORDER_FILLING_IOC); 
   
   // Add this line if your CTrade object supports it (Standard Library):
   // Trade.SetTimeout(2000); // 10 Seconds (if using custom CTrade class)
  
// 1. Initialize Timeframe Array
   Timeframes[0] = PERIOD_M1;
   TimeframeEnabled[0] = UseM1;
   Timeframes[1] = PERIOD_M3;
   TimeframeEnabled[1] = UseM3;
   Timeframes[2] = PERIOD_M15;
   TimeframeEnabled[2] = UseM15;
   Timeframes[3] = PERIOD_H1;
   TimeframeEnabled[3] = UseH1;
   Timeframes[4] = PERIOD_H4;
   TimeframeEnabled[4] = UseH4;
   Timeframes[5] = PERIOD_D1;
   TimeframeEnabled[5] = UseD1;
   Timeframes[6] = PERIOD_W1;
   TimeframeEnabled[6] = UseW1;

// 1b. Prime active strategy globals before symbol handles are created
   G_MA1_Period = MA1_Period;
   G_MA2_Period = MA2_Period;
   G_Box_Lookback = Box_Lookback;
   G_ADX_Period = ADX_Period;
   G_ADX_MinLevel = ADX_MinLevel;
   G_CurrencyStrengthDelta = CurrencyStrengthDelta;
   G_GridMultiplier = GridMultiplier;

// 1c. Ensure SQLite runtime schema is initialized before any worker/coordinator IPC
   if(InpV3_EnableSQLiteBridge)
   {
      V3_EnsureRuntimeSchema(InpV3_SQLitePath);
      if(IsBridgeRuntimeEnabled())
      {
         string initChannels[];
         int initChCount = MBP_ParseMasterBridgeChannels(initChannels);
         for(int ic = 0; ic < initChCount; ic++)
            V3_EnsureBridgeSchema(InpV3_SQLitePath, initChannels[ic]);
      }
   }

// 2. Build symbol list
    BuildSymbolList();
    if(IsParallelCoordinatorMode())
       MBP_EnsureWorkerSlots();
    else
       ArrayResize(G_WorkerSlots, 0);

    if(IsParallelWorkerMode())
       MasterPublishWorkerHeartbeatState("BOOTING", true);

// 3. DETERMINE REAL SYMBOL
   string parts[];
   if(StringSplit(_Symbol, '_', parts) > 0)
     {
      RealSymbol = parts[0];
     }
   else
     {
      RealSymbol = _Symbol;
     }

   G_FastChartSwitchMode = ConsumeFastChartSwitchPending();
   if(G_FastChartSwitchMode)
      RestoreFastChartSwitchDashboardState();

   if(!IsParallelWorkerMode())
      G_Coordinator.Initialize();

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Analysis symbol: ", _Symbol);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Execution symbol: ", RealSymbol);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Data mode: ", MBP_DataModeToText(MBP_EffectiveDataMode()),
         G_DataModeOverrideEnabled ? " (dashboard override)" : "");

   if(TradingSymbolsCount == 0)
     {
      string noSymbolsMsg = "No symbols configured. Set ManualSymbols, enable TradeAllMarketWatch, or turn on UseChartSymbol.";
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(noSymbolsMsg);
      Comment(noSymbolsMsg);
      return INIT_FAILED;
     }

// 4. Initialize symbol data array
   ArrayResize(SymbolData, TradingSymbolsCount);
   for(int i = 0; i < TradingSymbolsCount; i++)
   {
      MBP_ResetSymbolPointerState(SymbolData[i]);

      string seededSymbol = TradingSymbols[i];
      if(i >= 0 && i < ArraySize(G_RuntimeSymbols) && G_RuntimeSymbols[i].analysis_symbol != "")
         seededSymbol = G_RuntimeSymbols[i].analysis_symbol;

      string seededBaseSymbol = GetBaseSymbol(TradingSymbols[i]);
      if(seededBaseSymbol == "")
         seededBaseSymbol = GetBaseSymbol(seededSymbol);
      if(seededBaseSymbol == "")
         seededBaseSymbol = TradingSymbols[i];

      SymbolData[i].symbol = TradingSymbols[i];
      SymbolData[i].BaseSymbol = seededBaseSymbol;
      SymbolData[i].AnalysisSymbol = seededBaseSymbol;
      ENUM_MBP_DATA_MODE effectiveMode = MBP_EffectiveDataMode();
      SymbolData[i].DataMode = effectiveMode;
      SymbolData[i].active = false;
      SymbolData[i].LastTickMsc = 0;
      SymbolData[i].LastProcessedSourceTickMsc = 0;
      SymbolData[i].LastProcessedSourceTickCountAtMsc = 0;
      SymbolData[i].BoxHistoryWarmupQueued = false;
      SymbolData[i].BoxHistoryWarmupDone = false;
      SymbolData[i].BoxHistoryWarmupNextAttemptMs = 0;
      SymbolData[i].BoxHistoryWarmupInProgress = false;
      SymbolData[i].BoxHistoryWarmupCursor = 0;
      SymbolData[i].BoxHistoryWarmupBarsToCheck = 0;
      SymbolData[i].BoxHistoryWarmupPrevHigh = 0.0;
      SymbolData[i].BoxHistoryWarmupPrevLow = 0.0;
      SymbolData[i].BoxHistoryWarmupLastTotalBars = 0;
   }

   // Coordinator and standalone master own the analysis engine. Worker charts
   // are execution-only runtimes and must not initialize a second master engine
   // or compete for shared ShadowMaster/chart state.
   if(!IsParallelWorkerMode())
   {
      if(!InitializeMasterAnalysisEngine())
         return INIT_FAILED;
   }

   int activeSymbolsInitialized = 0;
   for(int i = 0; i < TradingSymbolsCount; i++)
   {
      string initialSymbol = TradingSymbols[i];
      if(i >= 0 && i < ArraySize(G_RuntimeSymbols) && G_RuntimeSymbols[i].analysis_symbol != "")
         initialSymbol = G_RuntimeSymbols[i].analysis_symbol;

      if(IsParallelWorkerMode() && !MBP_RuntimeWorkerOwnsSymbol(initialSymbol))
      {
         SymbolData[i].active = false;
         continue;
      }

      bool symbolInitialized = IsParallelCoordinatorMode()
                               ? InitializeCoordinatorSymbolState(initialSymbol, i)
                               : InitializeSymbolData(initialSymbol, i, MBP_EffectiveDataMode());
      if(!symbolInitialized) 
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Failed to initialize symbol: ", TradingSymbols[i]);
         SymbolData[i].active = false;
         continue;
      }

      SymbolData[i].BasketId = 1;
      SymbolData[i].IsPrimaryBasket = true;
      SymbolData[i].BasketActive = false;
      SymbolData[i].BasketInitialEntry = 0.0;
      SymbolData[i].BasketDirection = POSITION_TYPE_BUY;
      LoadBankState(i);
      activeSymbolsInitialized++;
   }
   G_FastChartSwitchMode = false;

   if(activeSymbolsInitialized == 0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("No symbols initialized successfully. Aborting startup.");
      return INIT_FAILED;
   }

// 5. Initialize excluded symbols array
   if(ExcludeSymbols != "")
     {
      StringSplit(ExcludeSymbols, ',', ExcludedSymbols);
     }

// 6. Set trade parameters
   Trade.SetDeviationInPoints(Slippage);

   // Compute effective magic — workers offset by index*STRIDE so each worker's
   // CloseByMagic only touches its own positions. Coordinator/legacy keep base magic.
   if(IsParallelWorkerMode() && G_RuntimeWorkerIndex >= 0 &&
      G_RuntimeWorkerIndex < MBP_WORKER_MAGIC_MAX_OFFSETS)
   {
      G_EffectiveMagicNumber = (long)MagicNumber + (long)G_RuntimeWorkerIndex * MBP_WORKER_MAGIC_STRIDE;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Worker ", G_RuntimeWorkerIndex,
            " effective magic: ", G_EffectiveMagicNumber, " (base ", MagicNumber, ").");
   }
   else
   {
      G_EffectiveMagicNumber = (long)MagicNumber;
   }
   Trade.SetExpertMagicNumber(G_EffectiveMagicNumber);

   if(IsParallelWorkerMode())
   {
      LastGlobalDailyReset = TimeCurrent();
      GlobalTotalProfit = 0;
      GlobalTotalLoss = 0;
      DailyGlobalProfit = 0;
      DailyGlobalLoss = 0;
      GlobalTradingEnabled = true;
      IsPaused = false;
      ResetBridgePendingRequest();
      ResetDashboardHeartbeat();
      ResetEntryGateDiagnostics();

      for(int i = 0; i < TradingSymbolsCount; i++)
      {
         if(SymbolData[i].active)
            AdoptAllMultiBasketsOnStartup(i);
      }

      ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);
      if(DashboardEnabledForThisChart())
      {
         DestroyDashboard();
         CreateDashboard();
      }
      else
         DestroyDashboard();
      InitIndicatorOverlay();
      G_WorkerDeferredInitialVisuals = true;

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("MultiBotPro EA Initialized Successfully");
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Account: ", AccountInfoDouble(ACCOUNT_BALANCE), " ", AccountInfoString(ACCOUNT_CURRENCY));
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Risk Mode: ", EnumToString(RiskMode));
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Grid Distance Type: ", EnumToString(GridDistanceType));
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Lock Trail: ", EnumToString(LockTrail));
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Stack Mode: ", StackMode ? "ON" : "OFF", " | Stack Start: ", StackStart);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Grid Lot Size Mode: ", EnumToString(GridRiskType));
      ApplyPanelChartForegroundMode();
      InitReferenceEquity();

      MasterStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      m_day_start_equity = AccountInfoDouble(ACCOUNT_EQUITY);
      if(InpMasterRiskMode == RISK_TRAILING)
      {
         double base = (InpStartingBalance > 0) ? InpStartingBalance : MasterStartEquity;
         EffectiveMasterRisk = base * (InpTrailPercent / 100.0);
      }
      else
      {
         EffectiveMasterRisk = InpMasterRisk;
      }

      Worker_InitSyntheticStandbyFactories();
      ShadowMaster_PollConfigUpdates(true);
      G_WorkerBootstrapCompleted = true;
      G_InitInProgress = false;
      MasterPublishWorkerHeartbeatState("RUNNING", true);
      const ENUM_MBP_DATA_MODE workerDataMode = MBP_EffectiveDataMode();
      int workerTimerMs = MBP_IsSyntheticDataMode(workerDataMode)
                          ? MBP_Speed_WorkerTimerMs()
                          : MathMax(125, MBP_Speed_WorkerTimerMs());
      EventSetMillisecondTimer(workerTimerMs);
      Comment("");
      return INIT_SUCCEEDED;
   }

// 7. Initialize Global Tracking
   LastGlobalDailyReset = TimeCurrent();
   GlobalTotalProfit = 0;
   GlobalTotalLoss = 0;
   DailyGlobalProfit = 0;
   DailyGlobalLoss = 0;
   GlobalTradingEnabled = true;
   IsPaused = false;
   ResetBridgePendingRequest();
   ResetDashboardHeartbeat();
   ResetEntryGateDiagnostics();

   if(!IsParallelCoordinatorMode())
   {
      for(int i = 0; i < TradingSymbolsCount; i++)
         AdoptAllMultiBasketsOnStartup(i);
   }

// 8. Chart/UI preparation
   // Timer is armed only after all startup state is fully initialized below.

// Force cleanup of old visual lines
   ObjectsDeleteAll(0, "BoxSeg_");
   ObjectsDeleteAll(0, "BoxVert_");
   ObjectsDeleteAll(0, MBV_PREFIX);

// Enable dragging
   ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);

// Create Dashboard
   if(DashboardEnabledForThisChart())
     {
      DestroyDashboard();
      CreateDashboard();
     }
   else
      DestroyDashboard();
// Initialize Manual Panel State (Hidden by default)
//ShowManualPanel = true;

// Force Initial Calculation (Box Levels)
    if(!IsParallelCoordinatorMode())
    {
       for(int i = 0; i < TradingSymbolsCount; i++)
       {
          if(SymbolData[i].active && SymbolData[i].symbol == _Symbol)
             UpdateBoxLevels(i);
       }

       InitIndicatorOverlay();
       RefreshCurrentChartBoxLines(true);
       RefreshIndicatorOverlay(true);
    }

// 9. LOGGING & DEBUG PRINTS
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("MultiBotPro EA Initialized Successfully");
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Account: ", AccountInfoDouble(ACCOUNT_BALANCE), " ", AccountInfoString(ACCOUNT_CURRENCY));
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Risk Mode: ", EnumToString(RiskMode));
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Grid Distance Type: ", EnumToString(GridDistanceType));
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Lock Trail: ", EnumToString(LockTrail));
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Stack Mode: ", StackMode ? "ON" : "OFF", " | Stack Start: ", StackStart);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Grid Lot Size Mode: ", EnumToString(GridRiskType));
   ApplyPanelChartForegroundMode();

// Timezone Check (Live Only)
   if(MQLInfoInteger(MQL_TESTER) == 0)
     {
      datetime gmt = TimeGMT();
      datetime srv = TimeCurrent();
      int offset = 0;
      string offsetReason = "";
      bool detectedOffsetOk = MBP_DetectServerGMTOffset(offset, offsetReason);

      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("--- TIMEZONE CHECK ---");
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("GMT Time: ", gmt);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("Trade Server Time: ", TimeTradeServer());
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("Server Time: ", srv);
      if(detectedOffsetOk)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("Detected Server Offset: UTC ", (offset >= 0 ? "+" : ""), offset);
         if(offsetReason != "")
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Timezone note: ", offsetReason);
      }
      else
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Detected Server Offset invalid (", offsetReason,
               "). Using configured InpServerGMTOffset: UTC ",
               (offset >= 0 ? "+" : ""), offset);
      }
     }
     
   InitReferenceEquity();
   
   // 1. Default to user inputs initially
   G_MA1_Period = MA1_Period;
   G_MA2_Period = MA2_Period;
   G_Box_Lookback = Box_Lookback;
   G_ADX_Period = ADX_Period;
   G_ADX_MinLevel = ADX_MinLevel;
   G_CurrencyStrengthDelta = CurrencyStrengthDelta;
   G_GridMultiplier = GridMultiplier;

   if(ShadowMaster_IsAiRuntimeEnabled() && ShadowMaster_ShouldOwnRuntime())
   {
      ShadowMaster_WriteRuntimeConfig(true);
      ShadowMaster_Supervise(true);
      ShadowMaster_PollConfigUpdates(true);
   }
   
// --- CRITICAL FIX FOR LAZY LOADER ---
// We reset the array to 0. This signals OnTimer to open the charts.
   ArrayResize(MyChartIDs, 0);
   
   // --- PERSISTENT MASTER EQUITY (Durable per-channel baselines, survives reinstalls & reloads) ---
   if(!IsParallelWorkerMode())
      Master_InitAllChannelBaselines();

   if(MasterStartEquity <= 0.0)
      MasterStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(m_day_start_equity <= 0.0)
      m_day_start_equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(m_current_day_of_year < 0)
      m_current_day_of_year = Master_GetNySessionDayOfYear();
   EffectiveMasterRisk = Master_ComputeEffectiveRiskForStartEquity(MasterStartEquity);
   if(g_HighWaterMark <= 0.0)
      g_HighWaterMark = Master_GetTrailBasisValue(AccountInfoDouble(ACCOUNT_EQUITY), AccountInfoDouble(ACCOUNT_BALANCE));
   g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk;
   if(!IsParallelWorkerMode() && IsBridgeRuntimeEnabled())
   {
      Master_LoadPersistedStopState();
      Master_SyncStopFlagGVs();
      G_SystemState.SetDayStartEquity(m_day_start_equity);
      G_SystemState.SetMasterStartEquity(MasterStartEquity);
      G_SystemState.SetHighWaterMark(g_HighWaterMark);
      G_SystemState.SetTrailingStopLevel(g_TrailingStopLevel);
      G_SystemState.SetEffectiveMasterRisk(EffectiveMasterRisk);
      G_SystemState.SetDailyStopHit(m_daily_stop_hit);
      G_SystemState.SetTotalStopHit(m_total_stop_hit);
      if((m_daily_stop_hit || m_total_stop_hit) && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("%s [MasterStop] Restored persisted stop state: daily_stop=%s total_stop=%s day_of_year=%d",
                     EmojiShield(), (m_daily_stop_hit ? "YES" : "NO"), (m_total_stop_hit ? "YES" : "NO"), m_current_day_of_year);
   }

   // if(!MasterGUI.CreatePanel("HedgeMaster", true)) return INIT_FAILED;
   // -----------------------------------
   // --- INITIALIZE SQLITE BRIDGE ---
   if(InpV3_EnableSQLiteBridge)
   {
      if(V3_EnsureRuntimeSchema(InpV3_SQLitePath))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " SQLite bridge initialized: ", InpV3_SQLitePath);
         if(IsBridgeRuntimeEnabled())
         {
            string bChannels[];
            int bCount = MBP_ParseMasterBridgeChannels(bChannels);
            for(int bc = 0; bc < bCount; bc++)
            {
               if(V3_EnsureBridgeSchema(InpV3_SQLitePath, bChannels[bc]) &&
                  MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                  Print(EmojiBrain(), " Shared hedge IPC database [", bChannels[bc], "]: ",
                        V3_GetBridgeDatabaseFileName(InpV3_SQLitePath, bChannels[bc]));
               V3_InsertEventRow(InpV3_SQLitePath, bChannels[bc], "master_init", "{\"status\":\"ready\"}");
            }
         }
      }
      else
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " SQLite runtime schema init failed. Falling back to the file bridge.");
      }
   }

    if(IsBridgeRuntimeEnabled())
    {
       DeleteExpiredMasterReinitMarker();
       if(!IsParallelWorkerMode())
       {
          Master_EnforceRiskStopThresholds();
          MasterPublishBridgeState(true);
       }
    }

    if(IsParallelWorkerMode())
    {
       G_WorkerBootstrapCompleted = true;
       MasterPublishWorkerHeartbeatState("RUNNING", true);
    }

    //EventSetTimer(60); // Set a 60-second timer
    G_MasterUiPriorityUntilMs = 0;
    G_InitInProgress = false;
    if(IsBridgeRuntimeEnabled() && !IsParallelWorkerMode())
       MasterPublishBridgeState(true);
    int timerIntervalMs = IsParallelCoordinatorMode() ? MBP_Speed_CoordinatorTimerMs() : MBP_Speed_WorkerTimerMs();
    if(!IsParallelCoordinatorMode() && !IsParallelWorkerMode() &&
       !MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
       timerIntervalMs = MathMax(125, timerIntervalMs);
    EventSetMillisecondTimer(timerIntervalMs);
   Comment("");
   return INIT_SUCCEEDED;
  }
//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void MBP_CoordinatorCloseAllWorkersFirst(const int reason)
{
   if(G_CoordWorkersClosedThisDeinit || !IsParallelCoordinatorMode())
      return;

   if(MBP_ShouldMarkWorkerReloadingOnDeinit(reason))
   {
      MBP_MarkCoordinatorReloading(G_RuntimeCoordinatorKey);
      return;
   }

   G_CoordWorkersClosedThisDeinit = true;
   ulong closeStartMs = GetTickCount64();
   const long myChartId = ChartID();

   if(G_RuntimeCoordinatorKey != "")
   {
      GlobalVariableSet(MBP_CoordShutdownGVName(G_RuntimeCoordinatorKey), (double)GetTickCount64());
      MBP_ClearCoordinatorReloading(G_RuntimeCoordinatorKey);
   }
   MBP_DeleteCoordinatorAliveHeartbeat(G_RuntimeCoordinatorKey);
   GlobalVariablesFlush();

   long workerCharts[];
   ArrayResize(workerCharts, 0);

   // 1. Tracked worker slots
   for(int s = 0; s < ArraySize(G_WorkerSlots); s++)
   {
      long slotChartId = G_WorkerSlots[s].chartId;
      if(slotChartId <= 0 || slotChartId == myChartId)
         continue;
      bool exists = false;
      for(int k = 0; k < ArraySize(workerCharts); k++)
      {
         if(workerCharts[k] == slotChartId)
         {
            exists = true;
            break;
         }
      }
      if(!exists)
      {
         int n = ArraySize(workerCharts);
         ArrayResize(workerCharts, n + 1);
         workerCharts[n] = slotChartId;
      }
   }

   // 2. Open charts matching worker assignment OR terminal-owned custom symbol with worker marker/EA
   long scanChartId = ChartFirst();
   while(scanChartId >= 0)
   {
      long nextChartId = ChartNext(scanChartId);
      if(scanChartId > 0 && scanChartId != myChartId)
      {
         bool match = false;
         string assignedSymbol = "";
         string assignedSymbolsCsv = "";
         string assignedChartSymbol = "";
         string assignedCoordinatorKey = "";
         long assignedCoordinatorChartId = 0;
         string assignedSignature = "";
         datetime assignedAt = 0;
         if(MBP_ReadWorkerAssignment(scanChartId,
                                     assignedSymbol,
                                     assignedSymbolsCsv,
                                     assignedChartSymbol,
                                     assignedCoordinatorKey,
                                     assignedCoordinatorChartId,
                                     assignedSignature,
                                     assignedAt))
         {
            bool keyMatches = (G_RuntimeCoordinatorKey != "" &&
                               MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, G_RuntimeCoordinatorKey));
            bool chartMatches = (assignedCoordinatorChartId > 0 && assignedCoordinatorChartId == myChartId);
            if(keyMatches || chartMatches)
               match = true;
         }

         if(!match)
         {
            string cSym = ChartSymbol(scanChartId);
            if(cSym != "" && MBP_OwnsCustomSymbol(cSym) &&
               (MBP_HasWorkerLaunchMarker(scanChartId) || MBP_ChartHasOwnExpertAttached(scanChartId)))
               match = true;
         }

         if(match)
         {
            bool exists = false;
            for(int k = 0; k < ArraySize(workerCharts); k++)
            {
               if(workerCharts[k] == scanChartId)
               {
                  exists = true;
                  break;
               }
            }
            if(!exists)
            {
               int n = ArraySize(workerCharts);
               ArrayResize(workerCharts, n + 1);
               workerCharts[n] = scanChartId;
            }
         }
      }
      scanChartId = nextChartId;
   }

   // 3. Remove assignment/launch markers and close every worker chart immediately
   int totalWorkers = ArraySize(workerCharts);
   for(int w = 0; w < totalWorkers; w++)
   {
      long workerChartId = workerCharts[w];
      if(workerChartId <= 0 || workerChartId == myChartId)
         continue;
      string assignmentFile = MBP_WorkerAssignmentFile(workerChartId);
      if(FileIsExist(assignmentFile, FILE_COMMON))
         FileDelete(assignmentFile, FILE_COMMON);
      MBP_ClearWorkerLaunchMarker(workerChartId);
      ResetLastError();
      ChartClose(workerChartId);
   }

   // 4. Short bounded verification pass (skip Sleep on REASON_CLOSE)
   int closedCount = totalWorkers;
   if(totalWorkers > 0 && reason != REASON_CLOSE)
   {
      bool retried = false;
      while((GetTickCount64() - closeStartMs) < 150)
      {
         int aliveCount = 0;
         bool doRetry = (!retried && (GetTickCount64() - closeStartMs) >= 60);
         for(int w = 0; w < totalWorkers; w++)
         {
            long workerChartId = workerCharts[w];
            if(workerChartId <= 0 || workerChartId == myChartId)
               continue;
            if(MBP_IsChartAlive(workerChartId))
            {
               aliveCount++;
               if(doRetry)
               {
                  ResetLastError();
                  ChartClose(workerChartId);
               }
            }
         }
         if(doRetry)
            retried = true;
         closedCount = totalWorkers - aliveCount;
         if(aliveCount == 0)
            break;
         Sleep(20);
      }
   }

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("%s Coordinator closed %d/%d worker chart(s) before completing deinit; leaving coordinator chart %I64d open.",
                  EmojiBrain(), closedCount, totalWorkers, myChartId);
}

void Master_OnDeinit(const int reason)
  {
    ulong deinitStartMs = GetTickCount64();
    const long myChartId = ChartID();
    const bool isCoordShutdown = IsParallelCoordinatorMode() &&
                                 !MBP_ShouldMarkWorkerReloadingOnDeinit(reason);

    // Fallback only: normally MBP_CoordinatorCloseAllWorkersFirst() already ran
    // at the very first line of OnDeinit() before any DLL/visual teardown.
    if(isCoordShutdown && !G_CoordWorkersClosedThisDeinit)
       MBP_CoordinatorCloseAllWorkersFirst(reason);

    const bool closeWorkerChartOnDeinit =
       IsParallelWorkerMode() &&
       !MBP_ShouldMarkWorkerReloadingOnDeinit(reason) &&
       reason != REASON_CHARTCLOSE &&
       reason != REASON_CLOSE &&
       ChartID() != G_RuntimeAssignedCoordinatorChartId &&
       ChartID() != G_MasterHostChartID;
    G_CoordinatorReloading = (IsParallelCoordinatorMode() &&
                              MBP_ShouldMarkWorkerReloadingOnDeinit(reason));
    ShutdownMasterAnalysisEngine();
    G_CoordinatorReloading = false;
    SaveAllBankStates();
    if(IsBridgeRuntimeEnabled() && ArraySize(G_SignalQueue) > 0)
       FlushBridgeSignalQueue();
    G_WorkerBootstrapCompleted = false;
     
    G_IS_DEINIT = true; // Raise the flag first
   DestroyIndicatorOverlay();
   ForceDeleteAllBotObjects();
   
// 1. Deinitialize all symbol data (Releases Indicators)

   for(int i = 0; i < ArraySize(SymbolData); i++)
      {
       DeinitializeSymbolData(i);
      }

   ReleaseCurrencyStrengthHandles();

   if(IsParallelWorkerMode())
   {
      string workerSymbol = G_RuntimeAssignedWorkerSymbol;
      if(workerSymbol == "")
         workerSymbol = GetBaseSymbol(G_RuntimeAssignedChartSymbol);
      if(workerSymbol == "")
         workerSymbol = GetBaseSymbol(_Symbol);
      if(workerSymbol == "")
         workerSymbol = _Symbol;

      string assignedSymbolsCsv = MBP_GetAssignedWorkerSymbolsCsv();
      string assignedChartSymbol = G_RuntimeAssignedChartSymbol;
      if(assignedChartSymbol == "")
         assignedChartSymbol = ChartSymbol(0);
      string assignmentSignature = G_RuntimeAssignedWorkerSignature;
      if(assignmentSignature == "")
         assignmentSignature = MBP_BuildWorkerAssignmentSignature(workerSymbol, assignedChartSymbol, assignedSymbolsCsv);

      if(MBP_ShouldMarkWorkerReloadingOnDeinit(reason) &&
         !G_WorkerDetachingForShutdown &&
         !G_WorkerCoordinatorDegraded)
      {
         MBP_WriteWorkerHeartbeatRecord(workerSymbol,
                                       G_RuntimeCoordinatorKey,
                                       assignedChartSymbol,
                                       assignedSymbolsCsv,
                                       assignmentSignature,
                                       "RELOADING",
                                       0,
                                       MBP_RuntimeServerNow(),
                                       ChartID());
      }
      else
      {
         const bool skipBlockingWorkerSqlite =
            (G_WorkerDetachingForShutdown ||
             MBP_IsCoordinatorShutdownActiveForWorker() ||
             reason == REASON_CHARTCLOSE ||
             reason == REASON_CLOSE);
         if(!skipBlockingWorkerSqlite)
         {
            MBP_WriteWorkerHeartbeatRecord(workerSymbol,
                                          G_RuntimeCoordinatorKey,
                                          assignedChartSymbol,
                                          assignedSymbolsCsv,
                                          assignmentSignature,
                                          "STOPPING",
                                          0,
                                          MBP_RuntimeServerNow(),
                                          ChartID());
            if(InpV3_EnableSQLiteBridge && V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath))
               V3_DeleteWorkerStatus(InpV3_SQLitePath, G_RuntimeCoordinatorKey, workerSymbol, ChartID());
         }

         string heartbeatFile = MBP_WorkerHeartbeatFile(workerSymbol, G_RuntimeCoordinatorKey);
         if(FileIsExist(heartbeatFile, FILE_COMMON) &&
            MBP_IsHeartbeatOwnedByChart(workerSymbol,
                                        G_RuntimeCoordinatorKey,
                                        assignmentSignature,
                                        ChartID()))
         {
            FileDelete(heartbeatFile, FILE_COMMON);
         }
         MBP_ClearWorkerLaunchMarker(ChartID());
         string assignmentFile = MBP_WorkerAssignmentFile(ChartID());
         if(FileIsExist(assignmentFile, FILE_COMMON))
            FileDelete(assignmentFile, FILE_COMMON);
      }
   }

   if(IsBridgeRuntimeEnabled() && !IsParallelWorkerMode())
   {
      double currentEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      if(AccountInfoInteger(ACCOUNT_LOGIN) > 0 && currentEquity > 0.0)
      {
         bool isHotReload = MBP_ShouldMarkWorkerReloadingOnDeinit(reason);
         SmartHedge_ReconcileProtectedTrades();
         string dChannels[];
         int dChCount = MBP_ParseMasterBridgeChannels(dChannels);
         for(int dc = 0; dc < dChCount; dc++)
         {
            int dSlot = Master_EnsureChannelBaselineSlot(dChannels[dc]);
            if(dSlot < 0)
               continue;
            double chStartEq = G_MasterChannelBaselines[dSlot].start_equity;
            double chDayEq = G_MasterChannelBaselines[dSlot].day_start_equity;
            double totalPnL = currentEquity - chStartEq;
            double dailyPnL = currentEquity - chDayEq;
            SmartHedge_ApplyPnLAdjustments(totalPnL, dailyPnL);

            HedgeState deinitState;
            ZeroMemory(deinitState);
            double deinitBal = AccountInfoDouble(ACCOUNT_BALANCE);
            double deinitStartBal = (G_MasterChannelBaselines[dSlot].start_balance > 0.0)
                                    ? G_MasterChannelBaselines[dSlot].start_balance
                                    : chStartEq;
            double deinitBalPnL = (deinitBal > 0.0) ? (deinitBal - deinitStartBal) : totalPnL;
            deinitState.master_current_equity = currentEquity;
            deinitState.master_start_equity = chStartEq;
            deinitState.master_pnl = totalPnL;
            deinitState.master_balance_pnl = deinitBalPnL;
            deinitState.master_daily_pnl = dailyPnL;
            double deinitEffRisk = Master_ComputeEffectiveRiskForStartEquity(chStartEq);
            double deinitHwm = (G_MasterChannelBaselines[dSlot].high_water_mark > 0.0)
                               ? G_MasterChannelBaselines[dSlot].high_water_mark
                               : MathMax(chStartEq, currentEquity);
            deinitState.master_target_risk = deinitEffRisk;
            deinitState.master_target_profit = InpMasterTargetProfit;
            deinitState.master_daily_limit = InpMasterDailyLoss;
            deinitState.master_daily_target = InpMasterDailyProfit;
            deinitState.slave_target_gain = InpSlaveGain;
            deinitState.is_daily_stopped = m_daily_stop_hit;
            deinitState.is_total_stopped = m_total_stop_hit;
            deinitState.is_paused = isHotReload ? IsPaused : true;
            deinitState.reset_id = (ulong)G_MasterChannelBaselines[dSlot].reset_id;
            deinitState.last_heartbeat = (ulong)TimeGMT();
            deinitState.master_risk_mode = (InpMasterRiskMode == RISK_TRAILING ? 1 : 0);
            deinitState.master_stop_floor_eq = (InpMasterRiskMode == RISK_TRAILING)
                                               ? (deinitHwm - deinitEffRisk)
                                               : (chStartEq - deinitEffRisk);

            MBP_WriteMasterStateFileAtomic(dChannels[dc], deinitState);
            if(isHotReload && InpV3_EnableSQLiteBridge && (GetTickCount64() - deinitStartMs) < 500)
               V3_WriteMasterStateRow(InpV3_SQLitePath, dChannels[dc], deinitState);
         }
      }

      string reinitFile = GetMasterReinitFile();
      int hReinit = FileOpen(reinitFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
      if(hReinit != INVALID_HANDLE)
      {
         FileWriteLong(hReinit, (long)(TimeGMT() + 120));
         FileClose(hReinit);
      }
   }

   if(IsParallelCoordinatorMode())
   {
      MBP_PurgeWorkerLaunchMarkers();
   }

// 2. Remove timer
   EventKillTimer();
   V3_CloseCachedDatabase();
   ResetBridgePendingRequest();

// 3. Final sweep to guarantee both panels and all visuals are destroyed
   MBP_ImmediateDestroyAllPanelsAndVisuals();

   if(closeWorkerChartOnDeinit && !IsParallelCoordinatorMode())
   {
      ResetLastError();
      if(ChartClose(ChartID()))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print(EmojiBrain(), " Worker closed its chart ", ChartID(), " after coordinator removal.");
      }
      else if(_LastError != 4102 && _LastError != 4022 && MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
      {
         Print(EmojiWarning(), " Worker could not close its chart ", ChartID(),
               " (error=", _LastError, ").");
      }
   }

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("MultiBotPro EA Deinitialized");
  }

//+------------------------------------------------------------------+
//| Timer function for periodic updates                              |
//+------------------------------------------------------------------+
bool MasterIsUiPriorityWindowActive()
{
   ulong nowMs = GetTickCount();
   if(nowMs < G_MasterUiPriorityUntilMs)
      return true;
   if(MasterHasQueuedUiCommands() || MasterHasPendingTradeControlJob())
      return true;
   if(IsDragging || G_DashboardDragArmed || Panel_IsModifying || ShowManualSection || ShowTradeList)
      return true;
   return false;
}

void MasterPublishCoordinatorAliveHeartbeatFast()
{
   if(!IsParallelCoordinatorMode() || !MBP_HasCoordinatorLease() || G_RuntimeCoordinatorKey == "")
      return;

   MBP_WriteCoordinatorAliveHeartbeat(G_RuntimeCoordinatorKey, ChartID());
}

// A worker with live baskets remains responsible for managing those trades if
// its coordinator is delayed or exits. Degraded mode pauses fresh signal
// entries while existing grid recovery and phase-2 management keep running.
bool MBP_IsCoordinatorShutdownActiveForWorker()
{
   if(!IsParallelWorkerMode() || G_RuntimeCoordinatorKey == "")
      return false;

   string shutdownGV = MBP_CoordShutdownGVName(G_RuntimeCoordinatorKey);
   if(!GlobalVariableCheck(shutdownGV))
      return false;

   ulong shutdownMs = (ulong)GlobalVariableGet(shutdownGV);
   ulong checkNowMs = GetTickCount64();
   if(shutdownMs == 0 || checkNowMs < shutdownMs || (checkNowMs - shutdownMs) > 60000)
      return false;

   if(G_WorkerBootMs > 0 && shutdownMs >= G_WorkerBootMs)
      return true;

   if(G_WorkerBootMs >= shutdownMs && (G_WorkerBootMs - shutdownMs) <= 15000 &&
      !MBP_IsCoordinatorLeaseHeldByAnother(G_RuntimeCoordinatorKey))
      return true;

   return false;
}

bool MBP_WorkerShouldStopForMissingCoordinator(const string context)
{
   if(!IsParallelWorkerMode() || G_RuntimeCoordinatorKey == "")
   {
      G_WorkerCoordinatorDegraded = false;
      return false;
   }

   static ulong s_lastCoordCheckMs = 0;
   const ulong checkNowMs = GetTickCount64();
   if((context == "timer" || context == "tick") && s_lastCoordCheckMs > 0 &&
      checkNowMs >= s_lastCoordCheckMs &&
      (checkNowMs - s_lastCoordCheckMs) < 1000)
      return G_WorkerCoordinatorDegraded;
   if(context == "timer" || context == "tick")
      s_lastCoordCheckMs = checkNowMs;

   if(MBP_IsCoordinatorShutdownActiveForWorker())
   {
      G_WorkerDetachingForShutdown = true;
      G_WorkerCoordinatorDegraded = true;
      string detachSymbol = G_RuntimeAssignedWorkerSymbol;
      if(detachSymbol == "")
         detachSymbol = GetBaseSymbol(G_RuntimeAssignedChartSymbol);
      if(detachSymbol == "")
         detachSymbol = GetBaseSymbol(_Symbol);
      if(detachSymbol == "")
         detachSymbol = _Symbol;
      string detachHbFile = MBP_WorkerHeartbeatFile(detachSymbol, G_RuntimeCoordinatorKey);
      if(FileIsExist(detachHbFile, FILE_COMMON) &&
         MBP_IsHeartbeatOwnedByChart(detachSymbol, G_RuntimeCoordinatorKey, G_RuntimeAssignedWorkerSignature, ChartID()))
         FileDelete(detachHbFile, FILE_COMMON);
      string staleRestoreTpl = MBP_ReadWorkerRestoreTemplate(ChartID());
      if(staleRestoreTpl != "" && FileIsExist(staleRestoreTpl, FILE_COMMON))
         FileDelete(staleRestoreTpl, FILE_COMMON);
      string ownAssignFile = MBP_WorkerAssignmentFile(ChartID());
      if(FileIsExist(ownAssignFile, FILE_COMMON))
         FileDelete(ownAssignFile, FILE_COMMON);
      MBP_ClearWorkerLaunchMarker(ChartID());
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[Worker] Coordinator shutdown detected; removing worker and closing chart ", ChartID(), ".");
      MBP_ImmediateDestroyAllPanelsAndVisuals();
      bool closedDirect = false;
      if(ChartID() != G_RuntimeAssignedCoordinatorChartId && ChartID() != G_MasterHostChartID)
      {
         ResetLastError();
         closedDirect = ChartClose(ChartID());
      }
      if(!closedDirect)
         ExpertRemove();
      return true;
   }

   // Belt-and-suspenders: if the coordinator died abnormally (e.g. Abnormal termination)
   // and never wrote the shutdown GV, its exclusive OS file lease is automatically released.
   static ulong s_leaseMissingSinceMs = 0;
   bool coordLeaseHeld = MBP_IsCoordinatorLeaseHeldByAnother(G_RuntimeCoordinatorKey);
   bool coordReloading = MBP_IsCoordinatorReloadingActive(G_RuntimeCoordinatorKey);
   if(coordLeaseHeld || coordReloading)
   {
      s_leaseMissingSinceMs = 0;
   }
   else
   {
      if(s_leaseMissingSinceMs == 0)
         s_leaseMissingSinceMs = checkNowMs;
      if((checkNowMs - s_leaseMissingSinceMs) >= 4000)
      {
         string aliveCheckGV = MBP_CoordAliveGVName(G_RuntimeCoordinatorKey);
         bool hbMissingOrStale = true;
         if(GlobalVariableCheck(aliveCheckGV))
         {
            ulong lastHb = (ulong)GlobalVariableGet(aliveCheckGV);
            if(lastHb > 0 && checkNowMs >= lastHb && (checkNowMs - lastHb) <= 3000)
               hbMissingOrStale = false;
         }
         if(hbMissingOrStale)
         {
            G_WorkerDetachingForShutdown = true;
            G_WorkerCoordinatorDegraded = true;
            string detachSymbol = G_RuntimeAssignedWorkerSymbol;
            if(detachSymbol == "") detachSymbol = GetBaseSymbol(G_RuntimeAssignedChartSymbol);
            if(detachSymbol == "") detachSymbol = GetBaseSymbol(_Symbol);
            if(detachSymbol == "") detachSymbol = _Symbol;
            string detachHbFile = MBP_WorkerHeartbeatFile(detachSymbol, G_RuntimeCoordinatorKey);
            if(FileIsExist(detachHbFile, FILE_COMMON) &&
               MBP_IsHeartbeatOwnedByChart(detachSymbol, G_RuntimeCoordinatorKey, G_RuntimeAssignedWorkerSignature, ChartID()))
               FileDelete(detachHbFile, FILE_COMMON);
            string staleRestoreTpl = MBP_ReadWorkerRestoreTemplate(ChartID());
            if(staleRestoreTpl != "" && FileIsExist(staleRestoreTpl, FILE_COMMON))
               FileDelete(staleRestoreTpl, FILE_COMMON);
            string ownAssignFile = MBP_WorkerAssignmentFile(ChartID());
            if(FileIsExist(ownAssignFile, FILE_COMMON))
               FileDelete(ownAssignFile, FILE_COMMON);
            MBP_ClearWorkerLaunchMarker(ChartID());
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print("[Worker] Coordinator lease gone (terminated/removed); closing worker chart ", ChartID(), ".");
            MBP_ImmediateDestroyAllPanelsAndVisuals();
            bool closedDirect = false;
            if(ChartID() != G_RuntimeAssignedCoordinatorChartId && ChartID() != G_MasterHostChartID)
            {
               ResetLastError();
               closedDirect = ChartClose(ChartID());
            }
            if(!closedDirect)
               ExpertRemove();
            return true;
         }
      }
   }

   static ulong missingStartedMs = 0;
   static ulong lastWarnMs = 0;
   string coordAliveGV = MBP_CoordAliveGVName(G_RuntimeCoordinatorKey);
   ulong nowMs = GetTickCount64();

   string assignedSymbol = "";
   string assignedSymbolsCsv = "";
   string assignedChartSymbol = "";
   string assignedCoordinatorKey = "";
   long assignedCoordinatorChartId = 0;
   string assignedSignature = "";
   datetime assignedAt = 0;
   if(MBP_ReadWorkerAssignment(ChartID(), assignedSymbol, assignedSymbolsCsv,
                               assignedChartSymbol, assignedCoordinatorKey,
                               assignedCoordinatorChartId, assignedSignature, assignedAt) &&
      (assignedCoordinatorKey == "" ||
       MBP_CoordinatorKeyMatchesRuntime(assignedCoordinatorKey, G_RuntimeCoordinatorKey)) &&
      assignedCoordinatorChartId > 0)
   {
      long liveOwnerChart = MBP_ReadCoordinatorOwnerChartId(G_RuntimeCoordinatorKey);
      if(liveOwnerChart > 0 && liveOwnerChart != assignedCoordinatorChartId)
      {
         G_WorkerCoordinatorDegraded = true;
         if(nowMs - lastWarnMs >= 30000)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(),
                  " Worker assignment owner changed: assigned coordinator chart=",
                  assignedCoordinatorChartId, " live owner chart=", liveOwnerChart,
                  ". Worker remains in basket-management mode until reassigned. Key=",
                  G_RuntimeCoordinatorKey, " context=", context, ".");
            lastWarnMs = nowMs;
         }
         return true;
      }
   }

   if(!GlobalVariableCheck(coordAliveGV))
   {
      if(missingStartedMs == 0)
         missingStartedMs = nowMs;
      if((nowMs - missingStartedMs) <= 15000)
      {
         G_WorkerCoordinatorDegraded = false;
         return false;
      }

      G_WorkerCoordinatorDegraded = true;
      if(nowMs - lastWarnMs >= 30000)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Coordinator heartbeat missing; worker entering existing-basket management mode. New signal entries are paused. Key=",
               G_RuntimeCoordinatorKey, " context=", context, ".");
         lastWarnMs = nowMs;
      }
      return true;
   }

   missingStartedMs = 0;
   ulong lastBeat = (ulong)GlobalVariableGet(coordAliveGV);
   if(lastBeat <= 0 || nowMs < lastBeat)
   {
      G_WorkerCoordinatorDegraded = false;
      return false;
   }

   ulong staleMs = nowMs - lastBeat;
   if(staleMs <= 10000)
   {
      G_WorkerCoordinatorDegraded = false;
      return false;
   }

   long ownerChartId = MBP_ReadCoordinatorOwnerChartId(G_RuntimeCoordinatorKey);
   bool ownerAlive = (ownerChartId > 0 && MBP_IsChartAlive(ownerChartId));
   if(ownerAlive)
   {
      if(staleMs <= 300000)
      {
         G_WorkerCoordinatorDegraded = false;
         return false;
      }

      G_WorkerCoordinatorDegraded = true;
      if(nowMs - lastWarnMs >= 30000)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Coordinator heartbeat stale (",
               staleMs / 1000, "s). Key=", G_RuntimeCoordinatorKey,
               " ownerChart=", ownerChartId,
               " ownerAlive=true. Worker continues managing existing baskets; new signal entries are paused.");
         lastWarnMs = nowMs;
      }

      return true;
   }

   if(!ownerAlive && staleMs > 15000)
   {
      G_WorkerCoordinatorDegraded = true;
      if(nowMs - lastWarnMs >= 30000)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Coordinator owner is gone (",
               staleMs / 1000, "s stale). Key=", G_RuntimeCoordinatorKey,
               " ownerChart=", ownerChartId,
               "). Worker continues managing existing baskets; new signal entries are paused.");
         lastWarnMs = nowMs;
      }
      return true;
   }

   G_WorkerCoordinatorDegraded = true;
   if(nowMs - lastWarnMs >= 30000)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Coordinator heartbeat stale (",
            staleMs / 1000, "s). Key=", G_RuntimeCoordinatorKey,
            " ownerChart=", ownerChartId,
            " ownerAlive=", (ownerAlive ? "true" : "false"),
            ". Worker continues managing existing baskets; new signal entries are paused.");
      lastWarnMs = nowMs;
   }

   return true;
}

// A custom Renko chart can publish a completed brick without producing a
// worker OnTick callback on every terminal/build. Drain the same per-symbol
// sequence cursor from the worker timer so a completed signal bar cannot be
// stranded waiting for a market tick event. CheckEntrySignals owns and advances
// RenkoV3EntrySequence, so the OnTick and OnTimer paths cannot evaluate a brick
// twice.
void MasterEvaluatePendingRenkoEntriesOnTimer()
{
   if(!IsParallelWorkerMode() || !G_LicenseValid)
      return;

   for(int i = 0; i < ArraySize(SymbolData); ++i)
   {
      if(!SymbolData[i].active || SymbolData[i].DataMode != MBP_DATA_RENKO_V3)
         continue;

      const string analysisSymbol = (SymbolData[i].AnalysisSymbol != "") ?
                                    SymbolData[i].AnalysisSymbol : SymbolData[i].symbol;
      long latestSequence = 0;
      if(MBP_RenkoV3ExternalSymbol(analysisSymbol))
         latestSequence = (long)iTime(analysisSymbol, PERIOD_M1, 1);
      else
      {
         double published = 0.0;
         if(GlobalVariableGet(MBP_RenkoV3SequenceKey(analysisSymbol), published))
            latestSequence = (long)published;
      }

      if(latestSequence <= 0 || latestSequence == SymbolData[i].RenkoV3EntrySequence)
      {
         ENUM_ENTRY_GATE_REASON currentGate = GetEntryGateDiagnosticReason(i);
         if(currentGate == ENTRY_GATE_UNKNOWN || currentGate == ENTRY_GATE_READY)
            SetEntryGateDiagnostic(i, ENTRY_GATE_SIGNAL_STACK,
                                   "Waiting for a completed Renko brick");
         WorkerEntryDiagnostic(i, latestSequence <= 0 ?
                               "Renko feed has no completed bar" :
                               "waiting for a new completed Renko brick");
         continue;
      }

      // Mirror the entry gates applied by Master_OnTick. Continue to manage
      // open baskets normally; this timer path only drains a new signal brick.
      if(G_Cache_IsHardBlock)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_HARD_BLOCK, G_Cache_BlockReason);
         WorkerEntryDiagnostic(i, "hard block: " + G_Cache_BlockReason);
         continue;
      }
      if(G_BridgePending.active || G_BridgePending.approved)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_BRIDGE_PENDING, "Bridge approval pending");
         WorkerEntryDiagnostic(i, "bridge approval pending");
         continue;
      }
      if(G_Cache_SystemBlocked)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SYSTEM_BLOCKED, "Master risk block");
         WorkerEntryDiagnostic(i, "master risk block");
         continue;
      }
      if(IsMasterRiskStopActive())
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SYSTEM_BLOCKED, "Master daily/total stop active");
         WorkerEntryDiagnostic(i, "master daily/total stop active");
         continue;
      }
      if(IsAccountLossSymbolBlocked(i))
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SYSTEM_BLOCKED, "Per-symbol account loss limit lock");
         WorkerEntryDiagnostic(i, "per-symbol account loss limit lock");
         continue;
      }
      if(IsBotPaused())
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SYSTEM_BLOCKED, "Bot is paused");
         WorkerEntryDiagnostic(i, "bot paused");
         continue;
      }
      if(G_WorkerCoordinatorDegraded)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SYSTEM_BLOCKED, "Coordinator unavailable; new entries paused");
         WorkerEntryDiagnostic(i, "coordinator unavailable; new entries paused");
         continue;
      }
      if(OperationMode == MODE_SEMI_AUTO)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SEMI_AUTO, "Auto-entry disabled");
         WorkerEntryDiagnostic(i, "semi-auto mode: auto-entry disabled");
         continue;
      }
      if(!G_Cache_IsTradingTime)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SESSION_BLOCKED, "Outside trading window");
         WorkerEntryDiagnostic(i, "outside trading window");
         continue;
      }
      if(G_Cache_IsNewsTime)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_NEWS_BLOCKED, "News or holiday window");
         WorkerEntryDiagnostic(i, "news or holiday window");
         continue;
      }
      if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_NOT_PRIMARY_BASKET, "Primary basket routes new signals");
         WorkerEntryDiagnostic(i, "not primary basket");
         continue;
      }
      if(!MBP_RenkoV3ExternalSymbol(analysisSymbol) &&
         (!MBP_RenkoV3FeedReady(analysisSymbol) ||
          MBP_RenkoV3CompletedShift(analysisSymbol, PERIOD_M1) < 0))
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SIGNAL_STACK,
                                "Waiting for the Renko V3 feed to catch up", false);
         WorkerEntryDiagnostic(i, "Renko V3 feed not ready");
         continue;
      }

      const string executionSymbol = GetManagedBaseSymbol(i);
      MqlTick executionQuote;
      ZeroMemory(executionQuote);
      if(executionSymbol == "" || !SymbolInfoTick(executionSymbol, executionQuote) ||
         executionQuote.bid <= 0.0 || executionQuote.ask <= 0.0)
      {
         SetEntryGateDiagnostic(i, ENTRY_GATE_SIGNAL_STACK,
                                "Renko brick ready; waiting for execution-symbol quote");
         WorkerEntryDiagnostic(i, "Renko brick ready; execution-symbol quote unavailable");
         continue;
      }

      if(!UseORReversal && MaxSpreadATR > 0.0)
      {
         double entryATR = 0.0;
         if(!GetStableATR(i, entryATR))
         {
            RefreshStableATRCache(i, false);
            if(!GetStableATR(i, entryATR))
            {
               SetEntryGateDiagnostic(i, ENTRY_GATE_SIGNAL_STACK,
                                      "Waiting for stable entry ATR data", false);
               WorkerEntryDiagnostic(i, "waiting for stable entry ATR data");
               continue;
            }
         }
      }
      if(!UseORReversal && RiskMode == RISK_MODE_GRID && MaxGridDistanceDailyATR > 0.0)
      {
         double capDailyATR = 0.0;
         if(!GetStableDailyATR(i, capDailyATR))
         {
            RefreshDailyATRCache(i, false);
            if(!GetStableDailyATR(i, capDailyATR))
            {
               SetEntryGateDiagnostic(i, ENTRY_GATE_SIGNAL_STACK,
                                      "Waiting for stable grid-cap daily ATR data", false);
               WorkerEntryDiagnostic(i, "waiting for stable grid-cap daily ATR data");
               continue;
            }
         }
      }

      if(UseORReversal)
      {
         if(!MBP_AllowRenkoV3EntryEvaluation(i))
            continue;
         CheckORReversalSignals(i);
      }
      else
         CheckEntrySignals(i);
   }
}

void Master_ReconcileSlaveActiveTickets()
{
   if(IsParallelWorkerMode() || !IsBridgeRuntimeEnabled() || G_InitInProgress || G_IS_DEINIT || IsStopped())
      return;

   static ulong s_missingTicket[64];
   static ulong s_firstMissingMs[64];
   static ulong s_lastEmitMs[64];
   static int   s_missingCount = 0;

   ulong nowMs = GetTickCount64();
   string channels[];
   int chCount = MBP_ParseMasterBridgeChannels(channels);
   ulong seenMissing[];
   int seenCount = 0;

   for(int c = 0; c < chCount; c++)
   {
      string ch = channels[c];
      string activeFile = "HedgeSlaveActive_" + ch + ".bin";
      if(!FileIsExist(activeFile, FILE_COMMON))
         continue;

      long modTime = FileGetInteger(activeFile, FILE_MODIFY_DATE, true);
      if(modTime > 0 && ((long)TimeLocal() - modTime) > 120)
         continue;

      int h = FileOpen(activeFile, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h == INVALID_HANDLE)
         continue;
      if(FileSize(h) < 4)
      {
         FileClose(h);
         continue;
      }
      int ticketCount = FileReadInteger(h, INT_VALUE);
      if(ticketCount <= 0 || ticketCount > 4096)
      {
         FileClose(h);
         continue;
      }
      ulong tickets[];
      ArrayResize(tickets, ticketCount);
      uint readCount = FileReadArray(h, tickets, 0, ticketCount);
      FileClose(h);
      if(readCount == 0)
         continue;

      for(int i = 0; i < (int)readCount; i++)
      {
         ulong mTkt = tickets[i];
         if(mTkt == 0 || SmartHedge_IsProtectedTicket(mTkt))
            continue;
         if(SelectOpenPositionByIdentifier(mTkt))
            continue;

         ArrayResize(seenMissing, seenCount + 1, 32);
         seenMissing[seenCount++] = mTkt;

         int idx = -1;
         for(int k = 0; k < s_missingCount; k++)
         {
            if(s_missingTicket[k] == mTkt) { idx = k; break; }
         }
         if(idx < 0)
         {
            if(s_missingCount < 64)
            {
               idx = s_missingCount++;
               s_missingTicket[idx] = mTkt;
               s_firstMissingMs[idx] = nowMs;
               s_lastEmitMs[idx] = 0;
            }
            continue;
         }

         if(nowMs >= s_firstMissingMs[idx] && (nowMs - s_firstMissingMs[idx]) >= 1200 &&
            (s_lastEmitMs[idx] == 0 || nowMs < s_lastEmitMs[idx] || (nowMs - s_lastEmitMs[idx]) >= 3000))
         {
            string baseSym = "SYNC";
            if(HistorySelectByPosition((long)mTkt))
            {
               int deals = HistoryDealsTotal();
               for(int d = 0; d < deals; d++)
               {
                  ulong dTkt = HistoryDealGetTicket(d);
                  if(dTkt == 0) continue;
                  string dSym = HistoryDealGetString(dTkt, DEAL_SYMBOL);
                  if(dSym != "")
                  {
                     baseSym = GetBaseSymbol(dSym);
                     if(baseSym == "") baseSym = dSym;
                     break;
                  }
               }
            }
            HedgeSignal closeSig;
            ZeroMemory(closeSig);
            closeSig.time_msc = GetTickCount();
            closeSig.ticket = mTkt;
            closeSig.action = 2;
            StringToCharArray(baseSym, closeSig.symbol);
            if(WriteSignal(closeSig))
            {
               s_lastEmitMs[idx] = nowMs;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                  PrintFormat(EmojiShield() + " Re-emitted close for closed Master ticket #%I64u still active on Slave [%s] (sym=%s).",
                              mTkt, ch, baseSym);
            }
         }
      }
   }

   int writeIdx = 0;
   for(int k = 0; k < s_missingCount; k++)
   {
      bool stillMissing = false;
      for(int s = 0; s < seenCount; s++)
      {
         if(seenMissing[s] == s_missingTicket[k]) { stillMissing = true; break; }
      }
      if(stillMissing)
      {
         if(writeIdx != k)
         {
            s_missingTicket[writeIdx] = s_missingTicket[k];
            s_firstMissingMs[writeIdx] = s_firstMissingMs[k];
            s_lastEmitMs[writeIdx] = s_lastEmitMs[k];
         }
         writeIdx++;
      }
   }
   s_missingCount = writeIdx;
}

void Master_OnTimer()
{
   const bool uiBurst = (IsDragging || G_DashboardDragArmed ||
                         MasterHasQueuedUiCommands() || MasterHasPendingTradeControlJob() ||
                         (GetTickCount() < G_MasterUiPriorityUntilMs));

   if(!IsParallelWorkerMode() && IsBridgeRuntimeEnabled())
   {
      static ulong lastMasterStopCheckMs = 0;
      ulong masterStopNowMs = GetTickCount64();
      if(lastMasterStopCheckMs == 0 || masterStopNowMs < lastMasterStopCheckMs || (masterStopNowMs - lastMasterStopCheckMs) >= 250)
      {
         Master_EnforceRiskStopThresholds();
         lastMasterStopCheckMs = masterStopNowMs;
      }
   }

   if(!IsParallelWorkerMode() && !uiBurst)
   {
      static ulong lastAccountGuardMs = 0;
      ulong accountGuardNowMs = GetTickCount64();
      if(lastAccountGuardMs == 0 || accountGuardNowMs < lastAccountGuardMs || accountGuardNowMs-lastAccountGuardMs >= 500)
      {
         CheckGlobalDollarLimits();
         CheckAccountEquityLimits();
         lastAccountGuardMs = accountGuardNowMs;
      }
      if(TimeCurrent() - LastGlobalCheck > 60)
      {
         CheckGlobalLimits();
         LastGlobalCheck = TimeCurrent();
      }
   }

   if(IsParallelWorkerMode())
   {
      const bool terminalUiBusy = MBP_IsTerminalUiPriorityActive();
      const ulong workerNowMs = GetTickCount64();

      // Refresh degraded-mode state at most once per second.
      static ulong s_lastWorkerCoordCheckMs = 0;
      if(s_lastWorkerCoordCheckMs == 0 || workerNowMs < s_lastWorkerCoordCheckMs ||
         (workerNowMs - s_lastWorkerCoordCheckMs) >= 1000)
      {
         s_lastWorkerCoordCheckMs = workerNowMs;
         MBP_WorkerShouldStopForMissingCoordinator("timer");
      }

      if(G_RuntimeCoordinatorKey != "")
      {
         bool coordPaused = MBP_IsCoordinatorPaused(G_RuntimeCoordinatorKey) || MBP_IsCoordinatorResetting(G_RuntimeCoordinatorKey);
         IsPaused = coordPaused;
      }

      MasterPublishWorkerHeartbeat();

      static ulong s_lastWorkerBridgeMs = 0;
      bool bridgeUrgent = (G_BridgePending.active || G_BridgePending.approved || ArraySize(G_SignalQueue) > 0);
      if(bridgeUrgent || s_lastWorkerBridgeMs == 0 || workerNowMs < s_lastWorkerBridgeMs ||
         (workerNowMs - s_lastWorkerBridgeMs) >= 500)
      {
         s_lastWorkerBridgeMs = workerNowMs;
         ProcessBridgePendingRequest();
         FlushBridgeSignalQueue();
      }

      static ulong s_lastWorkerShadowPollMs = 0;
      if(!terminalUiBusy &&
         (s_lastWorkerShadowPollMs == 0 || workerNowMs < s_lastWorkerShadowPollMs ||
          (workerNowMs - s_lastWorkerShadowPollMs) >= MBP_Speed_ShadowPollMs()))
      {
         s_lastWorkerShadowPollMs = workerNowMs;
         ShadowMaster_PollConfigUpdates(false);
      }

      if(!MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
         MasterPumpTimerServices();

      if(MBP_EffectiveDataMode() == MBP_DATA_RENKO_V3)
      {
         static ulong s_lastRenkoEntryEvalMs = 0;
         if(s_lastRenkoEntryEvalMs == 0 || workerNowMs < s_lastRenkoEntryEvalMs ||
            (workerNowMs - s_lastRenkoEntryEvalMs) >= 250)
         {
            s_lastRenkoEntryEvalMs = workerNowMs;
            MasterEvaluatePendingRenkoEntriesOnTimer();
         }
      }

      static ulong lastWorkerDashMs = 0;
      ulong workerDashNowMs = GetTickCount64();
      ulong workerDashCadenceMs = MBP_Speed_WorkerDashboardMs();
      bool p4VisualAllowed = (!MBP_Gov_IsSlaveExecLeaseActive() &&
                              !MBP_Gov_IsCurrentChartDegraded() &&
                              MBP_Sched_HasBudget(MBP_PRIO_P4_VISUAL_DIAG));
      if(DashboardEnabledForThisChart() && !DashboardCollapsed && !IsDragging && !G_DashboardDragArmed &&
         (G_ForceDashboardRefresh ||
          (!terminalUiBusy &&
           (lastWorkerDashMs == 0 || workerDashNowMs < lastWorkerDashMs ||
            (workerDashNowMs - lastWorkerDashMs) >= (p4VisualAllowed ? workerDashCadenceMs : MathMax((uint)2000, workerDashCadenceMs))))))
      {
         lastWorkerDashMs = workerDashNowMs;
         UpdateDashboard(0);
      }

      if(!terminalUiBusy && p4VisualAllowed)
      {
         if(G_WorkerDeferredInitialVisuals)
         {
            bool workerRenkoFeedReady = true;
            for(int i = 0; i < ArraySize(SymbolData); i++)
            {
               if(!SymbolData[i].active || SymbolData[i].DataMode != MBP_DATA_RENKO_V3)
                  continue;
               string sym = (SymbolData[i].AnalysisSymbol != "") ? SymbolData[i].AnalysisSymbol : SymbolData[i].symbol;
               if(sym != "" && !MBP_RenkoV3ExternalSymbol(sym) && !MBP_RenkoV3FeedReady(sym))
               {
                  workerRenkoFeedReady = false;
                  break;
               }
            }
            if(workerRenkoFeedReady)
            {
               G_WorkerDeferredInitialVisuals = false;
               RefreshCurrentChartBoxLines(true);
               RefreshIndicatorOverlay(true);
            }
         }
         else if(MasterVisualRefreshDue(false))
         {
            RefreshCurrentChartBoxLines(false);
            RefreshIndicatorOverlay(false);
         }
      }

      return;
   }

   if(!uiBurst)
   {
      static ulong lastDailyRolloverCheckMs = 0;
      ulong rolloverNowMs = GetTickCount64();
      if(lastDailyRolloverCheckMs == 0 || rolloverNowMs < lastDailyRolloverCheckMs || (rolloverNowMs - lastDailyRolloverCheckMs) >= 15000)
      {
         MasterCheckDailyEquityRollover();
         lastDailyRolloverCheckMs = rolloverNowMs;
      }
      static ulong lastSlaveReconcileMs = 0;
      if(IsBridgeRuntimeEnabled() &&
         (lastSlaveReconcileMs == 0 || rolloverNowMs < lastSlaveReconcileMs || (rolloverNowMs - lastSlaveReconcileMs) >= 1000))
      {
         Master_ReconcileSlaveActiveTickets();
         lastSlaveReconcileMs = rolloverNowMs;
      }
      MasterConsumeSlaveCounterResetRequests();
   }
   MasterPublishCoordinatorAliveHeartbeatFast();
   G_Coordinator.ProcessCycle();
   if(!IsParallelWorkerMode() && MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
      MasterPumpSyntheticLiveFeeds();
}

void MasterCheckDailyEquityRollover()
{
   if(IsParallelWorkerMode())
      return;

   datetime gmtNow = TimeGMT();
   int nyOffset = (-5 + InpNYManualShift) * 3600;
   datetime sessionNow = gmtNow + nyOffset + (7 * 3600);
   MqlDateTime dtSession;
   TimeToStruct(sessionNow, dtSession);

   if(m_current_day_of_year < 0)
   {
      m_current_day_of_year = dtSession.day_of_year;
      return;
   }

   if(m_current_day_of_year == dtSession.day_of_year)
      return;

   m_current_day_of_year = dtSession.day_of_year;
   m_day_start_equity = AccountInfoDouble(ACCOUNT_EQUITY);
   m_daily_stop_hit = false;
   if(!m_total_stop_hit)
      m_stop_reason = "";
   DailyGlobalProfit = 0.0;
   DailyGlobalLoss = 0.0;
   LastGlobalDailyReset = TimeCurrent();
   SmartHedge_ResetDailyBaselines();
   Master_RolloverAllChannelBaselines(m_current_day_of_year, m_day_start_equity);
   Master_SavePersistedStopState();
   Master_SyncStopFlagGVs();
   G_SystemState.SetDailyStopHit(false);
   G_SystemState.SetDayStartEquity(m_day_start_equity);
   G_ForceDashboardRefresh = true;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("[Bridge] Daily 5 PM NY session rollover: day_of_year=%d day_start_equity=%.2f",
                  m_current_day_of_year, m_day_start_equity);
   MasterPublishBridgeState(true);
}

void Master_SyncStopFlagGVs()
{
   if(!IsBridgeRuntimeEnabled())
      return;

   string channels[];
   int count = MBP_ParseMasterBridgeChannels(channels);
   bool stopActive = (m_daily_stop_hit || m_total_stop_hit);
   bool changed = false;
   for(int i = 0; i < count; i++)
   {
      string stopVar = channels[i] + "_STOP_FLAG";
      if(stopActive)
      {
         if(!GlobalVariableCheck(stopVar) || GlobalVariableGet(stopVar) <= 0.1)
         {
            GlobalVariableSet(stopVar, 1.0);
            changed = true;
         }
      }
      else if(GlobalVariableCheck(stopVar))
      {
         GlobalVariableDel(stopVar);
         changed = true;
      }
   }
   if(changed)
      GlobalVariablesFlush();
}

void Master_SavePersistedStopState()
{
   if(!IsBridgeRuntimeEnabled() || IsParallelWorkerMode())
      return;

   string primaryCh = MBP_GetPrimaryBridgeChannel();
   string dailyKey = MBP_MasterAccountGVKeyForChannel(primaryCh, "MasterDailyStopDay");
   string totalKey = MBP_MasterAccountGVKeyForChannel(primaryCh, "MasterTotalStop");
   bool changed = false;

   if(m_daily_stop_hit && m_current_day_of_year >= 0)
   {
      double targetDay = (double)m_current_day_of_year;
      if(!GlobalVariableCheck(dailyKey) || MathAbs(GlobalVariableGet(dailyKey) - targetDay) > 0.1)
      {
         GlobalVariableSet(dailyKey, targetDay);
         changed = true;
      }
   }
   else if(GlobalVariableCheck(dailyKey))
   {
      GlobalVariableDel(dailyKey);
      changed = true;
   }

   if(m_total_stop_hit)
   {
      if(!GlobalVariableCheck(totalKey) || GlobalVariableGet(totalKey) <= 0.5)
      {
         GlobalVariableSet(totalKey, 1.0);
         changed = true;
      }
   }
   else if(GlobalVariableCheck(totalKey))
   {
      GlobalVariableDel(totalKey);
      changed = true;
   }

   if(changed)
      GlobalVariablesFlush();
}

void Master_LoadPersistedStopState()
{
   if(!IsBridgeRuntimeEnabled() || IsParallelWorkerMode())
      return;

   string primaryCh = MBP_GetPrimaryBridgeChannel();
   string dailyKey = MBP_MasterAccountGVKeyForChannel(primaryCh, "MasterDailyStopDay");
   string totalKey = MBP_MasterAccountGVKeyForChannel(primaryCh, "MasterTotalStop");

   if(GlobalVariableCheck(dailyKey))
   {
      int savedDay = (int)GlobalVariableGet(dailyKey);
      if(savedDay == m_current_day_of_year)
      {
         m_daily_stop_hit = true;
         if(m_stop_reason == "")
            m_stop_reason = "Daily Limit Hit (Restored)";
      }
      else
      {
         m_daily_stop_hit = false;
         GlobalVariableDel(dailyKey);
      }
   }
   else
   {
      m_daily_stop_hit = false;
   }

   if(GlobalVariableCheck(totalKey) && GlobalVariableGet(totalKey) > 0.5)
   {
      m_total_stop_hit = true;
      m_stop_reason = "Total Limit Hit (Restored)";
   }
   else
   {
      m_total_stop_hit = false;
   }
}

void Master_UpdateTrailingHighWaterMark(const double currentEquity, const double currentBalance)
{
   static ulong s_lastHwmSaveMs = 0;
   static double s_lastSavedHwm = 0.0;

   EffectiveMasterRisk = Master_ComputeEffectiveRiskForStartEquity(MasterStartEquity);
   if(InpMasterRiskMode == RISK_TRAILING)
   {
      double basisVal = Master_GetTrailBasisValue(currentEquity, currentBalance);
      if(g_HighWaterMark <= 0.0)
         g_HighWaterMark = basisVal;

      if(basisVal > g_HighWaterMark)
      {
         g_HighWaterMark = basisVal;
         ulong nowMs = GetTickCount64();
         if(s_lastHwmSaveMs == 0 || nowMs < s_lastHwmSaveMs ||
            (nowMs - s_lastHwmSaveMs) >= 5000 || MathAbs(g_HighWaterMark - s_lastSavedHwm) >= 0.50)
         {
            for(int i = 0; i < G_MasterChannelBaselineCount; i++)
            {
               if(basisVal > G_MasterChannelBaselines[i].high_water_mark)
               {
                  G_MasterChannelBaselines[i].high_water_mark = basisVal;
                  Master_SaveChannelBaseline(G_MasterChannelBaselineNames[i], G_MasterChannelBaselines[i]);
               }
            }
            s_lastSavedHwm = g_HighWaterMark;
            s_lastHwmSaveMs = nowMs;
         }
      }
   }
   g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk;
   G_SystemState.SetHighWaterMark(g_HighWaterMark);
   G_SystemState.SetTrailingStopLevel(g_TrailingStopLevel);
   G_SystemState.SetEffectiveMasterRisk(EffectiveMasterRisk);
}

void Master_ClosePositionsForRiskStop(const string reason)
{
   static ulong s_nextCloseAttemptMs = 0;
   static ulong s_lastCloseWarnMs = 0;

   bool hasPendingOrders = false;
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      ulong orderTicket = OrderGetTicket(o);
      if(orderTicket > 0 && OrderSelect(orderTicket) &&
         IsAppTrade(OrderGetInteger(ORDER_MAGIC)))
      {
         hasPendingOrders = true;
         break;
      }
   }

   if(!HasManagedBotPositionsGlobal() && !hasPendingOrders)
   {
      s_nextCloseAttemptMs = 0;
      return;
   }

   ulong nowMs = GetTickCount64();
   if(s_nextCloseAttemptMs > 0 && nowMs < s_nextCloseAttemptMs)
      return;

   if(G_BridgePending.active || G_BridgePending.approved)
      ResetBridgePendingRequest();

   if(s_lastCloseWarnMs == 0 || nowMs < s_lastCloseWarnMs || (nowMs - s_lastCloseWarnMs) >= 60000)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat("%s [MasterStop] %s — closing all active bot positions and pending orders.", EmojiShield(), reason);
      s_lastCloseWarnMs = nowMs;
   }

   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      ulong orderTicket = OrderGetTicket(o);
      if(orderTicket > 0 && OrderSelect(orderTicket) &&
         IsAppTrade(OrderGetInteger(ORDER_MAGIC)))
      {
         Trade.OrderDelete(orderTicket);
      }
   }

   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(SymbolData[i].active)
         CloseAllGridPositions(i, reason);
   }
   bool allClosed = CloseAllGlobalPositions(reason);
   FlushBridgeSignalQueue();

   bool pendingRemain = false;
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      ulong orderTicket = OrderGetTicket(o);
      if(orderTicket > 0 && OrderSelect(orderTicket) &&
         IsAppTrade(OrderGetInteger(ORDER_MAGIC)))
      {
         pendingRemain = true;
         break;
      }
   }

   if((allClosed || !HasManagedBotPositionsGlobal()) && !pendingRemain)
   {
      for(int i = 0; i < ArraySize(SymbolData); i++)
      {
         if(SymbolData[i].active)
         {
            WipeBankState(i);
            SymbolData[i].LastGridReset = TimeCurrent() + 10;
            ResetGridTracking(i, true, BasketRuntimeIdForIndex(i));
         }
      }
      s_nextCloseAttemptMs = 0;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("%s [MasterStop] All bot positions/orders closed and banks cleared (%s).", EmojiCheck(), reason);
   }
   else
   {
      uint ret = Trade.ResultRetcode();
      if(ret == TRADE_RETCODE_MARKET_CLOSED ||
         ret == TRADE_RETCODE_TRADE_DISABLED ||
         ret == TRADE_RETCODE_CONNECTION)
         s_nextCloseAttemptMs = nowMs + 15000;
      else
         s_nextCloseAttemptMs = nowMs + 1000;
   }
}

bool Master_CheckFreshSlaveTargetReached(string &outReason)
{
   outReason = "";
   if(IsParallelWorkerMode() || !IsBridgeRuntimeEnabled())
      return false;

   static ulong s_lastCheckMs = 0;
   ulong nowMs = GetTickCount64();
   if(s_lastCheckMs > 0 && nowMs >= s_lastCheckMs && (nowMs - s_lastCheckMs) < 500)
      return false;
   s_lastCheckMs = nowMs;

   string channels[];
   int chCount = MBP_ParseMasterBridgeChannels(channels);
   ulong nowGmt = (ulong)TimeGMT();

   for(int c = 0; c < chCount; c++)
   {
      string ch = channels[c];
      int slot = Master_EnsureChannelBaselineSlot(ch);
      if(slot < 0)
         continue;

      string slaveFile = GetSlaveFile(ch);
      if(!FileIsExist(slaveFile, FILE_COMMON))
         continue;

      int hs = FileOpen(slaveFile, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(hs == INVALID_HANDLE)
         continue;

      HedgeState slaveSt;
      ZeroMemory(slaveSt);
      bool readOk = (FileSize(hs) >= (ulong)sizeof(HedgeState) && FileReadStruct(hs, slaveSt) > 0);
      FileClose(hs);
      if(!readOk)
         continue;

      if(slaveSt.last_heartbeat == 0 || slaveSt.last_heartbeat > nowGmt + 60)
         continue;
      ulong ageSec = (nowGmt >= slaveSt.last_heartbeat) ? (nowGmt - slaveSt.last_heartbeat) : 0;
      if(ageSec > 30)
         continue;
      if(slaveSt.reset_id != (ulong)G_MasterChannelBaselines[slot].reset_id)
         continue;

      if(slaveSt.slave_target_gain > 0.0 && slaveSt.slave_pnl >= slaveSt.slave_target_gain)
      {
         outReason = StringFormat("Slave Target Gain Hit [%s] (slavePnL=%.2f >= %.2f)",
                                  ch, slaveSt.slave_pnl, slaveSt.slave_target_gain);
         return true;
      }
   }

   return false;
}

void Master_EnforceRiskStopThresholds()
{
   if(IsParallelWorkerMode() || !IsBridgeRuntimeEnabled() || G_InitInProgress || G_IS_DEINIT || IsStopped())
      return;
   if(G_TradeControlJobType == MBP_CONTROL_JOB_RESET)
      return;

   double currentEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   double currentBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   if(AccountInfoInteger(ACCOUNT_LOGIN) <= 0 || currentEquity <= 0.0 ||
      MasterStartEquity <= 0.0 || m_day_start_equity <= 0.0)
      return;

   if(m_current_day_of_year >= 0 && Master_GetNySessionDayOfYear() != m_current_day_of_year)
      MasterCheckDailyEquityRollover();

   Master_UpdateTrailingHighWaterMark(currentEquity, currentBalance);

   double totalPnL = currentEquity - MasterStartEquity;
   double dailyPnL = currentEquity - m_day_start_equity;
   bool newlyTriggered = false;
   string triggerReason = "";

   if(InpMasterDailyLoss > 0.0 && !m_daily_stop_hit && dailyPnL <= -InpMasterDailyLoss)
   {
      m_daily_stop_hit = true;
      newlyTriggered = true;
      triggerReason = StringFormat("Daily Loss Limit Hit (dailyPnL=%.2f <= -%.2f)", dailyPnL, InpMasterDailyLoss);
   }
   if(InpMasterDailyProfit > 0.0 && !m_daily_stop_hit && dailyPnL >= InpMasterDailyProfit)
   {
      m_daily_stop_hit = true;
      newlyTriggered = true;
      triggerReason = StringFormat("Daily Profit Target Limit Hit (dailyPnL=%.2f >= %.2f)", dailyPnL, InpMasterDailyProfit);
   }
   if(InpMasterTargetProfit > 0.0 && !m_total_stop_hit && totalPnL >= InpMasterTargetProfit)
   {
      m_total_stop_hit = true;
      newlyTriggered = true;
      triggerReason = StringFormat("Master Target Profit Limit Hit (totalPnL=%.2f >= %.2f)", totalPnL, InpMasterTargetProfit);
   }
   if(!m_total_stop_hit)
   {
      if(InpMasterRiskMode == RISK_STATIC && InpMasterRisk > 0.0)
      {
         if(totalPnL <= -InpMasterRisk)
         {
            m_total_stop_hit = true;
            newlyTriggered = true;
            triggerReason = StringFormat("Master Max Drawdown Limit Hit (totalPnL=%.2f <= -%.2f)", totalPnL, InpMasterRisk);
         }
      }
      else if(InpMasterRiskMode == RISK_TRAILING && InpTrailPercent > 0.0 &&
              EffectiveMasterRisk > 0.0 && g_HighWaterMark > 0.0)
      {
         double drawdownFromHwm = g_HighWaterMark - currentEquity;
         if(drawdownFromHwm >= EffectiveMasterRisk)
         {
            m_total_stop_hit = true;
            newlyTriggered = true;
            triggerReason = StringFormat("Master Trailing Stop Limit Hit (eq=%.2f <= stop=%.2f, HWM=%.2f, trail=%.2f)",
                                         currentEquity, g_TrailingStopLevel, g_HighWaterMark, EffectiveMasterRisk);
         }
      }
   }
   if(!m_total_stop_hit)
   {
      string slaveTargetReason = "";
      if(Master_CheckFreshSlaveTargetReached(slaveTargetReason))
      {
         m_total_stop_hit = true;
         newlyTriggered = true;
         triggerReason = slaveTargetReason;
      }
   }

   if(newlyTriggered)
   {
      m_stop_reason = triggerReason;
      Master_SavePersistedStopState();
      Master_SyncStopFlagGVs();
      GlobalVariablesFlush();
      G_SystemState.SetDailyStopHit(m_daily_stop_hit);
      G_SystemState.SetTotalStopHit(m_total_stop_hit);
      if(G_BridgePending.active || G_BridgePending.approved)
         ResetBridgePendingRequest();
      MasterPublishBridgeState(true);
      G_ForceDashboardRefresh = true;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat("%s [MasterStop] %s | daily_stop=%s total_stop=%s",
                     EmojiShield(), triggerReason,
                     (m_daily_stop_hit ? "YES" : "NO"), (m_total_stop_hit ? "YES" : "NO"));
   }

   if(m_daily_stop_hit || m_total_stop_hit)
   {
      if(!IsHedgeStopFlagActive())
         Master_SyncStopFlagGVs();
      if(!(IsDragging || G_DashboardDragArmed || MasterHasPendingTradeControlJob()))
      {
         string closeReason = (m_stop_reason != "") ? m_stop_reason : "Master Daily/Total Limit Hit";
         Master_ClosePositionsForRiskStop(closeReason);
      }
   }
}

bool MasterApplyCounterResetFromSlave(const string channel, const string requestId)
{
   string requestKey = MBP_MasterAccountGVKeyForChannel(channel, "LastSlaveRstH");
   uint requestHash = MasterCounterResetRequestHash(requestId);
   if(GlobalVariableCheck(requestKey) && (uint)GlobalVariableGet(requestKey) == requestHash)
      return true;

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(AccountInfoInteger(ACCOUNT_LOGIN) <= 0 || equity <= 0.0)
      return false;

   int slot = Master_EnsureChannelBaselineSlot(channel);
   if(slot < 0)
      return false;

   int nyDay = Master_GetNySessionDayOfYear();
   double resetHwm = Master_GetTrailBasisValue(equity, AccountInfoDouble(ACCOUNT_BALANCE));
   long nextResetId = (long)MathMax((double)(G_MasterChannelBaselines[slot].reset_id + 1), (double)TimeGMT() + 1.0);
   G_MasterChannelBaselines[slot].start_equity = equity;
   double rstBal = AccountInfoDouble(ACCOUNT_BALANCE);
   G_MasterChannelBaselines[slot].start_balance = (rstBal > 0.0 ? rstBal : equity);
   G_MasterChannelBaselines[slot].day_start_equity = equity;
   G_MasterChannelBaselines[slot].day_of_year = nyDay;
   G_MasterChannelBaselines[slot].high_water_mark = resetHwm;
   G_MasterChannelBaselines[slot].reset_id = nextResetId;
   Master_SaveChannelBaseline(channel, G_MasterChannelBaselines[slot]);
   GlobalVariableSet(requestKey, (double)requestHash);

   string allChannels[];
   int chCount = MBP_ParseMasterBridgeChannels(allChannels);
   if(chCount == 1 || StringCompare(channel, MBP_GetPrimaryBridgeChannel(), false) == 0)
   {
      GlobalTotalProfit = 0.0;
      GlobalTotalLoss = 0.0;
      DailyGlobalProfit = 0.0;
      DailyGlobalLoss = 0.0;
      LastGlobalCheck = TimeCurrent();
      LastGlobalDailyReset = TimeCurrent();
      MasterStartEquity = equity;
      m_day_start_equity = equity;
      m_current_day_of_year = nyDay;
      CurrentResetID = nextResetId;
      SmartHedge_RebaselineAllBaselines();
      InitReferenceEquity(true);
      EffectiveMasterRisk = Master_ComputeEffectiveRiskForStartEquity(equity);
      g_HighWaterMark = resetHwm;
      g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk;
      m_daily_stop_hit = false;
      m_total_stop_hit = false;
      m_stop_reason = "";
      Master_SavePersistedStopState();
      Master_SyncStopFlagGVs();
      GlobalVariablesFlush();
      G_SystemState.SetDailyStopHit(false);
      G_SystemState.SetTotalStopHit(false);
      G_SystemState.SetHighWaterMark(g_HighWaterMark);
      G_SystemState.SetTrailingStopLevel(g_TrailingStopLevel);
      G_SystemState.SetEffectiveMasterRisk(EffectiveMasterRisk);
      G_ForceDashboardRefresh = true;
   }

   MasterPublishBridgeState(true);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print(EmojiReset(), " Master counters rebaselined for channel=", channel,
            " from Slave reset request=", requestId,
            " equity=", DoubleToString(equity, 2),
            " reset_id=", nextResetId,
            ". Open trades were left untouched; trading pause was not changed.");
   return true;
}

uint MasterCounterResetRequestHash(const string requestId)
{
   uint hash = 2166136261;
   for(int i=0; i<StringLen(requestId); i++)
      hash = (hash ^ (uint)StringGetCharacter(requestId, i)) * 16777619;
   return hash;
}

void MasterConsumeSlaveCounterResetRequests()
{
   if(IsDragging || G_DashboardDragArmed || MasterIsUiPriorityWindowActive())
      return;

   static ulong lastPollMs = 0;
   ulong nowMs = GetTickCount64();
   if(lastPollMs > 0 && nowMs >= lastPollMs && nowMs-lastPollMs < 2000)
      return;
   lastPollMs = nowMs;

   if(!IsBridgeRuntimeEnabled())
      return;

   string channels[];
   int chCount = MBP_ParseMasterBridgeChannels(channels);
   for(int c = 0; c < chCount; c++)
   {
      string ch = channels[c];
      if(InpV3_EnableSQLiteBridge)
      {
         for(int n=0; n<4; n++)
         {
            long rowId = -1;
            string requestId = "";
            if(!V3_SelectPendingCounterResetRequest(InpV3_SQLitePath, ch, rowId, requestId))
               break;
            if(!MasterApplyCounterResetFromSlave(ch, requestId))
            {
               static ulong s_lastDeferredRstLogMs = 0;
               ulong logNowMs = GetTickCount64();
               if(s_lastDeferredRstLogMs == 0 || logNowMs < s_lastDeferredRstLogMs || (logNowMs - s_lastDeferredRstLogMs) >= 15000)
               {
                  s_lastDeferredRstLogMs = logNowMs;
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                     Print(EmojiWarning(), " Deferring Slave counter reset [", ch, "] request=", requestId,
                           " until Master account equity syncs (> 0.0).");
               }
               break;
            }
            if(!V3_MarkCounterResetRequestProcessed(InpV3_SQLitePath, ch, rowId))
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(),
                     " Master applied Slave counter reset [", ch, "] request=", requestId,
                     " but could not acknowledge it in SQLite; duplicate delivery will be ignored by request ledger.");
               break;
            }
         }
      }

      // File fallback uses one channel-scoped request file.
      string fileName = "HedgeCounterReset_" + ch + ".req";
      if(FileIsExist(fileName, FILE_COMMON))
      {
         int file = FileOpen(fileName, FILE_READ|FILE_TXT|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
         if(file != INVALID_HANDLE)
         {
            string requestId = FileReadString(file);
            FileClose(file);
            if(requestId != "")
            {
               if(MasterApplyCounterResetFromSlave(ch, requestId))
                  FileDelete(fileName, FILE_COMMON);
            }
         }
      }
   }
}

// Share one bar gate across timer and tick paths so visual work cannot be
// repeated twice within the same chart bar. Chart events still run immediately.
bool MasterVisualRefreshDue(const bool force)
{
   if(force || !InpRefreshVisualsPerBar)
      return true;
   static datetime lastVisualBar = 0;
   string barSym = _Symbol;
   ENUM_TIMEFRAMES barPeriod = PERIOD_CURRENT;
   if(MBP_EffectiveDataMode() == MBP_DATA_RENKO_V3)
   {
      int focusIdx = ResolveDashboardHostFocusSymbolIndex(_Symbol);
      if(focusIdx >= 0 && focusIdx < ArraySize(SymbolData))
      {
         barSym = SymbolData[focusIdx].symbol;
         barPeriod = PERIOD_M1;
      }
   }
   datetime currentBar = iTime(barSym, barPeriod, 0);
   if(currentBar <= 0)
      currentBar = TimeCurrent();
   if(currentBar == lastVisualBar)
      return false;
   lastVisualBar = currentBar;
   return true;
}


//+------------------------------------------------------------------+
//| Expert tick function (ULTRA-OPTIMIZED WITH SYMBOL FILTERING)     |
//+------------------------------------------------------------------+
void Master_OnTick()
{
   if(G_IS_DEINIT || IsStopped()) return;
   if(!G_LicenseValid) return;

   MasterPublishCoordinatorAliveHeartbeatFast();

   // A missing coordinator blocks fresh entries, not protection/management of
   // baskets already owned by this worker.
   MBP_WorkerShouldStopForMissingCoordinator("tick");

   if(IsParallelWorkerMode() && G_RuntimeCoordinatorKey != "")
   {
      bool coordPaused = MBP_IsCoordinatorPaused(G_RuntimeCoordinatorKey) || MBP_IsCoordinatorResetting(G_RuntimeCoordinatorKey);
      IsPaused = coordPaused;
   }

   if(!MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()) &&
      MBP_WorkerTradingPausedForCustomChartBuild())
   {
      MasterPublishWorkerHeartbeatState("BUILDING_CUSTOM_CHART", false);
      return;
   }

   if(IsParallelWorkerMode() && MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
      MasterPumpWorkerSyntheticLiveTick();

   ulong tickStartMs = GetTickCount();
   bool uiPanelActive = (ShowManualSection || ShowTradeList || Panel_IsModifying ||
                         IsDragging || G_DashboardDragArmed ||
                         tickStartMs < G_MasterUiPriorityUntilMs ||
                         MBP_IsTerminalUiPriorityActive());

   // --- SAFETY VALVE (DEATH SPIRAL PREVENTION) ---
   static bool wasPaused = false;
   if(GetTickCount() - G_LastLossTime < 5000) 
   {
      Comment(EmojiWarning() + " Safety pause: cooling down after loss...");
       wasPaused = true; 
       return;
   }
   else if(wasPaused)
   {
      Comment("");
      wasPaused = false;
   }

   // --- FORCE CHART APPEARANCE IN CODE ---
   if(!TemplatesApplied && MQLInfoInteger(MQL_TESTER))
   {
      long currChart = ChartFirst();
      while(currChart >= 0)
      {
         ApplyChartStyles(currChart);
         ChartRedraw(currChart);
         currChart = ChartNext(currChart);
      }
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Charts forced to Candles/Colors via Code.");
      TemplatesApplied = true;
   }

   // ==================================================================
   // GLOBAL CALCULATIONS (Run regardless of block)
   // ==================================================================
   
   // --- Hide/Restore SL & TP Logic ---
   if(HideSLTPDuringCloseBlock)
     {
      if(G_Cache_IsDailyCloseBlock && !G_SLTP_Hidden)
        {
         HideAllStops();
         G_SLTP_Hidden = true;
        }
      else if(!G_Cache_IsDailyCloseBlock && G_SLTP_Hidden)
        {
         RestoreAllStops();
         G_SLTP_Hidden = false;
        }
     }
   if(!IsParallelWorkerMode())
   {
   }

   // ==================================================================
   // EMERGENCY MASTER LIMIT OVERRIDE 
   // ==================================================================
   if(!IsParallelWorkerMode() && IsBridgeRuntimeEnabled())
   {
      Master_EnforceRiskStopThresholds();
      if(m_daily_stop_hit || m_total_stop_hit)
         return;
   }
   if(IsParallelWorkerMode() && IsBridgeRuntimeEnabled() && IsMasterRiskStopActive())
   {
      ProcessBridgePendingRequest();
      FlushBridgeSignalQueue();
      return;
   }

   static ulong lastTickBridgeServiceMs = 0;
   ulong nowBridgeMs = GetTickCount();
   bool bridgeUrgent = (G_BridgePending.active || G_BridgePending.approved);
   if(bridgeUrgent ||
      (!uiPanelActive &&
       (lastTickBridgeServiceMs == 0 ||
        nowBridgeMs <= lastTickBridgeServiceMs ||
        (nowBridgeMs - lastTickBridgeServiceMs) >= 500)))
   {
      ProcessBridgePendingRequest();
      FlushBridgeSignalQueue();
      lastTickBridgeServiceMs = nowBridgeMs;
   }

   if(IsParallelCoordinatorMode())
   {
      return;
   }

   // ==================================================================
   // MAIN LOOP (Risk-First Dynamic Urgency Ordering)
   // ==================================================================
   int urgencyOrder[];
   int urgencyLevels[];
   int totalSymbols = MBP_Sched_BuildUrgencyOrder(urgencyOrder, urgencyLevels);
   int minSymbolsThisTick = uiPanelActive ? 1 : MathMin(2, totalSymbols);
   int maxSymbolsThisTick = uiPanelActive ? MathMin(2, totalSymbols) : totalSymbols;
   uint tickBudgetMs = uiPanelActive ? 8 : 25;
   int processedSymbols = 0;

   for(int step = 0; step < totalSymbols; step++)
   {
      int symbolIndex = urgencyOrder[step];
      int symbolUrgency = urgencyLevels[step];

      if(!SymbolData[symbolIndex].active) continue;
      processedSymbols++;
      
      string symbol = GetAnalysisSymbolByIndex(symbolIndex);

      // ========================================================
      // ?? THE TICK GATEKEEPER ??
      // Check if this specific symbol has received new price data
      // ========================================================
      MqlTick currentTick;
      bool hasNewTick = false;
      if(!MasterPrepareSymbolTick(symbolIndex, currentTick, hasNewTick))
         continue;

      // --------------------------------------------------------
// ZONE 1: CRITICAL EXITS (Always Execute - Time/Block Based)
// --------------------------------------------------------
if(G_Cache_IsHardBlock)
{
   SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_HARD_BLOCK, G_Cache_BlockReason);
   if(ClosePositionsAtBlockStart && PositionsTotal() > 0)
   {
      // FIX: Unconditionally close if trades exist. 
      // Do not rely on cached trackers which are paused during a block.
      CloseAllGridPositions(symbolIndex, G_Cache_BlockReason);
      CloseAllGlobalPositions(G_Cache_BlockReason);
   }
   continue; // Prevent new entries
}

      if(UseTimeFilter && !G_Cache_IsTradingTime && CloseTradesOnSessionExit)
      {
         if(PositionsTotal() > 0)
         {
            CloseAllGridPositions(symbolIndex, "Session Ended - Auto Close");
            CloseAllGlobalPositions("Session Ended - Auto Close");
         }
      }

      if(G_Cache_IsNewsTime && CloseOnNews)
      {
         if(PositionsTotal() > 0)
         {
            CloseAllGridPositions(symbolIndex, "News/Holiday - Auto Close");
            CloseAllGlobalPositions("News/Holiday - Auto Close");
         }
      }

      // ========================================================
      // ?? SYSTEM BLOCK CHECK ??
      // If blocked by Hedge Master or Bridge, stop further processing
      // ========================================================
      if(G_BridgePending.active || G_BridgePending.approved)
      {
         SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_BRIDGE_PENDING, "Bridge approval pending");
         continue;
      }

      if(G_Cache_SystemBlocked)
      {
         SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SYSTEM_BLOCKED, "Master risk block");
         continue;
      }

      // --------------------------------------------------------
      // ZONE 2: PRICE DEPENDENT LOGIC (Only Execute on New Tick)
      // --------------------------------------------------------
      double renkoPublished = 0;
      bool renkoPending = false;
      if(SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3)
      {
         if(MBP_RenkoV3ExternalSymbol(symbol))
            renkoPublished = (double)iTime(symbol, PERIOD_M1, 1);
         else
            GlobalVariableGet(MBP_RenkoV3SequenceKey(symbol), renkoPublished);
         renkoPending = renkoPublished > 0 &&
                        (long)renkoPublished != SymbolData[symbolIndex].RenkoV3EntrySequence;
      }
      if(hasNewTick || renkoPending)
      {
         // --- A. Indicator & Signal Updates ---
         SymbolData[symbolIndex].NonGridSLMovedThisTick = false;
         SymbolData[symbolIndex].GridSLMovedThisTick = false;

         ENUM_TIMEFRAMES barTf = GetManagedSeriesTimeframe(symbolIndex);
         datetime currentTime = iTime(symbol, barTf, 0);
         bool isNewBar = (SymbolData[symbolIndex].LastCandleTime != currentTime);
         bool isPrimaryBasket = (!InpEnableMultiBaskets) || SymbolData[symbolIndex].IsPrimaryBasket;

         if(isNewBar)
         {
            SymbolData[symbolIndex].LastCandleTime = currentTime;
            SymbolData[symbolIndex].ProcessedThisCandle = false;

            if(isPrimaryBasket)
            {
               UpdateBoxLevels(symbolIndex);
               if(ShouldUpdateVWAPRuntime()) UpdateVWAP(symbolIndex);
            }
         }

         // Fast-path skip for flat synthetic workers already evaluated on this bar:
         // avoid heavy Position/Risk/Trail scans on every synthetic preview tick.
         bool isFlatState = (SymbolData[symbolIndex].PositionCount == 0 &&
                             SymbolData[symbolIndex].GridLevels == 0 &&
                             !SymbolData[symbolIndex].ZoneActive &&
                             !SymbolData[symbolIndex].GridPhase1Active &&
                             !SymbolData[symbolIndex].GridPhase2Active &&
                             !SymbolData[symbolIndex].GridProtectionPending &&
                             !SymbolData[symbolIndex].HasPendingTrail);
         if(isFlatState && InpProcessSignalsPerBar &&
            MBP_IsSyntheticDataMode(SymbolData[symbolIndex].DataMode) &&
            SymbolData[symbolIndex].ProcessedThisCandle &&
            !isNewBar && !renkoPending)
         {
            static ulong s_lastFlatPosSyncMs = 0;
            ulong flatNowMs = GetTickCount64();
            if(s_lastFlatPosSyncMs == 0 || flatNowMs < s_lastFlatPosSyncMs ||
               (flatNowMs - s_lastFlatPosSyncMs) >= MBP_Speed_FlatPosSyncMs())
            {
               s_lastFlatPosSyncMs = flatNowMs;
               UpdatePositionTracking(symbolIndex);
            }
            continue;
         }

         UpdatePositionTracking(symbolIndex);

         // --- B. Entry Signals ---
         bool accountSymbolBlocked=IsAccountLossSymbolBlocked(symbolIndex);
         bool allowEntry = !IsBotPaused() && !accountSymbolBlocked && !G_WorkerCoordinatorDegraded &&
                           G_Cache_IsTradingTime && !G_Cache_IsNewsTime;
         if(accountSymbolBlocked)
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SYSTEM_BLOCKED, "Per-symbol account loss limit lock");
         }
         else if(IsBotPaused())
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SYSTEM_BLOCKED, "Bot is paused");
         }
         else if(G_WorkerCoordinatorDegraded)
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SYSTEM_BLOCKED,
                                   "Coordinator unavailable; new entries paused");
         }
         else if(OperationMode == MODE_SEMI_AUTO)
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SEMI_AUTO, "Auto-entry disabled");
            allowEntry = false;
         }
         else if(!G_Cache_IsTradingTime)
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SESSION_BLOCKED, "Outside trading window");
         }
         else if(G_Cache_IsNewsTime)
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_NEWS_BLOCKED, "News or holiday window");
         }
         else if(!isPrimaryBasket)
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_NOT_PRIMARY_BASKET, "Primary basket routes new signals");
         }

         bool doSignalCheck = allowEntry && isPrimaryBasket;
         if(doSignalCheck && SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3 &&
            !MBP_RenkoV3FeedReady(SymbolData[symbolIndex].symbol))
         {
            SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SIGNAL_STACK,
                                   "Waiting for the Renko V3 feed to catch up", false);
            doSignalCheck = false;
         }
         if(doSignalCheck)
         {
            if(InpProcessSignalsPerBar && SymbolData[symbolIndex].DataMode != MBP_DATA_RENKO_V3 &&
               SymbolData[symbolIndex].ProcessedThisCandle)
            {
               SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SIGNAL_STACK, "Waiting for a new bar", false);
            }
            else
            {
               // If the stable ATR snapshot is still warming up, keep this
               // candle pending and retry on later ticks instead of consuming
               // the bar's only entry check with a temporary data failure.
               bool atrReadyForEntry = true;
               if(!UseORReversal && MaxSpreadATR > 0.0)
               {
                  double entryATR=0.0;
                  atrReadyForEntry=GetStableATR(symbolIndex,entryATR);
                  if(!atrReadyForEntry)
                  {
                     RefreshStableATRCache(symbolIndex,false);
                     atrReadyForEntry=GetStableATR(symbolIndex,entryATR);
                  }
               }
               if(atrReadyForEntry && !UseORReversal && RiskMode==RISK_MODE_GRID &&
                  MaxGridDistanceDailyATR>0.0)
               {
                  double capDailyATR=0.0;
                  atrReadyForEntry=GetStableDailyATR(symbolIndex,capDailyATR);
                  if(!atrReadyForEntry)
                  {
                     RefreshDailyATRCache(symbolIndex,false);
                     atrReadyForEntry=GetStableDailyATR(symbolIndex,capDailyATR);
                  }
               }

               if(!atrReadyForEntry)
               {
                  SetEntryGateDiagnostic(symbolIndex, ENTRY_GATE_SIGNAL_STACK,
                                         "Waiting for stable entry/grid-cap ATR data", false);
               }
               else
               {
                  if(UseORReversal) CheckORReversalSignals(symbolIndex);
                  else CheckEntrySignals(symbolIndex);
                  if(InpProcessSignalsPerBar)
                     SymbolData[symbolIndex].ProcessedThisCandle = true;
               }
            }
         }
         // --- C. Trade Management (Trailing, Grids, Stacks) ---
         ManageAllPositionsOnTick(symbolIndex);
         if(!SymbolData[symbolIndex].GridPhase2Active && SymbolData[symbolIndex].HasPendingTrail)
            ApplyPendingTrail(symbolIndex);

         if(SymbolData[symbolIndex].GridProtectionPending)
         {
            int protectionBasket=SymbolData[symbolIndex].GridProtectionBasketId;
            if(protectionBasket<0) protectionBasket=BasketRuntimeIdForIndex(symbolIndex);
            TransitionToGridPhase2(symbolIndex,protectionBasket);
         }
         else if(!IsBotPaused())
         {
            if(!SymbolData[symbolIndex].GridPhase2Active)
               CheckStackTradesOnTick(symbolIndex);

            bool gridAllowed = true;
            if(UseORReversal && !SymbolData[symbolIndex].GridInTrailing) gridAllowed = false;
            
            if(RiskMode == RISK_MODE_GRID && gridAllowed && (SymbolData[symbolIndex].GridLevels > 0 || SymbolData[symbolIndex].GridPhase1Active))
            {
               CheckGridOnTick(symbolIndex);
               if(!SymbolData[symbolIndex].GridTargetReached && SymbolData[symbolIndex].GridPhase1Active)
                  CheckGridTargetOnTick(symbolIndex);
            }

            if(RiskMode == RISK_MODE_ZONE_RECOVERY) CheckZoneRecovery(symbolIndex);
         }
         ManageRisk(symbolIndex);
      }

      // Always service open-risk P1 symbols (>= 2) before checking tick/frame budgets
      if(symbolUrgency < 2)
      {
         if(processedSymbols >= maxSymbolsThisTick)
            break;

         if(processedSymbols >= minSymbolsThisTick &&
            ((GetTickCount() - tickStartMs) >= tickBudgetMs || !MBP_Sched_HasBudget(MBP_PRIO_P2_FEED_SIGNAL)))
            break;
      }
   }

   bool visualRefreshDue = (!uiPanelActive &&
                            !MBP_Gov_IsSlaveExecLeaseActive() &&
                            !MBP_Gov_IsCurrentChartDegraded() &&
                            MBP_Sched_HasBudget(MBP_PRIO_P4_VISUAL_DIAG) &&
                            MasterVisualRefreshDue(false));
   if(!uiPanelActive && visualRefreshDue)
   {
      RefreshCurrentChartBoxLines(false);
      RefreshIndicatorOverlay(false);
   }

   if(!IsParallelWorkerMode() && InpShowSyntheticVisuals && !uiPanelActive && visualRefreshDue)
      Master_RefreshChartVisualPackages(false);
}

//+------------------------------------------------------------------+
//| Trade transaction handler (FIXED: Handles Debt Repayment)        |
//+------------------------------------------------------------------+
void Master_OnTradeTransaction(const MqlTradeTransaction& trans, const MqlTradeRequest& request, const MqlTradeResult& result)
{
   InvalidatePositionTrackingSnapshots();
   if(!IsParallelWorkerMode() && trans.type == TRADE_TRANSACTION_DEAL_ADD && trans.deal > 0 && HistoryDealSelect(trans.deal))
   {
      static ulong s_lastMasterBalanceDeal = 0;
      ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(trans.deal, DEAL_TYPE);
      if((dealType == DEAL_TYPE_BALANCE || dealType == DEAL_TYPE_CREDIT || dealType == DEAL_TYPE_CORRECTION) &&
         trans.deal != s_lastMasterBalanceDeal)
      {
         s_lastMasterBalanceDeal = trans.deal;
         double balanceDelta = HistoryDealGetDouble(trans.deal, DEAL_PROFIT);
         if(MathAbs(balanceDelta) > 0.0)
            Master_AdjustAllChannelBaselinesForBalanceDeal(trans.deal, balanceDelta);
         return;
      }
   }
   if(!IsParallelWorkerMode() && IsBridgeRuntimeEnabled() && trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      Master_EnforceRiskStopThresholds();
      static ulong s_lastDealPublishMs = 0;
      ulong dealNowMs = GetTickCount64();
      if(s_lastDealPublishMs == 0 || dealNowMs < s_lastDealPublishMs || (dealNowMs - s_lastDealPublishMs) >= 200)
      {
         s_lastDealPublishMs = dealNowMs;
         MasterPublishBridgeState(true);
      }
   }
   if(IsParallelCoordinatorMode())
   {
      // The coordinator owns portfolio-level risk accounting; record each
      // managed close once here while workers continue their local bookkeeping.
      if(trans.type==TRADE_TRANSACTION_DEAL_ADD && HistoryDealSelect(trans.deal))
      {
         long coordinatorMagic=HistoryDealGetInteger(trans.deal,DEAL_MAGIC);
         ENUM_DEAL_ENTRY coordinatorEntry=(ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
         if(IsAppTrade(coordinatorMagic) && (coordinatorEntry==DEAL_ENTRY_OUT ||
            coordinatorEntry==DEAL_ENTRY_OUT_BY || coordinatorEntry==DEAL_ENTRY_INOUT))
         {
            string riskSymbol=HistoryDealGetString(trans.deal,DEAL_SYMBOL);
            RecordPerSymbolAccountLossDeal(riskSymbol,
               HistoryDealGetDouble(trans.deal,DEAL_PROFIT)+
               HistoryDealGetDouble(trans.deal,DEAL_SWAP)+
               HistoryDealGetDouble(trans.deal,DEAL_COMMISSION));
         }
      }
      return;
   }

   // Even when coordination is unavailable, process closes/deals so basket
   // state and recovery accounting stay synchronized.
   MBP_WorkerShouldStopForMissingCoordinator("trade");

   if(MBP_WorkerTradingPausedForCustomChartBuild())
      return;

   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      ulong dealTicket = trans.deal;
      if(HistoryDealSelect(dealTicket))
      {
         MasterRecordTradeVisualDeal(dealTicket);
         long magic = HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
         if(!IsAppTrade(magic))
            return;

         ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
         if(entryType == DEAL_ENTRY_OUT || entryType == DEAL_ENTRY_OUT_BY || entryType == DEAL_ENTRY_INOUT)
         {
            string accountRiskSymbol=HistoryDealGetString(dealTicket,DEAL_SYMBOL);
            if(MasterRuntimeShouldHandleTradeSymbol(accountRiskSymbol))
               RecordPerSymbolAccountLossDeal(accountRiskSymbol,
                  HistoryDealGetDouble(dealTicket,DEAL_PROFIT)+
                  HistoryDealGetDouble(dealTicket,DEAL_SWAP)+
                  HistoryDealGetDouble(dealTicket,DEAL_COMMISSION));
         }

         // We only care when trades CLOSE (Entry Out)
         if(entryType == DEAL_ENTRY_OUT)
         {
            double profit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
            double swap   = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
            double comm   = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
            double netProfit = profit + swap + comm;
            
            string symbol = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
            if(!MasterRuntimeShouldHandleTradeSymbol(symbol))
               return;

            int symbolIndex = GetSymbolIndex(symbol);

            if(symbolIndex >= 0)
            {
               // Update Global Stats
               SymbolData[symbolIndex].DailyProfitLoss += netProfit;
               DailyGlobalProfit += (netProfit > 0 ? netProfit : 0);
               DailyGlobalLoss += (netProfit < 0 ? MathAbs(netProfit) : 0);

               // --- BRIDGE SIGNAL ---
               if(IsBridgeRuntimeEnabled())
               {
                  ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
                  bool wasBuy = (dealType == DEAL_TYPE_SELL); // Closing a Buy creates a Sell deal
                  SendBridgeClose(wasBuy);
               }

               // Sequence-level reconciliation is the single source of truth for banks
               // (avoids per-leg double counting and Critical Bank pollution on net-winning sequences).
               string baseTradeSym = GetBaseSymbol(symbol);
               if(RiskMode == RISK_MODE_NONE)
               {
                  ulong posId = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
                  if(posId > 0)
                  {
                     for(int k = 0; k < ArraySize(SymbolData); k++)
                     {
                        if(!SymbolData[k].active) continue;
                        if(StringCompare(GetBaseSymbol(SymbolData[k].symbol), baseTradeSym, false) != 0) continue;
                        if(SymbolData[k].MasterTicket == posId)
                        {
                           ReconcileNormalTrade(k);
                           break;
                        }
                     }
                  }
               }
               else if(RiskMode == RISK_MODE_GRID || RiskMode == RISK_MODE_ZONE_RECOVERY)
               {
                  for(int k = 0; k < ArraySize(SymbolData); k++)
                  {
                     if(!SymbolData[k].active) continue;
                     if(StringCompare(GetBaseSymbol(SymbolData[k].symbol), baseTradeSym, false) != 0) continue;
                     if((SymbolData[k].GridPhase2Active || SymbolData[k].GridLevels > 0 || SymbolData[k].ZoneActive) &&
                        CountGridPositions(k, true) == 0)
                     {
                        if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                           Print(SymbolData[k].symbol, " All Grid/Zone Positions Closed (Detected in OnTradeTransaction). Reconciling & Resetting Tracking.");
                        ResetGridTracking(k, false, BasketRuntimeIdForIndex(k));
                     }
                  }
               }
            }
         }
      }
   }
   
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      ulong dealTicket = trans.deal;
      if(HistoryDealSelect(dealTicket))
      {
         long magic = HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
         if(!IsAppTrade(magic))
            return;

         long entry = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
         ulong posID = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID); // <--- GET POSITION ID

         string sym = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
         if(!MasterRuntimeShouldHandleTradeSymbol(sym))
            return;
         if(!IsBridgeRuntimeEnabled())
            return;

         HedgeSignal signal;
         ZeroMemory(signal);
         string baseSym = GetBaseSymbol(sym);
         signal.time_msc = GetTickCount();
         signal.ticket = posID; // <--- FIX 2: ALWAYS USE POSITION ID
         StringToCharArray(baseSym, signal.symbol);

         // CASE 1: NEW TRADE OPENED
         if(entry == DEAL_ENTRY_IN) {
            if(IsMasterRiskStopActive())
            {
               if(SelectOpenPositionByIdentifier(posID))
               {
                  ulong openTicket = (ulong)PositionGetInteger(POSITION_TICKET);
                  if(openTicket > 0)
                     Trade.PositionClose(openTicket);
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                     PrintFormat("%s [MasterStop] Closed rogue entry #%I64u (%s) opened while Master stop is active.",
                                 EmojiWarning(), posID, baseSym);
               }
               return;
            }
            signal.action = 1;
            signal.lots = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);

            string signalTypeSource = "";
            int signalType = ResolveExecutedMasterSignalType(dealTicket, posID, signalTypeSource);
            if(signalType < 0)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Bridge signal ignored: unable to resolve the executed master side for ticket=%I64u symbol=%s",
                           posID,
                           baseSym);
               return;
            }

            signal.type = signalType;

            if((G_BridgePending.active || G_BridgePending.approved) &&
               G_BridgePending.requestId != 0 &&
               G_BridgePending.symbolIndex >= 0 &&
               G_BridgePending.symbolIndex < ArraySize(SymbolData))
            {
               string pendingBaseSymbol = GetBaseSymbol(SymbolData[G_BridgePending.symbolIndex].symbol);
               int queuedSignalType = (G_BridgePending.orderType == ORDER_TYPE_BUY) ? 0 : 1;
               if(StringCompare(pendingBaseSymbol, baseSym, false) == 0 && queuedSignalType != signal.type)
               {
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Bridge side mismatch: req=%I64d ticket=%I64u queued=%s executed=%s source=%s symbol=%s. Using the executed master side.",
                              G_BridgePending.requestId,
                              posID,
                              (queuedSignalType == 0 ? "BUY" : "SELL"),
                              (signal.type == 0 ? "BUY" : "SELL"),
                              signalTypeSource,
                              baseSym);
                  G_BridgePending.orderType = (signal.type == 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
               }
            }
            
            string cmt = HistoryDealGetString(dealTicket, DEAL_COMMENT);
            StringToCharArray(cmt, signal.comment);

            double sl = 0, tp = 0;
            if(SelectOpenPositionByIdentifier(posID)) {
               sl = PositionGetDouble(POSITION_SL);
               tp = PositionGetDouble(POSITION_TP);
            }
            double openPrice = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
            double pt = SymbolInfoDouble(sym, SYMBOL_POINT); if(pt == 0) pt = 1.0;
            signal.tp_dist_points = (tp > 0) ? MathAbs(openPrice - tp) / pt : 0;

            int bridgeSymbolIndex = GetPrimarySymbolIndexByBase(baseSym, false);
            if((G_BridgePending.active || G_BridgePending.approved) &&
               G_BridgePending.symbolIndex >= 0 &&
               G_BridgePending.symbolIndex < ArraySize(SymbolData))
            {
               string pendingBaseSymbol = GetBaseSymbol(SymbolData[G_BridgePending.symbolIndex].symbol);
               if(StringCompare(pendingBaseSymbol, baseSym, false) == 0)
                  bridgeSymbolIndex = G_BridgePending.symbolIndex;
            }

            int commentSymbolIndex = Master_FindSymbolIndexForBridgeTrade(baseSym, cmt, bridgeSymbolIndex);
            if(commentSymbolIndex >= 0)
               bridgeSymbolIndex = commentSymbolIndex;

            if(SmartHedge_ShouldBypassSlaveForSymbol(bridgeSymbolIndex))
            {
               double baselinePnl = 0.0;
               if(SelectOpenPositionByIdentifier(posID))
                  baselinePnl = PositionGetDouble(POSITION_PROFIT) +
                                PositionGetDouble(POSITION_SWAP) +
                                GetPositionCommission(PositionGetInteger(POSITION_IDENTIFIER));
               SmartHedge_RegisterProtectedTicket(bridgeSymbolIndex, posID, baselinePnl);
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Smart hedge bypass active: ticket=%I64u symbol=%s basket=%d | slave mirror skipped.",
                           posID,
                           baseSym,
                           ((bridgeSymbolIndex >= 0 && bridgeSymbolIndex < ArraySize(SymbolData)) ? MathMax(1, SymbolData[bridgeSymbolIndex].BasketId) : 1));
               return;
            }

            double effectiveStop = 0.0;
            double slDistPoints = 0.0;
            double riskMoney = 0.0;
            string riskSource = "";
            string failureReason = "";
            ENUM_ORDER_TYPE executedOrderType = (signal.type == 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
            if(!ResolveEffectiveBridgeRisk(bridgeSymbolIndex, sym, executedOrderType, openPrice, sl, signal.lots, true,
                                           effectiveStop, slDistPoints, riskMoney, riskSource, failureReason))
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Bridge signal skipped: ticket=%I64u symbol=%s reason=%s",
                           posID,
                           baseSym,
                           failureReason);
               return;
            }

            signal.sl_dist_points = slDistPoints;
            signal.risk_money = riskMoney;
            signal.master_dollar_per_unit = MBP_ComputeDollarPerPriceUnit(sym);
            signal.master_sl_price = (sl > 0.0 ? sl : 0.0);
            signal.master_tp_price = (tp > 0.0 ? tp : 0.0);

            if(Master_HasRecentBridgeSignal(posID, signal.action))
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Duplicate bridge open signal ignored: ticket=%I64u symbol=%s",
                           posID,
                           baseSym);
               return;
            }
            Master_RememberBridgeSignal(posID, signal.action);
            
            // Queue and immediately flush so Slave mirrors OPEN in ~0ms.
            int qSize = ArraySize(G_SignalQueue);
            ArrayResize(G_SignalQueue, qSize + 1);
            G_SignalQueue[qSize] = signal;
            FlushBridgeSignalQueue();

            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Bridge signal emitted: ticket=%I64u | executed master %s | source=%s | symbol=%s | risk_source=%s | stop=%.5f | sl_pts=%.1f | risk=%.2f",
                        posID,
                        (signal.type == 0 ? "BUY" : "SELL"),
                        signalTypeSource,
                        baseSym,
                        riskSource,
                        effectiveStop,
                        signal.sl_dist_points,
                        signal.risk_money);
         }
         // CASE 2: TRADE CLOSED
         else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY || entry == DEAL_ENTRY_INOUT) {
            if(SmartHedge_IsProtectedTicket(posID))
               return;

            // Partial close guard: only emit CLOSE when Master position is fully closed or reversed.
            if(entry != DEAL_ENTRY_INOUT && SelectOpenPositionByIdentifier(posID) &&
               PositionGetDouble(POSITION_VOLUME) > 1e-8)
               return;

            signal.action = 2; // CLOSE
            if(Master_HasRecentBridgeSignal(posID, signal.action))
               return;
            Master_RememberBridgeSignal(posID, signal.action);
            // Queue and immediately flush so Slave closes its hedge in ~0ms.
            int qSize = ArraySize(G_SignalQueue);
            ArrayResize(G_SignalQueue, qSize + 1);
            G_SignalQueue[qSize] = signal;
            FlushBridgeSignalQueue();
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Bridge close signal emitted: ticket=%I64u | symbol=%s",
                        posID,
                        baseSym);
         }
      }
   }

   if(trans.type == TRADE_TRANSACTION_REQUEST &&
      request.action == TRADE_ACTION_SLTP &&
      result.retcode == TRADE_RETCODE_DONE &&
      IsBridgeRuntimeEnabled())
   {
      ulong posId = request.position;
      if(posId > 0 && PositionSelectByTicket(posId))
      {
         long posMagic = PositionGetInteger(POSITION_MAGIC);
         string posSym = PositionGetString(POSITION_SYMBOL);
         if(IsAnyBotTrade(posMagic) &&
            MasterRuntimeShouldHandleTradeSymbol(posSym) &&
            !SmartHedge_IsProtectedTicket(posId))
         {
            double newSl = PositionGetDouble(POSITION_SL);
            double newTp = PositionGetDouble(POSITION_TP);
            double pt = SymbolInfoDouble(posSym, SYMBOL_POINT);
            if(pt <= 0.0) pt = 1e-5;

            static ulong  s_lastModTicket[64];
            static double s_lastModSl[64];
            static double s_lastModTp[64];
            static int    s_lastModCursor = 0;
            bool isDup = false;
            int foundSlot = -1;
            for(int mi = 0; mi < 64; mi++)
            {
               if(s_lastModTicket[mi] == posId)
               {
                  foundSlot = mi;
                  if(MathAbs(s_lastModSl[mi] - newSl) < (pt * 0.5) &&
                     MathAbs(s_lastModTp[mi] - newTp) < (pt * 0.5))
                     isDup = true;
                  break;
               }
            }
            if(!isDup)
            {
               int writeSlot = (foundSlot >= 0) ? foundSlot : (s_lastModCursor++ % 64);
               s_lastModTicket[writeSlot] = posId;
               s_lastModSl[writeSlot] = newSl;
               s_lastModTp[writeSlot] = newTp;

               string baseSym = GetBaseSymbol(posSym);
               HedgeSignal modSig;
               ZeroMemory(modSig);
               modSig.time_msc = GetTickCount();
               modSig.ticket = posId;
               modSig.action = 3; // MODIFY_SLTP
               modSig.type = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 0 : 1);
               modSig.lots = PositionGetDouble(POSITION_VOLUME);
               modSig.master_sl_price = (newSl > 0.0 ? newSl : 0.0);
               modSig.master_tp_price = (newTp > 0.0 ? newTp : 0.0);
               modSig.master_dollar_per_unit = MBP_ComputeDollarPerPriceUnit(posSym);
               StringToCharArray(baseSym, modSig.symbol);

               int qSize = ArraySize(G_SignalQueue);
               ArrayResize(G_SignalQueue, qSize + 1);
               G_SignalQueue[qSize] = modSig;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
                  PrintFormat(EmojiShield() + " Bridge SL/TP modify emitted: ticket=%I64u | symbol=%s | sl=%.5f | tp=%.5f",
                              posId, baseSym, modSig.master_sl_price, modSig.master_tp_price);
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| EVENT HANDLER: Button Clicks & Dragging (OPTIMIZED)              |
//+------------------------------------------------------------------+
void Master_OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(id == CHARTEVENT_CHART_CHANGE && IsParallelCoordinatorMode())
      MasterPublishCoordinatorAliveHeartbeatFast();
   G_Coordinator.OnChartEvent(id, lparam, dparam, sparam);
}

static ulong g_BankAccountedPosIds[512];
static int   g_BankAccountedPosCursor = 0;

int MBP_BankOwnerIndex(const int idx)
{
   int count = ArraySize(SymbolData);
   if(idx < 0 || idx >= count)
      return -1;
   if(!InpEnableMultiBaskets || SymbolData[idx].IsPrimaryBasket)
      return idx;
   string base = GetBaseSymbol(SymbolData[idx].symbol);
   int primary = GetPrimarySymbolIndexByBase(base, false);
   return (primary >= 0 && primary < count) ? primary : idx;
}

void MBP_SyncBanksToSameBaseClones(const int ownerIdx)
{
   int primary = MBP_BankOwnerIndex(ownerIdx);
   if(primary < 0 || primary >= ArraySize(SymbolData))
      return;

   double pruneBal = MBP_NormalizeBankAmount(SymbolData[primary].AccumulatedPruningLoss);
   double critBal  = MBP_NormalizeBankAmount(SymbolData[primary].AccumulatedCriticalLoss);
   int    iter     = MathMax(1, SymbolData[primary].RecoveryIteration);

   SymbolData[primary].AccumulatedPruningLoss  = pruneBal;
   SymbolData[primary].AccumulatedCriticalLoss = critBal;
   SymbolData[primary].RecoveryIteration       = iter;

   string base = GetBaseSymbol(SymbolData[primary].symbol);
   for(int k = 0; k < ArraySize(SymbolData); k++)
   {
      if(k == primary) continue;
      if(StringCompare(GetBaseSymbol(SymbolData[k].symbol), base, false) == 0)
      {
         SymbolData[k].AccumulatedPruningLoss  = pruneBal;
         SymbolData[k].AccumulatedCriticalLoss = critBal;
         SymbolData[k].RecoveryIteration       = iter;
      }
   }
}

bool MBP_IsPositionBankAccounted(const ulong posId)
{
   if(posId == 0) return false;
   for(int i = 0; i < 512; i++)
   {
      if(g_BankAccountedPosIds[i] == posId)
         return true;
   }
   return false;
}

void MBP_MarkPositionBankAccounted(const ulong posId)
{
   if(posId == 0 || MBP_IsPositionBankAccounted(posId))
      return;
   g_BankAccountedPosIds[g_BankAccountedPosCursor] = posId;
   g_BankAccountedPosCursor = (g_BankAccountedPosCursor + 1) % 512;
}

bool MBP_PromoteCriticalBankIfReady(const int symbolIndex, const string contextTag)
{
   int ownerIdx = MBP_BankOwnerIndex(symbolIndex);
   if(ownerIdx < 0 || !UsePruningRecovery)
      return false;

   if(SymbolData[ownerIdx].AccumulatedCriticalLoss > 0.0 &&
      SymbolData[ownerIdx].AccumulatedPruningLoss < 1.0)
   {
      double transferAmount = SymbolData[ownerIdx].AccumulatedCriticalLoss;
      SymbolData[ownerIdx].AccumulatedPruningLoss = MBP_NormalizeBankAmount(SymbolData[ownerIdx].AccumulatedPruningLoss + transferAmount);
      SymbolData[ownerIdx].AccumulatedCriticalLoss = 0.0;
      SymbolData[ownerIdx].RecoveryIteration = 1;
      MBP_SyncBanksToSameBaseClones(ownerIdx);

      string baseSym = GetBaseSymbol(SymbolData[ownerIdx].symbol);
      AppendDebtLedgerEvent(baseSym, "CRITICAL_MERGE", transferAmount,
                            SymbolData[ownerIdx].AccumulatedPruningLoss,
                            SymbolData[ownerIdx].AccumulatedCriticalLoss);
      SaveBankState(ownerIdx);

      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         Print(baseSym, " 💥 Critical bank merge [", contextTag, "]: transferred $",
               DoubleToString(transferAmount, 2),
               " to main debt bank (Prune=$", DoubleToString(SymbolData[ownerIdx].AccumulatedPruningLoss, 2), ").");
      return true;
   }
   return false;
}

void MBP_ApplyClosedSequenceToBanks(const int symbolIndex, const double sequenceNetProfit, const bool isPruneTriggered, const string contextTag)
{
   int ownerIdx = MBP_BankOwnerIndex(symbolIndex);
   if(ownerIdx < 0 || !UsePruningRecovery)
      return;

   string baseSym = GetBaseSymbol(SymbolData[ownerIdx].symbol);

   if(sequenceNetProfit > 0.0)
   {
      if(SymbolData[ownerIdx].AccumulatedPruningLoss > 0.0)
      {
         double oldDebt = SymbolData[ownerIdx].AccumulatedPruningLoss;
         double appliedRepay = MathMin(oldDebt, sequenceNetProfit);
         SymbolData[ownerIdx].AccumulatedPruningLoss = MBP_NormalizeBankAmount(oldDebt - sequenceNetProfit);

         if(SymbolData[ownerIdx].AccumulatedPruningLoss == 0.0)
            SymbolData[ownerIdx].RecoveryIteration = 1;
         else if(!isPruneTriggered)
            SymbolData[ownerIdx].RecoveryIteration++;
         else
            SymbolData[ownerIdx].RecoveryIteration = 1;

         MBP_SyncBanksToSameBaseClones(ownerIdx);
         AppendDebtLedgerEvent(baseSym, "PRUNING_REPAY", -appliedRepay,
                               SymbolData[ownerIdx].AccumulatedPruningLoss,
                               SymbolData[ownerIdx].AccumulatedCriticalLoss);
         SaveBankState(ownerIdx);

         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print("💸 Debt repayment [", contextTag, "] ", baseSym, ": $",
                  DoubleToString(oldDebt, 2), " -> $", DoubleToString(SymbolData[ownerIdx].AccumulatedPruningLoss, 2),
                  " (Net=$", DoubleToString(sequenceNetProfit, 2), ")");
      }

      // Promote Critical Bank immediately once Prune Bank falls below $1.00 across all modes
      MBP_PromoteCriticalBankIfReady(ownerIdx, contextTag);
   }
   else if(sequenceNetProfit < 0.0)
   {
      double realizedLoss = MathAbs(sequenceNetProfit);

      // Do NOT re-add CurrentRecoveryPortion: it was only allocated to target sizing, never deducted.
      if(isPruneTriggered)
      {
         SymbolData[ownerIdx].AccumulatedPruningLoss = MBP_NormalizeBankAmount(SymbolData[ownerIdx].AccumulatedPruningLoss + realizedLoss);
         SymbolData[ownerIdx].RecoveryIteration = 1;
         MBP_SyncBanksToSameBaseClones(ownerIdx);
         AppendDebtLedgerEvent(baseSym, "PRUNING_ADD", realizedLoss,
                               SymbolData[ownerIdx].AccumulatedPruningLoss,
                               SymbolData[ownerIdx].AccumulatedCriticalLoss);
         SaveBankState(ownerIdx);

         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print("⚠️ Pruning loss banked [", contextTag, "] ", baseSym, ": +$",
                  DoubleToString(realizedLoss, 2), " -> Prune=$",
                  DoubleToString(SymbolData[ownerIdx].AccumulatedPruningLoss, 2));
      }
      else
      {
         SymbolData[ownerIdx].AccumulatedCriticalLoss = MBP_NormalizeBankAmount(SymbolData[ownerIdx].AccumulatedCriticalLoss + realizedLoss);
         SymbolData[ownerIdx].RecoveryIteration = 1;
         G_LastLossTime = GetTickCount();
         MBP_SyncBanksToSameBaseClones(ownerIdx);
         AppendDebtLedgerEvent(baseSym, "CRITICAL_ADD", realizedLoss,
                               SymbolData[ownerIdx].AccumulatedPruningLoss,
                               SymbolData[ownerIdx].AccumulatedCriticalLoss);
         SaveBankState(ownerIdx);

         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("💥 Critical loss banked [", contextTag, "] ", baseSym, ": +$",
                  DoubleToString(realizedLoss, 2), " -> Crit=$",
                  DoubleToString(SymbolData[ownerIdx].AccumulatedCriticalLoss, 2));
      }
   }
}

//+------------------------------------------------------------------+
//| HELPER: Save all symbol bank state                               |
//+------------------------------------------------------------------+
void SaveAllBankStates()
{
   if(G_ResetPending) return;

   for(int i = 0; i < ArraySize(SymbolData); i++)
   {
      if(!SymbolData[i].active)
         continue;
      if(InpEnableMultiBaskets && !SymbolData[i].IsPrimaryBasket)
         continue;
      SaveBankState(i);
   }
}

//+------------------------------------------------------------------+
//| HELPER: Persistence for Prune & Crit Banks                       |
//+------------------------------------------------------------------+
struct SBankSaveCache
{
   double lastPrune;
   double lastCrit;
   bool   initialized;
};
static SBankSaveCache g_BankSaveCache[];

double MBP_NormalizeBankAmount(const double amount)
{
   if(!MathIsValidNumber(amount) || amount < 0.0)
      return 0.0;
   return NormalizeDouble(amount, 2);
}

void SaveBankState(int idx)
{
   if(G_ResetPending) return;

   int ownerIdx = MBP_BankOwnerIndex(idx);
   if(ownerIdx < 0 || ownerIdx >= ArraySize(SymbolData) || !SymbolData[ownerIdx].active) return;

   if(ownerIdx >= ArraySize(g_BankSaveCache))
      ArrayResize(g_BankSaveCache, ownerIdx + 1, 16);

   double curPrune = MBP_NormalizeBankAmount(SymbolData[ownerIdx].AccumulatedPruningLoss);
   double curCrit  = MBP_NormalizeBankAmount(SymbolData[ownerIdx].AccumulatedCriticalLoss);
   SymbolData[ownerIdx].AccumulatedPruningLoss  = curPrune;
   SymbolData[ownerIdx].AccumulatedCriticalLoss = curCrit;
   MBP_SyncBanksToSameBaseClones(ownerIdx);

   if(g_BankSaveCache[ownerIdx].initialized &&
      g_BankSaveCache[ownerIdx].lastPrune == curPrune &&
      g_BankSaveCache[ownerIdx].lastCrit  == curCrit)
   {
      return;
   }

   g_BankSaveCache[ownerIdx].lastPrune   = curPrune;
   g_BankSaveCache[ownerIdx].lastCrit    = curCrit;
   g_BankSaveCache[ownerIdx].initialized = true;

   string baseSym = GetBaseSymbol(SymbolData[ownerIdx].symbol);
   string pName = StringFormat("MBP_%d_%s_Prune", MagicNumber, baseSym);
   string cName = StringFormat("MBP_%d_%s_Crit",  MagicNumber, baseSym);

   GlobalVariableSet(pName, curPrune);
   GlobalVariableSet(cName, curCrit);
}

void LoadBankState(int idx)
{
   if(G_ResetPending) return;
   if(idx < 0 || idx >= ArraySize(SymbolData) || !SymbolData[idx].active) return;

   int ownerIdx = MBP_BankOwnerIndex(idx);
   if(ownerIdx < 0 || !SymbolData[ownerIdx].active) return;

   if(idx != ownerIdx)
   {
      MBP_SyncBanksToSameBaseClones(ownerIdx);
      return;
   }

   string sym     = SymbolData[ownerIdx].symbol;
   string baseSym = GetBaseSymbol(sym);
   string pName   = StringFormat("MBP_%d_%s_Prune", MagicNumber, baseSym);
   string cName   = StringFormat("MBP_%d_%s_Crit",  MagicNumber, baseSym);
   string pLegacy = (sym != baseSym) ? StringFormat("MBP_%d_%s_Prune", MagicNumber, sym) : "";
   string cLegacy = (sym != baseSym) ? StringFormat("MBP_%d_%s_Crit",  MagicNumber, sym) : "";

   if(GlobalVariableCheck(pName))
   {
      double saved = GlobalVariableGet(pName);
      SymbolData[ownerIdx].AccumulatedPruningLoss = MBP_NormalizeBankAmount(saved);
      if(!MathIsValidNumber(saved) || saved < 0.0)
         GlobalVariableDel(pName);
      else if(SymbolData[ownerIdx].AccumulatedPruningLoss != saved)
         GlobalVariableSet(pName, SymbolData[ownerIdx].AccumulatedPruningLoss);
   }
   else if(pLegacy != "" && GlobalVariableCheck(pLegacy))
   {
      double saved = GlobalVariableGet(pLegacy);
      SymbolData[ownerIdx].AccumulatedPruningLoss = MBP_NormalizeBankAmount(saved);
      GlobalVariableSet(pName, SymbolData[ownerIdx].AccumulatedPruningLoss);
      GlobalVariableDel(pLegacy);
   }

   if(GlobalVariableCheck(cName))
   {
      double saved = GlobalVariableGet(cName);
      SymbolData[ownerIdx].AccumulatedCriticalLoss = MBP_NormalizeBankAmount(saved);
      if(!MathIsValidNumber(saved) || saved < 0.0)
         GlobalVariableDel(cName);
      else if(SymbolData[ownerIdx].AccumulatedCriticalLoss != saved)
         GlobalVariableSet(cName, SymbolData[ownerIdx].AccumulatedCriticalLoss);
   }
   else if(cLegacy != "" && GlobalVariableCheck(cLegacy))
   {
      double saved = GlobalVariableGet(cLegacy);
      SymbolData[ownerIdx].AccumulatedCriticalLoss = MBP_NormalizeBankAmount(saved);
      GlobalVariableSet(cName, SymbolData[ownerIdx].AccumulatedCriticalLoss);
      GlobalVariableDel(cLegacy);
   }

   if(ownerIdx >= ArraySize(g_BankSaveCache))
      ArrayResize(g_BankSaveCache, ownerIdx + 1, 16);

   g_BankSaveCache[ownerIdx].lastPrune   = SymbolData[ownerIdx].AccumulatedPruningLoss;
   g_BankSaveCache[ownerIdx].lastCrit    = SymbolData[ownerIdx].AccumulatedCriticalLoss;
   g_BankSaveCache[ownerIdx].initialized = true;

   MBP_SyncBanksToSameBaseClones(ownerIdx);
}

void WipeBankState(int idx)
{
   if(idx < 0 || idx >= ArraySize(SymbolData)) return;
   int ownerIdx = MBP_BankOwnerIndex(idx);
   if(ownerIdx < 0) ownerIdx = idx;

   string sym     = SymbolData[ownerIdx].symbol;
   string baseSym = GetBaseSymbol(sym);

   // 1. Clear RAM across primary + same-base clones
   SymbolData[ownerIdx].AccumulatedPruningLoss    = 0.0;
   SymbolData[ownerIdx].AccumulatedCriticalLoss   = 0.0;
   SymbolData[ownerIdx].CurrentRecoveryPortion    = 0.0;
   SymbolData[ownerIdx].RecoveryIteration         = 1;
   SymbolData[ownerIdx].PruningOccurredThisSequence = false;

   for(int k = 0; k < ArraySize(SymbolData); k++)
   {
      if(StringCompare(GetBaseSymbol(SymbolData[k].symbol), baseSym, false) == 0)
      {
         SymbolData[k].AccumulatedPruningLoss    = 0.0;
         SymbolData[k].AccumulatedCriticalLoss   = 0.0;
         SymbolData[k].CurrentRecoveryPortion    = 0.0;
         SymbolData[k].RecoveryIteration         = 1;
         SymbolData[k].PruningOccurredThisSequence = false;
      }
   }

   if(ownerIdx >= ArraySize(g_BankSaveCache))
      ArrayResize(g_BankSaveCache, ownerIdx + 1, 16);
   g_BankSaveCache[ownerIdx].lastPrune   = 0.0;
   g_BankSaveCache[ownerIdx].lastCrit    = 0.0;
   g_BankSaveCache[ownerIdx].initialized = true;

   // 2. Clear Global Variable Memory (base-symbol, symbol-scoped, and legacy)
   string pBase   = StringFormat("MBP_%d_%s_Prune", MagicNumber, baseSym);
   string cBase   = StringFormat("MBP_%d_%s_Crit",  MagicNumber, baseSym);
   string pSym    = StringFormat("MBP_%d_%s_Prune", MagicNumber, sym);
   string cSym    = StringFormat("MBP_%d_%s_Crit",  MagicNumber, sym);
   string legBase = "Debt_" + baseSym;
   string legSym  = "Debt_" + sym;

   if(GlobalVariableCheck(pBase))   GlobalVariableDel(pBase);
   if(GlobalVariableCheck(cBase))   GlobalVariableDel(cBase);
   if(GlobalVariableCheck(pSym))    GlobalVariableDel(pSym);
   if(GlobalVariableCheck(cSym))    GlobalVariableDel(cSym);
   if(GlobalVariableCheck(legBase)) GlobalVariableDel(legBase);
   if(GlobalVariableCheck(legSym))  GlobalVariableDel(legSym);

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBroom(), " Wiped bank state for ", baseSym, " (RAM and disk).");
}

//+------------------------------------------------------------------+
//| Helper: Perform the Full Reset Sequence (Close -> Wipe -> Unlock)|
//+------------------------------------------------------------------+
void ExecuteFullReset()
{
   StartAsyncControlJob(MBP_CONTROL_JOB_RESET, -1, "Master Reset");
}

// Rebuilds the obfuscated URL at runtime
string GetAuthURL()
  {
   // Example: "https://script.google.com/macros/s/..."
   // Replace these numbers with the ASCII values of your actual Apps Script URL
   uchar secret_url[] = {104, 116, 116, 112, 115, 58, 47, 47, 115, 99, 114, 105, 112, 116, 46, 103, 111, 111, 103, 108, 101, 46, 99, 111, 109, 47, 109, 97, 99, 114, 111, 115, 47, 115, 47, 65, 75, 102, 121, 99, 98, 122, 95, 54, 57, 71, 75, 45, 68, 99, 81, 86, 70, 78, 50, 109, 66, 97, 86, 74, 78, 67, 121, 122, 121, 54, 71, 76, 107, 51, 111, 120, 51, 55, 115, 105, 68, 86, 87, 114, 102, 45, 71, 97, 102, 110, 53, 108, 79, 71, 65, 99, 103, 119, 106, 108, 107, 81, 75, 84, 71, 49, 73, 87, 56, 118, 52, 111, 65, 47, 101, 120, 101, 99}; 
   return CharArrayToString(secret_url);
  }

#define LICENSE_FAST_CACHE_SECONDS 120
#define LICENSE_RELOAD_GRACE_SECONDS 300

string GetLicenseCacheKey(const long account)
  {
   return "MBP_" + IntegerToString(MagicNumber) + "_" + IntegerToString((int)account) + "_LicenseCache";
  }

string GetLicenseReloadGraceKey(const long account)
  {
   return "MBP_" + IntegerToString(MagicNumber) + "_" + IntegerToString((int)account) + "_LicenseReloadGrace";
  }

bool UseRecentLicenseCache(const long account)
  {
   if(account <= 0)
      return false;

   string key = GetLicenseCacheKey(account);
   if(!GlobalVariableCheck(key))
      return false;

   datetime cached_at = (datetime)GlobalVariableGet(key);
   if(cached_at <= 0)
     {
      GlobalVariableDel(key);
      return false;
     }

   if((TimeCurrent() - cached_at) > LICENSE_FAST_CACHE_SECONDS)
     {
      GlobalVariableDel(key);
      return false;
     }

   G_LicenseValid = true;
   return true;
  }

bool IsHotReloadDeinitReason(const int reason)
  {
   return (reason == REASON_CHARTCHANGE ||
           reason == REASON_PARAMETERS ||
           reason == REASON_TEMPLATE ||
           reason == REASON_RECOMPILE);
  }

bool UseLicenseReloadGrace(const long account)
  {
   if(account <= 0)
      return false;

   string key = GetLicenseReloadGraceKey(account);
   if(!GlobalVariableCheck(key))
      return false;

   datetime cached_at = (datetime)GlobalVariableGet(key);
   if(cached_at <= 0)
     {
      GlobalVariableDel(key);
      return false;
     }

   if((TimeCurrent() - cached_at) > LICENSE_RELOAD_GRACE_SECONDS)
     {
      GlobalVariableDel(key);
      return false;
     }

   G_LicenseValid = true;
   TouchLicenseCache(account);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiLock(), " Reusing verified license during chart reload.");
   return true;
  }

void TouchLicenseCache(const long account)
  {
   if(account <= 0)
      return;

   GlobalVariableSet(GetLicenseCacheKey(account), (double)TimeCurrent());
  }

void TouchLicenseReloadGrace(const long account, const int reason)
  {
   if(account <= 0 || !G_LicenseValid || !IsHotReloadDeinitReason(reason))
      return;

   GlobalVariableSet(GetLicenseReloadGraceKey(account), (double)TimeCurrent());
   TouchLicenseCache(account);
  }

void ClearLicenseCache(const long account)
  {
   if(account <= 0)
      return;

   string key = GetLicenseCacheKey(account);
   if(GlobalVariableCheck(key))
      GlobalVariableDel(key);
  }

bool VerifyLicense()
  {
   G_LicenseExpiredExplicit = false;

   if(IsParallelWorkerMode())
     {
      G_LicenseValid = true;
      return true;
     }

   // --- STRATEGY TESTER BYPASS ---
   if(MQLInfoInteger(MQL_TESTER))
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print(EmojiTest(), " Strategy Tester mode detected. Bypassing license verification.");
      G_LicenseValid = true;
      return true;
     }

   // --- CACHE BUSTER FIX ---
   // We append "?cb=" and the current tick count to the URL.
   // This forces MT5 to fetch a fresh Google Redirect token every hour!
   string url = GetAuthURL() + "?cb=" + IntegerToString(GetTickCount());
   
   string headers;
   char post[], result[];

   // Account number is the sole license identity. Read it on every check so
   // changing the logged-in trading account cannot reuse another account's
   // cached identity or grace period.
   long licenseAccount = AccountInfoInteger(ACCOUNT_LOGIN);

   if(UseRecentLicenseCache(licenseAccount))
      return true;

   if(UseLicenseReloadGrace(licenseAccount))
      return true;
     
   if(licenseAccount == 0)
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Terminal disconnected from the broker. Delaying the background license check.");
      return true; 
     }
   // -----------------------------
   
   // Prepare POST payload
   string post_data = "key=" + InpLicenseKey + "&account=" + IntegerToString(licenseAccount);
   StringToCharArray(post_data, post);
   
   // Timeout set to 8000ms. 
   ResetLastError();
   int res = WebRequest("POST", url, "", 8000, post, result, headers);
   int webErr = GetLastError();

   if(res == 200)
     {
      string responseStr = CharArrayToString(result);

      // Use our new lightweight parser!
      string status  = ExtractJSONValue(responseStr, "status");
      string message = ExtractJSONValue(responseStr, "message");
      string expires = ExtractJSONValue(responseStr, "expires");
      
      if(status == "valid")
        {
         G_LicenseValid = true;
         G_LicenseExpiredExplicit = false;
         TouchLicenseCache(licenseAccount);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiLock(), " MultiBotPro license verified. Expires: ", expires);
         return true;
        }
      else if(status == "expired")
        {
         G_LicenseValid = false;
         G_LicenseExpiredExplicit = true;
         ClearLicenseCache(licenseAccount);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Subscription expired: ", message);
         return false;
        }
      else
        {
         G_LicenseValid = false;
         G_LicenseExpiredExplicit = true;
         ClearLicenseCache(licenseAccount);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " License error: ", message);
         return false;
        }
     }
   else
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(EmojiWarning(), " License server request failed. HTTP code: ", res, " | Error: ", webErr);

      if(UseLicenseReloadGrace(licenseAccount))
         return true;

      // Mid-session network tolerance: If already running and verified in this session,
      // a temporary connection/timeout glitch (e.g. error 5203) must not kill the bot or close positions.
      if(G_LicenseValid)
        {
         G_LicenseExpiredExplicit = false;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print(EmojiWarning(), " Operating under mid-session network grace period. Retaining active license.");
         return true;
        }

      G_LicenseValid = false;
      G_LicenseExpiredExplicit = false;
      return false;
     }
  }
  
//+------------------------------------------------------------------+
//| Extract a specific value from a flat JSON string                 |
//+------------------------------------------------------------------+
string ExtractJSONValue(string json, string key)
  {
   // Look for the key wrapped in quotes, followed by a colon
   string search_key = "\"" + key + "\":";
   int key_pos = StringFind(json, search_key);
   
   // If the key doesn't exist in the server response, return nothing
   if(key_pos < 0) return ""; 
   
   // Find where the actual value starts
   int val_start = key_pos + StringLen(search_key);
   
   // Skip any formatting spaces between the colon and the value
   while(val_start < StringLen(json) && StringSubstr(json, val_start, 1) == " ")
      val_start++;
      
   string result = "";
   
   // Check if the server sent a string (wrapped in quotes)
   if(StringSubstr(json, val_start, 1) == "\"")
     {
      val_start++; // Skip the opening quote
      int val_end = StringFind(json, "\"", val_start); // Find the closing quote
      if(val_end > val_start)
         result = StringSubstr(json, val_start, val_end - val_start);
     }
   else
     {
      // It's a number or boolean, read until the next comma or closing brace
      int end_comma = StringFind(json, ",", val_start);
      int end_brace = StringFind(json, "}", val_start);
      
      int val_end = end_comma;
      if(val_end < 0 || (end_brace > 0 && end_brace < val_end))
         val_end = end_brace;
         
      if(val_end > val_start)
         result = StringSubstr(json, val_start, val_end - val_start);
     }
     
   // Clean up any stray spaces
   StringTrimLeft(result);
   StringTrimRight(result);
   
   return result;
  }

bool WriteSignal(HedgeSignal &sig)
{
   string channels[];
   int chCount = MBP_ParseMasterBridgeChannels(channels);
   bool anyOk = false;
   bool sqliteEnabled = (IsBridgeRuntimeEnabled() && InpV3_EnableSQLiteBridge);

   for(int c = 0; c < chCount; c++)
   {
      string ch = channels[c];
      bool ok = false;
      if(sqliteEnabled)
      {
         if(V3_InsertSignalRow(InpV3_SQLitePath, ch, sig))
            ok = true;
         else if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print(EmojiWarning(), " SQLite write failed [", ch, "]. Falling back to the binary file bridge.");
      }

      if(!ok)
      {
         string sf = GetSignalFile(ch);
         int h = FileOpenRobust(sf, FILE_READ|FILE_WRITE|FILE_BIN|FILE_COMMON);
         if(h != INVALID_HANDLE)
         {
            FileSeek(h, 0, SEEK_END);
            FileWriteStruct(h, sig);
            FileClose(h);
            ok = true;
         }
         else if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print(EmojiWarning(), " Bridge signal write failed [", ch, "]: could not open fallback signal file.");
      }

      if(ok)
         anyOk = true;
   }
   return anyOk;
}

bool ValidateBridgeSignalForWrite(const HedgeSignal &sig, string &reason)
{
   reason = "";

   string symbol = CharArrayToString(sig.symbol);
   if(sig.ticket == 0)
   {
      reason = "missing_ticket";
      return false;
   }

   if(symbol == "")
   {
      reason = "missing_symbol";
      return false;
   }

   if(sig.action == 1)
   {
      if(sig.type != 0 && sig.type != 1)
      {
         reason = "invalid_side";
         return false;
      }
      if(sig.lots <= 0.0)
      {
         reason = "invalid_lots";
         return false;
      }
      if(sig.sl_dist_points <= 0.0)
      {
         reason = "invalid_sl_distance";
         return false;
      }
      if(sig.risk_money <= 0.0)
      {
         reason = "invalid_risk";
         return false;
      }
      return true;
   }

   if(sig.action == 2)
      return true;

   if(sig.action == 3)
      return true;

   reason = "unsupported_action";
   return false;
}

void FlushBridgeSignalQueue(const int maxSignals = 16)
{
   int qSize = ArraySize(G_SignalQueue);
   if(qSize <= 0 || maxSignals <= 0)
      return;

   if(!IsBridgeRuntimeEnabled())
   {
      ArrayResize(G_SignalQueue, 0);
      return;
   }

   int processedCount = 0;
   int writeLimit = MathMin(qSize, maxSignals);
   for(int i = 0; i < writeLimit; i++)
   {
      HedgeSignal sig = G_SignalQueue[i];
      string rejectReason = "";
      if(!ValidateBridgeSignalForWrite(sig, rejectReason))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Bridge signal discarded before write: ticket=%I64u action=%d symbol=%s reason=%s lots=%.2f sl_pts=%.2f risk=%.2f",
                     sig.ticket,
                     sig.action,
                     CharArrayToString(sig.symbol),
                     rejectReason,
                     sig.lots,
                     sig.sl_dist_points,
                     sig.risk_money);
         processedCount++;
         continue;
      }

      if(!WriteSignal(sig))
         break;
      processedCount++;
   }

   if(processedCount > 0)
      TrimBridgeSignalQueue(processedCount);
}

bool Master_HasRecentBridgeSignal(const ulong masterTicket, const int action, const int ttlSec = 30)
{
   datetime now = TimeCurrent();
   int writeIdx = 0;
   bool found = false;

   for(int i = 0; i < ArraySize(G_BridgeSignalStamps); i++)
   {
      if((now - G_BridgeSignalStamps[i].seenAt) > ttlSec)
         continue;

      if(writeIdx != i)
         G_BridgeSignalStamps[writeIdx] = G_BridgeSignalStamps[i];

      if(G_BridgeSignalStamps[writeIdx].masterTicket == masterTicket &&
         G_BridgeSignalStamps[writeIdx].action == action)
      {
         found = true;
      }

      writeIdx++;
   }

   if(writeIdx != ArraySize(G_BridgeSignalStamps))
      ArrayResize(G_BridgeSignalStamps, writeIdx);

   return found;
}

void Master_RememberBridgeSignal(const ulong masterTicket, const int action)
{
   int idx = ArraySize(G_BridgeSignalStamps);
   ArrayResize(G_BridgeSignalStamps, idx + 1);
   G_BridgeSignalStamps[idx].masterTicket = masterTicket;
   G_BridgeSignalStamps[idx].action = action;
   G_BridgeSignalStamps[idx].seenAt = TimeCurrent();
}

void TrimBridgeSignalQueue(int processedCount)
{
   int qSize = ArraySize(G_SignalQueue);
   if(processedCount <= 0 || qSize <= 0)
      return;

   if(processedCount >= qSize)
   {
      ArrayResize(G_SignalQueue, 0);
      return;
   }

   for(int i = processedCount; i < qSize; i++)
      G_SignalQueue[i - processedCount] = G_SignalQueue[i];

   ArrayResize(G_SignalQueue, qSize - processedCount);
}

void ProcessBridgeFeedbackRecord(HedgeFeedback &fb, const string feedbackNote)
{
   if(fb.action == 1)
   {
      if(SmartHedge_IsProtectedTicket(fb.master_ticket))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiShield(), " Smart hedge ignored slave kill for protected master ticket #", fb.master_ticket,
               (StringLen(feedbackNote) > 0 ? " | Note: " + feedbackNote : ""));
         return;
      }

      if(PositionSelectByTicket(fb.master_ticket))
      {
         Trade.PositionClose(fb.master_ticket);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiShield(), " Slave commanded kill. Closed master ticket #", fb.master_ticket);
      }
      int cooldownMinutes = (InpV3_PauseCooldownMinutes > 0) ? InpV3_PauseCooldownMinutes : ((AccountLimitCooldownMinutes > 0) ? AccountLimitCooldownMinutes : 2);
      double resumeAt = (double)(TimeCurrent() + (cooldownMinutes * 60));
      string primaryCh = MBP_GetPrimaryBridgeChannel();
      GlobalVariableSet(primaryCh + "_COOLDOWN_TIMER", resumeAt);
      GlobalVariableSet(primaryCh + "_PAUSE_FLAG", 1.0);
   }
   else if(fb.action == 2)
   {
      if(StringLen(feedbackNote) > 0)
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiShield(), " Slave close acknowledged: master ticket #", fb.master_ticket, " | Note: ", feedbackNote);
      else
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiShield(), " Slave close acknowledged: master ticket #", fb.master_ticket);
   }
}

void ProcessBridgeFeedbackFileBatch(const string feedbackFile, const int maxItems)
{
   int hf = FileOpenRobust(feedbackFile, FILE_READ|FILE_BIN|FILE_COMMON);
   if(hf == INVALID_HANDLE)
      return;

   HedgeFeedback pending[];
   while(!FileIsEnding(hf))
   {
      HedgeFeedback fb;
      if(FileReadStruct(hf, fb) <= 0)
         break;

      int idx = ArraySize(pending);
      ArrayResize(pending, idx + 1, 32);
      pending[idx] = fb;
   }
   FileClose(hf);

   int total = ArraySize(pending);
   if(total <= 0)
   {
      FileDelete(feedbackFile, FILE_COMMON);
      return;
   }

   int processCount = MathMin(total, maxItems);
   for(int i = 0; i < processCount; i++)
      ProcessBridgeFeedbackRecord(pending[i], "");

   if(processCount >= total)
   {
      FileDelete(feedbackFile, FILE_COMMON);
      return;
   }

   int hw = FileOpenRobust(feedbackFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(hw == INVALID_HANDLE)
      return;

   for(int i = processCount; i < total; i++)
      FileWriteStruct(hw, pending[i]);

   FileClose(hw);
}

void MasterProcessBridgeFeedback()
{
   if(!IsBridgeRuntimeEnabled() || IsParallelWorkerMode())
      return;

   if(IsDragging || G_DashboardDragArmed || (GetTickCount() < G_MasterUiPriorityUntilMs))
      return;

   static ulong lastFeedbackPollMs = 0;
   const ulong nowMs = GetTickCount64();
   if(lastFeedbackPollMs > 0 && nowMs >= lastFeedbackPollMs && (nowMs - lastFeedbackPollMs) < 1500)
      return;
   lastFeedbackPollMs = nowMs;

   string channels[];
   int chCount = MBP_ParseMasterBridgeChannels(channels);
   bool sqliteEnabled = V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath);
   for(int c = 0; c < chCount; c++)
   {
      string ch = channels[c];
      if(sqliteEnabled)
      {
         long rowId = -1;
         HedgeFeedback fb;
         string note = "";
         while(V3_SelectPendingFeedbackRow(InpV3_SQLitePath, ch, rowId, fb, note))
         {
            ProcessBridgeFeedbackRecord(fb, note);
            V3_MarkFeedbackConsumed(InpV3_SQLitePath, rowId, ch);
         }
      }

      string feedbackFile = GetFeedbackFile(ch);
      if(FileIsExist(feedbackFile, FILE_COMMON))
      {
         ProcessBridgeFeedbackFileBatch(feedbackFile, 4);
      }
   }
}

void MasterPublishBridgeState(const bool forcePublish = false)
{
   if(!IsBridgeRuntimeEnabled() || IsParallelWorkerMode())
      return;

   if(!forcePublish && (IsDragging || G_DashboardDragArmed))
      return;

   double currentEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(AccountInfoInteger(ACCOUNT_LOGIN) <= 0 || currentEquity <= 0.0)
      return;

   if(G_MasterDeferredBaselineReset)
   {
      G_MasterDeferredBaselineReset = false;
      double currentBal = AccountInfoDouble(ACCOUNT_BALANCE);
      double deferredHwm = Master_GetTrailBasisValue(currentEquity, currentBal);
      int nyDay = Master_GetNySessionDayOfYear();
      MasterStartEquity = currentEquity;
      m_day_start_equity = currentEquity;
      m_current_day_of_year = nyDay;
      g_HighWaterMark = deferredHwm;
      EffectiveMasterRisk = Master_ComputeEffectiveRiskForStartEquity(currentEquity);
      g_TrailingStopLevel = g_HighWaterMark - EffectiveMasterRisk;
      CurrentResetID = (long)MathMax((double)(CurrentResetID + 1), (double)TimeGMT() + 1.0);
      InitReferenceEquity(true);
      string dChannels[];
      int dChCount = MBP_ParseMasterBridgeChannels(dChannels);
      for(int dc = 0; dc < dChCount; dc++)
      {
         int dSlot = Master_EnsureChannelBaselineSlot(dChannels[dc]);
         if(dSlot >= 0)
         {
            G_MasterChannelBaselines[dSlot].start_equity = currentEquity;
            G_MasterChannelBaselines[dSlot].start_balance = (currentBal > 0.0 ? currentBal : currentEquity);
            G_MasterChannelBaselines[dSlot].day_start_equity = currentEquity;
            G_MasterChannelBaselines[dSlot].day_of_year = nyDay;
            G_MasterChannelBaselines[dSlot].high_water_mark = deferredHwm;
            G_MasterChannelBaselines[dSlot].reset_id = (long)MathMax((double)(G_MasterChannelBaselines[dSlot].reset_id + 1), (double)CurrentResetID);
            CurrentResetID = G_MasterChannelBaselines[dSlot].reset_id;
            Master_SaveChannelBaseline(dChannels[dc], G_MasterChannelBaselines[dSlot]);
         }
         if(GlobalVariableCheck(dChannels[dc] + "_STOP_FLAG"))
            GlobalVariableDel(dChannels[dc] + "_STOP_FLAG");
         if(GlobalVariableCheck(dChannels[dc] + "_COOLDOWN_TIMER"))
            GlobalVariableDel(dChannels[dc] + "_COOLDOWN_TIMER");
         if(GlobalVariableCheck(dChannels[dc] + "_PAUSE_FLAG"))
            GlobalVariableDel(dChannels[dc] + "_PAUSE_FLAG");
         GlobalVariablesDeleteAll(dChannels[dc] + "_SYM_CD_");
      }
      Master_SavePersistedStopState();
      Master_SyncStopFlagGVs();
      G_SystemState.SetDailyStopHit(false);
      G_SystemState.SetTotalStopHit(false);
      G_SystemState.SetHighWaterMark(g_HighWaterMark);
      G_SystemState.SetTrailingStopLevel(g_TrailingStopLevel);
      G_SystemState.SetEffectiveMasterRisk(EffectiveMasterRisk);
      G_ForceDashboardRefresh = true;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(EmojiReset(), " Deferred Master reset baseline committed on equity sync: equity=",
               DoubleToString(currentEquity, 2), " reset_id=", CurrentResetID);
   }

   static bool s_bridgeStateInit = false;
   static bool s_lastPaused = false;
   static bool s_lastDailyStop = false;
   static bool s_lastTotalStop = false;
   static long s_lastResetId = -1;
   static double s_lastPublishedEquity = -1.0;
   static ulong s_lastSlaveReadMs = 0;
   static double s_cachedSlavePnL = 0.0;
   const bool criticalChanged = (!s_bridgeStateInit ||
                                 s_lastPaused != IsPaused ||
                                 s_lastDailyStop != m_daily_stop_hit ||
                                 s_lastTotalStop != m_total_stop_hit ||
                                 s_lastResetId != CurrentResetID);

   uint keepaliveMs = MBP_Speed_BridgeKeepaliveMs();
   static ulong lastStatePublishMs = 0;
   ulong nowMs = GetTickCount64();
   bool equityChanged = (!s_bridgeStateInit || MathAbs(currentEquity - s_lastPublishedEquity) >= 0.05);
   if(!forcePublish && !criticalChanged && !equityChanged &&
      lastStatePublishMs > 0 && nowMs >= lastStatePublishMs && (nowMs - lastStatePublishMs) < keepaliveMs)
      return;
   lastStatePublishMs = nowMs;
   s_bridgeStateInit = true;
   s_lastPaused = IsPaused;
   s_lastDailyStop = m_daily_stop_hit;
   s_lastTotalStop = m_total_stop_hit;
   s_lastResetId = CurrentResetID;
   s_lastPublishedEquity = currentEquity;

   SmartHedge_ReconcileProtectedTrades();
   bool sqliteEnabled = (InpV3_EnableSQLiteBridge && V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath));
   string channels[];
   int chCount = MBP_ParseMasterBridgeChannels(channels);
   ulong hbNow = (ulong)TimeGMT();
   bool refreshSlaveFile = (forcePublish || s_lastSlaveReadMs == 0 || nowMs < s_lastSlaveReadMs ||
                            (nowMs - s_lastSlaveReadMs) >= MBP_Speed_SlaveFileReadMs());
   if(refreshSlaveFile)
      s_lastSlaveReadMs = nowMs;

   for(int c = 0; c < chCount; c++)
   {
      string ch = channels[c];
      int slot = Master_EnsureChannelBaselineSlot(ch);
      if(slot < 0)
         continue;

      double chStartEq = G_MasterChannelBaselines[slot].start_equity;
      double chDayEq = G_MasterChannelBaselines[slot].day_start_equity;
      double totalPnL = currentEquity - chStartEq;
      double dailyPnL = currentEquity - chDayEq;
      SmartHedge_ApplyPnLAdjustments(totalPnL, dailyPnL);

      double slavePnL = s_cachedSlavePnL;
      if(refreshSlaveFile)
      {
         string slaveFile = GetSlaveFile(ch);
         if(FileIsExist(slaveFile, FILE_COMMON))
         {
            int hs = FileOpen(slaveFile, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
            if(hs != INVALID_HANDLE)
            {
               HedgeState slaveSt;
               ZeroMemory(slaveSt);
               if(FileSize(hs) >= (ulong)sizeof(HedgeState) && FileReadStruct(hs, slaveSt) > 0)
               {
                  slavePnL = slaveSt.slave_pnl;
                  if(c == 0)
                     s_cachedSlavePnL = slavePnL;
               }
               FileClose(hs);
            }
         }
      }

      HedgeState state;
      ZeroMemory(state);
      double currentBalance = AccountInfoDouble(ACCOUNT_BALANCE);
      double chStartBal = (G_MasterChannelBaselines[slot].start_balance > 0.0)
                          ? G_MasterChannelBaselines[slot].start_balance
                          : chStartEq;
      double balPnL = (currentBalance > 0.0) ? (currentBalance - chStartBal) : totalPnL;
      state.master_current_equity = currentEquity;
      state.master_start_equity   = chStartEq;
      state.master_pnl            = totalPnL;
      state.master_balance_pnl    = balPnL;
      state.master_daily_pnl      = dailyPnL;
      double effRisk = Master_ComputeEffectiveRiskForStartEquity(chStartEq);
      double chHwm = (G_MasterChannelBaselines[slot].high_water_mark > 0.0)
                     ? G_MasterChannelBaselines[slot].high_water_mark
                     : MathMax(chStartEq, currentEquity);
      state.master_target_risk    = effRisk;
      state.master_target_profit  = InpMasterTargetProfit;
      state.master_daily_limit    = InpMasterDailyLoss;
      state.master_daily_target   = InpMasterDailyProfit;
      state.slave_target_gain     = InpSlaveGain;
      state.slave_pnl             = slavePnL;
      state.is_daily_stopped      = m_daily_stop_hit;
      state.is_total_stopped      = m_total_stop_hit;
      state.is_paused             = IsPaused;
      state.reset_id              = (ulong)G_MasterChannelBaselines[slot].reset_id;
      state.last_heartbeat        = hbNow;
      state.master_risk_mode      = (InpMasterRiskMode == RISK_TRAILING ? 1 : 0);
      state.master_stop_floor_eq  = (InpMasterRiskMode == RISK_TRAILING)
                                    ? (chHwm - effRisk)
                                    : (chStartEq - effRisk);

      if(sqliteEnabled)
         V3_WriteMasterStateRow(InpV3_SQLitePath, ch, state);
      MBP_WriteMasterStateFileAtomic(ch, state);
   }
}

 //+------------------------------------------------------------------+
//| Initiates the Async Handshake and Locks the State Machine        |
//+------------------------------------------------------------------+
bool SendAsyncBridgeProposal(int symbolIndex, int type, double lots, string sym, double riskMoney)
{
   if(IsMasterRiskStopActive())
      return false;

   // 1. Prevent overlapping requests (Double-check)
   if(G_BridgePending.active || G_BridgePending.approved) 
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiShield(), " Async handshake blocked: another request is already active.");
       return false;
   }

   // 2. Generate a unique request ID (using TickCount64 for uniqueness)
   ulong mockTicket = GetTickCount64(); 

   // 3. Create the payload (Must match BridgeProposal struct)
   BridgeProposal prop;
   ZeroMemory(prop);
   prop.ticket     = mockTicket;
   prop.lots       = lots;
   prop.type       = type;
   prop.action     = 10; // 10 = Proposal Request
   prop.time_msc   = (long)TimeCurrent();
   prop.risk_money = riskMoney;
   prop.master_dollar_per_unit = MBP_ComputeDollarPerPriceUnit(sym);
   StringToCharArray(sym, prop.symbol);

   // 4. Define file names
   string primaryCh = MBP_GetPrimaryBridgeChannel();
   string propFile = GetProposalFile(primaryCh);
   string repFile  = GetReplyFile(primaryCh);

   // 5. Write to common file securely
   int h = FileOpenRobust(propFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(h != INVALID_HANDLE) 
   {
      FileWriteStruct(h, prop);
      FileClose(h);
      
      // 6. Lock the Async State Machine
      G_BridgePending.active       = true;
      G_BridgePending.approved     = false;
      G_BridgePending.orderType = (ENUM_ORDER_TYPE)type;
      G_BridgePending.requestId = (long)mockTicket;
      G_BridgePending.symbolIndex  = symbolIndex;
      G_BridgePending.totalLot     = lots;
      G_BridgePending.proposalFile = propFile;
      G_BridgePending.replyFile    = repFile;
      
      // Calculate expiration time (fallback to 3 seconds if input is missing/0)
      int timeoutSecs = (InpV3_HandshakeTimeoutMs > 0) ? (InpV3_HandshakeTimeoutMs / 1000) : 3;
      G_BridgePending.expiresAt    = TimeCurrent() + timeoutSecs; 
      
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiShield(), " Async handshake sent for ", sym, ". State machine locked.");
      return true;
   }
   if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Async handshake file write failed.");
   return false;
}

//+------------------------------------------------------------------+
//| SECURITY: Check if Master trades have a running Slave counterpart|
//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
//| Unified Runtime Router                                           |
//+------------------------------------------------------------------+
bool IsSlaveModeSelected()
{
   return (BotSystemMode == BOT_MODE_SLAVE);
}

uint MBP_InstancePathHash(const string value)
{
   uint hash = 2166136261;
   for(int i=0; i<StringLen(value); i++)
      hash = (hash ^ (uint)StringGetCharacter(value, i)) * 16777619;
   return hash;
}

string MBP_InstanceLeaseFile()
{
   string terminalPath = TerminalInfoString(TERMINAL_DATA_PATH);
   return StringFormat("MBP_Instance_%I64d_%u_%I64d.lease",
                       AccountInfoInteger(ACCOUNT_LOGIN), MBP_InstancePathHash(terminalPath), ChartID());
}

void MBP_WriteInstanceLease()
{
   string lease = MBP_InstanceLeaseFile();
   int handle = FileOpen(lease, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(handle == INVALID_HANDLE) return;
   FileWriteLong(handle, (long)TimeLocal());
   FileClose(handle);
}

bool MBP_HasOtherLiveInstanceLease()
{
   string found;
   long search = FileFindFirst("MBP_Instance_*.lease", found, FILE_COMMON);
   if(search == INVALID_HANDLE) return false;
   string ownLease = MBP_InstanceLeaseFile();
   bool anotherLive = false;
   do
   {
      if(found != ownLease)
      {
         int handle = FileOpen(found, FILE_READ|FILE_BIN|FILE_COMMON);
         long heartbeat = 0;
         if(handle != INVALID_HANDLE)
         {
            heartbeat = FileReadLong(handle);
            FileClose(handle);
         }
         if(handle == INVALID_HANDLE || (heartbeat > 0 &&
            (TimeLocal() < heartbeat || TimeLocal()-heartbeat <= 60)))
            anotherLive = true;
         else if(heartbeat <= 0 || TimeLocal()-heartbeat > 60)
            FileDelete(found, FILE_COMMON);
      }
   }
   while(!anotherLive && FileFindNext(search, found));
   FileFindClose(search);
   return anotherLive;
}

void MBP_ReleaseRuntimeLeaseAndStopIfLast(const bool coordinatorDeinit)
{
   string ownLease = MBP_InstanceLeaseFile();
   if(FileIsExist(ownLease, FILE_COMMON)) FileDelete(ownLease, FILE_COMMON);
   if(IsSlaveModeSelected())
      return;
   if(!coordinatorDeinit && MBP_HasOtherLiveInstanceLease())
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("Runtime shutdown deferred: another MultiBotPro instance is still active.");
      return;
   }
#ifdef MBP_COMPILE_ACCEL_DLL
   int stopped = MBP_StopWorkersW(MBP_GetShadowMasterExecutablePath(), "ShadowMaster");
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("ShadowMaster shutdown complete: matching processes stopped=%d coordinator_deinit=%s",
                  stopped, coordinatorDeinit ? "true" : "false");
#endif
}

int OnInit()
{
   G_IS_DEINIT = false;
   G_InitInProgress = false;
   G_InTimerCycle = false;
   G_CoordinatorReloading = false;
   G_CoordWorkersClosedThisDeinit = false;
   ChartMode = MBP_DataModeToChartMode(MBP_EffectiveDataMode());
   G_RuntimeRole = ResolveRuntimeRoleForCurrentChart();
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("Terminal isolation scope: instance=%s coordinator=%s sqlite=%s shadow_config=%s",
                  MBP_TerminalInstanceToken(),
                  MBP_GetActiveCoordinatorKey(),
                  V3_GetDbFileName(InpV3_SQLitePath),
                  ShadowMaster_GetRuntimeConfigPath());
   ResetSystemSnapshot();

   // Initialize System State with current account equity
   G_SystemState.SetDayStartEquity(AccountInfoDouble(ACCOUNT_EQUITY));
   G_SystemState.SetHighWaterMark(AccountInfoDouble(ACCOUNT_EQUITY));
   G_SystemState.SetMasterStartEquity(AccountInfoDouble(ACCOUNT_EQUITY));
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   G_SystemState.SetCurrentDayOfYear(dt.day_of_year);
   MBP_Gov_Init();

   if(IsSlaveModeSelected())
   {
      SlaveConfig slaveCfg;
      BuildSlaveConfigSnapshot(slaveCfg);
      G_ActiveComputeBackend = COMPUTE_BACKEND_PYTHON;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " MultiBotPro booting in ", AppModeToText(BotSystemMode),
            " mode | Channel=", slaveCfg.channel);
      int slaveResult = Slave_OnInit();
      if(slaveResult == INIT_SUCCEEDED)
      {
         MBP_WriteInstanceLease();
         G_PositionTool.OnInit(MBP_GetPositionToolMagic(), (int)MathMax(1, Slippage * 10));
      }
      return slaveResult;
   }

   MasterConfig masterCfg;
   BuildMasterConfigSnapshot(masterCfg);
   G_ActiveComputeBackend = masterCfg.preferred_backend;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " MultiBotPro booting in ", AppModeToText(BotSystemMode),
         " | Runtime=", RuntimeRoleToText(G_RuntimeRole),
         " mode | Data=", MBP_DataModeToText(MBP_EffectiveDataMode()),
         " | Backend=", ComputeBackendToText(masterCfg.preferred_backend));
   int masterResult = Master_OnInit();
   if(masterResult == INIT_SUCCEEDED)
   {
      MBP_WriteInstanceLease();
      G_PositionTool.OnInit(MBP_GetPositionToolMagic(), (int)MathMax(1, Slippage * 10));
      SyncPosToolDashboardButton();
   }
   return masterResult;
}

string AppModeToText(ENUM_BOT_MODE mode)
{
   if(mode == BOT_MODE_STANDALONE) return "STANDALONE";
   if(mode == BOT_MODE_MASTER) return "MASTER";
   if(mode == BOT_MODE_SLAVE) return "SLAVE";
   return "UNKNOWN";
}

string ComputeBackendToText(ENUM_COMPUTE_BACKEND backend)
{
   if(backend == COMPUTE_BACKEND_DLL) return MBP_IsAccelDllCompiled() ? "DLL" : "DLL_DISABLED";
   if(backend == COMPUTE_BACKEND_PYTHON) return "PYTHON";
   if(backend == COMPUTE_BACKEND_NATIVE) return "NATIVE";
   return "UNKNOWN";
}

void MBP_ImmediateDestroyAllPanelsAndVisuals()
{
   G_IS_DEINIT = true;
   EventKillTimer();
   G_PositionTool.OnDeinit();
   g_SlavePanel.Destroy();
   ObjectsDeleteAll(0, "HedgeSlave_");
   DestroyDashboard();
   DestroyManualPanel();
   DestroyIndicatorOverlay();
   ForceDeleteAllBotObjects();
   Comment("");
   ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
   ChartRedraw(0);
}

void OnDeinit(const int reason)
{
   bool coordinatorShutdown = IsParallelCoordinatorMode() &&
                              !MBP_ShouldMarkWorkerReloadingOnDeinit(reason);
   if(IsParallelCoordinatorMode())
      MBP_CoordinatorCloseAllWorkersFirst(reason);
   MBP_ImmediateDestroyAllPanelsAndVisuals();
   TouchLicenseReloadGrace((long)AccountInfoInteger(ACCOUNT_LOGIN), reason);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("[Runtime] Deinit requested: reason=%d role=%s coordinator_shutdown=%s chart=%I64d symbol=%s period=%s",
                  reason, RuntimeRoleToText(G_RuntimeRole), coordinatorShutdown ? "true" : "false",
                  ChartID(), _Symbol, EnumToString((ENUM_TIMEFRAMES)_Period));
   MBP_ReleaseRuntimeLeaseAndStopIfLast(coordinatorShutdown);

   if(IsSlaveModeSelected())
      Slave_OnDeinit(reason);
   else
      Master_OnDeinit(reason);

   // Keep the lease until shutdown has closed workers and cleared the public
   // heartbeat, then allow exactly one replacement coordinator to claim it.
   MBP_ReleaseCoordinatorLease();
   MBP_Gov_Shutdown();
}

void RecordEventDuration(const int kind,const ulong started)
{
   static ulong maxima[5];
   static ulong lastReport=0;
   ulong now=GetTickCount64();
   ulong duration=now-started;
   if(duration>maxima[kind]) maxima[kind]=duration;
   if(lastReport==0) lastReport=now;
   if(now-lastReport<60000) return;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
      PrintFormat("Peak handler ms: timer=%I64u tick=%I64u chart=%I64u overlay=%I64u ShadowMaster=%I64u",
                  maxima[0],maxima[1],maxima[2],maxima[3],maxima[4]);
   ArrayInitialize(maxima,0);
   lastReport=now;
}

void OnTimer()
{
   if(G_InitInProgress || G_IS_DEINIT || IsStopped())
      return;

   if(G_InTimerCycle)
      return;

   ulong started=GetTickCount64();
   G_InTimerCycle = true;
   MBP_Sched_BeginFrame(IsParallelWorkerMode());
   const bool uiUrgent = (IsDragging || G_DashboardDragArmed ||
                          MasterHasPendingTradeControlJob() || MasterHasQueuedUiCommands() ||
                          MBP_Gov_IsUiOrSafetyLeaseActive() ||
                          (!IsParallelWorkerMode() && GetTickCount() < G_MasterUiPriorityUntilMs));
   const bool crossUiBusy = MBP_IsTerminalUiPriorityActive();
   // Keep coordinator-owned Renko quotes ahead of ATR/cache, bridge and visual
   // maintenance. MT5 queues timer work per EA, so the live feed gets first use
   // of each timer slice after any previous callback completes.
   if(!uiUrgent && !IsSlaveModeSelected() && !IsParallelWorkerMode() &&
      MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
      MasterPumpSyntheticLiveFeeds();
   else if(!uiUrgent && !IsSlaveModeSelected() && IsParallelWorkerMode() &&
           MBP_IsSyntheticDataMode(MBP_EffectiveDataMode()))
      MasterPumpWorkerSyntheticFeeds();
   static ulong lastLeaseHeartbeatMs = 0;
   ulong leaseNowMs = GetTickCount64();
   if(!uiUrgent && !crossUiBusy && MBP_Sched_HasBudget(MBP_PRIO_P3_IPC_SYNC) &&
      (lastLeaseHeartbeatMs == 0 || leaseNowMs < lastLeaseHeartbeatMs || leaseNowMs-lastLeaseHeartbeatMs >= MBP_Speed_InstanceLeaseMs()))
   {
      MBP_WriteInstanceLease();
      lastLeaseHeartbeatMs = leaseNowMs;
   }
   if(IsSlaveModeSelected())
   {
      // Slave runtime is a bridge consumer only. Keep master/coordinator
      // market-data scans and app launch services out of this path.
      RefreshSystemSnapshot(false, true, false, false, "");
      Slave_OnTimer();
   }
   else
   {
      if(!uiUrgent && !crossUiBusy && MBP_Sched_HasBudget(MBP_PRIO_P3_IPC_SYNC))
      {
         static ulong s_lastStableAtrAllMs = 0;
         static ulong s_lastDailyAtrAllMs = 0;
         static ulong s_lastAiPollMs = 0;
         ulong svcNowMs = GetTickCount64();
         if(!IsParallelCoordinatorMode() &&
            (s_lastStableAtrAllMs == 0 || svcNowMs < s_lastStableAtrAllMs || (svcNowMs - s_lastStableAtrAllMs) >= MBP_Speed_StableAtrMs()))
         {
            s_lastStableAtrAllMs = svcNowMs;
            RefreshStableATRCacheAll();
         }
         if(!IsParallelCoordinatorMode())
         {
            bool anyDailyMissing = false;
            if(MaxGridDistanceDailyATR > 0.0)
            {
               for(int di = 0; di < ArraySize(SymbolData); di++)
               {
                  if(SymbolData[di].active && SymbolData[di].DailyATR_ClosedValue <= 0.0)
                  {
                     anyDailyMissing = true;
                     break;
                  }
               }
            }
            ulong dailyCadenceMs = anyDailyMissing ? (uint)2000 : MBP_Speed_DailyAtrMs();
            if(s_lastDailyAtrAllMs == 0 || svcNowMs < s_lastDailyAtrAllMs || (svcNowMs - s_lastDailyAtrAllMs) >= dailyCadenceMs)
            {
               s_lastDailyAtrAllMs = svcNowMs;
               RefreshDailyATRCacheAll();
            }
         }
         if(!IsParallelWorkerMode() &&
            (s_lastAiPollMs == 0 || svcNowMs < s_lastAiPollMs || (svcNowMs - s_lastAiPollMs) >= MBP_Speed_AiPollMs()))
         {
            s_lastAiPollMs = svcNowMs;
            G_AIBridge.PollLaunch();
         }
      }
      Master_OnTimer();
   }

   MBP_Sched_EndFrame(true);
   if(G_PositionTool.IsVisible() || G_PositionTool.HasVirtualRecords())
      G_PositionTool.OnTick();
   G_InTimerCycle = false;
   RecordEventDuration(0,started);
}

void OnTick()
{
   if(G_InitInProgress || G_IS_DEINIT || IsStopped())
      return;

   ulong started=GetTickCount64();
   G_LastRealTickMs = started;
   MBP_Sched_BeginFrame(IsParallelWorkerMode());
   G_PositionTool.OnTick();
   if(IsSlaveModeSelected())
      Slave_OnTick();
   else
   {
      if(IsParallelCoordinatorMode())
      {
         MBP_Sched_EndFrame(false);
         return;
      }

      Master_OnTick();
   }
   MBP_Sched_EndFrame(false);
   RecordEventDuration(1,started);
}

void OnTradeTransaction(const MqlTradeTransaction& trans, const MqlTradeRequest& request, const MqlTradeResult& result)
{
   if(G_InitInProgress || G_IS_DEINIT || IsStopped())
      return;

   if(trans.type==TRADE_TRANSACTION_DEAL_ADD) G_GridGuideDirty=true;
   if(IsSlaveModeSelected())
      Slave_OnTradeTransaction(trans, request, result);
   else
      Master_OnTradeTransaction(trans, request, result);
}

void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(G_InitInProgress || G_IS_DEINIT || IsStopped())
      return;

   if(id == CHARTEVENT_OBJECT_CLICK || id == CHARTEVENT_OBJECT_DRAG ||
      (id == CHARTEVENT_MOUSE_MOVE && (IsDragging || G_DashboardDragArmed)))
      MBP_Gov_RaiseUiLease(350);

   if(G_PositionTool.OnChartEvent(id, lparam, dparam, sparam))
   {
      SyncPosToolDashboardButton();
      return;
   }

   if(!IsParallelCoordinatorMode() &&
      (id==CHARTEVENT_OBJECT_DELETE || id==CHARTEVENT_OBJECT_CHANGE || id==CHARTEVENT_OBJECT_DRAG))
      g_geometry[OverlayGeometrySlot(0,sparam)].checked=0;
   ulong started=GetTickCount64();
   if(IsSlaveModeSelected())
      Slave_OnChartEvent(id, lparam, dparam, sparam);
   else
      Master_OnChartEvent(id, lparam, dparam, sparam);
   RecordEventDuration(2,started);
}

// --- Telemetry Stubs (Ported/Restored) ---
void ResetSystemSnapshot() { /* Telemetry Init */ }
void RefreshSystemSnapshot(bool a, bool b, bool c, bool d, string e) { /* Telemetry Refresh */ }

void TouchMasterAnalysisEngineOnTimer()
{
   // Runtime/timer services are now pumped exclusively from Master_OnTimer()
   // to avoid bursty double-processing and UI starvation.
}

bool InitializeMasterAnalysisEngine()
{
   return (Master_OnInit_Runtime() == INIT_SUCCEEDED);
}

