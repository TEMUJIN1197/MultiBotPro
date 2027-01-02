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
bool     g_SlaveDeferredResetClick = false;
ulong    g_SlaveDeferredResetLogMs = 0;

struct SlaveSymbolCloseBackoff
{
   string symbol;
   ulong  retryAfterMs;
   ulong  lastWarnMs;
   uint   lastRetcode;
};
SlaveSymbolCloseBackoff g_SlaveCloseBackoffs[];
bool     g_SlaveMasterStateFresh  = false;
ulong    g_SlaveMasterHeartbeatAgeSec = 0;
string   g_SlaveSignalFileName    = "";
string   g_SlaveStateFileName     = "";
string   g_SlaveFeedbackFileName  = "";
string   g_SlaveActiveFileName    = "";
string   g_SlaveNetLegsFileName   = "";
CHedgePanel g_SlavePanel;

struct SlaveLotCarry
{
   string symbol;
   double carry;
};
SlaveLotCarry g_SlaveLotCarries[];

struct SlaveCommCache
{
   string symbol;
   double roundTurnPerLot;
   ulong  cachedAtMs;
};
SlaveCommCache g_SlaveCommCache[];

ulong  g_SlavePreOpenSnapMs      = 0;
string g_SlavePreOpenSym         = "";
double g_SlavePreOpenMasterDelta = 0.0;
double g_SlavePreOpenSlaveDelta  = 0.0;

struct SlaveNetLeg
{
   ulong  masterTicket;
   char   symbol[32];
   int    masterType;      // 0 = Master BUY (wants Slave SELL), 1 = Master SELL (wants Slave BUY)
   double targetSlaveLots; // Positive lot size computed at open
   double masterSlPrice;
   double masterTpPrice;
};
SlaveNetLeg g_SlaveNetLegs[];
bool        g_SlaveDeferNetReconcile = false;
string      g_SlaveDeferredNetSymbols[];
ulong       g_SlavePendingCloseMasterTickets[];

enum ENUM_MBP_SLAVE_MASTER_STATE_SOURCE
{
   MBP_SLAVE_MASTER_STATE_NONE = 0,
   MBP_SLAVE_MASTER_STATE_SQLITE,
   MBP_SLAVE_MASTER_STATE_FILE
};

HedgeState g_SlaveCachedMasterState;
bool g_SlaveHasCachedMasterState = false;
ENUM_MBP_SLAVE_MASTER_STATE_SOURCE g_SlavePreferredMasterStateSource = MBP_SLAVE_MASTER_STATE_SQLITE;

#define MBP_SLAVE_MAX_SQLITE_SIGNALS_PER_TIMER 16
#define MBP_SLAVE_MAX_FILE_SIGNALS_PER_TIMER   16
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
   void   Slave_RefreshPanelNow();
   double Slave_GetMeasuredCommissionPerLot(const string sym);
string BuildSlavePanelStatusText();
datetime Slave_GetNewYorkTime();
bool Slave_CanUseFileFallback(const bool sqliteEnabled);
double Slave_ClampDouble(const double value, const double minValue, const double maxValue);
int Slave_VolumeDigitsFromStep(double step);
double Slave_NormalizeVolumeDown(double volume, double minVolume, double step);
double Slave_NormalizeVolumeNearest(double volume, double minVolume, double step);
double Slave_GetLotCarry(const string sym);
void   Slave_SetLotCarry(const string sym, const double val);
void   Slave_ResetAllLotCarries();
void   Slave_LoadNetLegs();
void   Slave_SaveNetLegs();
int    Slave_FindNetLegIndex(const ulong masterTicket);
void   Slave_UpsertNetLeg(const ulong masterTicket, const string mySym, const int masterType, const double slaveLots, const double slPrice, const double tpPrice);
bool   Slave_RemoveNetLeg(const ulong masterTicket, string &outSymbol);
void   Slave_ClearAllNetLegs();
int    Slave_CountNetLegsForSymbol(const string mySym);
void   Slave_ComputeNetDesiredForSymbol(const string mySym, double &outSignedLots, double &outSingleSl, double &outSingleTp, int &outLegCount);
void   Slave_ComputeMirrorSLTP(const string mySym, const ENUM_ORDER_TYPE slaveType, const double masterSlPrice, const double masterTpPrice, double &outSlaveSl, double &outSlaveTp);
void   Slave_ModifyMirrorSLTP(const ulong masterTicket, const string mySym, const double masterSlPrice, const double masterTpPrice);
bool   Slave_ReconcileNetExposureForSymbol(const string mySym, const ulong triggerMasterTicket, const string comment);
void   Slave_PollIncomingBridgeSignals();
void   Slave_VerifyCloseAndNetIntegrity();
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
bool Slave_OpenTrade(string sym, ENUM_ORDER_TYPE type, double lots, double masterSlPrice, double masterTpPrice, string comment, ulong masterTicket, ulong &slaveTicket, const bool applyMirrorSLTP = true);
bool Slave_OpenLinkedHedgeTrades(string sym, ENUM_ORDER_TYPE type, double totalLots, double masterSlPrice, double masterTpPrice, string comment, ulong masterTicket);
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
   G_IS_DEINIT = false;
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
   g_SlaveNetLegsFileName = "HedgeNetLegs_" + cfg.channel + ".bin";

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
   Slave_LoadNetLegs();

   if(!Slave_InpCopyStopsToBroker)
   {
      // Honor disabled SL/TP copying immediately by clearing any leftover stops from prior versions.
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong tkt = PositionGetTicket(i);
         if(!PositionSelectByTicket(tkt)) continue;
         if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic) continue;
         if(PositionGetDouble(POSITION_SL) > 0.0 || PositionGetDouble(POSITION_TP) > 0.0)
            Trade.PositionModify(tkt, 0.0, 0.0);
      }
   }

   if(!g_SlavePanel.CreatePanel("HedgeSlave", false))
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("FATAL: failed to create slave panel.");
      return INIT_FAILED;
   }
   g_SlavePanel.Run();
   Slave_RefreshPanelNow();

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
   g_SlaveInitialized = false;
   EventKillTimer();
   g_SlavePanel.Destroy();
   ObjectsDeleteAll(0, "HedgeSlave_");
   DestroyDashboard();
   DestroyManualPanel();
   ForceDeleteAllBotObjects();
   Comment("");
   ChartRedraw(0);

   Slave_SaveMap();
   V3_CloseCachedDatabase();
   ChartRedraw(0);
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
   ulong timerNowMs = GetTickCount64();
   if(g_SlaveResetPendingAck && timerNowMs >= g_SlaveResetPendingAtMs && (timerNowMs - g_SlaveResetPendingAtMs) > 60000)
   {
      g_SlaveResetPendingAck = false;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(EmojiWarning(), " Slave pending reset ack expired after 60s; resuming authoritative Master baseline sync.");
   }

   if(g_SlavePanel.CheckResetRequest())
      g_SlaveDeferredResetClick = true;

   if(g_SlaveDeferredResetClick)
   {
      ulong nowMs = GetTickCount64();
      if(g_SlaveLastResetClickMs == 0 || nowMs < g_SlaveLastResetClickMs || nowMs - g_SlaveLastResetClickMs >= 1500)
      {
         double curEq = AccountInfoDouble(ACCOUNT_EQUITY);
         double curBal = AccountInfoDouble(ACCOUNT_BALANCE);
         if(AccountInfoInteger(ACCOUNT_LOGIN) <= 0 || curEq <= 0.0)
         {
            if(g_SlaveDeferredResetLogMs == 0 || nowMs < g_SlaveDeferredResetLogMs || (nowMs - g_SlaveDeferredResetLogMs) >= 15000)
            {
               g_SlaveDeferredResetLogMs = nowMs;
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                  Print(EmojiWarning(), " Slave reset queued: waiting for account equity sync (> 0.0) before rebaselining.");
            }
         }
         else
         {
            g_SlaveDeferredResetClick = false;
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
               g_SlaveStartEquity = curEq;
               g_SlaveStartBalance = (curBal > 0.0 ? curBal : curEq);
               if(g_SlaveHasCachedMasterState && g_SlaveCachedMasterState.master_current_equity > 0.0)
               {
                  g_SlaveMasterBaseEquity = g_SlaveCachedMasterState.master_current_equity;
                  GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveMasterBaseEq"), g_SlaveMasterBaseEquity);
               }
               g_SlaveResetPendingAck = true;
               g_SlaveResetPendingAtMs = nowMs;
               g_SlaveHasPersistedResetId = true;
               Slave_ResetAllLotCarries();
               if(!Slave_HasOpenSlavePositionsOrOrders())
                  Slave_ClearAllNetLegs();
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
   }

   HedgeState state;
   ZeroMemory(state);
   bool stateLoaded = false;

   if(Slave_IsBridgeEnabled())
   {
      Slave_PollIncomingBridgeSignals();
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
         Slave_ResetAllLotCarries();
         if(!Slave_HasOpenSlavePositionsOrOrders())
            Slave_ClearAllNetLegs();
         Slave_ClearStopFlagsForReset();
         Slave_SaveBaseline();
      }
      else
      {
         double curEq = AccountInfoDouble(ACCOUNT_EQUITY);
         double curBal = AccountInfoDouble(ACCOUNT_BALANCE);
         if(AccountInfoInteger(ACCOUNT_LOGIN) > 0 && curEq > 0.0)
         {
            g_SlaveResetPendingAck = false;
            g_SlaveLocalResetID = state.reset_id;
            g_SlaveStartEquity = curEq;
            g_SlaveStartBalance = (curBal > 0.0 ? curBal : curEq);
            Slave_SyncMasterBaseEquity(state, true);
            Slave_ResetAllLotCarries();
            if(!Slave_HasOpenSlavePositionsOrOrders())
               Slave_ClearAllNetLegs();
            Slave_ClearStopFlagsForReset();
            Slave_SaveBaseline();
            forceStateWrite = true;
         }
      }
   }

   if(stateLoaded || g_SlaveHasCachedMasterState)
   {
      if(stateLoaded)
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
       static ulong s_lastIntegrityMs = 0;
       ulong integrityNowMs = GetTickCount64();
       if(!g_SlaveDeferNetReconcile &&
          (s_lastIntegrityMs == 0 || integrityNowMs < s_lastIntegrityMs || (integrityNowMs - s_lastIntegrityMs) >= 1000))
       {
          s_lastIntegrityMs = integrityNowMs;
          Slave_VerifyCloseAndNetIntegrity();
       }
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
void Slave_MarkDirtyNetSymbol(const string sym)
{
   if(sym == "") return;
   for(int i = 0; i < ArraySize(g_SlaveDeferredNetSymbols); i++)
   {
      if(StringCompare(g_SlaveDeferredNetSymbols[i], sym, false) == 0)
         return;
   }
   int n = ArraySize(g_SlaveDeferredNetSymbols);
   ArrayResize(g_SlaveDeferredNetSymbols, n + 1, 16);
   g_SlaveDeferredNetSymbols[n] = sym;
}

bool Slave_IsDirtyNetSymbol(const string sym)
{
   for(int i = 0; i < ArraySize(g_SlaveDeferredNetSymbols); i++)
   {
      if(StringCompare(g_SlaveDeferredNetSymbols[i], sym, false) == 0)
         return true;
   }
   return false;
}

void Slave_FlushDeferredNetReconciles()
{
   int n = ArraySize(g_SlaveDeferredNetSymbols);
   if(n <= 0) return;
   string toFlush[];
   ArrayResize(toFlush, n);
   for(int i = 0; i < n; i++)
      toFlush[i] = g_SlaveDeferredNetSymbols[i];
   ArrayResize(g_SlaveDeferredNetSymbols, 0);
   for(int i = 0; i < n; i++)
   {
      if(toFlush[i] != "")
         Slave_ReconcileNetExposureForSymbol(toFlush[i], 0, "NetBatch");
   }
}

void Slave_PollIncomingBridgeSignals()
{
   if(!Slave_IsBridgeEnabled())
      return;

   string ch = Slave_GetChannelName();
   Slave_CheckProposals();

   bool prevDefer = g_SlaveDeferNetReconcile;
   g_SlaveDeferNetReconcile = Slave_InpUseNetExposureHedge;

   bool sqliteEnabled = Slave_IsSQLiteRuntimeEnabled();
   if(sqliteEnabled)
   {
      int processedSignals = 0;
      while(processedSignals < MBP_SLAVE_MAX_SQLITE_SIGNALS_PER_TIMER)
      {
         long signalRowId = -1;
         HedgeSignal sig;
         ZeroMemory(sig);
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

   g_SlaveDeferNetReconcile = prevDefer;
   if(!g_SlaveDeferNetReconcile)
      Slave_FlushDeferredNetReconciles();
}

void Slave_OnTick()
{
   if(!g_SlaveInitialized || BotSystemMode == BOT_MODE_MASTER)
      return;

   static ulong s_lastTickPollMs = 0;
   static ulong s_lastTickStopCheckMs = 0;
   ulong nowMs = GetTickCount64();

   if(Slave_IsBridgeEnabled() && (s_lastTickPollMs == 0 || nowMs < s_lastTickPollMs || (nowMs - s_lastTickPollMs) >= 50))
   {
      s_lastTickPollMs = nowMs;
      Slave_PollIncomingBridgeSignals();
   }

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
   double authStartEq = state.master_start_equity;
   double liveMasterEq = (state.master_current_equity > 0.0 ? state.master_current_equity : authStartEq);
   if(liveMasterEq <= 0.0 && authStartEq <= 0.0)
      return;

   double targetBase = g_SlaveMasterBaseEquity;
   if(forceReset)
   {
      targetBase = (liveMasterEq > 0.0 ? liveMasterEq : authStartEq);
   }
   else if(!g_SlaveResetPendingAck && authStartEq > 0.0)
   {
      // Always follow Master's authoritative reset/balance-adjusted baseline.
      targetBase = authStartEq;
   }
   else if(g_SlaveMasterBaseEquity <= 0.0)
   {
      targetBase = (authStartEq > 0.0 ? authStartEq : liveMasterEq);
   }

   if(targetBase > 0.0 && MathAbs(targetBase - g_SlaveMasterBaseEquity) >= 0.005)
   {
      g_SlaveMasterBaseEquity = targetBase;
      string ch = Slave_GetChannelName();
      GlobalVariableSet(Slave_AccountGVKey(ch, "SlaveMasterBaseEq"), g_SlaveMasterBaseEquity);
   }
   else if(g_SlaveMasterBaseEquity <= 0.0 && targetBase > 0.0)
   {
      g_SlaveMasterBaseEquity = targetBase;
   }
}

void Slave_RefreshPanelNow()
{
   HedgeState st;
   ZeroMemory(st);
   bool loaded = (Slave_IsBridgeEnabled() && Slave_LoadLatestMasterState(st));
   if(!loaded && g_SlaveHasCachedMasterState)
      st = g_SlaveCachedMasterState;
   if(loaded || g_SlaveHasCachedMasterState)
   {
      if(loaded)
         Slave_SyncMasterBaseEquity(st, false);
      st.master_pnl = Slave_GetLiveMasterEquityDelta(st);
      st.master_start_equity = (g_SlaveMasterBaseEquity > 0.0 ? g_SlaveMasterBaseEquity : st.master_start_equity);
   }
   st.slave_target_gain = Slave_GetEffectiveTargetGain(st);
   st.slave_pnl = Slave_GetLivePnL();
   g_SlavePanel.SetStatusText(BuildSlavePanelStatusText());
   g_SlavePanel.UpdateStats(st);
}

double Slave_GetMeasuredCommissionPerLot(const string sym)
{
   ulong nowMs = GetTickCount64();
   for(int i = 0; i < ArraySize(g_SlaveCommCache); i++)
   {
      if(StringCompare(g_SlaveCommCache[i].symbol, sym, false) == 0)
      {
         if(g_SlaveCommCache[i].cachedAtMs > 0 && nowMs >= g_SlaveCommCache[i].cachedAtMs &&
            (nowMs - g_SlaveCommCache[i].cachedAtMs) < 60000)
            return g_SlaveCommCache[i].roundTurnPerLot;
         break;
      }
   }

   double fallbackComm = MathMax(0.0, Slave_InpEstCommCost);
   double measured = fallbackComm;
   datetime toTime = TimeCurrent() + 60;
   datetime fromTime = (datetime)MathMax((long)0, (long)toTime - (30 * 86400));

   if(HistorySelect(fromTime, toTime))
   {
      int total = HistoryDealsTotal();
      double symInComm = 0.0, symInVol = 0.0, symOutComm = 0.0, symOutVol = 0.0;
      double allInComm = 0.0, allInVol = 0.0, allOutComm = 0.0, allOutVol = 0.0;
      int scanned = 0;

      for(int i = total - 1; i >= 0 && scanned < 400; i--)
      {
         ulong deal = HistoryDealGetTicket(i);
         if(deal == 0) continue;
         ENUM_DEAL_TYPE dt = (ENUM_DEAL_TYPE)HistoryDealGetInteger(deal, DEAL_TYPE);
         if(dt != DEAL_TYPE_BUY && dt != DEAL_TYPE_SELL) continue;
         double vol = HistoryDealGetDouble(deal, DEAL_VOLUME);
         if(vol <= 0.0) continue;
         double comm = MathAbs(HistoryDealGetDouble(deal, DEAL_COMMISSION));
         ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal, DEAL_ENTRY);
         string dSym = HistoryDealGetString(deal, DEAL_SYMBOL);
         bool matchSym = (sym != "" && StringCompare(dSym, sym, false) == 0);

         if(de == DEAL_ENTRY_IN)
         {
            allInComm += comm;
            allInVol += vol;
            if(matchSym) { symInComm += comm; symInVol += vol; }
         }
         else if(de == DEAL_ENTRY_OUT || de == DEAL_ENTRY_OUT_BY)
         {
            allOutComm += comm;
            allOutVol += vol;
            if(matchSym) { symOutComm += comm; symOutVol += vol; }
         }
         scanned++;
      }

      double inComm = (symInVol > 0.0 ? symInComm : allInComm);
      double inVol  = (symInVol > 0.0 ? symInVol  : allInVol);
      double outComm = (symOutVol > 0.0 ? symOutComm : allOutComm);
      double outVol  = (symOutVol > 0.0 ? symOutVol  : allOutVol);

      if(inVol > 0.0 && outVol > 0.0)
         measured = (inComm / inVol) + (outComm / outVol);
      else if(inVol > 0.0)
      {
         double inRate = inComm / inVol;
         if(inRate <= 0.0)
            measured = 0.0;
         else
            measured = (fallbackComm > 0.0 && inRate <= 0.65 * fallbackComm) ? (2.0 * inRate) : inRate;
      }
   }

   int cacheIdx = -1;
   for(int i = 0; i < ArraySize(g_SlaveCommCache); i++)
   {
      if(StringCompare(g_SlaveCommCache[i].symbol, sym, false) == 0)
      {
         cacheIdx = i;
         break;
      }
   }
   if(cacheIdx < 0)
   {
      cacheIdx = ArraySize(g_SlaveCommCache);
      ArrayResize(g_SlaveCommCache, cacheIdx + 1, 16);
      g_SlaveCommCache[cacheIdx].symbol = sym;
   }
   g_SlaveCommCache[cacheIdx].roundTurnPerLot = measured;
   g_SlaveCommCache[cacheIdx].cachedAtMs = nowMs;
   return measured;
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

double Slave_NormalizeVolumeNearest(double volume, double minVolume, double step)
{
   if(step <= 0.0) step = minVolume;
   if(step <= 0.0) step = 0.01;
   if(volume <= 0.0) return 0.0;

   int digits = Slave_VolumeDigitsFromStep(step);
   double normalized = MathRound(volume / step) * step;
   normalized = NormalizeDouble(normalized, digits);

   if(normalized < minVolume)
   {
      if(volume >= minVolume * 0.5)
         return NormalizeDouble(minVolume, digits);
      return 0.0;
   }
   return normalized;
}

double Slave_GetLotCarry(const string sym)
{
   for(int i = 0; i < ArraySize(g_SlaveLotCarries); i++)
   {
      if(StringCompare(g_SlaveLotCarries[i].symbol, sym, false) == 0)
         return g_SlaveLotCarries[i].carry;
   }
   return 0.0;
}

void Slave_SetLotCarry(const string sym, const double val)
{
   if(sym == "") return;
   for(int i = 0; i < ArraySize(g_SlaveLotCarries); i++)
   {
      if(StringCompare(g_SlaveLotCarries[i].symbol, sym, false) == 0)
      {
         g_SlaveLotCarries[i].carry = val;
         return;
      }
   }
   int n = ArraySize(g_SlaveLotCarries);
   ArrayResize(g_SlaveLotCarries, n + 1, 16);
   g_SlaveLotCarries[n].symbol = sym;
   g_SlaveLotCarries[n].carry = val;
}

void Slave_ResetAllLotCarries()
{
   ArrayResize(g_SlaveLotCarries, 0);
}

void Slave_LoadNetLegs()
{
   if(g_SlaveNetLegsFileName == "")
      g_SlaveNetLegsFileName = "HedgeNetLegs_" + Slave_GetChannelName() + ".bin";
   if(!FileIsExist(g_SlaveNetLegsFileName, FILE_COMMON))
   {
      ArrayResize(g_SlaveNetLegs, 0);
      return;
   }
   int h = FileOpen(g_SlaveNetLegsFileName, FILE_READ|FILE_BIN|FILE_COMMON);
   if(h == INVALID_HANDLE)
      return;
   ulong fileSize = FileSize(h);
   int recSize = (int)sizeof(SlaveNetLeg);
   if(fileSize == 0 || recSize <= 0 || (fileSize % (ulong)recSize) != 0)
   {
      ArrayResize(g_SlaveNetLegs, 0);
      FileClose(h);
      if(fileSize > 0)
         FileDelete(g_SlaveNetLegsFileName, FILE_COMMON);
      return;
   }
   int count = (int)(fileSize / (ulong)recSize);
   if(count < 0 || count > MBP_SLAVE_MAX_TRADE_LINKS)
   {
      ArrayResize(g_SlaveNetLegs, 0);
      FileClose(h);
      FileDelete(g_SlaveNetLegsFileName, FILE_COMMON);
      return;
   }
   ArrayResize(g_SlaveNetLegs, count);
   if(count > 0)
      FileReadArray(h, g_SlaveNetLegs);
   FileClose(h);
}

void Slave_SaveNetLegs()
{
   if(g_SlaveNetLegsFileName == "")
      g_SlaveNetLegsFileName = "HedgeNetLegs_" + Slave_GetChannelName() + ".bin";
   string tmpFile = g_SlaveNetLegsFileName + ".tmp";
   int h = FileOpen(tmpFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(h != INVALID_HANDLE)
   {
      if(ArraySize(g_SlaveNetLegs) > 0)
         FileWriteArray(h, g_SlaveNetLegs);
      FileFlush(h);
      FileClose(h);
      if(!FileMove(tmpFile, FILE_COMMON, g_SlaveNetLegsFileName, FILE_COMMON | FILE_REWRITE))
      {
         int hf = FileOpenRobust(g_SlaveNetLegsFileName, FILE_WRITE|FILE_BIN|FILE_COMMON);
         if(hf != INVALID_HANDLE)
         {
            if(ArraySize(g_SlaveNetLegs) > 0)
               FileWriteArray(hf, g_SlaveNetLegs);
            FileClose(hf);
         }
         if(FileIsExist(tmpFile, FILE_COMMON))
            FileDelete(tmpFile, FILE_COMMON);
      }
   }
}

int Slave_FindNetLegIndex(const ulong masterTicket)
{
   if(masterTicket == 0) return -1;
   for(int i = 0; i < ArraySize(g_SlaveNetLegs); i++)
   {
      if(g_SlaveNetLegs[i].masterTicket == masterTicket)
         return i;
   }
   return -1;
}

void Slave_UpsertNetLeg(const ulong masterTicket, const string mySym, const int masterType,
                        const double slaveLots, const double slPrice, const double tpPrice)
{
   if(masterTicket == 0 || mySym == "" || slaveLots <= 0.0) return;
   int idx = Slave_FindNetLegIndex(masterTicket);
   if(idx < 0)
   {
      idx = ArraySize(g_SlaveNetLegs);
      ArrayResize(g_SlaveNetLegs, idx + 1, 64);
      ZeroMemory(g_SlaveNetLegs[idx]);
   }
   g_SlaveNetLegs[idx].masterTicket = masterTicket;
   ArrayInitialize(g_SlaveNetLegs[idx].symbol, 0);
   StringToCharArray(mySym, g_SlaveNetLegs[idx].symbol, 0, ArraySize(g_SlaveNetLegs[idx].symbol));
   g_SlaveNetLegs[idx].masterType = masterType;
   g_SlaveNetLegs[idx].targetSlaveLots = slaveLots;
   g_SlaveNetLegs[idx].masterSlPrice = slPrice;
   g_SlaveNetLegs[idx].masterTpPrice = tpPrice;
   Slave_SaveNetLegs();
}

bool Slave_RemoveNetLeg(const ulong masterTicket, string &outSymbol)
{
   outSymbol = "";
   int idx = Slave_FindNetLegIndex(masterTicket);
   if(idx < 0) return false;
   outSymbol = CharArrayToString(g_SlaveNetLegs[idx].symbol);
   int s = ArraySize(g_SlaveNetLegs);
   for(int j = idx; j < s - 1; j++)
      g_SlaveNetLegs[j] = g_SlaveNetLegs[j + 1];
   ArrayResize(g_SlaveNetLegs, s - 1);
   Slave_SaveNetLegs();
   return true;
}

void Slave_ClearAllNetLegs()
{
   if(ArraySize(g_SlaveNetLegs) == 0) return;
   ArrayResize(g_SlaveNetLegs, 0);
   Slave_SaveNetLegs();
}

int Slave_CountNetLegsForSymbol(const string mySym)
{
   int count = 0;
   for(int i = 0; i < ArraySize(g_SlaveNetLegs); i++)
   {
      if(StringCompare(CharArrayToString(g_SlaveNetLegs[i].symbol), mySym, false) == 0)
         count++;
   }
   return count;
}

void Slave_ComputeNetDesiredForSymbol(const string mySym, double &outSignedLots,
                                      double &outSingleSl, double &outSingleTp, int &outLegCount)
{
   outSignedLots = 0.0;
   outSingleSl = 0.0;
   outSingleTp = 0.0;
   outLegCount = 0;
   for(int i = 0; i < ArraySize(g_SlaveNetLegs); i++)
   {
      if(StringCompare(CharArrayToString(g_SlaveNetLegs[i].symbol), mySym, false) != 0)
         continue;
      outLegCount++;
      // Master BUY (0) -> Slave SELL (-); Master SELL (1) -> Slave BUY (+)
      if(g_SlaveNetLegs[i].masterType == 1)
         outSignedLots += g_SlaveNetLegs[i].targetSlaveLots;
      else if(g_SlaveNetLegs[i].masterType == 0)
         outSignedLots -= g_SlaveNetLegs[i].targetSlaveLots;
      outSingleSl = g_SlaveNetLegs[i].masterSlPrice;
      outSingleTp = g_SlaveNetLegs[i].masterTpPrice;
   }
}

void Slave_ComputeMirrorSLTP(const string mySym, const ENUM_ORDER_TYPE slaveType,
                             const double masterSlPrice, const double masterTpPrice,
                             double &outSlaveSl, double &outSlaveTp)
{
   outSlaveSl = 0.0;
   outSlaveTp = 0.0;
   if(!Slave_InpCopyStopsToBroker || mySym == "")
      return;
   if(masterSlPrice <= 0.0 && masterTpPrice <= 0.0)
      return;

   int digits = (int)SymbolInfoInteger(mySym, SYMBOL_DIGITS);
   double point = SymbolInfoDouble(mySym, SYMBOL_POINT);
   if(point <= 0.0) point = 0.00001;
   long stopsLevelPts = SymbolInfoInteger(mySym, SYMBOL_TRADE_STOPS_LEVEL);
   double minStopDist = (double)(MathMax((long)0, stopsLevelPts) + 2) * point;
   double ask = SymbolInfoDouble(mySym, SYMBOL_ASK);
   double bid = SymbolInfoDouble(mySym, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) return;

   double spreadPrice = MathMax(point, ask - bid);
   double slBuffer = MathMax(2.0 * spreadPrice, 5.0 * point);

   if(slaveType == ORDER_TYPE_BUY)
   {
      // Master SELL -> Slave BUY: Master SL becomes Slave TP (exact); Master TP becomes Slave SL (buffered below)
      if(masterSlPrice > bid + minStopDist)
         outSlaveTp = NormalizeDouble(masterSlPrice, digits);
      if(masterTpPrice > 0.0)
      {
         double candSl = NormalizeDouble(masterTpPrice - slBuffer, digits);
         if(candSl > 0.0 && candSl < bid - minStopDist)
            outSlaveSl = candSl;
      }
   }
   else if(slaveType == ORDER_TYPE_SELL)
   {
      // Master BUY -> Slave SELL: Master SL becomes Slave TP (exact); Master TP becomes Slave SL (buffered above)
      if(masterSlPrice > 0.0 && masterSlPrice < ask - minStopDist)
         outSlaveTp = NormalizeDouble(masterSlPrice, digits);
      if(masterTpPrice > 0.0)
      {
         double candSl = NormalizeDouble(masterTpPrice + slBuffer, digits);
         if(candSl > ask + minStopDist)
            outSlaveSl = candSl;
      }
   }
}

void Slave_ModifyMirrorSLTP(const ulong masterTicket, const string mySym,
                            const double masterSlPrice, const double masterTpPrice)
{
   if(masterTicket == 0 || mySym == "")
      return;

   double point = SymbolInfoDouble(mySym, SYMBOL_POINT);
   if(point <= 0.0) point = 0.00001;

   if(Slave_InpUseNetExposureHedge)
   {
      int legIdx = Slave_FindNetLegIndex(masterTicket);
      if(legIdx >= 0)
      {
         g_SlaveNetLegs[legIdx].masterSlPrice = masterSlPrice;
         g_SlaveNetLegs[legIdx].masterTpPrice = masterTpPrice;
         Slave_SaveNetLegs();

         string legSym = CharArrayToString(g_SlaveNetLegs[legIdx].symbol);
         if(legSym == "") legSym = mySym;
         int legCount = 0;
         double signedLots = 0.0, singleSl = 0.0, singleTp = 0.0;
         Slave_ComputeNetDesiredForSymbol(legSym, signedLots, singleSl, singleTp, legCount);

         for(int i = PositionsTotal() - 1; i >= 0; i--)
         {
            ulong ticket = PositionGetTicket(i);
            if(!PositionSelectByTicket(ticket)) continue;
            if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic) continue;
            if(StringCompare(PositionGetString(POSITION_SYMBOL), legSym, false) != 0) continue;

            double curSl = PositionGetDouble(POSITION_SL);
            double curTp = PositionGetDouble(POSITION_TP);
            double newSl = 0.0, newTp = 0.0;
            if(legCount == 1)
            {
               ENUM_ORDER_TYPE pType = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
               Slave_ComputeMirrorSLTP(legSym, pType, singleSl, singleTp, newSl, newTp);
            }
            if(MathAbs(curSl - newSl) >= point || MathAbs(curTp - newTp) >= point)
            {
               if(!Trade.PositionModify(ticket, newSl, newTp))
               {
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
                     PrintFormat(EmojiWarning() + " Net mirror SL/TP modify skipped: ticket=%I64u sym=%s sl=%.5f tp=%.5f ret=%u",
                                 ticket, legSym, newSl, newTp, Trade.ResultRetcode());
               }
            }
         }
         return;
      }
   }

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong slaveTicket = PositionGetTicket(i);
      if(!PositionSelectByTicket(slaveTicket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic) continue;
      if(Slave_ResolveMasterTicketForOpenPosition(slaveTicket) != masterTicket) continue;

      string posSym = PositionGetString(POSITION_SYMBOL);
      ENUM_ORDER_TYPE pType = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      double newSl = 0.0, newTp = 0.0;
      Slave_ComputeMirrorSLTP(posSym, pType, masterSlPrice, masterTpPrice, newSl, newTp);
      double curSl = PositionGetDouble(POSITION_SL);
      double curTp = PositionGetDouble(POSITION_TP);
      if(MathAbs(curSl - newSl) >= point || MathAbs(curTp - newTp) >= point)
         Trade.PositionModify(slaveTicket, newSl, newTp);
   }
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
      Slave_ClearAllNetLegs();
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
      Slave_ClearAllNetLegs();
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

   if(Slave_InpUseNetExposureHedge && Slave_FindNetLegIndex(masterTicket) >= 0)
      return true;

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

   if(Slave_InpUseNetExposureHedge && Slave_CountNetLegsForSymbol(symbol) > 0)
      return true;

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

   if(Slave_InpUseNetExposureHedge)
   {
      for(int n = 0; n < ArraySize(g_SlaveNetLegs); n++)
      {
         string currentSymbol = CharArrayToString(g_SlaveNetLegs[n].symbol);
         if(currentSymbol == "") continue;
         bool exists = false;
         for(int j = 0; j < uniqueCount; j++)
         {
            if(StringCompare(activeSymbols[j], currentSymbol, false) == 0)
            {
               exists = true;
               break;
            }
         }
         if(exists) continue;
         ArrayResize(activeSymbols, uniqueCount + 1, 128);
         activeSymbols[uniqueCount] = currentSymbol;
         uniqueCount++;
      }
   }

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
   if(Slave_InpUseNetExposureHedge)
   {
      for(int n = 0; n < ArraySize(g_SlaveNetLegs); n++)
      {
         ulong mTkt = g_SlaveNetLegs[n].masterTicket;
         if(mTkt == 0 || count >= MBP_SLAVE_MAX_ACTIVE_TICKETS) continue;
         ArrayResize(tickets, count + 1, 128);
         tickets[count] = mTkt;
         count++;
      }
   }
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
      bool dup = false;
      for(int k = 0; k < count; k++)
      {
         if(tickets[k] == linkedMasterTicket) { dup = true; break; }
      }
      if(dup) continue;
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

   // Refresh live tick data for accurate entry, spread, and OrderCalcProfit valuation
   MqlTick liveTick;
   ZeroMemory(liveTick);
   SymbolInfoTick(mySym, liveTick);
   double ask = (liveTick.ask > 0.0) ? liveTick.ask : SymbolInfoDouble(mySym, SYMBOL_ASK);
   double bid = (liveTick.bid > 0.0) ? liveTick.bid : SymbolInfoDouble(mySym, SYMBOL_BID);
   double entryPrice = (slaveType == ORDER_TYPE_BUY) ? ask : bid;

   double baseRatio = state.slave_target_gain / state.master_target_risk;
   double liveMasterDelta = Slave_GetLiveMasterEquityDelta(state);
   double liveSlaveDelta  = Slave_GetLivePnL();
   double estComm = Slave_GetMeasuredCommissionPerLot(mySym);

   if(g_SlaveTargetStopHit || (state.slave_target_gain > 0.0 && liveSlaveDelta >= state.slave_target_gain))
      return -1.0;

   // Eliminate phantom entry-commission syncLag between Master open and Slave open
   double masterDelta = liveMasterDelta;
   double slaveDelta  = liveSlaveDelta;
   ulong snapNowMs = GetTickCount64();
   if(stageLabel == "estimated")
   {
      g_SlavePreOpenSnapMs = snapNowMs;
      g_SlavePreOpenSym = mySym;
      g_SlavePreOpenMasterDelta = liveMasterDelta;
      g_SlavePreOpenSlaveDelta = liveSlaveDelta;
   }
   else
   {
      if(g_SlavePreOpenSnapMs > 0 && snapNowMs >= g_SlavePreOpenSnapMs &&
         (snapNowMs - g_SlavePreOpenSnapMs) <= 8000 &&
         StringCompare(g_SlavePreOpenSym, mySym, false) == 0)
      {
         masterDelta = g_SlavePreOpenMasterDelta;
         slaveDelta  = g_SlavePreOpenSlaveDelta;
      }
      else
      {
         masterDelta = liveMasterDelta + (0.5 * estComm * MathMax(0.0, sig.lots));
      }
   }

   double point = SymbolInfoDouble(mySym, SYMBOL_POINT);
   if(point <= 0.0) point = 0.00001;
   double tickVal = SymbolInfoDouble(mySym, SYMBOL_TRADE_TICK_VALUE);
   if(tickVal <= 0.0) tickVal = SymbolInfoDouble(mySym, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickVal <= 0.0) tickVal = SymbolInfoDouble(mySym, SYMBOL_TRADE_TICK_VALUE_PROFIT);
   double tickSize = SymbolInfoDouble(mySym, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0) tickSize = point;

   double slaveDollarPerUnit = (tickSize > 0.0 && tickVal > 0.0) ? (tickVal / tickSize) : 0.0;
   double actualPhysicalDist = (sig.sl_dist_points > 0.0) ? (sig.sl_dist_points * point) : 0.0;
   double liveSpreadPrice = MathMax(0.0, ask - bid);

   // Exact 1.0-lot Slave gross value & spread cost via OrderCalcProfit (handles cross-currency & exit price)
   double exactGrossPerLot = 0.0;
   if(actualPhysicalDist > 0.0 && entryPrice > 0.0)
   {
      double targetExit = (slaveType == ORDER_TYPE_BUY)
                          ? (entryPrice + actualPhysicalDist)
                          : MathMax(point, entryPrice - actualPhysicalDist);
      double calcProfit = 0.0;
      if(OrderCalcProfit(slaveType, mySym, 1.0, entryPrice, targetExit, calcProfit) && MathAbs(calcProfit) > 0.0)
         exactGrossPerLot = MathAbs(calcProfit);
   }
   if(exactGrossPerLot <= 0.0 && actualPhysicalDist > 0.0 && slaveDollarPerUnit > 0.0)
      exactGrossPerLot = actualPhysicalDist * slaveDollarPerUnit;

   double spreadCostPerLot = -1.0;
   if(bid > 0.0 && ask > bid)
   {
      double spCalc = 0.0;
      if(OrderCalcProfit(ORDER_TYPE_BUY, mySym, 1.0, bid, ask, spCalc))
         spreadCostPerLot = MathAbs(spCalc);
   }
   if(spreadCostPerLot < 0.0)
      spreadCostPerLot = liveSpreadPrice * slaveDollarPerUnit;

   double frictionPerLot = spreadCostPerLot + estComm;

   // Dual-Outcome Closed-Loop Lot Controller (tracks drift across both Master DD and Master Profit outcomes)
   double idealSlavePnL = -baseRatio * masterDelta;
   double syncDrift = slaveDelta - idealSlavePnL; // negative = Slave behind parity; positive = Slave ahead
   double syncLag = -syncDrift;
   double userMaxAdj = Slave_ClampDouble(Slave_InpMaxSyncAdjustPct / 100.0, 0.02, 0.25);

   double masterGrossPerLot = (sig.lots > 0.0) ? (sig.risk_money / sig.lots) : exactGrossPerLot;
   double fullSlFric = 1.0;
   if(exactGrossPerLot > 0.0 && masterGrossPerLot > 0.0)
   {
      double slNetDenom = MathMax(0.75 * exactGrossPerLot, exactGrossPerLot - (2.0 * spreadCostPerLot) - estComm);
      fullSlFric = Slave_ClampDouble(((masterGrossPerLot + estComm) / masterGrossPerLot) * (exactGrossPerLot / slNetDenom), 1.0, 1.24);
   }

   double effectiveRatio = baseRatio;
   double nudge = 0.0;
   string outcomeTag = "DD";
   if(masterDelta < 0.0)
   {
      // Outcome A: Master in Drawdown (converge remaining Master risk -> remaining Slave gain target)
      double ddProgress = 0.0;
      if(state.master_target_risk > 0.0)
         ddProgress = Slave_ClampDouble((-masterDelta) / state.master_target_risk, 0.0, 1.0);
      if(state.master_risk_mode == 1 && state.master_stop_floor_eq > 0.0 &&
         state.master_current_equity > state.master_stop_floor_eq &&
         state.master_target_risk > 0.0)
      {
         double remTrail = state.master_current_equity - state.master_stop_floor_eq;
         double trailProg = Slave_ClampDouble(1.0 - (remTrail / state.master_target_risk), 0.0, 1.0);
         if(trailProg > ddProgress)
            ddProgress = trailProg;
      }

      double remMasterRisk = MathMax(0.20 * state.master_target_risk, state.master_target_risk + masterDelta);
      if(state.master_risk_mode == 1 && state.master_stop_floor_eq > 0.0 && state.master_current_equity > state.master_stop_floor_eq)
         remMasterRisk = MathMin(remMasterRisk, MathMax(0.20 * state.master_target_risk, state.master_current_equity - state.master_stop_floor_eq));
      double remSlaveGain = MathMax(0.0, state.slave_target_gain - slaveDelta);
      double reqRatio = (remMasterRisk > 0.0) ? (remSlaveGain / remMasterRisk) : baseRatio;

      double slopeWeight = Slave_ClampDouble(0.45 + 0.55 * ddProgress, 0.0, 1.0);
      double ratioMult = 1.0 + ((reqRatio / baseRatio) - 1.0) * slopeWeight;
      double lagFrac = (state.slave_target_gain > 0.0) ? (syncLag / state.slave_target_gain) : 0.0;
      double fricWeight = (MathAbs(lagFrac) > 0.02)
                          ? MathMax(ddProgress, Slave_ClampDouble(lagFrac * 2.5, 0.0, 1.0))
                          : ddProgress;
      double fricBlend = 1.0 + (fullSlFric - 1.0) * fricWeight;
      double combMult = Slave_ClampDouble(ratioMult * fricBlend, 1.0 - userMaxAdj, 1.0 + userMaxAdj);
      effectiveRatio = baseRatio * combMult;
      nudge = combMult - 1.0;
   }
   else
   {
      // Outcome B: Master Flat or in Profit (converge remaining Master profit -> remaining Slave loss budget)
      outcomeTag = "PROFIT";
      double masterProfitEndpoint = (state.master_target_profit > 0.0) ? state.master_target_profit : state.master_target_risk;
      double profitProgress = (masterProfitEndpoint > 0.0) ? Slave_ClampDouble(masterDelta / masterProfitEndpoint, 0.0, 1.0) : 0.0;
      double remMasterProfit = MathMax(0.20 * masterProfitEndpoint, masterProfitEndpoint - masterDelta);
      double idealSlaveAtProfitTarget = baseRatio * masterProfitEndpoint;
      double remSlaveLossBudget = MathMax(0.0, idealSlaveAtProfitTarget + slaveDelta);
      double reqProfitRatio = (remMasterProfit > 0.0) ? (remSlaveLossBudget / remMasterProfit) : baseRatio;

      double absLagFrac = (state.slave_target_gain > 0.0) ? MathAbs(syncLag / state.slave_target_gain) : 0.0;
      double slopeWeight = Slave_ClampDouble(MathMax(profitProgress, absLagFrac * 2.0), 0.15, 1.0);
      double ratioMult = 1.0 + ((reqProfitRatio / baseRatio) - 1.0) * slopeWeight;

      double profitFricTrim = 1.0;
      if(syncLag > 0.0 && profitProgress > 0.05 && exactGrossPerLot > 0.0 && frictionPerLot > 0.0)
      {
         double rawTrim = Slave_ClampDouble(exactGrossPerLot / (exactGrossPerLot + frictionPerLot), 0.86, 1.0);
         profitFricTrim = 1.0 - (1.0 - rawTrim) * Slave_ClampDouble(profitProgress + absLagFrac, 0.0, 1.0);
      }

      double combMult = Slave_ClampDouble(ratioMult * profitFricTrim, 1.0 - userMaxAdj, 1.0 + userMaxAdj);
      effectiveRatio = baseRatio * combMult;
      nudge = combMult - 1.0;
   }

   double rawLots = 0.0;
   double desiredTradeCash = sig.risk_money * effectiveRatio;
   if(Slave_InpUseExposureParity && sig.lots > 0.0)
   {
      if(exactGrossPerLot > 0.0 && sig.risk_money > 0.0)
      {
         // Exact OrderCalcProfit-to-OrderCalcProfit exposure parity across all quote currencies and exit prices
         rawLots = desiredTradeCash / exactGrossPerLot;
      }
      else if(slaveDollarPerUnit > 0.0)
      {
         double masterDollarPerUnit = sig.master_dollar_per_unit;
         if(masterDollarPerUnit <= 0.0 && sig.risk_money > 0.0 && actualPhysicalDist > 0.0)
            masterDollarPerUnit = sig.risk_money / (sig.lots * actualPhysicalDist);
         if(masterDollarPerUnit <= 0.0)
            masterDollarPerUnit = slaveDollarPerUnit;
         rawLots = sig.lots * effectiveRatio * (masterDollarPerUnit / slaveDollarPerUnit);
      }
      else
         return -1.0;
   }
   else
   {
      // Legacy risk-money sizing with fixed friction sign, bounded to prevent tight-SL blowup.
      if(exactGrossPerLot > 0.0)
      {
         double netGainPerLot = MathMax(0.85 * exactGrossPerLot, exactGrossPerLot - frictionPerLot);
         rawLots = desiredTradeCash / netGainPerLot;
      }
      else
      {
         if(sig.lots <= 0.0)
            return -1.0;
         rawLots = sig.lots * effectiveRatio;
      }
   }

   double minVolume = SymbolInfoDouble(mySym, SYMBOL_VOLUME_MIN);
   double maxVolume = SymbolInfoDouble(mySym, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(mySym, SYMBOL_VOLUME_STEP);
   if(step <= 0.0) step = minVolume;
   if(step <= 0.0) step = 0.01;

   bool commitCarry = (stageLabel == "executed");
   double carry = Slave_GetLotCarry(mySym);
   double targetLots = rawLots + carry;
   double totalLots = Slave_NormalizeVolumeNearest(targetLots, minVolume, step);
   if(totalLots < minVolume && rawLots >= (minVolume * 0.50))
      totalLots = minVolume;
   if(totalLots < minVolume)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat(EmojiWarning() + " Hedge sizing [%s] failed (below min lot): symbol=%s ticket=%I64u | raw_lots=%.6f carry=%.6f < min=%.4f (step=%.4f) | desired_cash=$%.2f (master_risk=$%.2f * eff_ratio=%.4f) | sl_pts=%.1f",
                     stageLabel, mySym, sig.ticket, rawLots, carry, minVolume, step,
                     desiredTradeCash, sig.risk_money, effectiveRatio, sig.sl_dist_points);
      return -1.0;
   }

   double fittedLots = Slave_FitLotsToMargin(mySym, slaveType, totalLots, minVolume, maxVolume, step, entryPrice);
   if(fittedLots < minVolume)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat(EmojiWarning() + " Hedge sizing [%s] failed (insufficient margin): symbol=%s ticket=%I64u | target_lots=%.4f min=%.4f | free_margin=$%.2f price=%.5f",
                     stageLabel, mySym, sig.ticket, totalLots, minVolume, AccountInfoDouble(ACCOUNT_MARGIN_FREE), entryPrice);
      return -1.0;
   }

   if(commitCarry && fittedLots >= minVolume)
      Slave_SetLotCarry(mySym, Slave_ClampDouble(targetLots - fittedLots, -step, step));

   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) PrintFormat(EmojiCalc() + " Hedge sizing [%s]: ticket=%I64u | mode=%s outcome=%s | master=%s %.2f -> slave=%s %.2f (raw=%.4f carry=%.4f effR=%.4f syncLag=$%.2f nudge=%.2f%%)",
               stageLabel, sig.ticket, (Slave_InpUseExposureParity ? "PARITY" : "RISK"), outcomeTag,
               Slave_SignalTypeToText(sig.type), sig.lots, Slave_OrderTypeToText(slaveType), fittedLots,
               rawLots, carry, effectiveRatio, syncLag, nudge * 100.0);
   return fittedLots;
}

bool Slave_OpenTrade(string sym, ENUM_ORDER_TYPE type, double lots, double masterSlPrice, double masterTpPrice, string comment, ulong masterTicket, ulong &slaveTicket, const bool applyMirrorSLTP)
{
   slaveTicket = 0;
   double price = (type == ORDER_TYPE_BUY) ? SymbolInfoDouble(sym, SYMBOL_ASK) : SymbolInfoDouble(sym, SYMBOL_BID);
   double slaveSl = 0.0, slaveTp = 0.0;
   if(applyMirrorSLTP)
      Slave_ComputeMirrorSLTP(sym, type, masterSlPrice, masterTpPrice, slaveSl, slaveTp);

   Trade.SetExpertMagicNumber(Slave_InpSlaveMagic);
   if(!Trade.PositionOpen(sym, type, lots, price, slaveSl, slaveTp, comment))
   {
      uint ret = Trade.ResultRetcode();
      if((slaveSl > 0.0 || slaveTp > 0.0) &&
         (ret == TRADE_RETCODE_INVALID_STOPS || ret == TRADE_RETCODE_INVALID_PRICE))
      {
         price = (type == ORDER_TYPE_BUY) ? SymbolInfoDouble(sym, SYMBOL_ASK) : SymbolInfoDouble(sym, SYMBOL_BID);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat(EmojiWarning() + " Mirror SL/TP rejected (ret=%u) for %s; retrying hedge open without broker SL/TP.", ret, sym);
         if(!Trade.PositionOpen(sym, type, lots, price, 0.0, 0.0, comment))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Hedge order failed: sym=%s side=%s lots=%.2f retcode=%u err=%d",
                        sym, Slave_OrderTypeToText(type), lots, Trade.ResultRetcode(), GetLastError());
            return false;
         }
      }
      else
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Hedge order failed: sym=%s side=%s lots=%.2f retcode=%u err=%d",
                     sym, Slave_OrderTypeToText(type), lots, ret, GetLastError());
         return false;
      }
   }

   slaveTicket = Trade.ResultOrder();
   if(slaveTicket == 0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Hedge order opened, but no slave ticket was returned for master %I64u.", masterTicket);
      return false;
   }

   if(masterTicket > 0)
      Slave_AddLink(slaveTicket, masterTicket);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiShield(), " Hedge child opened. Linked slave #", slaveTicket, " to master #", masterTicket);
   return true;
}

bool Slave_OpenLinkedHedgeTrades(string sym, ENUM_ORDER_TYPE type, double totalLots, double masterSlPrice, double masterTpPrice, string comment, ulong masterTicket)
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
      if(!Slave_OpenTrade(sym, type, chunk, masterSlPrice, masterTpPrice, comment, masterTicket, slaveTicket, Slave_InpCopyStopsToBroker))
      {
         if(ArraySize(openedTickets) == 0)
         {
            Slave_SendFeedback(masterTicket, MBP_FEEDBACK_ACTION_FAIL, Slave_GetCloseReasonNote(MBP_CLOSE_REASON_OPEN_FAILURE));
         }
         else
         {
            for(int i = 0; i < ArraySize(openedTickets); i++)
               Slave_CloseTrackedPosition(openedTickets[i], masterTicket, MBP_FEEDBACK_ACTION_FAIL, MBP_CLOSE_REASON_OPEN_FAILURE);
            Slave_SendFeedback(masterTicket, MBP_FEEDBACK_ACTION_FAIL, Slave_GetCloseReasonNote(MBP_CLOSE_REASON_OPEN_FAILURE));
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

int Slave_FindCloseBackoffSlot(const string sym, const bool createIfMissing)
{
   for(int i = 0; i < ArraySize(g_SlaveCloseBackoffs); i++)
   {
      if(StringCompare(g_SlaveCloseBackoffs[i].symbol, sym, false) == 0)
         return i;
   }
   if(!createIfMissing)
      return -1;
   int idx = ArraySize(g_SlaveCloseBackoffs);
   ArrayResize(g_SlaveCloseBackoffs, idx + 1, 16);
   g_SlaveCloseBackoffs[idx].symbol = sym;
   g_SlaveCloseBackoffs[idx].retryAfterMs = 0;
   g_SlaveCloseBackoffs[idx].lastWarnMs = 0;
   g_SlaveCloseBackoffs[idx].lastRetcode = 0;
   return idx;
}

bool Slave_IsMarketClosedRetcode(const uint ret)
{
   return (ret == TRADE_RETCODE_MARKET_CLOSED ||
           ret == TRADE_RETCODE_TRADE_DISABLED ||
           ret == TRADE_RETCODE_CONNECTION);
}

void Slave_RecordCloseAttempt(const string sym, const bool ok, const uint retcode)
{
   if(sym == "") return;
   int slot = Slave_FindCloseBackoffSlot(sym, true);
   if(slot < 0) return;
   ulong nowMs = GetTickCount64();
   if(ok)
   {
      g_SlaveCloseBackoffs[slot].retryAfterMs = 0;
      g_SlaveCloseBackoffs[slot].lastRetcode = 0;
      return;
   }
   bool isClosed = Slave_IsMarketClosedRetcode(retcode);
   ulong backoffMs = isClosed ? 60000 : 2000;
   g_SlaveCloseBackoffs[slot].retryAfterMs = nowMs + backoffMs;
   g_SlaveCloseBackoffs[slot].lastRetcode = retcode;
   if(isClosed &&
      (g_SlaveCloseBackoffs[slot].lastWarnMs == 0 ||
       nowMs < g_SlaveCloseBackoffs[slot].lastWarnMs ||
       (nowMs - g_SlaveCloseBackoffs[slot].lastWarnMs) >= 300000))
   {
      g_SlaveCloseBackoffs[slot].lastWarnMs = nowMs;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat(EmojiWarning() + " [SlaveClose] Market closed/disabled for %s (ret=%u); pausing close retries for 60s until market reopens.",
                     sym, retcode);
   }
}

bool Slave_IsSymbolCloseBackedOff(const string sym)
{
   if(sym == "") return false;
   ulong nowMs = GetTickCount64();
   long tradeMode = SymbolInfoInteger(sym, SYMBOL_TRADE_MODE);
   if(tradeMode == SYMBOL_TRADE_MODE_DISABLED)
   {
      Slave_RecordCloseAttempt(sym, false, TRADE_RETCODE_TRADE_DISABLED);
      return true;
   }
   int slot = Slave_FindCloseBackoffSlot(sym, false);
   if(slot < 0) return false;
   if(g_SlaveCloseBackoffs[slot].retryAfterMs > 0 &&
      nowMs < g_SlaveCloseBackoffs[slot].retryAfterMs)
      return true;
   return false;
}

bool Slave_ReconcileNetExposureForSymbol(const string mySym, const ulong triggerMasterTicket, const string comment)
{
   if(mySym == "" || !SymbolSelect(mySym, true))
      return false;

   double minVolume = SymbolInfoDouble(mySym, SYMBOL_VOLUME_MIN);
   double maxVolume = SymbolInfoDouble(mySym, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(mySym, SYMBOL_VOLUME_STEP);
   if(step <= 0.0) step = (minVolume > 0.0 ? minVolume : 0.01);
   if(minVolume <= 0.0) minVolume = step;
   double point = SymbolInfoDouble(mySym, SYMBOL_POINT);
   if(point <= 0.0) point = 0.00001;

   double desiredSigned = 0.0, singleSl = 0.0, singleTp = 0.0;
   int legCount = 0;
   Slave_ComputeNetDesiredForSymbol(mySym, desiredSigned, singleSl, singleTp, legCount);

   bool wantBuy = (desiredSigned >= 0.0);
   double desiredMag = Slave_NormalizeVolumeNearest(MathAbs(desiredSigned), minVolume, step);
   if(MathAbs(desiredSigned) < minVolume * 0.50)
      desiredMag = 0.0;

   // Close opposite-side positions first to immediately eliminate opposing spread/commission/swap.
   double currentBuy = 0.0, currentSell = 0.0;
   ulong buyTickets[], sellTickets[];
   double buyVols[], sellVols[];
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tkt = PositionGetTicket(i);
      if(!PositionSelectByTicket(tkt)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic) continue;
      if(StringCompare(PositionGetString(POSITION_SYMBOL), mySym, false) != 0) continue;

      double v = PositionGetDouble(POSITION_VOLUME);
      long pType = PositionGetInteger(POSITION_TYPE);
      if(pType == POSITION_TYPE_BUY)
      {
         int n = ArraySize(buyTickets);
         ArrayResize(buyTickets, n + 1, 16);
         ArrayResize(buyVols, n + 1, 16);
         buyTickets[n] = tkt;
         buyVols[n] = v;
         currentBuy += v;
      }
      else if(pType == POSITION_TYPE_SELL)
      {
         int n = ArraySize(sellTickets);
         ArrayResize(sellTickets, n + 1, 16);
         ArrayResize(sellVols, n + 1, 16);
         sellTickets[n] = tkt;
         sellVols[n] = v;
         currentSell += v;
      }
   }

   // Close opposite-side positions
   bool closeOk = true;
   bool marketClosedAbort = false;
   if(wantBuy || desiredMag <= 0.0)
   {
      for(int s = 0; s < ArraySize(sellTickets); s++)
      {
         bool cOk = Trade.PositionClose(sellTickets[s]);
         uint cRet = Trade.ResultRetcode();
         Slave_RecordCloseAttempt(mySym, cOk, cRet);
         if(cOk)
            Slave_RemoveLink(sellTickets[s]);
         else
         {
            closeOk = false;
            if(Slave_IsMarketClosedRetcode(cRet))
            {
               marketClosedAbort = true;
               break;
            }
         }
      }
      currentSell = 0.0;
   }
   if(!marketClosedAbort && (!wantBuy || desiredMag <= 0.0))
   {
      for(int b = 0; b < ArraySize(buyTickets); b++)
      {
         bool cOk = Trade.PositionClose(buyTickets[b]);
         uint cRet = Trade.ResultRetcode();
         Slave_RecordCloseAttempt(mySym, cOk, cRet);
         if(cOk)
            Slave_RemoveLink(buyTickets[b]);
         else
         {
            closeOk = false;
            if(Slave_IsMarketClosedRetcode(cRet))
            {
               marketClosedAbort = true;
               break;
            }
         }
      }
      currentBuy = 0.0;
   }

   if(marketClosedAbort || desiredMag <= 0.0)
      return closeOk;

   ENUM_ORDER_TYPE targetSide = wantBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double currentSame = wantBuy ? currentBuy : currentSell;
   double diff = desiredMag - currentSame;
   double tol = step * 0.5;
   bool openOk = true;

   // Reduce excess volume on the same side (prefer exact linked master ticket / exact volume match first)
   if(diff < -tol)
   {
      double toClose = Slave_NormalizeVolumeDown(MathAbs(diff), minVolume, step);
      int posCount = wantBuy ? ArraySize(buyTickets) : ArraySize(sellTickets);

      // Pass 1: Close exact matching linked-master ticket(s) or exact volume match before partial-closing larger tickets
      for(int i = 0; i < posCount && toClose >= minVolume; i++)
      {
         ulong tkt = wantBuy ? buyTickets[i] : sellTickets[i];
         if(tkt == 0) continue;
         double vol = wantBuy ? buyVols[i] : sellVols[i];
         bool exactMasterMatch = (triggerMasterTicket > 0 && Slave_GetLinkedMaster(tkt) == triggerMasterTicket && vol <= toClose + tol);
         bool exactVolMatch = (MathAbs(vol - toClose) <= tol);
         if(!exactMasterMatch && !exactVolMatch) continue;
         if(!PositionSelectByTicket(tkt))
         {
            if(wantBuy) buyTickets[i] = 0; else sellTickets[i] = 0;
            continue;
         }
         bool cOk = Trade.PositionClose(tkt);
         uint cRet = Trade.ResultRetcode();
         Slave_RecordCloseAttempt(mySym, cOk, cRet);
         if(cOk)
         {
            Slave_RemoveLink(tkt);
            toClose = MathMax(0.0, toClose - vol);
            if(wantBuy) buyTickets[i] = 0; else sellTickets[i] = 0;
         }
         else
         {
            closeOk = false;
            if(Slave_IsMarketClosedRetcode(cRet))
            {
               marketClosedAbort = true;
               break;
            }
         }
      }

      // Pass 2: General reduction / partial-close fallback on remaining open tickets
      for(int i = 0; i < posCount && toClose >= minVolume && !marketClosedAbort; i++)
      {
         ulong tkt = wantBuy ? buyTickets[i] : sellTickets[i];
         if(tkt == 0) continue;
         double vol = wantBuy ? buyVols[i] : sellVols[i];
         if(!PositionSelectByTicket(tkt)) continue;
         if(vol <= toClose + tol)
         {
            bool cOk = Trade.PositionClose(tkt);
            uint cRet = Trade.ResultRetcode();
            Slave_RecordCloseAttempt(mySym, cOk, cRet);
            if(cOk)
            {
               Slave_RemoveLink(tkt);
               toClose = MathMax(0.0, toClose - vol);
            }
            else
            {
               closeOk = false;
               if(Slave_IsMarketClosedRetcode(cRet))
               {
                  marketClosedAbort = true;
                  break;
               }
            }
         }
         else
         {
            double rem = vol - toClose;
            if(rem < minVolume)
            {
               // Closing partial would leave sub-min dust: close full and reopen desired remainder.
               bool cOk = Trade.PositionClose(tkt);
               uint cRet = Trade.ResultRetcode();
               Slave_RecordCloseAttempt(mySym, cOk, cRet);
               if(cOk)
               {
                  Slave_RemoveLink(tkt);
                  double reopenVol = Slave_NormalizeVolumeNearest(rem, minVolume, step);
                  if(reopenVol >= minVolume)
                  {
                     ulong newTkt = 0;
                     openOk = Slave_OpenTrade(mySym, targetSide, reopenVol, singleSl, singleTp, comment, triggerMasterTicket, newTkt, (Slave_InpCopyStopsToBroker && legCount == 1));
                  }
                  toClose = 0.0;
               }
               else
               {
                  closeOk = false;
                  if(Slave_IsMarketClosedRetcode(cRet))
                  {
                     marketClosedAbort = true;
                     break;
                  }
               }
            }
            else
            {
               double chunkClose = Slave_NormalizeVolumeDown(toClose, minVolume, step);
               if(chunkClose >= minVolume)
               {
                  bool cOk = Trade.PositionClosePartial(tkt, chunkClose);
                  uint cRet = Trade.ResultRetcode();
                  Slave_RecordCloseAttempt(mySym, cOk, cRet);
                  if(cOk)
                     toClose = MathMax(0.0, toClose - chunkClose);
                  else
                  {
                     closeOk = false;
                     if(Slave_IsMarketClosedRetcode(cRet))
                     {
                        marketClosedAbort = true;
                        break;
                     }
                  }
               }
            }
         }
      }
   }
   // Open additional volume on the target side
   else if(diff > tol)
   {
      double remaining = Slave_NormalizeVolumeNearest(diff, minVolume, step);
      while(remaining >= minVolume)
      {
         double chunk = MathMin(maxVolume, remaining);
         chunk = Slave_NormalizeVolumeDown(chunk, minVolume, step);
         if(chunk < minVolume) break;
         ulong newTkt = 0;
         if(!Slave_OpenTrade(mySym, targetSide, chunk, singleSl, singleTp, comment, triggerMasterTicket, newTkt, (Slave_InpCopyStopsToBroker && legCount == 1)))
         {
            openOk = false;
            break;
         }
         remaining = Slave_NormalizeVolumeDown(remaining - chunk, minVolume, step);
      }
   }

   // Sync Broker Mirror SL/TP: active ONLY when opted-in AND legCount == 1; clear otherwise.
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tkt = PositionGetTicket(i);
      if(!PositionSelectByTicket(tkt)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic) continue;
      if(StringCompare(PositionGetString(POSITION_SYMBOL), mySym, false) != 0) continue;

      double curSl = PositionGetDouble(POSITION_SL);
      double curTp = PositionGetDouble(POSITION_TP);
      double newSl = 0.0, newTp = 0.0;
      if(Slave_InpCopyStopsToBroker && legCount == 1)
      {
         ENUM_ORDER_TYPE pType = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
         Slave_ComputeMirrorSLTP(mySym, pType, singleSl, singleTp, newSl, newTp);
      }
      if(MathAbs(curSl - newSl) >= point || MathAbs(curTp - newTp) >= point)
         Trade.PositionModify(tkt, newSl, newTp);
   }
   return (openOk && closeOk);
}

void Slave_QueuePendingCloseMasterTicket(const ulong masterTicket)
{
   if(masterTicket == 0) return;
   for(int i = 0; i < ArraySize(g_SlavePendingCloseMasterTickets); i++)
   {
      if(g_SlavePendingCloseMasterTickets[i] == masterTicket)
         return;
   }
   int n = ArraySize(g_SlavePendingCloseMasterTickets);
   ArrayResize(g_SlavePendingCloseMasterTickets, n + 1, 32);
   g_SlavePendingCloseMasterTickets[n] = masterTicket;
}

void Slave_RemovePendingCloseMasterTicket(const ulong masterTicket)
{
   int s = ArraySize(g_SlavePendingCloseMasterTickets);
   for(int i = 0; i < s; i++)
   {
      if(g_SlavePendingCloseMasterTickets[i] == masterTicket)
      {
         for(int j = i; j < s - 1; j++)
            g_SlavePendingCloseMasterTickets[j] = g_SlavePendingCloseMasterTickets[j + 1];
         ArrayResize(g_SlavePendingCloseMasterTickets, s - 1);
         return;
      }
   }
}

void Slave_PruneClosedLinksFromMap()
{
   int s = ArraySize(TradeMap);
   if(s <= 0) return;
   int writeIdx = 0;
   for(int i = 0; i < s; i++)
   {
      ulong sTkt = TradeMap[i].slaveTicket;
      if(sTkt > 0 && PositionSelectByTicket(sTkt) &&
         PositionGetInteger(POSITION_MAGIC) == Slave_InpSlaveMagic)
      {
         if(writeIdx != i)
            TradeMap[writeIdx] = TradeMap[i];
         writeIdx++;
      }
   }
   if(writeIdx != s)
   {
      ArrayResize(TradeMap, writeIdx);
      Slave_SaveMap();
   }
}

void Slave_RetryPendingCloses()
{
   int n = ArraySize(g_SlavePendingCloseMasterTickets);
   if(n <= 0) return;
   ulong copy[];
   ArrayResize(copy, n);
   for(int i = 0; i < n; i++)
      copy[i] = g_SlavePendingCloseMasterTickets[i];
   for(int i = 0; i < n; i++)
      Slave_CloseLinkedSlaveTradesByMaster(copy[i], MBP_FEEDBACK_ACTION_ACK, MBP_CLOSE_REASON_MASTER_CLOSE);
}

void Slave_VerifyCloseAndNetIntegrity()
{
   Slave_RetryPendingCloses();

   static ulong s_lastPruneMs = 0;
   ulong nowMs = GetTickCount64();
   if(s_lastPruneMs == 0 || nowMs < s_lastPruneMs || (nowMs - s_lastPruneMs) >= 10000)
   {
      s_lastPruneMs = nowMs;
      Slave_PruneClosedLinksFromMap();
   }

   if(!Slave_InpUseNetExposureHedge)
      return;

   string syms[];
   int symCount = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tkt = PositionGetTicket(i);
      if(!PositionSelectByTicket(tkt)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic) continue;
      string ps = PositionGetString(POSITION_SYMBOL);
      if(ps == "") continue;
      bool found = false;
      for(int k = 0; k < symCount; k++)
         if(StringCompare(syms[k], ps, false) == 0) { found = true; break; }
      if(!found)
      {
         ArrayResize(syms, symCount + 1, 16);
         syms[symCount++] = ps;
      }
   }
   for(int n = 0; n < ArraySize(g_SlaveNetLegs); n++)
   {
      string ls = CharArrayToString(g_SlaveNetLegs[n].symbol);
      if(ls == "") continue;
      bool found = false;
      for(int k = 0; k < symCount; k++)
         if(StringCompare(syms[k], ls, false) == 0) { found = true; break; }
      if(!found)
      {
         ArrayResize(syms, symCount + 1, 16);
         syms[symCount++] = ls;
      }
   }

   for(int s = 0; s < symCount; s++)
   {
      string sym = syms[s];
      double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
      double minVol = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      if(step <= 0.0) step = (minVol > 0.0 ? minVol : 0.01);
      double tol = step * 0.5;

      double desiredSigned = 0.0, singleSl = 0.0, singleTp = 0.0;
      int legCount = 0;
      Slave_ComputeNetDesiredForSymbol(sym, desiredSigned, singleSl, singleTp, legCount);

      double liveBuy = 0.0, liveSell = 0.0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong tkt = PositionGetTicket(i);
         if(!PositionSelectByTicket(tkt)) continue;
         if(PositionGetInteger(POSITION_MAGIC) != Slave_InpSlaveMagic) continue;
         if(StringCompare(PositionGetString(POSITION_SYMBOL), sym, false) != 0) continue;
         long pType = PositionGetInteger(POSITION_TYPE);
         double v = PositionGetDouble(POSITION_VOLUME);
         if(pType == POSITION_TYPE_BUY) liveBuy += v;
         else if(pType == POSITION_TYPE_SELL) liveSell += v;
      }

      double liveSigned = liveBuy - liveSell;
      bool oppositeExists = (liveBuy > tol && liveSell > tol);
      if(oppositeExists || MathAbs(liveSigned - desiredSigned) > tol)
      {
         if(Slave_IsSymbolCloseBackedOff(sym))
            continue;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat(EmojiShield() + " [NetIntegrity] Reconciling %s: live=%.2f (B=%.2f/S=%.2f) vs desired=%.2f (legs=%d)",
                        sym, liveSigned, liveBuy, liveSell, desiredSigned, legCount);
         Slave_ReconcileNetExposureForSymbol(sym, 0, "NetIntegrity");
      }
   }
}

bool Slave_CloseTrackedPosition(ulong slaveTicket, ulong masterTicket, int feedbackAction, int reasonCode)
{
   if(slaveTicket == 0)
      return false;

   if(!PositionSelectByTicket(slaveTicket))
      return false;

   string posSym = PositionGetString(POSITION_SYMBOL);
   if(Slave_IsSymbolCloseBackedOff(posSym))
      return false;

   bool closed = Trade.PositionClose(slaveTicket);
   Slave_RecordCloseAttempt(posSym, closed, Trade.ResultRetcode());
   if(!closed)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Slave close request failed: slave=%I64u master=%I64u err=%d",
                  slaveTicket, masterTicket, GetLastError());
      return false;
   }

   Slave_RemoveLink(slaveTicket);
   return true;
}

void Slave_CloseLinkedSlaveTradesByMaster(ulong masterTicket, int feedbackAction, int reasonCode)
{
   if(masterTicket == 0)
      return;

   int matches = 0;
   bool anyFailed = false;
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
      if(!Slave_CloseTrackedPosition(slaveTicket, masterTicket, feedbackAction, reasonCode))
         anyFailed = true;
   }

   if(anyFailed)
   {
      Slave_QueuePendingCloseMasterTicket(masterTicket);
      return;
   }

   Slave_RemovePendingCloseMasterTicket(masterTicket);
   if(feedbackAction == MBP_FEEDBACK_ACTION_ACK && !Slave_HasFeedbackState(masterTicket))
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
      if(Slave_InpUseNetExposureHedge)
      {
         if(g_SlaveDeferNetReconcile && Slave_IsDirtyNetSymbol(mySym))
            Slave_FlushDeferredNetReconciles();
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat(EmojiShield() + " Hedge open [NET]: master %s %.2f -> slave %s %.2f | ticket=%I64u | symbol=%s",
                        Slave_SignalTypeToText(sig.type), sig.lots, Slave_OrderTypeToText(slaveType), myLots, sig.ticket, mySym);
         Slave_UpsertNetLeg(sig.ticket, mySym, sig.type, myLots, sig.master_sl_price, sig.master_tp_price);
         if(Slave_ReconcileNetExposureForSymbol(mySym, sig.ticket, finalCmt))
            g_SlaveLastProcessedMasterTicket = sig.ticket;
         else
         {
            string rollbackSym = "";
            Slave_RemoveNetLeg(sig.ticket, rollbackSym);
            Slave_ReconcileNetExposureForSymbol(mySym, sig.ticket, finalCmt);
            Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_FAIL, Slave_GetCloseReasonNote(MBP_CLOSE_REASON_OPEN_FAILURE));
         }
      }
      else
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Hedge open: executed master %s -> slave %s | ticket=%I64u | symbol=%s | lots=%.2f",
                     Slave_SignalTypeToText(sig.type), Slave_OrderTypeToText(slaveType), sig.ticket, mySym, myLots);
         if(Slave_OpenLinkedHedgeTrades(mySym, slaveType, myLots, sig.master_sl_price, sig.master_tp_price, finalCmt, sig.ticket))
            g_SlaveLastProcessedMasterTicket = sig.ticket;
      }
      Slave_RefreshPanelNow();
   }
   else if(sig.action == 2)
   {
      if(Slave_InpUseNetExposureHedge)
      {
         string legSym = "";
         if(Slave_RemoveNetLeg(sig.ticket, legSym))
         {
            if(legSym == "") legSym = mySym;
            if(g_SlaveDeferNetReconcile)
            {
               Slave_MarkDirtyNetSymbol(legSym);
               if(!Slave_HasFeedbackState(sig.ticket))
                  Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_ACK, Slave_GetCloseReasonNote(MBP_CLOSE_REASON_MASTER_CLOSE));
            }
            else
            {
               bool recOk = Slave_ReconcileNetExposureForSymbol(legSym, sig.ticket, "NetReconcile");
               if(recOk && !Slave_HasFeedbackState(sig.ticket))
                  Slave_SendFeedback(sig.ticket, MBP_FEEDBACK_ACTION_ACK, Slave_GetCloseReasonNote(MBP_CLOSE_REASON_MASTER_CLOSE));
            }
            Slave_RefreshPanelNow();
            return;
         }
      }
      Slave_CloseLinkedSlaveTradesByMaster(sig.ticket, MBP_FEEDBACK_ACTION_ACK, MBP_CLOSE_REASON_MASTER_CLOSE);
      Slave_RefreshPanelNow();
   }
   else if(sig.action == 3)
   {
      if(Slave_InpUseNetExposureHedge && g_SlaveDeferNetReconcile)
      {
         int legIdx = Slave_FindNetLegIndex(sig.ticket);
         if(legIdx >= 0)
         {
            g_SlaveNetLegs[legIdx].masterSlPrice = sig.master_sl_price;
            g_SlaveNetLegs[legIdx].masterTpPrice = sig.master_tp_price;
            Slave_SaveNetLegs();
            string legSym = CharArrayToString(g_SlaveNetLegs[legIdx].symbol);
            Slave_MarkDirtyNetSymbol(legSym != "" ? legSym : mySym);
            return;
         }
      }
      Slave_ModifyMirrorSLTP(sig.ticket, mySym, sig.master_sl_price, sig.master_tp_price);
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

   bool prevDefer = g_SlaveDeferNetReconcile;
   g_SlaveDeferNetReconcile = Slave_InpUseNetExposureHedge;
   int processCount = MathMin(total, maxSignals);
   for(int i = 0; i < processCount; i++)
   {
      if(pending[i].time_msc > g_SlaveLastProcessedTime)
         g_SlaveLastProcessedTime = pending[i].time_msc;
      Slave_ProcessSignal(pending[i]);
   }
   g_SlaveDeferNetReconcile = prevDefer;
   if(!g_SlaveDeferNetReconcile)
      Slave_FlushDeferredNetReconciles();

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
   sig.master_dollar_per_unit = prop.master_dollar_per_unit;
   sig.master_sl_price = prop.master_sl_price;
   sig.master_tp_price = prop.master_tp_price;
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

