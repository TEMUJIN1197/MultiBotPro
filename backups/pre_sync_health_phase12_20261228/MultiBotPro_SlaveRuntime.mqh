//+------------------------------------------------------------------+
//|                                     MultiBotPro_SlaveRuntime.mqh |
//|                                  Copyright 2025, MetaQuotes Ltd. |
//+------------------------------------------------------------------+
#ifndef __MULTIBOTPRO_SLAVE_RUNTIME_MQH__
#define __MULTIBOTPRO_SLAVE_RUNTIME_MQH__

#include "MultiBotPro_Defines.mqh"
#include "hedgeBridge.mqh"

// --- GLOBALS ---
bool     g_SlaveInitialized     = false;
bool     g_SlaveBaselineReady   = false;
bool     g_SlaveHasPersistedResetId = false;
long     g_SlaveLastProcessedTime = 0;
ulong    g_SlaveLocalResetID      = 0;
ulong    g_SlaveLastResetClickMs  = 0;
ulong    g_SlaveLastBalanceDeal   = 0;
double   g_SlaveStartEquity       = 0;
double   g_SlaveStartBalance      = 0;
double   g_SlaveMasterBaseEquity  = 0.0;
bool     g_MasterStopped          = false;
bool     g_SlaveTargetStopHit     = false;
string   g_SlaveStopReason        = "";
ulong    g_SlaveLastProcessedMasterTicket = 0;
bool     g_SlaveResetPendingAck   = false;
ulong    g_SlaveResetPendingAtMs  = 0;
bool     g_SlaveMasterStateFresh  = false;
ulong    g_SlaveMasterHeartbeatAgeSec = 0;
string   g_SlaveSignalFileName    = "";
string   g_SlaveStateFileName     = "";
string   g_SlaveFeedbackFileName  = "";
string   g_SlaveActiveFileName    = "";
CHedgePanel g_SlavePanel;

enum ENUM_MBP_SLAVE_MASTER_STATE_SOURCE
{
   MBP_SLAVE_MASTER_STATE_NONE = 0,
   MBP_SLAVE_MASTER_STATE_SQLITE,
   MBP_SLAVE_MASTER_STATE_FILE
};

HedgeState g_SlaveCachedMasterState;
bool g_SlaveHasCachedMasterState = false;
ENUM_MBP_SLAVE_MASTER_STATE_SOURCE g_SlavePreferredMasterStateSource = MBP_SLAVE_MASTER_STATE_SQLITE;

#define MBP_SLAVE_MAX_SQLITE_SIGNALS_PER_TIMER 4
#define MBP_SLAVE_MAX_FILE_SIGNALS_PER_TIMER   4
#define MBP_SLAVE_MAX_TRADE_LINKS              4096
#define MBP_SLAVE_MAX_ACTIVE_TICKETS           4096
#define MBP_SLAVE_MIN_TIMER_MS                 50
#define MBP_SLAVE_DEFAULT_TIMER_MS             250
#define MBP_SLAVE_PANEL_REFRESH_MS             250
#define MBP_FEEDBACK_ACTION_FAIL 1
#define MBP_FEEDBACK_ACTION_ACK  2
#define MBP_CLOSE_REASON_MASTER_CLOSE 1
#define MBP_CLOSE_REASON_OPEN_FAILURE 6

struct SlaveFeedbackState
{
   ulong masterTicket;
   int   lastAction;
};
SlaveFeedbackState g_SlaveFeedbackStates[];

struct SlaveConfig {
   string channel;
   int magic;
};

string Slave_SanitizeToken(string value)
{
   StringTrimLeft(value);
   StringTrimRight(value);
   string badChars[] = {"\\", "/", ":", "*", "?", "\"", "<", ">", "|", ",", ";", " ", "\t", "\r", "\n"};
   for(int i = 0; i < ArraySize(badChars); i++)
      StringReplace(value, badChars[i], "_");
   return value;
}

string Slave_GetChannelName()
{
   string ch = Slave_InpChannelName;
   StringTrimLeft(ch);
   StringTrimRight(ch);
   if(ch == "")
      return "HEDGE_A";
   return ch;
}

double Slave_GetEffectiveTargetGain(const HedgeState &state)
{
   return (Slave_InpTargetGain > 0.0) ? Slave_InpTargetGain : state.slave_target_gain;
}

ulong Slave_GetFailsafeTimeoutSec()
{
   return (Slave_FailsafeTimeoutSeconds > 0) ? (ulong)Slave_FailsafeTimeoutSeconds : (ulong)30;
}

uint Slave_ServerHash()
{
   string server = AccountInfoString(ACCOUNT_SERVER);
   if(server == "")
      server = TerminalInfoString(TERMINAL_COMPANY);
   uint hash = 2166136261;
   for(int i = 0; i < StringLen(server); i++)
      hash = (hash ^ (uint)StringGetCharacter(server, i)) * 16777619;
   return hash;
}

string Slave_AccountGVKey(const string channel, const string suffix)
{
   string ch = Slave_SanitizeToken(channel);
   if(StringLen(ch) > 16)
      ch = StringSubstr(ch, 0, 16);
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login > 0)
      return StringFormat("%s_%I64d_%s", ch, login, suffix);
   return ch + "_" + suffix;
}

string Slave_BaselineFile(const string channel)
{
   return StringFormat("MBP_SlaveBase_%I64d_%08X_%s.bin",
                       AccountInfoInteger(ACCOUNT_LOGIN),
                       Slave_ServerHash(),
                       Slave_SanitizeToken(channel));
}

void Slave_SaveBaseline()
{
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login <= 0 || g_SlaveStartEquity <= 0.0)
      return;

   string ch = Slave_GetChannelName();
   SMbpEquityBaseline b;
   ZeroMemory(b);
   b.version = 1;
   b.account_login = login;
   b.start_equity = g_SlaveStartEquity;
   b.start_balance = g_SlaveStartBalance;
   b.day_start_equity = g_SlaveStartEquity;
   b.reset_id = (long)g_SlaveLocalResetID;
   b.last_balance_deal = g_SlaveLastBalanceDeal;
   b.updated_gmt = TimeGMT();

   string finalFile = Slave_BaselineFile(ch);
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

   GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveStartEq"), g_SlaveStartEquity);
   GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveStartBal"), g_SlaveStartBalance);
   GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveResetID"), (double)g_SlaveLocalResetID);
   if(g_SlaveMasterBaseEquity > 0.0)
      GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveMasterBaseEq"), g_SlaveMasterBaseEquity);
}

bool Slave_LoadOrInitBaseline()
{
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   double currentEq = AccountInfoDouble(ACCOUNT_EQUITY);
   double currentBal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(login <= 0 || currentEq <= 0.0)
      return false;

   string ch = Slave_GetChannelName();
   bool loaded = false;
   bool dirty = false;
   datetime lastUpdated = 0;

   string baseFile = Slave_BaselineFile(ch);
   if(FileIsExist(baseFile, FILE_COMMON))
   {
      int h = FileOpenRobust(baseFile, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h != INVALID_HANDLE)
      {
         SMbpEquityBaseline disk;
         ZeroMemory(disk);
         if(FileSize(h) >= (ulong)sizeof(SMbpEquityBaseline) && FileReadStruct(h, disk) > 0)
         {
            if(disk.version == 1 && disk.account_login == login && disk.start_equity > 0.0 && disk.start_equity < 100000000.0)
            {
               g_SlaveStartEquity = disk.start_equity;
               g_SlaveStartBalance = (disk.start_balance > 0.0 ? disk.start_balance : currentBal);
               g_SlaveLocalResetID = (ulong)MathMax((long)0, disk.reset_id);
               g_SlaveLastBalanceDeal = disk.last_balance_deal;
               lastUpdated = disk.updated_gmt;
               g_SlaveHasPersistedResetId = true;
               loaded = true;
            }
         }
         FileClose(h);
      }
   }

   if(!loaded)
   {
      string gvEq = Slave_AccountGVKey(ch, "SlaveStartEq");
      string gvBal = Slave_AccountGVKey(ch, "SlaveStartBal");
      string gvRst = Slave_AccountGVKey(ch, "SlaveResetID");
      if(GlobalVariableCheck(gvEq))
      {
         double savedEq = GlobalVariableGet(gvEq);
         if(savedEq > 0.0 && savedEq < 100000000.0)
         {
            g_SlaveStartEquity = savedEq;
            g_SlaveStartBalance = (GlobalVariableCheck(gvBal) && GlobalVariableGet(gvBal) > 0.0) ? GlobalVariableGet(gvBal) : currentBal;
            if(GlobalVariableCheck(gvRst))
            {
               g_SlaveLocalResetID = (ulong)MathMax(0.0, GlobalVariableGet(gvRst));
               g_SlaveHasPersistedResetId = true;
            }
            loaded = true;
            dirty = true;
         }
      }
   }

   if(loaded)
   {
      string gvMasterEq = Slave_AccountGVKey(ch, "SlaveMasterBaseEq");
      if(GlobalVariableCheck(gvMasterEq))
      {
         double savedMasterEq = GlobalVariableGet(gvMasterEq);
         if(savedMasterEq > 0.0 && savedMasterEq < 100000000.0)
            g_SlaveMasterBaseEquity = savedMasterEq;
      }
   }

   if(!loaded)
   {
      g_SlaveStartEquity = currentEq;
      g_SlaveStartBalance = currentBal;
      g_SlaveMasterBaseEquity = 0.0;
      g_SlaveLocalResetID = 0;
      g_SlaveLastBalanceDeal = 0;
      g_SlaveHasPersistedResetId = false;
      if(HistorySelect(0, TimeCurrent() + 60))
      {
         int total = HistoryDealsTotal();
         for(int i = total - 1; i >= 0; i--)
         {
            ulong deal = HistoryDealGetTicket(i);
            if(deal == 0) continue;
            ENUM_DEAL_TYPE dt = (ENUM_DEAL_TYPE)HistoryDealGetInteger(deal, DEAL_TYPE);
            if(dt == DEAL_TYPE_BALANCE || dt == DEAL_TYPE_CREDIT || dt == DEAL_TYPE_CORRECTION)
            {
               g_SlaveLastBalanceDeal = deal;
               break;
            }
         }
      }
      dirty = true;
   }
   else if(lastUpdated > 0 && HistorySelect((datetime)MathMax((long)0, (long)lastUpdated - 60), TimeCurrent() + 60))
   {
      ulong maxDeal = g_SlaveLastBalanceDeal;
      int total = HistoryDealsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong deal = HistoryDealGetTicket(i);
         if(deal == 0 || deal <= g_SlaveLastBalanceDeal) continue;
         ENUM_DEAL_TYPE dt = (ENUM_DEAL_TYPE)HistoryDealGetInteger(deal, DEAL_TYPE);
         if(dt != DEAL_TYPE_BALANCE && dt != DEAL_TYPE_CREDIT && dt != DEAL_TYPE_CORRECTION) continue;
         double delta = HistoryDealGetDouble(deal, DEAL_PROFIT);
         if(MathAbs(delta) > 0.0)
         {
            g_SlaveStartEquity += delta;
            g_SlaveStartBalance += delta;
            dirty = true;
         }
         if(deal > maxDeal) maxDeal = deal;
      }
      if(maxDeal > g_SlaveLastBalanceDeal)
      {
         g_SlaveLastBalanceDeal = maxDeal;
         dirty = true;
      }
   }

   g_SlaveBaselineReady = true;
   if(dirty)
      Slave_SaveBaseline();
   return true;
}

void BuildSlaveConfigSnapshot(SlaveConfig &cfg) {
   cfg.channel = Slave_GetChannelName();
   cfg.magic = (int)Slave_InpSlaveMagic;
}

struct MasterConfig {
   ENUM_MBP_DATA_MODE analysis_mode;
   ENUM_COMPUTE_BACKEND preferred_backend;
};

void BuildMasterConfigSnapshot(MasterConfig &cfg) {
   cfg.analysis_mode = InpDataMode;
   cfg.preferred_backend = InpPrimaryComputeBackend;
   if(InpDataMode == MBP_DATA_LIVE)
      cfg.preferred_backend = COMPUTE_BACKEND_NATIVE;
   if(cfg.preferred_backend == COMPUTE_BACKEND_DLL && !MBP_IsAccelDllCompiled())
      cfg.preferred_backend = COMPUTE_BACKEND_NATIVE;
}

// --- MAPPING STRUCT (Shadow Link) ---
struct TradeLink {
   ulong slaveTicket;
   ulong masterTicket;
};
TradeLink TradeMap[];
string    MapFileName;

// Internal helpers ported from hedge_slave.mq5
void Slave_LoadMap();
void Slave_SaveMap();
void Slave_AddLink(ulong slaveT, ulong masterT);
void Slave_RemoveLink(ulong slaveT);
ulong Slave_GetLinkedMaster(ulong slaveT);
string Slave_GetMappedSymbol(string in);
string Slave_GetBaseSymbol(string analysisSymbol);
bool Slave_LoadLatestMasterState(HedgeState &state);
void Slave_ProcessSignal(HedgeSignal &sig);
void Slave_CheckProposals();
void Slave_SendFeedback(ulong ticket, int action, string note = "");
bool Slave_IsReasonableHeartbeat(const ulong heartbeat);
void Slave_WriteRuntimeState(HedgeState &state, const bool forceWrite = false);
void Slave_WriteActiveMasterTickets();
bool Slave_IsBridgeEnabled();
bool Slave_IsSQLiteRuntimeEnabled();
   double Slave_GetLivePnL();
   void   Slave_SyncMasterBaseEquity(const HedgeState &state, const bool forceReset);
   double Slave_GetLiveMasterEquityDelta(const HedgeState &state);
string BuildSlavePanelStatusText();
datetime Slave_GetNewYorkTime();
bool Slave_CanUseFileFallback(const bool sqliteEnabled);
double Slave_ClampDouble(const double value, const double minValue, const double maxValue);
int Slave_VolumeDigitsFromStep(double step);
double Slave_NormalizeVolumeDown(double volume, double minVolume, double step);
bool Slave_TryGetOrderType(const int masterType, ENUM_ORDER_TYPE &slaveType);
string Slave_SignalTypeToText(const int signalType);
string Slave_OrderTypeToText(const ENUM_ORDER_TYPE orderType);
string Slave_GetCloseReasonNote(const int reasonCode);
int Slave_FindFeedbackStateIndex(const ulong masterTicket);
bool Slave_HasFeedbackState(const ulong masterTicket);
void Slave_ClearFeedbackState(const ulong masterTicket);
void Slave_RememberFeedbackState(const ulong masterTicket, const int action);
ulong Slave_ExtractTicketFromComment(const string comment);
ulong Slave_ResolveMasterTicketForOpenPosition(const ulong positionTicket);
bool Slave_HasActiveLinkedSymbol(const string symbol);
int Slave_CountActiveLinkedSymbols();
bool Slave_IsSymbolCapacityAvailable(const string requestedSymbol, const HedgeState &state);
double Slave_EstimateSplitMargin(string symbol, ENUM_ORDER_TYPE orderType, double totalLots, double minVolume, double maxVolume, double step, double price);
double Slave_FitLotsToMargin(string symbol, ENUM_ORDER_TYPE orderType, double totalLots, double minVolume, double maxVolume, double step, double price);
double Slave_CalculateRobustLots(HedgeSignal &sig, string mySym, HedgeState &state, ENUM_ORDER_TYPE slaveType, string stageLabel);
bool Slave_OpenTrade(string sym, ENUM_ORDER_TYPE type, double lots, double sl_pts, double tp_pts, string comment, ulong masterTicket, ulong &slaveTicket);
bool Slave_OpenLinkedHedgeTrades(string sym, ENUM_ORDER_TYPE type, double totalLots, double sl_pts, double tp_pts, string comment, ulong masterTicket);
bool Slave_CloseTrackedPosition(ulong slaveTicket, ulong masterTicket, int feedbackAction, int reasonCode);
void Slave_CloseLinkedSlaveTradesByMaster(ulong masterTicket, int feedbackAction, int reasonCode);
void Slave_SaveTargetStopState();
void Slave_LoadTargetStopState();
void Slave_ClearStopFlagsForReset();
bool Slave_HasOpenSlavePositionsOrOrders();
void Slave_CloseAllPositionsForStop(const string reason);
bool Slave_EvaluateStopFlags(const HedgeState &state, const bool stateFresh, string &outReason, bool &outNewlyTriggeredTarget);
void Slave_ProcessSignalFileBatch(const string procFileName, const int maxSignals);

//+------------------------------------------------------------------+
//| Slave_OnInit                                                    |
//+------------------------------------------------------------------+
int Slave_OnInit()
{
   if(BotSystemMode != BOT_MODE_SLAVE)
      return INIT_SUCCEEDED;

   if(!VerifyLicense())
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("FATAL: MultiBotPro slave initialization aborted due to invalid license.");
      return INIT_FAILED;
   }

   if(Slave_IsBridgeEnabled() && !Slave_InpV3_EnableSQLiteBridge && !Slave_InpV3_EnableFileFallback)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Slave bridge is enabled, but both SQLite and file fallback are disabled.");
      return INIT_FAILED;
   }

   SlaveConfig cfg;
   BuildSlaveConfigSnapshot(cfg);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(">>> Initializing Slave Runtime (Mode: ", BotSystemMode, ", Channel: ", cfg.channel,
         "). Coordinator=OFF; signal search=OFF; trade execution follows Master IPC only.");
   
   g_SlaveStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   g_SlaveStartBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   g_SlaveBaselineReady = false;
   g_SlaveHasPersistedResetId = false;
   g_SlaveMasterStateFresh = false;
   g_SlaveMasterHeartbeatAgeSec = 0;
   g_SlaveHasCachedMasterState = false;
   g_SlaveSignalFileName = GetSignalFile(cfg.channel);
   g_SlaveStateFileName = GetSlaveFile(cfg.channel);
   g_SlaveFeedbackFileName = GetFeedbackFile(cfg.channel);
   g_SlaveActiveFileName = "HedgeSlaveActive_" + cfg.channel + ".bin";

   if(Slave_IsSQLiteRuntimeEnabled())
   {
      bool localSchemaReady = V3_EnsureRuntimeSchema(Slave_InpV3_SQLitePath);
      bool ipcSchemaReady = V3_EnsureBridgeSchema(Slave_InpV3_SQLitePath, cfg.channel);
      if(localSchemaReady && ipcSchemaReady)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Slave SQLite bridge ready: ",
               V3_GetBridgeDatabaseFileName(Slave_InpV3_SQLitePath, cfg.channel));
      }
      else
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Slave SQLite schema init failed. Using file fallback where available.");
   }

   Slave_LoadOrInitBaseline();
   Slave_LoadTargetStopState();

   Slave_LoadMap();

   if(!g_SlavePanel.CreatePanel("HedgeSlave", false))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("FATAL: failed to create slave panel.");
      return INIT_FAILED;
   }
   g_SlavePanel.Run();
   g_SlavePanel.SetStatusText(BuildSlavePanelStatusText());

   ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);
   int slaveTimerMs = MBP_Speed_SlaveTimerMs();
   if(slaveTimerMs < MBP_SLAVE_MIN_TIMER_MS)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print(EmojiWarning(), " Slave heartbeat clamped from ", slaveTimerMs,
            "ms to ", MBP_SLAVE_MIN_TIMER_MS, "ms to avoid UI/thread starvation.");
      slaveTimerMs = MBP_SLAVE_MIN_TIMER_MS;
   }
   EventSetMillisecondTimer(slaveTimerMs);

   g_SlaveInitialized = true;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("MultiBotPro Slave Initialized Successfully");
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Slave_OnDeinit                                                  |
//+------------------------------------------------------------------+
void Slave_OnDeinit(const int reason)
{
   Slave_SaveMap();
   g_SlaveInitialized = false;
   g_SlavePanel.Destroy();
   V3_CloseCachedDatabase();
   EventKillTimer();
}

//+------------------------------------------------------------------+
//| Slave_OnTimer                                                   |
//+------------------------------------------------------------------+
void Slave_OnTimer()
{
   if(!g_SlaveInitialized || BotSystemMode == BOT_MODE_MASTER)
      return;

   if(MQLInfoInteger(MQL_TESTER))
      g_SlavePanel.PollButtonStates();

   if(!g_SlaveBaselineReady)
      Slave_LoadOrInitBaseline();

   string ch = Slave_GetChannelName();
   if(Slave_IsBridgeEnabled())
      Slave_CheckProposals();

   bool forceStateWrite = false;
   if(g_SlavePanel.CheckResetRequest())
   {
      ulong nowMs = GetTickCount64();
      if(g_SlaveLastResetClickMs == 0 || nowMs < g_SlaveLastResetClickMs || nowMs-g_SlaveLastResetClickMs >= 1500)
      {
         g_SlaveLastResetClickMs = nowMs;
         string requestId = StringFormat("%I64d-%I64u-%I64d", (long)TimeGMT(), nowMs, ChartID());
         bool sent = false;
         if(Slave_IsSQLiteRuntimeEnabled())
            sent = V3_InsertCounterResetRequest(Slave_InpV3_SQLitePath, ch, requestId);

         // Common-files fallback is used only when the configured SQLite IPC
         // path is unavailable. The master consumes and deletes this request.
         if(!sent && Slave_InpV3_EnableFileFallback)
         {
            string resetFile = "HedgeCounterReset_" + ch + ".req";
            int file = FileOpen(resetFile, FILE_WRITE|FILE_TXT|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
            if(file != INVALID_HANDLE)
            {
               FileWriteString(file, requestId);
               FileFlush(file);
               FileClose(file);
               sent = true;
            }
         }

         if(sent)
         {
            double curEq = AccountInfoDouble(ACCOUNT_EQUITY);
            double curBal = AccountInfoDouble(ACCOUNT_BALANCE);
            if(curEq > 0.0)
               g_SlaveStartEquity = curEq;
            if(curBal > 0.0)
               g_SlaveStartBalance = curBal;
            if(g_SlaveHasCachedMasterState && g_SlaveCachedMasterState.master_current_equity > 0.0)
            {
               g_SlaveMasterBaseEquity = g_SlaveCachedMasterState.master_current_equity;
               GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveMasterBaseEq"), g_SlaveMasterBaseEquity);
            }
            g_SlaveResetPendingAck = true;
            g_SlaveResetPendingAtMs = nowMs;
            g_SlaveHasPersistedResetId = true;
            Slave_ClearStopFlagsForReset();
            Slave_SaveBaseline();
            forceStateWrite = true;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiReset(),
                  " Slave reset request sent to Master [", ch, "] (request=", requestId,
                  "). Master counters will rebaseline without closing trades or pausing trading.");
         }
         else if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(),
               " Slave reset request could not reach Master [", ch, "]; counters were not reported as reset. Check shared SQLite/file IPC settings.");
      }
   }

   HedgeState state;
   ZeroMemory(state);
   bool stateLoaded = false;

   if(Slave_IsBridgeEnabled())
   {
      bool sqliteEnabled = Slave_IsSQLiteRuntimeEnabled();
      if(sqliteEnabled)
      {
         int processedSignals = 0;
         while(processedSignals < MBP_SLAVE_MAX_SQLITE_SIGNALS_PER_TIMER)
         {
            long signalRowId = -1;
            HedgeSignal sig;
            if(!V3_SelectPendingSignalRow(Slave_InpV3_SQLitePath, ch, signalRowId, sig))
               break;

            if(sig.time_msc > g_SlaveLastProcessedTime)
               g_SlaveLastProcessedTime = sig.time_msc;

            Slave_ProcessSignal(sig);
            V3_MarkSignalProcessed(Slave_InpV3_SQLitePath, signalRowId, ch);
            processedSignals++;
         }
      }

      string procFileName = "HedgeSignal_" + ch + "_PROC.bin";
      if(Slave_CanUseFileFallback(sqliteEnabled) && FileIsExist(g_SlaveSignalFileName, FILE_COMMON))
      {
         if(!FileIsExist(procFileName, FILE_COMMON))
            FileMove(g_SlaveSignalFileName, FILE_COMMON, procFileName, FILE_COMMON);
      }

      if(Slave_CanUseFileFallback(sqliteEnabled) && FileIsExist(procFileName, FILE_COMMON))
         Slave_ProcessSignalFileBatch(procFileName, MBP_SLAVE_MAX_FILE_SIGNALS_PER_TIMER);

      stateLoaded = Slave_LoadLatestMasterState(state);
   }

   if(!stateLoaded && g_SlaveHasCachedMasterState)
      state = g_SlaveCachedMasterState;

   if(stateLoaded && state.reset_id > g_SlaveLocalResetID)
   {
      ulong ackNowMs = GetTickCount64();
      if(!g_SlaveHasPersistedResetId && g_SlaveLocalResetID == 0)
      {
         // First attach to an existing Master: adopt its reset_id without discarding Slave baseline.
         g_SlaveLocalResetID = state.reset_id;
         g_SlaveHasPersistedResetId = true;
         Slave_SyncMasterBaseEquity(state, false);
         Slave_SaveBaseline();
      }
      else if(g_SlaveResetPendingAck && ackNowMs >= g_SlaveResetPendingAtMs && (ackNowMs - g_SlaveResetPendingAtMs) <= 60000)
      {
         g_SlaveResetPendingAck = false;
         g_SlaveLocalResetID = state.reset_id;
         Slave_SyncMasterBaseEquity(state, true);
         Slave_ClearStopFlagsForReset();
         Slave_SaveBaseline();
      }
      else
      {
         g_SlaveResetPendingAck = false;
         g_SlaveLocalResetID = state.reset_id;
         double curEq = AccountInfoDouble(ACCOUNT_EQUITY);
         double curBal = AccountInfoDouble(ACCOUNT_BALANCE);
         if(curEq > 0.0)
            g_SlaveStartEquity = curEq;
         if(curBal > 0.0)
            g_SlaveStartBalance = curBal;
         Slave_SyncMasterBaseEquity(state, true);
         Slave_ClearStopFlagsForReset();
         Slave_SaveBaseline();
         forceStateWrite = true;
      }
   }

   if(stateLoaded)
   {
      Slave_SyncMasterBaseEquity(state, false);
      state.master_pnl = Slave_GetLiveMasterEquityDelta(state);
      state.master_start_equity = (g_SlaveMasterBaseEquity > 0.0 ? g_SlaveMasterBaseEquity : state.master_start_equity);
   }
   state.slave_target_gain = Slave_GetEffectiveTargetGain(state);
   state.slave_pnl = Slave_GetLivePnL();
   state.last_heartbeat = (ulong)TimeGMT();
   state.reset_id = g_SlaveLocalResetID;

   string slaveStopReason = "";
   bool newSlaveTargetStop = false;
   bool slaveStopActive = Slave_EvaluateStopFlags(state, stateLoaded && g_SlaveMasterStateFresh, slaveStopReason, newSlaveTargetStop);
   if(g_SlaveTargetStopHit)
      state.is_total_stopped = true;
   if(newSlaveTargetStop)
      forceStateWrite = true;
   if(slaveStopActive)
      Slave_CloseAllPositionsForStop(slaveStopReason);

    if(Slave_IsBridgeEnabled())
    {
       Slave_WriteRuntimeState(state, forceStateWrite);
       Slave_WriteActiveMasterTickets();
    }

   static ulong lastPanelRefreshMs = 0;
   ulong nowMs = GetTickCount();
   if(lastPanelRefreshMs == 0 || (nowMs - lastPanelRefreshMs) >= MBP_SLAVE_PANEL_REFRESH_MS)
   {
      g_SlavePanel.UpdateStats(state);
      g_SlavePanel.SetStatusText(BuildSlavePanelStatusText());
      lastPanelRefreshMs = nowMs;
   }
}

//+------------------------------------------------------------------+
//| Slave_OnTick                                                    |
//+------------------------------------------------------------------+
void Slave_OnTick()
{
   if(!g_SlaveInitialized || BotSystemMode == BOT_MODE_MASTER)
      return;

   static ulong s_lastTickStopCheckMs = 0;
   ulong nowMs = GetTickCount64();
   if(s_lastTickStopCheckMs > 0 && nowMs >= s_lastTickStopCheckMs && (nowMs - s_lastTickStopCheckMs) < 150)
      return;
   s_lastTickStopCheckMs = nowMs;

   if(!g_SlaveHasCachedMasterState)
      return;

   HedgeState state = g_SlaveCachedMasterState;
   state.master_pnl = Slave_GetLiveMasterEquityDelta(state);
   state.slave_target_gain = Slave_GetEffectiveTargetGain(state);
   state.slave_pnl = Slave_GetLivePnL();

   string stopReason = "";
   bool newTargetStop = false;
   bool stopActive = Slave_EvaluateStopFlags(state, g_SlaveMasterStateFresh, stopReason, newTargetStop);
   if(newTargetStop)
   {
      state.is_total_stopped = true;
      state.last_heartbeat = (ulong)TimeGMT();
      state.reset_id = g_SlaveLocalResetID;
      Slave_WriteRuntimeState(state, true);
   }
   if(stopActive)
      Slave_CloseAllPositionsForStop(stopReason);
}

//+------------------------------------------------------------------+
//| Slave_OnTradeTransaction                                         |
//+------------------------------------------------------------------+
void Slave_OnTradeTransaction(const MqlTradeTransaction& trans, const MqlTradeRequest& request, const MqlTradeResult& result)
{
   if(!g_SlaveInitialized || BotSystemMode == BOT_MODE_MASTER)
      return;

   if(trans.type == TRADE_TRANSACTION_DEAL_ADD && trans.deal > 0 && HistoryDealSelect(trans.deal))
   {
      ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(trans.deal, DEAL_TYPE);
      if((dealType == DEAL_TYPE_BALANCE || dealType == DEAL_TYPE_CREDIT || dealType == DEAL_TYPE_CORRECTION) &&
         trans.deal > g_SlaveLastBalanceDeal)
      {
         g_SlaveLastBalanceDeal = trans.deal;
         double balanceDelta = HistoryDealGetDouble(trans.deal, DEAL_PROFIT);
         if(MathAbs(balanceDelta) > 0.0)
         {
            g_SlaveStartEquity += balanceDelta;
            g_SlaveStartBalance += balanceDelta;
            Slave_SaveBaseline();
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               PrintFormat("[Bridge] Slave balance deal adjusted baselines: deal=%I64u delta=%.2f startEq=%.2f startBal=%.2f",
                           trans.deal, balanceDelta, g_SlaveStartEquity, g_SlaveStartBalance);
         }
         else
         {
            Slave_SaveBaseline();
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Slave_OnChartEvent                                              |
//+------------------------------------------------------------------+
void Slave_OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(!g_SlaveInitialized || BotSystemMode == BOT_MODE_MASTER)
      return;

   g_SlavePanel.ChartEvent(id, lparam, dparam, sparam);
}

// --- Logic Implementation ---

bool Slave_IsBridgeEnabled()
{
   return (BotSystemMode == BOT_MODE_SLAVE);
}

bool Slave_IsReasonableHeartbeat(const ulong heartbeat)
{
   if(heartbeat == 0)
      return false;

   ulong now = (ulong)TimeGMT();
   const ulong earliestAllowed = 1577836800; // 2020-01-01 UTC
   const ulong futureTolerance = 86400;      // 1 day

   if(heartbeat < earliestAllowed)
      return false;
   if(heartbeat > (now + futureTolerance))
      return false;

   return true;
}

bool Slave_IsSQLiteRuntimeEnabled()
{
   return (Slave_IsBridgeEnabled() && V3_RuntimeEnabled(Slave_InpV3_EnableSQLiteBridge, Slave_InpV3_SQLitePath));
}

bool Slave_CanUseFileFallback(const bool sqliteEnabled)
{
   return (Slave_IsBridgeEnabled() && (!sqliteEnabled || Slave_InpV3_EnableFileFallback));
}

double Slave_GetLivePnL()
{
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq <= 0.0)
      return 0.0;
   if(g_SlaveStartEquity <= 0.0)
   {
      if(!Slave_LoadOrInitBaseline())
         return 0.0;
   }
   return (eq - g_SlaveStartEquity);
}

void Slave_SyncMasterBaseEquity(const HedgeState &state, const bool forceReset)
{
   double liveMasterEq = (state.master_current_equity > 0.0 ? state.master_current_equity : state.master_start_equity);
   if(liveMasterEq <= 0.0)
      return;
   if(forceReset || g_SlaveMasterBaseEquity <= 0.0)
   {
      g_SlaveMasterBaseEquity = (forceReset ? liveMasterEq : (state.master_start_equity > 0.0 ? state.master_start_equity : liveMasterEq));
      string ch = Slave_GetChannelName();
      GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveMasterBaseEq"), g_SlaveMasterBaseEquity);
   }
}

double Slave_GetLiveMasterEquityDelta(const HedgeState &state)
{
   if(state.master_current_equity > 0.0 && g_SlaveMasterBaseEquity > 0.0)
      return (state.master_current_equity - g_SlaveMasterBaseEquity);
   return state.master_pnl;
}

double Slave_ClampDouble(const double value, const double minValue, const double maxValue)
{
   if(value < minValue) return minValue;
   if(value > maxValue) return maxValue;
   return value;
}

int Slave_VolumeDigitsFromStep(double step)
{
   if(step <= 0.0) return 2;

   for(int digits = 0; digits < 8; digits++)
   {
      if(MathAbs(step - NormalizeDouble(step, digits)) <= 1e-8)
         return digits;
   }

   return 8;
}

double Slave_NormalizeVolumeDown(double volume, double minVolume, double step)
{
   if(step <= 0.0) step = minVolume;
   if(step <= 0.0) step = 0.01;
   if(volume <= 0.0) return 0.0;

   int digits = Slave_VolumeDigitsFromStep(step);
   double normalized = MathFloor((volume + 1e-12) / step) * step;
   normalized = NormalizeDouble(normalized, digits);

   if(normalized < minVolume - (step * 0.5))
      return 0.0;

   return normalized;
}

bool Slave_TryGetOrderType(const int masterType, ENUM_ORDER_TYPE &slaveType)
{
   if(masterType == 0)
   {
      slaveType = ORDER_TYPE_SELL;
      return true;
   }

   if(masterType == 1)
   {
      slaveType = ORDER_TYPE_BUY;
      return true;
   }

   return false;
}

string Slave_SignalTypeToText(const int signalType)
{
   if(signalType == 0) return "BUY";
   if(signalType == 1) return "SELL";
   return "UNKNOWN";
}

string Slave_OrderTypeToText(const ENUM_ORDER_TYPE orderType)
{
   if(orderType == ORDER_TYPE_BUY) return "BUY";
   if(orderType == ORDER_TYPE_SELL) return "SELL";
   return "UNKNOWN";
}

string Slave_GetCloseReasonNote(const int reasonCode)
{
   switch(reasonCode)
   {
      case MBP_CLOSE_REASON_MASTER_CLOSE: return "master_close_ack";
      case MBP_CLOSE_REASON_OPEN_FAILURE: return "slave_open_failed";
   }
   return "";
}

int Slave_FindFeedbackStateIndex(const ulong masterTicket)
{
   for(int i = 0; i < ArraySize(g_SlaveFeedbackStates); i++)
   {
      if(g_SlaveFeedbackStates[i].masterTicket == masterTicket)
         return i;
   }

   return -1;
}

bool Slave_HasFeedbackState(const ulong masterTicket)
{
   return (Slave_FindFeedbackStateIndex(masterTicket) >= 0);
}

void Slave_ClearFeedbackState(const ulong masterTicket)
{
   int idx = Slave_FindFeedbackStateIndex(masterTicket);
   if(idx < 0)
      return;

   int size = ArraySize(g_SlaveFeedbackStates);
   for(int i = idx; i < size - 1; i++)
      g_SlaveFeedbackStates[i] = g_SlaveFeedbackStates[i + 1];

   ArrayResize(g_SlaveFeedbackStates, size - 1);
}

void Slave_RememberFeedbackState(const ulong masterTicket, const int action)
{
   int idx = Slave_FindFeedbackStateIndex(masterTicket);
   if(idx < 0)
   {
      idx = ArraySize(g_SlaveFeedbackStates);
      ArrayResize(g_SlaveFeedbackStates, idx + 1);
      g_SlaveFeedbackStates[idx].masterTicket = masterTicket;
   }

   g_SlaveFeedbackStates[idx].lastAction = action;
}

datetime Slave_GetNewYorkTime()
{
   datetime gmtTime = TimeGMT();
   int nyOffsetSeconds = (-5 + Slave_InpNYManualShift) * 3600;
   return gmtTime + nyOffsetSeconds;
}

void Slave_SaveTargetStopState()
{
   string ch = Slave_GetChannelName();
   string key = Slave_AccountGVKey(ch, "SlaveTargetStop");
   bool changed = false;
   if(g_SlaveTargetStopHit)
   {
      if(!GlobalVariableCheck(key) || GlobalVariableGet(key) <= 0.5)
      {
         GlobalVariableSet(key, 1.0);
         changed = true;
      }
   }
   else if(GlobalVariableCheck(key))
   {
      GlobalVariableDel(key);
      changed = true;
   }
   if(changed)
      GlobalVariablesFlush();
}

void Slave_LoadTargetStopState()
{
   string ch = Slave_GetChannelName();
   string key = Slave_AccountGVKey(ch, "SlaveTargetStop");
   if(GlobalVariableCheck(key) && GlobalVariableGet(key) > 0.5)
   {
      g_SlaveTargetStopHit = true;
      if(g_SlaveStopReason == "")
         g_SlaveStopReason = "Slave Target Gain Hit (Restored)";
   }
   else
   {
      g_SlaveTargetStopHit = false;
   }
}

void Slave_ClearStopFlagsForReset()
{
   g_SlaveTargetStopHit = false;
   g_MasterStopped = false;
   g_SlaveStopReason = "";
   Slave_SaveTargetStopState();
}

bool Slave_HasOpenSlavePositionsOrOrders()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket > 0 && PositionSelectByTicket(ticket) &&
         PositionGetInteger(POSITION_MAGIC) == Slave_InpSlaveMagic)
         return true;
   }
   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      ulong orderTicket = OrderGetTicket(o);
      if(orderTicket > 0 && OrderSelect(orderTicket) &&
         OrderGetInteger(ORDER_MAGIC) == Slave_InpSlaveMagic)
         return true;
   }
   return false;
}

void Slave_CloseAllPositionsForStop(const string reason)
{
   static ulong s_nextCloseAttemptMs = 0;
   static ulong s_lastCloseWarnMs = 0;

   if(!Slave_HasOpenSlavePositionsOrOrders())
   {
      s_nextCloseAttemptMs = 0;
      return;
   }

   ulong nowMs = GetTickCount64();
   if(s_nextCloseAttemptMs > 0 && nowMs < s_nextCloseAttemptMs)
      return;

   if(s_lastCloseWarnMs == 0 || nowMs < s_lastCloseWarnMs || (nowMs - s_lastCloseWarnMs) >= 60000)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat("%s [SlaveStop] %s — closing all slave positions and pending orders.", EmojiShield(), reason);
      s_lastCloseWarnMs = nowMs;
   }

   for(int o = OrdersTotal() - 1; o >= 0; o--)
   {
      ulong orderTicket = OrderGetTicket(o);
      if(orderTicket > 0 && OrderSelect(orderTicket) &&
         OrderGetInteger(ORDER_MAGIC) == Slave_InpSlaveMagic)
      {
         Trade.OrderDelete(orderTicket);
      }
   }

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong slaveTicket = PositionGetTicket(i);
      if(slaveTicket > 0 && PositionSelectByTicket(slaveTicket) &&
         PositionGetInteger(POSITION_MAGIC) == Slave_InpSlaveMagic)
      {
         if(Trade.PositionClose(slaveTicket))
            Slave_RemoveLink(slaveTicket);
      }
   }

   if(!Slave_HasOpenSlavePositionsOrOrders())
   {
      s_nextCloseAttemptMs = 0;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("%s [SlaveStop] All slave positions and pending orders closed (%s).", EmojiCheck(), reason);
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

bool Slave_EvaluateStopFlags(const HedgeState &state, const bool stateFresh, string &outReason, bool &outNewlyTriggeredTarget)
{
   outReason = "";
   outNewlyTriggeredTarget = false;

   double effTarget = Slave_GetEffectiveTargetGain(state);
   double slavePnL = Slave_GetLivePnL();
   if(!g_SlaveTargetStopHit && !g_SlaveResetPendingAck && effTarget > 0.0 && slavePnL >= effTarget)
   {
      g_SlaveTargetStopHit = true;
      g_SlaveStopReason = StringFormat("Slave Target Gain Hit (+$%.2f >= $%.2f)", slavePnL, effTarget);
      Slave_SaveTargetStopState();
      outNewlyTriggeredTarget = true;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat("%s [SlaveStop] %s — closing all slave positions and blocking new trades until reset.",
                     EmojiShield(), g_SlaveStopReason);
   }

   bool masterStopped = false;
   string masterReason = "";
   if(state.is_total_stopped)
   {
      masterStopped = true;
      masterReason = "Master Total Stop Active";
   }
   else if(state.is_daily_stopped)
   {
      masterStopped = true;
      masterReason = "Master Daily Stop Active";
   }
   else if(stateFresh && !g_SlaveResetPendingAck)
   {
      if(state.master_daily_limit > 0.0 && state.master_daily_pnl <= -state.master_daily_limit)
      {
         masterStopped = true;
         masterReason = StringFormat("Master Daily Loss Limit Hit (%.2f <= -%.2f)", state.master_daily_pnl, state.master_daily_limit);
      }
      else if(state.master_daily_target > 0.0 && state.master_daily_pnl >= state.master_daily_target)
      {
         masterStopped = true;
         masterReason = StringFormat("Master Daily Profit Target Hit (%.2f >= %.2f)", state.master_daily_pnl, state.master_daily_target);
      }
      else if(state.master_target_profit > 0.0 && state.master_pnl >= state.master_target_profit)
      {
         masterStopped = true;
         masterReason = StringFormat("Master Total Profit Target Hit (%.2f >= %.2f)", state.master_pnl, state.master_target_profit);
      }
      else if(state.master_target_risk > 0.0 && state.master_pnl <= -state.master_target_risk)
      {
         masterStopped = true;
         masterReason = StringFormat("Master Max Risk Limit Hit (%.2f <= -%.2f)", state.master_pnl, state.master_target_risk);
      }
   }
   g_MasterStopped = masterStopped;

   if(g_SlaveTargetStopHit)
   {
      outReason = (g_SlaveStopReason != "" ? g_SlaveStopReason : "Slave Target Gain Hit");
      return true;
   }
   if(g_MasterStopped)
   {
      outReason = masterReason;
      return true;
   }
   return false;
}

string BuildSlavePanelStatusText()
{
   string ch = Slave_GetChannelName();
   string modeText = "Bridge Off";
   if(Slave_IsBridgeEnabled())
   {
      if(g_SlaveTargetStopHit)
         modeText = "Slave Tgt Stop";
      else if(!g_SlaveHasCachedMasterState)
         modeText = "Waiting Master";
      else if(g_SlaveMasterStateFresh)
      {
         if(g_SlaveCachedMasterState.is_total_stopped)
            modeText = "Total Stop";
         else if(g_SlaveCachedMasterState.is_daily_stopped)
            modeText = "Daily Stop";
         else if(g_MasterStopped)
            modeText = "Limit Stop";
         else
            modeText = "Bridge On";
      }
      else
         modeText = StringFormat("Master Stale (%I64us)", g_SlaveMasterHeartbeatAgeSec);
   }
   return ch + " | " + modeText + " | " + TimeToString(Slave_GetNewYorkTime(), TIME_SECONDS) + " NY";
}

void Slave_LoadMap() 
{
   MapFileName = "HedgeMap_" + Slave_GetChannelName() + ".bin";
   if(FileIsExist(MapFileName, FILE_COMMON)) {
      int h = FileOpen(MapFileName, FILE_READ|FILE_BIN|FILE_COMMON);
      if(h != INVALID_HANDLE) {
         ulong fileSize = FileSize(h);
         int recordSize = (int)(sizeof(ulong) * 2);
         if(fileSize <= 0)
         {
            ArrayResize(TradeMap, 0);
         }
         else if(recordSize <= 0 || (fileSize % recordSize) != 0)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Ignoring malformed slave trade map: ", MapFileName, " (size=", fileSize, ")");
            ArrayResize(TradeMap, 0);
            FileClose(h);
            FileDelete(MapFileName, FILE_COMMON);
            return;
         }
         else
         {
            int recordCount = (int)(fileSize / recordSize);
            if(recordCount < 0 || recordCount > MBP_SLAVE_MAX_TRADE_LINKS)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Ignoring oversized slave trade map: ", MapFileName, " (records=", recordCount, ")");
               ArrayResize(TradeMap, 0);
               FileClose(h);
               FileDelete(MapFileName, FILE_COMMON);
               return;
            }

            ArrayResize(TradeMap, recordCount);
            uint loaded = (recordCount > 0) ? FileReadArray(h, TradeMap) : 0;
            if(recordCount > 0 && loaded != (uint)recordCount)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Incomplete slave trade map read. Resetting map cache.");
               ArrayResize(TradeMap, 0);
               FileClose(h);
               FileDelete(MapFileName, FILE_COMMON);
               return;
            }
         }
         FileClose(h);
      }
   }
}

void Slave_SaveMap() 
{
   string tmpFile = MapFileName + ".tmp";
   int h = FileOpen(tmpFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(h != INVALID_HANDLE) {
      FileWriteArray(h, TradeMap);
      FileFlush(h);
      FileClose(h);
      if(!FileMove(tmpFile, FILE_COMMON, MapFileName, FILE_COMMON | FILE_REWRITE))
      {
         int hf = FileOpenRobust(MapFileName, FILE_WRITE|FILE_BIN|FILE_COMMON);
         if(hf != INVALID_HANDLE) {
            FileWriteArray(hf, TradeMap);
            FileClose(hf);
         }
         if(FileIsExist(tmpFile, FILE_COMMON))
            FileDelete(tmpFile, FILE_COMMON);
      }
   }
}

void Slave_AddLink(ulong slaveT, ulong masterT) {
   int s = ArraySize(TradeMap);
   ArrayResize(TradeMap, s+1, 512);
   TradeMap[s].slaveTicket  = slaveT;
   TradeMap[s].masterTicket = masterT;
   Slave_SaveMap(); 
}

void Slave_RemoveLink(ulong slaveT) {
   int s = ArraySize(TradeMap);
   bool found = false;
   for(int i=0; i<s; i++) {
      if(TradeMap[i].slaveTicket == slaveT) {
         found = true;
         for(int j=i; j<s-1; j++) TradeMap[j] = TradeMap[j+1];
         break;
      }
   }
   if(found) {
      ArrayResize(TradeMap, s-1);
      Slave_SaveMap();
   }
}

ulong Slave_GetLinkedMaster(ulong slaveT) {
   for(int i=0; i<ArraySize(TradeMap); i++) {
      if(TradeMap[i].slaveTicket == slaveT) return TradeMap[i].masterTicket;
   }
   return 0;
}

bool Slave_HasLinkedTradesForMaster(const ulong masterTicket)
{
   if(masterTicket == 0)
      return false;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong slaveTicket = PositionGetTicket(i);
      if(!PositionSelectByTicket(slaveTicket))
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic)
         continue;
      if(Slave_ResolveMasterTicketForOpenPosition(slaveTicket) == masterTicket)
         return true;
   }

   return false;
}

ulong Slave_ExtractTicketFromComment(const string comment)
{
   return 0;
}

ulong Slave_ResolveMasterTicketForOpenPosition(const ulong positionTicket)
{
   ulong linkedMaster = Slave_GetLinkedMaster(positionTicket);
   if(linkedMaster > 0)
      return linkedMaster;

   return 0;
}

bool Slave_HasActiveLinkedSymbol(const string symbol)
{
   if(symbol == "")
      return false;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket))
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic)
         continue;
      if(Slave_ResolveMasterTicketForOpenPosition(ticket) == 0)
         continue;

      string currentSymbol = PositionGetString(POSITION_SYMBOL);
      if(StringCompare(currentSymbol, symbol, false) == 0)
         return true;
   }

   return false;
}

int Slave_CountActiveLinkedSymbols()
{
   string activeSymbols[];
   int uniqueCount = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket))
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic)
         continue;
      if(Slave_ResolveMasterTicketForOpenPosition(ticket) == 0)
         continue;

      string currentSymbol = PositionGetString(POSITION_SYMBOL);
      bool exists = false;
      for(int j = 0; j < uniqueCount; j++)
      {
         if(StringCompare(activeSymbols[j], currentSymbol, false) == 0)
         {
            exists = true;
            break;
         }
      }

      if(exists)
         continue;

      ArrayResize(activeSymbols, uniqueCount + 1, 128);
      activeSymbols[uniqueCount] = currentSymbol;
      uniqueCount++;
   }

   return uniqueCount;
}

bool Slave_IsSymbolCapacityAvailable(const string requestedSymbol, const HedgeState &state)
{
   if(requestedSymbol == "")
      return true;

   if(Slave_HasActiveLinkedSymbol(requestedSymbol))
      return true;

   int activeCount = Slave_CountActiveLinkedSymbols();
   if(Slave_InpMaxConcurrentSymbols > 0 && activeCount >= Slave_InpMaxConcurrentSymbols)
      return false;

   if(Slave_InpEnableLateStageSingleSymbolLock && activeCount >= 1)
   {
      bool masterLate = (state.master_target_risk > 0.0 && (-state.master_pnl / state.master_target_risk) >= 0.75);
      double effTarget = Slave_GetEffectiveTargetGain(state);
      bool slaveLate = (effTarget > 0.0 && (state.slave_pnl / effTarget) >= 0.75);
      if(masterLate || slaveLate)
         return false;
   }

   return true;
}

string Slave_GetMappedSymbol(string in) {
   string trimmedIn = in;
   StringTrimLeft(trimmedIn);
   StringTrimRight(trimmedIn);
   string rawPrefix = "";
   int usPos = StringFind(trimmedIn, "_");
   if(usPos > 0)
      rawPrefix = StringSubstr(trimmedIn, 0, usPos);

   if(Slave_InpSymbolMap != "")
   {
      string mapCopy = Slave_InpSymbolMap;
      StringReplace(mapCopy, ";", ",");
      string pairs[];
      int pairCount = StringSplit(mapCopy, ',', pairs);
      for(int i = 0; i < pairCount; i++)
      {
         string kv[];
         if(StringSplit(pairs[i], '=', kv) == 2)
         {
            string src = kv[0];
            string dst = kv[1];
            StringTrimLeft(src);
            StringTrimRight(src);
            StringTrimLeft(dst);
            StringTrimRight(dst);
            if(src != "" && dst != "" &&
               (StringCompare(src, trimmedIn, false) == 0 ||
                (rawPrefix != "" && StringCompare(src, rawPrefix, false) == 0)))
            {
               SymbolSelect(dst, true);
               return dst;
            }
         }
      }
   }

   return Slave_GetBaseSymbol(in);
}

string Slave_GetBaseSymbol(string analysisSymbol) {
   string candidates[];
   string guess = "";
   if(StringSplit(analysisSymbol, '_', candidates) > 1) {
      guess = candidates[0];
      if(SymbolSelect(guess, true)) return guess;
   }
   if(SymbolSelect(analysisSymbol, true)) return analysisSymbol;
   return analysisSymbol;
}

bool Slave_LoadLatestMasterState(HedgeState &state)
{
   ZeroMemory(state);
   if(!Slave_IsBridgeEnabled())
   {
      g_SlaveMasterStateFresh = false;
      return false;
   }

   string ch = Slave_GetChannelName();
   HedgeState sqliteState;
   HedgeState fileState;
   ZeroMemory(sqliteState);
   ZeroMemory(fileState);

   bool haveSqliteState = (Slave_IsSQLiteRuntimeEnabled() &&
                           V3_ReadLatestMasterState(Slave_InpV3_SQLitePath, ch, sqliteState));
   bool haveFileState = false;

   string masterFile = GetMasterFile(ch);
   if(FileIsExist(masterFile, FILE_COMMON))
   {
      int h = FileOpenRobust(masterFile, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h != INVALID_HANDLE)
      {
         if(FileSize(h) >= (ulong)sizeof(HedgeState))
            haveFileState = (FileReadStruct(h, fileState) > 0);
         FileClose(h);
      }
   }

   if(haveSqliteState &&
      (!Slave_IsReasonableHeartbeat(sqliteState.last_heartbeat) ||
       sqliteState.master_current_equity <= 0.0 ||
       sqliteState.master_start_equity <= 0.0))
      haveSqliteState = false;

   if(haveFileState &&
      (!Slave_IsReasonableHeartbeat(fileState.last_heartbeat) ||
       fileState.master_current_equity <= 0.0 ||
       fileState.master_start_equity <= 0.0))
      haveFileState = false;

   ENUM_MBP_SLAVE_MASTER_STATE_SOURCE chosenSource = MBP_SLAVE_MASTER_STATE_NONE;
   HedgeState chosenState;
   ZeroMemory(chosenState);

   if(haveSqliteState && haveFileState)
   {
      if(fileState.last_heartbeat > sqliteState.last_heartbeat ||
         (fileState.last_heartbeat == sqliteState.last_heartbeat && fileState.reset_id >= sqliteState.reset_id))
      {
         chosenSource = MBP_SLAVE_MASTER_STATE_FILE;
         chosenState = fileState;
      }
      else
      {
         chosenSource = MBP_SLAVE_MASTER_STATE_SQLITE;
         chosenState = sqliteState;
      }
   }
   else if(haveSqliteState)
   {
      chosenSource = MBP_SLAVE_MASTER_STATE_SQLITE;
      chosenState = sqliteState;
   }
   else if(haveFileState)
   {
      chosenSource = MBP_SLAVE_MASTER_STATE_FILE;
      chosenState = fileState;
   }

   ulong nowGmt = (ulong)TimeGMT();
   ulong failsafeSec = Slave_GetFailsafeTimeoutSec();

   if(chosenSource != MBP_SLAVE_MASTER_STATE_NONE)
   {
      if(!g_SlaveHasCachedMasterState ||
         chosenState.last_heartbeat > g_SlaveCachedMasterState.last_heartbeat ||
         (chosenState.last_heartbeat == g_SlaveCachedMasterState.last_heartbeat &&
          chosenState.reset_id >= g_SlaveCachedMasterState.reset_id))
      {
         g_SlaveCachedMasterState = chosenState;
         g_SlaveHasCachedMasterState = true;
         g_SlavePreferredMasterStateSource = chosenSource;
      }
   }

   if(g_SlaveHasCachedMasterState && Slave_IsReasonableHeartbeat(g_SlaveCachedMasterState.last_heartbeat))
   {
      ulong ageSec = (nowGmt >= g_SlaveCachedMasterState.last_heartbeat)
                     ? (nowGmt - g_SlaveCachedMasterState.last_heartbeat)
                     : 0;
      g_SlaveMasterHeartbeatAgeSec = ageSec;
      state = g_SlaveCachedMasterState;
      if(ageSec <= failsafeSec)
      {
         g_SlaveMasterStateFresh = true;
         return true;
      }
      g_SlaveMasterStateFresh = false;
      return false;
   }

   g_SlaveMasterStateFresh = false;
   g_SlaveMasterHeartbeatAgeSec = 0;
   return false;
}

void Slave_WriteRuntimeState(HedgeState &state, const bool forceWrite = false)
{
   static ulong s_lastSqliteWriteMs = 0;
   static ulong s_lastFileWriteMs = 0;
   ulong nowMs = GetTickCount64();
   string ch = Slave_GetChannelName();

   if(Slave_IsSQLiteRuntimeEnabled() &&
      (forceWrite || s_lastSqliteWriteMs == 0 || nowMs < s_lastSqliteWriteMs || (nowMs - s_lastSqliteWriteMs) >= 5000))
   {
      if(V3_WriteSlaveStateRow(Slave_InpV3_SQLitePath, ch, state))
         s_lastSqliteWriteMs = nowMs;
   }

   if(forceWrite || s_lastFileWriteMs == 0 || nowMs < s_lastFileWriteMs || (nowMs - s_lastFileWriteMs) >= 500)
   {
      string tmpFile = g_SlaveStateFileName + ".tmp";
      int h = FileOpen(tmpFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
      if(h != INVALID_HANDLE)
      {
         uint written = FileWriteStruct(h, state);
         FileFlush(h);
         FileClose(h);
         if(written > 0 && FileMove(tmpFile, FILE_COMMON, g_SlaveStateFileName, FILE_COMMON | FILE_REWRITE))
         {
            s_lastFileWriteMs = nowMs;
            return;
         }
         if(FileIsExist(tmpFile, FILE_COMMON))
            FileDelete(tmpFile, FILE_COMMON);
      }
      int hf = FileOpenRobust(g_SlaveStateFileName, FILE_WRITE|FILE_BIN|FILE_COMMON);
      if(hf != INVALID_HANDLE)
      {
         FileWriteStruct(hf, state);
         FileClose(hf);
         s_lastFileWriteMs = nowMs;
      }
   }
}

void Slave_WriteActiveMasterTickets()
{
   int hOut = FileOpen(g_SlaveActiveFileName, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(hOut == INVALID_HANDLE)
      return;

   ulong tickets[];
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket))
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic)
         continue;

      ulong linkedMasterTicket = Slave_GetLinkedMaster(ticket);
      if(linkedMasterTicket == 0)
         continue;
      if(count >= MBP_SLAVE_MAX_ACTIVE_TICKETS)
         break;

      ArrayResize(tickets, count + 1, 128);
      tickets[count] = linkedMasterTicket;
      count++;
   }

   FileWriteInteger(hOut, count, INT_VALUE);
   if(count > 0)
      FileWriteArray(hOut, tickets);
   FileClose(hOut);
}

double Slave_EstimateSplitMargin(string symbol, ENUM_ORDER_TYPE orderType, double totalLots, double minVolume, double maxVolume, double step, double price)
{
   double remaining = Slave_NormalizeVolumeDown(totalLots, minVolume, step);
   double totalMargin = 0.0;

   while(remaining >= minVolume)
   {
      double chunk = MathMin(maxVolume, remaining);
      chunk = Slave_NormalizeVolumeDown(chunk, minVolume, step);
      if(chunk < minVolume)
         break;

      double chunkMargin = 0.0;
      if(!OrderCalcMargin(orderType, symbol, chunk, price, chunkMargin))
         return -1.0;

      totalMargin += chunkMargin;
      remaining = Slave_NormalizeVolumeDown(remaining - chunk, minVolume, step);
   }

   return totalMargin;
}

double Slave_FitLotsToMargin(string symbol, ENUM_ORDER_TYPE orderType, double totalLots, double minVolume, double maxVolume, double step, double price)
{
   double freeMarginCap = AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.98;
   double fittedLots = Slave_NormalizeVolumeDown(totalLots, minVolume, step);
   int guard = 0;

   while(fittedLots >= minVolume && guard < 5000)
   {
      guard++;
      double requiredMargin = Slave_EstimateSplitMargin(symbol, orderType, fittedLots, minVolume, maxVolume, step, price);
      if(requiredMargin >= 0.0 && requiredMargin <= freeMarginCap)
         return fittedLots;

      fittedLots = Slave_NormalizeVolumeDown(fittedLots - step, minVolume, step);
   }

   return 0.0;
}

double Slave_CalculateRobustLots(HedgeSignal &sig, string mySym, HedgeState &state, ENUM_ORDER_TYPE slaveType, string stageLabel)
{
   if(!SymbolSelect(mySym, true))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Slave could not select symbol '", mySym, "'. Hedge denied.");
      return -1.0;
   }

   if(state.master_target_risk <= 0.0 || state.slave_target_gain <= 0.0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Hedge sizing failed: invalid master/slave state. master_risk=%.2f slave_target=%.2f signal_risk=%.2f ticket=%I64u symbol=%s",
                  state.master_target_risk, state.slave_target_gain, sig.risk_money, sig.ticket, mySym);
      return -1.0;
   }

   if(sig.risk_money <= 0.0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Hedge sizing failed: zero-risk payload from master. signal_risk=%.2f sl_dist=%.2f lots=%.2f ticket=%I64u symbol=%s",
                  sig.risk_money, sig.sl_dist_points, sig.lots, sig.ticket, mySym);
      return -1.0;
   }

   double baseRatio = state.slave_target_gain / state.master_target_risk;
   const double masterDelta = Slave_GetLiveMasterEquityDelta(state);
   const double slaveDelta  = Slave_GetLivePnL();

   if(g_SlaveTargetStopHit || (state.slave_target_gain > 0.0 && slaveDelta >= state.slave_target_gain))
      return -1.0;

   // Simplified equity-delta ratio:
   // - masterDelta > 0 means Master equity rose above base (more room before Master hits -master_target_risk).
   // - masterDelta < 0 means Master equity fell below base (less room before Master hits -master_target_risk).
   // - slaveDelta  > 0 means Slave equity rose above base (less remaining gain needed to reach +slave_target_gain).
   // - slaveDelta  < 0 means Slave equity fell below base (more remaining gain needed to reach +slave_target_gain).
   double remainingMasterRisk = MathMax(0.10 * state.master_target_risk, state.master_target_risk + masterDelta);
   double remainingSlaveGain  = state.slave_target_gain - slaveDelta;
   double effectiveRatio = baseRatio;
   if(remainingSlaveGain > 0.0)
      effectiveRatio = Slave_ClampDouble(remainingSlaveGain / remainingMasterRisk, 0.50 * baseRatio, 1.50 * baseRatio);

   double desiredTradeCash = sig.risk_money * effectiveRatio;
   if(desiredTradeCash <= 0.0)
      return -1.0;

   double point = SymbolInfoDouble(mySym, SYMBOL_POINT);
   if(point <= 0.0) point = 0.00001;
   double tickVal = SymbolInfoDouble(mySym, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(mySym, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0) tickSize = point;

   long liveSpreadPoints = SymbolInfoInteger(mySym, SYMBOL_SPREAD);
   double spreadCostPerLot = 0.0;
   if(tickVal > 0.0 && tickSize > 0.0)
      spreadCostPerLot = (liveSpreadPoints * point / tickSize) * tickVal;

   double totalLots = 0.0;
   double actualPhysicalDist = (sig.sl_dist_points > 0.0) ? (sig.sl_dist_points * point) : 0.0;
   if(actualPhysicalDist > 0.0 && tickVal > 0.0 && tickSize > 0.0)
   {
      double costPerLot = ((actualPhysicalDist / tickSize) * tickVal) + spreadCostPerLot + Slave_InpEstCommCost;
      if(costPerLot > 0.0)
         totalLots = desiredTradeCash / costPerLot;
   }

   if(totalLots <= 0.0)
   {
      if(sig.lots <= 0.0)
         return -1.0;
      totalLots = sig.lots * (desiredTradeCash / sig.risk_money);
   }

   double minVolume = SymbolInfoDouble(mySym, SYMBOL_VOLUME_MIN);
   double maxVolume = SymbolInfoDouble(mySym, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(mySym, SYMBOL_VOLUME_STEP);
   if(step <= 0.0) step = minVolume;
   if(step <= 0.0) step = 0.01;

   double rawLots = totalLots;
   totalLots = Slave_NormalizeVolumeDown(totalLots, minVolume, step);
   if(totalLots < minVolume)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat(EmojiWarning() + " Hedge sizing [%s] failed (below min lot): symbol=%s ticket=%I64u | raw_lots=%.6f < min=%.4f (step=%.4f) | desired_cash=$%.2f (master_risk=$%.2f * slave_target=$%.2f / master_target=$%.2f) | sl_pts=%.1f",
                     stageLabel, mySym, sig.ticket, rawLots, minVolume, step,
                     desiredTradeCash, sig.risk_money, state.slave_target_gain, state.master_target_risk, sig.sl_dist_points);
      return -1.0;
   }

   double entryPrice = (slaveType == ORDER_TYPE_BUY) ? SymbolInfoDouble(mySym, SYMBOL_ASK) : SymbolInfoDouble(mySym, SYMBOL_BID);
   double fittedLots = Slave_FitLotsToMargin(mySym, slaveType, totalLots, minVolume, maxVolume, step, entryPrice);
   if(fittedLots < minVolume)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat(EmojiWarning() + " Hedge sizing [%s] failed (insufficient margin): symbol=%s ticket=%I64u | target_lots=%.4f min=%.4f | free_margin=$%.2f price=%.5f",
                     stageLabel, mySym, sig.ticket, totalLots, minVolume, AccountInfoDouble(ACCOUNT_MARGIN_FREE), entryPrice);
      return -1.0;
   }

   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) PrintFormat(EmojiCalc() + " Hedge sizing [%s]: ticket=%I64u | master=%s -> slave=%s | Desired=$%.2f -> Total Lots: %.2f",
               stageLabel, sig.ticket, Slave_SignalTypeToText(sig.type), Slave_OrderTypeToText(slaveType), desiredTradeCash, fittedLots);
   return fittedLots;
}

bool Slave_OpenTrade(string sym, ENUM_ORDER_TYPE type, double lots, double sl_pts, double tp_pts, string comment, ulong masterTicket, ulong &slaveTicket)
{
   slaveTicket = 0;
   double price = (type == ORDER_TYPE_BUY) ? SymbolInfoDouble(sym, SYMBOL_ASK) : SymbolInfoDouble(sym, SYMBOL_BID);

   Trade.SetExpertMagicNumber(Slave_InpSlaveMagic);
   if(!Trade.PositionOpen(sym, type, lots, price, 0.0, 0.0, comment))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Hedge order failed: sym=%s side=%s lots=%.2f retcode=%u err=%d",
                  sym, Slave_OrderTypeToText(type), lots, Trade.ResultRetcode(), GetLastError());
      return false;
   }

   slaveTicket = Trade.ResultOrder();
   if(slaveTicket == 0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Hedge order opened, but no slave ticket was returned for master %I64u.", masterTicket);
      return false;
   }

   Slave_AddLink(slaveTicket, masterTicket);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiShield(), " Hedge child opened. Linked slave #", slaveTicket, " to master #", masterTicket);
   return true;
}

bool Slave_OpenLinkedHedgeTrades(string sym, ENUM_ORDER_TYPE type, double totalLots, double sl_pts, double tp_pts, string comment, ulong masterTicket)
{
   double minVolume = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double maxVolume = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(step <= 0.0) step = minVolume;
   if(step <= 0.0) step = 0.01;

   double remaining = Slave_NormalizeVolumeDown(totalLots, minVolume, step);
   if(remaining < minVolume)
      return false;

   double executedLots = 0.0;
   ulong openedTickets[];

   while(remaining >= minVolume)
   {
      double chunk = MathMin(maxVolume, remaining);
      chunk = Slave_NormalizeVolumeDown(chunk, minVolume, step);
      if(chunk < minVolume)
         break;

      ulong slaveTicket = 0;
      if(!Slave_OpenTrade(sym, type, chunk, sl_pts, tp_pts, comment, masterTicket, slaveTicket))
      {
         if(ArraySize(openedTickets) == 0)
         {
            Slave_SendFeedback(masterTicket, MBP_FEEDBACK_ACTION_FAIL, Slave_GetCloseReasonNote(MBP_CLOSE_REASON_OPEN_FAILURE));
         }
         else
         {
            for(int i = 0; i < ArraySize(openedTickets); i++)
               Slave_CloseTrackedPosition(openedTickets[i], masterTicket, MBP_FEEDBACK_ACTION_FAIL, MBP_CLOSE_REASON_OPEN_FAILURE);
         }
         return false;
      }

      int openedCount = ArraySize(openedTickets);
      ArrayResize(openedTickets, openedCount + 1);
      openedTickets[openedCount] = slaveTicket;
      executedLots += chunk;
      remaining = Slave_NormalizeVolumeDown(remaining - chunk, minVolume, step);
   }

   return (executedLots > 0.0);
}

bool Slave_CloseTrackedPosition(ulong slaveTicket, ulong masterTicket, int feedbackAction, int reasonCode)
{
   if(slaveTicket == 0)
      return false;

   if(!PositionSelectByTicket(slaveTicket))
      return false;

   if(!Trade.PositionClose(slaveTicket))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Slave close request failed: slave=%I64u master=%I64u err=%d",
                  slaveTicket, masterTicket, GetLastError());
      return false;
   }

   Slave_RemoveLink(slaveTicket);
   if(masterTicket > 0)
      Slave_SendFeedback(masterTicket, feedbackAction, Slave_GetCloseReasonNote(reasonCode));
   return true;
}

void Slave_CloseLinkedSlaveTradesByMaster(ulong masterTicket, int feedbackAction, int reasonCode)
{
   if(masterTicket == 0)
      return;

   int matches = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong slaveTicket = PositionGetTicket(i);
      if(!PositionSelectByTicket(slaveTicket))
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic)
         continue;
      if(Slave_ResolveMasterTicketForOpenPosition(slaveTicket) != masterTicket)
         continue;

      matches++;
      Slave_CloseTrackedPosition(slaveTicket, masterTicket, feedbackAction, reasonCode);
   }

   if(matches == 0 && feedbackAction == MBP_FEEDBACK_ACTION_ACK && !Slave_HasFeedbackState(masterTicket))
      Slave_SendFeedback(masterTicket, feedbackAction, Slave_GetCloseReasonNote(reasonCode));
}

void Slave_ProcessSignal(HedgeSignal &sig)
{
   if(!Slave_IsBridgeEnabled())
      return;

   MBP_Gov_RaiseSlaveExecLease(450);

   string masterSym = CharArrayToString(sig.symbol);
   string mySym = Slave_GetMappedSymbol(masterSym);

   if(sig.action == 1)
   {
      if(sig.ticket == g_SlaveLastProcessedMasterTicket)
         return;

      bool alreadyLinked = Slave_HasLinkedTradesForMaster(sig.ticket);
      if(alreadyLinked)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Duplicate hedge open signal ignored: master ticket=%I64u symbol=%s",
                     sig.ticket,
                     mySym);
         g_SlaveLastProcessedMasterTicket = sig.ticket;
         return;
      }

      ENUM_ORDER_TYPE slaveType;
      if(!Slave_TryGetOrderType(sig.type, slaveType))
      {
         Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_FAIL, "invalid_master_side");
         return;
      }

      if(sig.lots <= 0.0 || sig.risk_money <= 0.0 || sig.sl_dist_points <= 0.0)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Discarding malformed hedge signal from master. signal_risk=%.2f sl_dist=%.2f lots=%.2f ticket=%I64u symbol=%s",
                     sig.risk_money, sig.sl_dist_points, sig.lots, sig.ticket, mySym);
         if(sig.ticket > 0)
            g_SlaveLastProcessedMasterTicket = sig.ticket;
         return;
      }

      HedgeState state;
      if(!Slave_LoadLatestMasterState(state))
      {
         Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_FAIL, "master_state_unavailable");
         return;
      }
      Slave_SyncMasterBaseEquity(state, false);
      state.master_pnl = Slave_GetLiveMasterEquityDelta(state);
      state.slave_target_gain = Slave_GetEffectiveTargetGain(state);
      state.slave_pnl = Slave_GetLivePnL();

      string stopReason = "";
      bool newTargetStop = false;
      bool stopActive = Slave_EvaluateStopFlags(state, true, stopReason, newTargetStop);
      if(g_SlaveTargetStopHit)
      {
         if(newTargetStop)
         {
            state.is_total_stopped = true;
            state.last_heartbeat = (ulong)TimeGMT();
            state.reset_id = g_SlaveLocalResetID;
            Slave_WriteRuntimeState(state, true);
         }
         Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_FAIL, "slave_target_stop");
         Slave_CloseAllPositionsForStop(stopReason);
         return;
      }

      if(state.is_paused || state.is_daily_stopped || state.is_total_stopped || g_MasterStopped || stopActive)
      {
         Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_FAIL, "master_blocked");
         if(stopActive)
            Slave_CloseAllPositionsForStop(stopReason);
         return;
      }

      if(!Slave_IsSymbolCapacityAvailable(mySym, state))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Slave symbol cap reached. Rejected hedge open for master ticket %I64u | symbol=%s | active_symbols=%d | limit=%d",
                     sig.ticket,
                     mySym,
                     Slave_CountActiveLinkedSymbols(),
                     Slave_InpMaxConcurrentSymbols);
         Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_FAIL, "symbol_limit");
         return;
      }

      double myLots = Slave_CalculateRobustLots(sig, mySym, state, slaveType, "executed");
      if(myLots <= 0.0)
      {
         Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_FAIL, "lot_calc_failed");
         return;
      }

      string masterCmt = CharArrayToString(sig.comment);
      string finalCmt = masterCmt;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Hedge open: executed master %s -> slave %s | ticket=%I64u | symbol=%s | lots=%.2f",
                  Slave_SignalTypeToText(sig.type), Slave_OrderTypeToText(slaveType), sig.ticket, mySym, myLots);
      if(Slave_OpenLinkedHedgeTrades(mySym, slaveType, myLots, sig.sl_dist_points, sig.tp_dist_points, finalCmt, sig.ticket))
         g_SlaveLastProcessedMasterTicket = sig.ticket;
   }
   else if(sig.action == 2)
   {
      Slave_CloseLinkedSlaveTradesByMaster(sig.ticket, MBP_FEEDBACK_ACTION_ACK, MBP_CLOSE_REASON_MASTER_CLOSE);
   }
}

void Slave_ProcessSignalFileBatch(const string procFileName, const int maxSignals)
{
   int h = FileOpen(procFileName, FILE_READ|FILE_BIN|FILE_COMMON);
   if(h == INVALID_HANDLE)
      return;

   HedgeSignal pending[];
   while(!FileIsEnding(h))
   {
      HedgeSignal sig;
      if(FileReadStruct(h, sig) <= 0)
         break;

      int idx = ArraySize(pending);
      ArrayResize(pending, idx + 1, 32);
      pending[idx] = sig;
   }
   FileClose(h);

   int total = ArraySize(pending);
   if(total <= 0)
   {
      FileDelete(procFileName, FILE_COMMON);
      return;
   }

   int processCount = MathMin(total, maxSignals);
   for(int i = 0; i < processCount; i++)
   {
      if(pending[i].time_msc > g_SlaveLastProcessedTime)
         g_SlaveLastProcessedTime = pending[i].time_msc;
      Slave_ProcessSignal(pending[i]);
   }

   if(processCount >= total)
   {
      FileDelete(procFileName, FILE_COMMON);
      return;
   }

   int hw = FileOpenRobust(procFileName, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(hw == INVALID_HANDLE)
      return;

   for(int i = processCount; i < total; i++)
      FileWriteStruct(hw, pending[i]);

   FileClose(hw);
}

void Slave_CheckProposals()
{
   if(!Slave_IsBridgeEnabled())
      return;

   string ch = Slave_GetChannelName();
   string proposalFile = GetProposalFile(ch);
   string replyFile    = GetReplyFile(ch);
   bool sqliteEnabled  = Slave_IsSQLiteRuntimeEnabled();

   BridgeProposal prop;
   ZeroMemory(prop);
   bool hasProposal = false;
   bool sqliteProposal = false;
   long proposalRowId = -1;
   string requestId = "";

   if(sqliteEnabled)
   {
      if(V3_SelectPendingProposalRow(Slave_InpV3_SQLitePath, ch, proposalRowId, requestId, prop))
      {
         hasProposal = true;
         sqliteProposal = true;
      }
   }

   if(!hasProposal && Slave_CanUseFileFallback(sqliteEnabled) && FileIsExist(proposalFile, FILE_COMMON))
   {
      int h = FileOpen(proposalFile, FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h == INVALID_HANDLE)
         return;

      FileReadStruct(h, prop);
      FileClose(h);
      FileDelete(proposalFile, FILE_COMMON);
      requestId = StringFormat("%I64u", prop.ticket);
      hasProposal = true;
   }

   if(!hasProposal)
      return;

   MBP_Gov_RaiseSlaveExecLease(450);

   string proposalSymbol = CharArrayToString(prop.symbol);
   if(prop.lots <= 0.0 || prop.risk_money <= 0.0 || prop.sl_dist_points <= 0.0 || proposalSymbol == "")
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Discarding malformed hedge proposal from master. signal_risk=%.2f sl_dist=%.2f lots=%.2f ticket=%I64u symbol=%s",
                  prop.risk_money,
                  prop.sl_dist_points,
                  prop.lots,
                  prop.ticket,
                  proposalSymbol);

      if(sqliteProposal)
         V3_UpdateProposalState(Slave_InpV3_SQLitePath, proposalRowId, "INVALID", ch);

      return;
   }

   HedgeSignal sig;
   ZeroMemory(sig);
   sig.time_msc = prop.time_msc;
   sig.ticket = prop.ticket;
   sig.action = prop.action;
   sig.type = prop.type;
   sig.lots = prop.lots;
   sig.sl_dist_points = prop.sl_dist_points;
   sig.tp_dist_points = prop.tp_dist_points;
   sig.risk_money = prop.risk_money;
   ArrayCopy(sig.symbol, prop.symbol);

   string masterSym = proposalSymbol;
   string mySym = Slave_GetMappedSymbol(masterSym);

   HedgeState state;
   bool stateLoaded = Slave_LoadLatestMasterState(state);
   bool stopActive = false;
   bool newTargetStop = false;
   string stopReason = "";
   if(stateLoaded)
   {
      Slave_SyncMasterBaseEquity(state, false);
      state.master_pnl = Slave_GetLiveMasterEquityDelta(state);
      state.slave_target_gain = Slave_GetEffectiveTargetGain(state);
      state.slave_pnl = Slave_GetLivePnL();
      stopActive = Slave_EvaluateStopFlags(state, true, stopReason, newTargetStop);
      if(newTargetStop)
      {
         state.is_total_stopped = true;
         state.last_heartbeat = (ulong)TimeGMT();
         state.reset_id = g_SlaveLocalResetID;
         Slave_WriteRuntimeState(state, true);
      }
   }

   BridgeReply reply;
   ZeroMemory(reply);
   reply.master_ticket = prop.ticket;
   string replyNote = "denied";

   if(!stateLoaded)
   {
      reply.action = 0;
      replyNote = "master_state_unavailable";
   }
   else if(g_SlaveTargetStopHit)
   {
      reply.action = 0;
      replyNote = "slave_target_stop";
      Slave_CloseAllPositionsForStop(stopReason);
   }
   else if(state.is_paused || state.is_daily_stopped || state.is_total_stopped || g_MasterStopped || stopActive)
   {
      reply.action = 0;
      replyNote = "master_blocked";
      if(stopActive)
         Slave_CloseAllPositionsForStop(stopReason);
   }
   else if(!Slave_IsSymbolCapacityAvailable(mySym, state))
   {
      reply.action = 0;
      replyNote = "symbol_limit";
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Handshake denied: slave symbol cap reached for %s. active_symbols=%d limit=%d",
                  mySym,
                  Slave_CountActiveLinkedSymbols(),
                  Slave_InpMaxConcurrentSymbols);
   }
   else
   {
      ENUM_ORDER_TYPE slaveType;
      if(!Slave_TryGetOrderType(sig.type, slaveType))
      {
         reply.action = 0;
         replyNote = "invalid_master_side";
      }
      else
      {
         double myLots = Slave_CalculateRobustLots(sig, mySym, state, slaveType, "estimated");
         if(myLots > 0.0)
         {
            reply.action = 1;
            replyNote = "approved";
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Hedge handshake approved: ticket=%I64u | estimated master %s -> slave %s | symbol=%s | lots=%.2f",
                        sig.ticket, Slave_SignalTypeToText(sig.type), Slave_OrderTypeToText(slaveType), mySym, myLots);
         }
         else
         {
            reply.action = 0;
            replyNote = "lot_calc_failed";
         }
      }
   }

   if(sqliteProposal)
   {
      V3_InsertReplyRow(Slave_InpV3_SQLitePath, ch, requestId, reply.action, V3_BuildReplyPayload(replyNote));
      V3_UpdateProposalState(Slave_InpV3_SQLitePath, proposalRowId, (reply.action == 1) ? "APPROVED" : "DENIED", ch);
   }
   else
   {
      int rh = FileOpenRobust(replyFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
      if(rh != INVALID_HANDLE)
      {
         FileWriteStruct(rh, reply);
         FileClose(rh);
      }
   }
}

void Slave_SendFeedback(ulong ticket, int action, string note = "")
{
   if(!Slave_IsBridgeEnabled() || ticket == 0)
      return;

   if(Slave_HasFeedbackState(ticket))
      return;

   string ch = Slave_GetChannelName();
   bool sqliteEnabled = Slave_IsSQLiteRuntimeEnabled();
   if(sqliteEnabled)
   {
      if(V3_InsertFeedbackRow(Slave_InpV3_SQLitePath, ch, ticket, action, note))
      {
         Slave_RememberFeedbackState(ticket, action);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Feedback sent to SQLite: ticket=%I64u action=%d note=%s", ticket, action, note);
         return;
      }

      if(!Slave_CanUseFileFallback(sqliteEnabled))
         return;
   }
   else if(!Slave_CanUseFileFallback(sqliteEnabled))
   {
      return;
   }

   HedgeFeedback fb;
   fb.master_ticket = ticket;
   fb.action = action;

   int h = FileOpenRobust(g_SlaveFeedbackFileName, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(h != INVALID_HANDLE)
   {
      FileWriteStruct(h, fb);
      FileClose(h);
      Slave_RememberFeedbackState(ticket, action);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Feedback sent via the file bridge: ticket=%I64u action=%d", ticket, action);
   }
}

#endif // __MULTIBOTPRO_SLAVE_RUNTIME_MQH__

