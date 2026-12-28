#ifndef __MULTIBOTPRO_CHARTFACTORY_MQH__
#define __MULTIBOTPRO_CHARTFACTORY_MQH__

#include "MultiBotPro_Defines.mqh"
#include "MultiBotPro_HeikenAshi.mqh"
#include "MultiBotPro_CustomTime.mqh"
#include "MultiBotPro_RenkoV3Engine.mqh"

class CChartFactory : public CObject
{
private:
   string              m_symbol;
   string              m_customSymbol;
   ENUM_MBP_CHART_MODE m_chartType;
   int                 m_historyDays;
   long                m_chartID;
   bool                m_isPrepared;
   CHeikenAshiEngine   m_heikenAshi;
   CCustomTimeEngine   m_customTime;
   CRenkoV3Engine      m_renko;
   bool                m_externalRenko;
   bool                m_handedOffToWorker;
   bool                m_reclaimingFromWorker;
   ulong               m_lastLevels;
   ulong               m_lastWorkerStartFailLogMs;
   string              m_levelsSignature;

   bool StartRenkoV3Engine(const int daysBack, const bool rebuild, const bool preserveReady)
   {
      if(!MBP_OwnsCustomSymbol(m_customSymbol)) return false;
      const string key = MBP_RenkoV3CheckpointPath(m_customSymbol, daysBack);
      const datetime now = TimeCurrent();
      const datetime start = InpRenkoV3FixedStart > 0 ? InpRenkoV3FixedStart
                             : (InpRenkoV3TickHistory
                                ? (datetime)(now - (long)daysBack * 86400)
                                : MBP_ResolveTradingDaysStart(m_symbol, daysBack, now));
      const int minBricks = (InpRenkoV3FixedStart == 0 && !InpRenkoV3TickHistory && ATR_Period > 0) ? (ATR_Period + 1) : 0;
      m_renko.SetChartId(m_chartID);
      m_renko.SetPreviewIntervalMs((ulong)MBP_Speed_PreviewPublishMs());
      return (start < now &&
              m_renko.Start(m_symbol, m_customSymbol, key, start,
                            InpRenkoV3TickHistory, rebuild, InpRenkoV3Wicks,
                            InpRenkoV3Preview, InpRenkoV3Sizing, InpRenkoV3Size,
                            InpRenkoV3ATRTimeframe, InpRenkoV3ATRPeriod, preserveReady, minBricks));
   }

   void Level(const string key, const double price, const color ink,
              const string caption, const string tooltip)
   {
      if(price <= 0) return;
      string name = "SP.V3.Live." + key;
      if(ObjectFind(m_chartID, name) < 0)
         ObjectCreate(m_chartID, name, OBJ_HLINE, 0, 0, price);
      ObjectSetDouble(m_chartID, name, OBJPROP_PRICE, price);
      ObjectSetInteger(m_chartID, name, OBJPROP_COLOR, ink);
      ObjectSetInteger(m_chartID, name, OBJPROP_STYLE, STYLE_DASH);
      ObjectSetInteger(m_chartID, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(m_chartID, name, OBJPROP_HIDDEN, false);
      ObjectSetString(m_chartID, name, OBJPROP_TOOLTIP, tooltip);
   }

   void SyncBrokerLevels()
   {
      if(MBP_IsTerminalUiPriorityActive()) return;
      if(m_chartID <= 0 || ChartSymbol(m_chartID) != m_customSymbol)
         m_chartID = FindChartBySymbol(m_customSymbol);
      if(m_chartID <= 0 || GetTickCount64() - m_lastLevels < 1000) return;
      m_lastLevels = GetTickCount64();
      if(ChartSymbol(m_chartID) != m_customSymbol) return;
      string signature = IntegerToString(m_chartID);
      for(int i = PositionsTotal()-1; i >= 0; --i)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         signature += StringFormat("|%I64u:%.10f:%.10f:%.10f", ticket,
              PositionGetDouble(POSITION_PRICE_OPEN), PositionGetDouble(POSITION_SL), PositionGetDouble(POSITION_TP));
      }
      if(signature == m_levelsSignature) return;
      m_levelsSignature = signature;
      ChartSetInteger(m_chartID, CHART_SHOW_BID_LINE, true);
      ChartSetInteger(m_chartID, CHART_SHOW_ASK_LINE, true);
      ChartSetInteger(m_chartID, CHART_MODE, CHART_CANDLES);
      ObjectsDeleteAll(m_chartID, "SP.V3.Live.");
      for(int i = PositionsTotal()-1; i >= 0; --i)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         string key = IntegerToString((long)ticket);
         bool buy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
         double volume = PositionGetDouble(POSITION_VOLUME);
         double open = PositionGetDouble(POSITION_PRICE_OPEN);
         double sl = PositionGetDouble(POSITION_SL);
         double tp = PositionGetDouble(POSITION_TP);
         string direction = buy ? "BUY" : "SELL";
         string summary = StringFormat("Synaptix Prime | %s | %s | %.2f lots | Open %.8f | SL %.8f | TP %.8f",
                                       direction, m_symbol, volume, open, sl, tp);
         Level(key+".entry",open,buy ? clrDeepSkyBlue : clrOrange,direction,summary+" | Entry");
         Level(key+".sl",sl,clrTomato,"SL",summary+" | Stop loss");
         Level(key+".tp",tp,clrLimeGreen,"TP",summary+" | Take profit");
      }
   }

   bool ResolveRenkoTradeBarTime(const datetime tradeTime,
                                const double tradePrice,
                                datetime &barTime)
   {
      barTime = 0;
      if(tradeTime <= 0 || tradePrice <= 0.0 || m_customSymbol == "")
         return false;

      int seedShift = iBarShift(m_customSymbol, PERIOD_M1, tradeTime, false);
      int totalBars = Bars(m_customSymbol, PERIOD_M1);
      if(seedShift < 0 || totalBars <= 0)
         return false;

      // Renko V3 packs multiple bricks that complete in one broker minute
      // into neighboring M1 slots. A deal timestamp can fall between those
      // chart-bar times, so prefer a nearby brick whose price range contains
      // the actual fill rather than anchoring to the raw deal timestamp.
      int firstShift = MathMax(0, seedShift - 12);
      int count = MathMin(25, totalBars - firstShift);
      if(count <= 0)
         return false;

      MqlRates bars[];
      ArraySetAsSeries(bars, true);
      if(CopyRates(m_customSymbol, PERIOD_M1, firstShift, count, bars) != count)
         return false;

      double tick = SymbolInfoDouble(m_customSymbol, SYMBOL_TRADE_TICK_SIZE);
      if(tick <= 0.0)
         tick = SymbolInfoDouble(m_customSymbol, SYMBOL_POINT);
      double tolerance = tick > 0.0 ? tick * 0.5 : 0.0;
      bool haveBest = false;
      bool bestContainsPrice = false;
      double bestTimeDistance = 1.0e100;
      double bestPriceDistance = 1.0e100;

      for(int i=0; i<count; ++i)
      {
         if(bars[i].time <= 0 || bars[i].high <= 0.0 || bars[i].low <= 0.0)
            continue;
         bool containsPrice = (tradePrice >= bars[i].low - tolerance &&
                               tradePrice <= bars[i].high + tolerance);
         double priceDistance = containsPrice ? 0.0
                              : MathMin(MathAbs(tradePrice - bars[i].low),
                                        MathAbs(tradePrice - bars[i].high));
         double timeDistance = MathAbs((double)bars[i].time - (double)tradeTime);
         bool better = !haveBest ||
                       (containsPrice && !bestContainsPrice) ||
                       (containsPrice == bestContainsPrice && timeDistance < bestTimeDistance) ||
                       (containsPrice == bestContainsPrice && timeDistance == bestTimeDistance &&
                        priceDistance < bestPriceDistance);
         if(better)
         {
            haveBest = true;
            bestContainsPrice = containsPrice;
            bestTimeDistance = timeDistance;
            bestPriceDistance = priceDistance;
            barTime = bars[i].time;
         }
      }
      return haveBest && barTime > 0;
   }

public:
   void DrawClosedTrade(const ulong positionId, const ulong dealTicket,
                        const datetime entryTime, const double entryPrice,
                        const datetime exitTime, const double exitPrice,
                        const double volume, const bool buy,
                        const double netProfit, const double spreadPoints,
                        const string comment)
   {
      if(m_chartType != MBP_CHART_RENKO_V3 || positionId == 0 || dealTicket == 0 ||
         entryTime <= 0 || exitTime <= 0 || entryPrice <= 0.0 || exitPrice <= 0.0)
         return;
      if(m_chartID <= 0 || ChartSymbol(m_chartID) != m_customSymbol)
         m_chartID = FindChartBySymbol(m_customSymbol);
      if(m_chartID <= 0 || ChartSymbol(m_chartID) != m_customSymbol)
         return;

      datetime entryBarTime = 0;
      datetime exitBarTime = 0;
      if(!ResolveRenkoTradeBarTime(entryTime, entryPrice, entryBarTime) ||
         !ResolveRenkoTradeBarTime(exitTime, exitPrice, exitBarTime))
         return;

      string name = StringFormat("SP.V3.History.%I64d.%I64u", positionId, dealTicket);
      if(ObjectFind(m_chartID, name) >= 0)
         return;
      datetime drawExit = exitBarTime > entryBarTime ? exitBarTime : entryBarTime + 60;
      if(!ObjectCreate(m_chartID, name, OBJ_TREND, 0, entryBarTime, entryPrice, drawExit, exitPrice))
         return;

      string direction = buy ? "BUY" : "SELL";
      string resultText = netProfit >= 0.0 ? "PROFIT" : "LOSS";
      int digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      string tooltip = StringFormat("Synaptix Prime | %s %s | Position %I64u | %.2f lots\nEntry %s at %.*f\nExit %s at %.*f\nNet P/L %s%.2f\nEntry spread sampled at fill: %.1f points\n%s",
                                    resultText, direction, positionId, volume,
                                    TimeToString(entryTime, TIME_DATE|TIME_SECONDS), digits, entryPrice,
                                    TimeToString(exitTime, TIME_DATE|TIME_SECONDS), digits, exitPrice,
                                    netProfit >= 0.0 ? "+" : "", netProfit, spreadPoints,
                                    comment);
      ObjectSetInteger(m_chartID, name, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(m_chartID, name, OBJPROP_COLOR,
                       netProfit > 0.0 ? clrLimeGreen : (netProfit < 0.0 ? clrTomato : clrSilver));
      ObjectSetInteger(m_chartID, name, OBJPROP_STYLE, STYLE_SOLID);
      ObjectSetInteger(m_chartID, name, OBJPROP_WIDTH, 2);
      ObjectSetInteger(m_chartID, name, OBJPROP_BACK, false);
      ObjectSetInteger(m_chartID, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(m_chartID, name, OBJPROP_SELECTED, false);
      ObjectSetInteger(m_chartID, name, OBJPROP_HIDDEN, false);
      ObjectSetInteger(m_chartID, name, OBJPROP_ZORDER, 4);
      ObjectSetString(m_chartID, name, OBJPROP_TOOLTIP, tooltip);
   }

public:
   CChartFactory() : m_chartType(MBP_CHART_STANDARD), m_historyDays(5),
                     m_chartID(0), m_isPrepared(false), m_externalRenko(false),
                     m_handedOffToWorker(false), m_reclaimingFromWorker(false),
                     m_lastLevels(0), m_lastWorkerStartFailLogMs(0) {}

   void Init(const string symbol, const ENUM_MBP_CHART_MODE type,
             const string suffix, const int value = 0, const int historyDays = 5,
             const datetime fixedStart = 0)
   {
      m_symbol = symbol;
      m_chartType = type;
      m_historyDays = MathMax(1, historyDays);
      m_chartID = 0;
      m_isPrepared = false;
      m_externalRenko = false;
      m_handedOffToWorker = false;
      m_reclaimingFromWorker = false;
      m_lastWorkerStartFailLogMs = 0;

      string actualSuffix = suffix;
      if(actualSuffix != "" && StringSubstr(actualSuffix, 0, 1) != "_" &&
         StringSubstr(actualSuffix, 0, 1) != ".")
         actualSuffix = "_" + actualSuffix;
      if(actualSuffix == "")
      {
         if(m_chartType == MBP_CHART_HEIKEN_ASHI) actualSuffix = "_HA";
         else if(m_chartType == MBP_CHART_CUSTOM_TIME) actualSuffix = "_CT";
      }

      m_customSymbol = (m_chartType == MBP_CHART_STANDARD)
                       ? m_symbol
                       : MBP_TerminalScopedCustomSymbolName(m_symbol, actualSuffix);
      if(m_chartType == MBP_CHART_RENKO_V3)
         m_customSymbol = MBP_RenkoV3OutputSymbol(m_symbol);

      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
         m_heikenAshi.Init(m_symbol, m_customSymbol, PERIOD_M1, m_historyDays, fixedStart);
      else if(m_chartType == MBP_CHART_CUSTOM_TIME)
         m_customTime.Init(m_symbol, m_customSymbol, value, m_historyDays, fixedStart);
   }

   bool EnsureStartupShell(const int openAttempts = 5, const bool openChart = true)
   {
      if(m_chartType == MBP_CHART_STANDARD)
         return true;
      if((m_chartType == MBP_CHART_RENKO_V3 ||
          m_chartType == MBP_CHART_CUSTOM_TIME ||
          m_chartType == MBP_CHART_HEIKEN_ASHI) && IsParallelWorkerMode())
      {
         if(!EnsureCustomSymbol(m_symbol, m_customSymbol))
            return false;
         m_chartID = IsSelfSymbolCustomChart() ? ChartID() : FindChartBySymbol(m_customSymbol);
         if(m_chartID > 0 && !m_externalRenko)
         {
            ChartSetInteger(m_chartID, CHART_MODE, CHART_CANDLES);
            ChartSetInteger(m_chartID, CHART_SHOW_BID_LINE, true);
            ChartSetInteger(m_chartID, CHART_SHOW_ASK_LINE, true);
            ChartSetInteger(m_chartID, CHART_FOREGROUND, false);
         }
         BindChartToEngine();
         return SymbolSelect(m_customSymbol, true);
      }
      if(!EnsureCustomSymbol(m_symbol, m_customSymbol))
         return false;
      if(openChart)
         EnsureChartOpen(openAttempts);
      else
         m_chartID = (ChartSymbol(0) == m_customSymbol) ? ChartID() : 0;
      BindChartToEngine();
      return true;
   }

   bool PrepareStartup(const int openAttempts = 5,
                       const int historyAttempts = 5,
                       const bool openChart = true)
   {
      if(m_chartType == MBP_CHART_STANDARD) return true;
      if(m_isPrepared && HasUsableHistory())
      {
         EnsureStartupShell(openAttempts, openChart);
         return true;
      }
      if(!EnsureStartupShell(openAttempts, openChart))
         return false;

      bool success = true;
      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
         success = m_heikenAshi.PrepareStartup(m_historyDays);
      else if(m_chartType == MBP_CHART_CUSTOM_TIME)
         success = m_customTime.PrepareStartup(m_historyDays);
      else if(m_chartType == MBP_CHART_RENKO_V3)
         success = BuildHistory(m_historyDays);

      if(!success && !IsHistoryPending())
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[ChartFactory] Startup preparation failed for ", m_customSymbol,
                  " (", EnumToString(m_chartType), ")");
         m_isPrepared = false;
         return false;
      }
      if(!HasUsableHistory() && !IsHistoryPending())
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[ChartFactory] Engine returned without publishing bars: source=",
                  m_symbol, " custom=", m_customSymbol,
                  " type=", EnumToString(m_chartType));
         m_isPrepared = false;
         return false;
      }
      if(IsHistoryPending())
      {
         m_isPrepared = false;
         return true;
      }

      m_isPrepared = true;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
         Print("[ChartFactory] Custom chart ready: source=", m_symbol,
               " custom=", m_customSymbol, " type=", EnumToString(m_chartType));
      if(m_chartID > 0) ChartRedraw(m_chartID);
      return true;
   }

   bool BuildHistory(const int daysBack)
   {
      if(m_chartType == MBP_CHART_STANDARD) return true;
      int historyDays = (daysBack > 0 ? daysBack : m_historyDays);
      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
      {
         if(!m_heikenAshi.Started())
            m_heikenAshi.PrepareStartup(historyDays);
         m_heikenAshi.Pump();
         return m_heikenAshi.Ready();
      }
      if(m_chartType == MBP_CHART_CUSTOM_TIME)
      {
         if(!m_customTime.Started())
            m_customTime.PrepareStartup(historyDays);
         m_customTime.Pump();
         return m_customTime.Ready();
      }
      if(m_chartType == MBP_CHART_RENKO_V3)
      {
         if(!OwnsRenkoV3Producer())
            return HasUsableHistory();
         const bool rebuild = m_reclaimingFromWorker ? false : InpRenkoV3ForceRebuild;
         if(!StartRenkoV3Engine(historyDays, rebuild, m_reclaimingFromWorker))
            return false;
         m_reclaimingFromWorker = false;
         m_renko.Pump();
         return m_renko.Ready();
      }
      return false;
   }

   bool IsHistoryPending()
   {
      if(m_chartType == MBP_CHART_RENKO_V3) return !HasUsableHistory();
      if(m_chartType == MBP_CHART_HEIKEN_ASHI) return !m_heikenAshi.Ready();
      if(m_chartType == MBP_CHART_CUSTOM_TIME) return !m_customTime.Ready();
      return false;
   }

   bool OwnsSyntheticProducer() const
   {
      if(m_chartType == MBP_CHART_RENKO_V3) return OwnsRenkoV3Producer();
      return (m_chartType == MBP_CHART_CUSTOM_TIME || m_chartType == MBP_CHART_HEIKEN_ASHI);
   }

   bool IsSyntheticReady() const
   {
      if(m_chartType == MBP_CHART_RENKO_V3) return IsRenkoV3Ready();
      if(m_chartType == MBP_CHART_CUSTOM_TIME) return m_customTime.Ready();
      if(m_chartType == MBP_CHART_HEIKEN_ASHI) return m_heikenAshi.Ready();
      return true;
   }

   void ProcessSyntheticPump()
   {
      if(m_chartType == MBP_CHART_RENKO_V3)
      {
         if(!OwnsRenkoV3Producer())
            return;
         SyncBrokerLevels();
         if(m_renko.Started())
            m_renko.Pump();
         else
            BuildHistory(m_historyDays);
         return;
      }
      if(m_chartType == MBP_CHART_CUSTOM_TIME)
      {
         SyncBrokerLevels();
         if(m_customTime.Started())
            m_customTime.Pump();
         else
            BuildHistory(m_historyDays);
         return;
      }
      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
      {
         SyncBrokerLevels();
         if(m_heikenAshi.Started())
            m_heikenAshi.Pump();
         else
            BuildHistory(m_historyDays);
         return;
      }
   }

   bool ProcessSyntheticLiveTick(const MqlTick &tick)
   {
      if(m_chartType == MBP_CHART_RENKO_V3)
         return ProcessLiveTick(tick);
      if(m_chartType == MBP_CHART_CUSTOM_TIME)
      {
         SyncBrokerLevels();
         if(!m_customTime.Started())
            return false;
         return m_customTime.ProcessLiveTick(tick);
      }
      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
      {
         SyncBrokerLevels();
         if(!m_heikenAshi.Started())
            return false;
         return m_heikenAshi.ProcessLiveTick(tick);
      }
      return false;
   }

   void ProcessTick(const MqlTick &tick)
   {
      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
         m_heikenAshi.ProcessTick(tick);
      else if(m_chartType == MBP_CHART_CUSTOM_TIME)
         m_customTime.ProcessTick(tick);
   }

   int ProcessTickBatch(const MqlTick &ticks[], const int startIndex, const int count)
   {
      if(m_chartType == MBP_CHART_STANDARD || count <= 0 || startIndex < 0)
         return 0;
      int processed = 0;
      int limit = MathMin(count, ArraySize(ticks) - startIndex);
      for(int i = 0; i < limit; i++)
      {
         ProcessTick(ticks[startIndex + i]);
         processed++;
      }
      return processed;
   }

   bool IsHandedOffToWorker() const { return m_handedOffToWorker; }
   void MarkHandedOffToWorker() { m_handedOffToWorker = true; }
   bool CanHandoffToWorker() const
   {
      return (m_chartType == MBP_CHART_RENKO_V3 && !m_externalRenko &&
              !IsParallelWorkerMode() && !m_handedOffToWorker &&
              m_renko.Started() && m_renko.Ready());
   }

   bool PauseForWorkerHandoff()
   {
      if(m_chartType != MBP_CHART_RENKO_V3 || IsParallelWorkerMode() || m_externalRenko)
         return false;
      if(!m_renko.HandoffPause())
         return false;
      m_handedOffToWorker = true;
      return true;
   }

   void ResumeFromWorkerHandoff()
   {
      if(m_chartType != MBP_CHART_RENKO_V3 || IsParallelWorkerMode() || m_externalRenko)
         return;
      if(m_handedOffToWorker)
      {
         m_handedOffToWorker = false;
         m_reclaimingFromWorker = true;
      }
   }

   void ProcessWorkerRenkoTimer()
   {
      if(m_chartType != MBP_CHART_RENKO_V3 || !IsParallelWorkerMode() || m_externalRenko)
         return;
      SyncBrokerLevels();
      const bool isOwner = MBP_IsRenkoV3WorkerOwner(m_customSymbol, ChartID());
      if(isOwner)
      {
         if(!m_renko.Started())
         {
            if(!StartRenkoV3Engine(m_historyDays, false, true))
            {
               const ulong nowMs = GetTickCount64();
               if(m_lastWorkerStartFailLogMs == 0 || (nowMs >= m_lastWorkerStartFailLogMs && nowMs - m_lastWorkerStartFailLogMs >= 10000))
               {
                  m_lastWorkerStartFailLogMs = nowMs;
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                     Print("[Renko V3] Worker chart ", ChartID(), " waiting to start live producer for ",
                           m_symbol, " -> ", m_customSymbol,
                           " (owns_symbol=", (MBP_OwnsCustomSymbol(m_customSymbol) ? "true" : "false"),
                           ", last_error=", GetLastError(), ").");
               }
               return;
            }
            m_lastWorkerStartFailLogMs = 0;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print("[Renko V3] Worker chart ", ChartID(), " started live producer for ",
                     m_symbol, " -> ", m_customSymbol, ".");
         }
         if(m_renko.Started())
            m_renko.Pump();
      }
      else if(m_renko.Started())
      {
         m_renko.HandoffPause();
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print("[Renko V3] Worker chart ", ChartID(), " paused live producer for ",
                  m_symbol, " -> ", m_customSymbol, " (ownership revoked).");
      }
   }

   void ProcessTimer(const MqlTick &tick, const bool hasLiveTick)
   {
      if(m_chartType == MBP_CHART_RENKO_V3)
      {
         if(m_externalRenko)
            return;
         if(OwnsRenkoV3Producer())
         {
            SyncBrokerLevels();
            if(m_renko.Started())
               m_renko.Pump();
            else
               BuildHistory(m_historyDays);
            return;
         }
         if(IsParallelWorkerMode())
         {
            ProcessWorkerRenkoTimer();
            return;
         }
         if(m_handedOffToWorker)
            return;
         return;
      }
      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
      {
         SyncBrokerLevels();
         if(!m_heikenAshi.Started())
            BuildHistory(m_historyDays);
         else if(hasLiveTick && m_heikenAshi.Ready())
            m_heikenAshi.ProcessLiveTick(tick);
         else
            m_heikenAshi.Pump();
         return;
      }
      if(m_chartType == MBP_CHART_CUSTOM_TIME)
      {
         SyncBrokerLevels();
         if(!m_customTime.Started())
            BuildHistory(m_historyDays);
         else if(hasLiveTick && m_customTime.Ready())
            m_customTime.ProcessLiveTick(tick);
         else
            m_customTime.Pump();
         return;
      }
   }

   bool ProcessLiveTick(const MqlTick &tick)
   {
      if(!OwnsRenkoV3Producer())
         return false;
      SyncBrokerLevels();
      if(!m_renko.Started())
         return BuildHistory(m_historyDays);
      return m_renko.ProcessLiveTick(tick);
   }

   void ProcessTimer()
   {
      MqlTick emptyTick;
      ZeroMemory(emptyTick);
      ProcessTimer(emptyTick, false);
   }

   void Deinit()
   {
      m_isPrepared = false;
      if(m_chartType != MBP_CHART_STANDARD && m_chartID > 0)
      {
         if(m_chartType == MBP_CHART_RENKO_V3) ObjectsDeleteAll(m_chartID, "SP.V3.");
         else if(m_chartType == MBP_CHART_CUSTOM_TIME || m_chartType == MBP_CHART_HEIKEN_ASHI)
            ObjectsDeleteAll(m_chartID, "SP.V3.Live.");
         DestroyIndicatorOverlayForChart(m_chartID);
         DeleteBoxObjectsForChart(m_chartID);
      }
      if(m_chartType == MBP_CHART_HEIKEN_ASHI) m_heikenAshi.Deinit();
      else if(m_chartType == MBP_CHART_CUSTOM_TIME) m_customTime.Deinit();
      else if(m_chartType == MBP_CHART_RENKO_V3)
      {
         if(IsParallelWorkerMode())
         {
            if(!m_externalRenko)
            {
               m_renko.Stop();
               if(MBP_IsRenkoV3WorkerOwner(m_customSymbol, ChartID()))
                  MBP_ClearRenkoV3OwnerChartId(m_customSymbol);
               if(!G_CoordinatorReloading && m_chartID > 0 && m_chartID != ChartID() &&
                  StringCompare(ChartSymbol(m_chartID), m_customSymbol, false) == 0)
                  ChartClose(m_chartID);
            }
         }
         else
         {
            if(!(G_CoordinatorReloading && m_handedOffToWorker))
               MBP_ClearRenkoV3OwnerChartId(m_customSymbol);
            m_renko.Stop();
         }
      }
   }

   void RefreshNativeVisuals(const bool allowFullRedraw = false)
   {
      SyncNativeVisuals(allowFullRedraw);
   }

   void DrawVisuals(const long magic)
   {
      if(m_chartType != MBP_CHART_STANDARD)
         SyncNativeVisuals(false);
   }

   bool GetBar(const int shift, SMBPCustomBar &outBar)
   {
      if(m_chartType == MBP_CHART_HEIKEN_ASHI)
         return m_heikenAshi.GetBar(shift, outBar);
      if(m_chartType == MBP_CHART_CUSTOM_TIME)
         return m_customTime.GetBar(shift, outBar);
      if(m_chartType == MBP_CHART_RENKO_V3)
         return GetStandardBar(m_customSymbol, shift, outBar, PERIOD_M1);
      return GetStandardBar(m_symbol, shift, outBar);
   }

   string GetCustomSymbol() { return m_customSymbol; }
   ENUM_MBP_CHART_MODE GetChartType() { return m_chartType; }
   long GetChartID() { return m_chartID; }
   bool IsExternalRenko() const { return m_externalRenko; }
   bool IsSelfSymbolCustomChart() const { return (StringCompare(ChartSymbol(0), m_customSymbol, false) == 0); }
   bool OwnsRenkoV3Producer() const { return (m_chartType == MBP_CHART_RENKO_V3 && !m_externalRenko && !m_handedOffToWorker); }
   bool IsRenkoV3Ready() const { return (m_chartType != MBP_CHART_RENKO_V3 || m_externalRenko || m_renko.Ready()); }

private:
   bool EnsureCustomSymbol(const string base, const string custom)
   {
      if(SymbolInfoInteger(custom, SYMBOL_CUSTOM))
      {
         const string group = MBP_TerminalCustomSymbolGroup();
         const string path = SymbolInfoString(custom, SYMBOL_PATH);
         if(StringFind("\\" + path + "\\", "\\" + group + "\\") < 0)
         {
            m_externalRenko = m_chartType == MBP_CHART_RENKO_V3 && MBP_RenkoV3ExternalSymbol(custom);
            return m_externalRenko && SymbolSelect(custom, true);
         }
      }
      if(!SymbolInfoInteger(custom, SYMBOL_CUSTOM))
      {
         ResetLastError();
         if(!CustomSymbolCreate(custom, MBP_TerminalCustomSymbolGroup(), base))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
               Print("[ChartFactory] CustomSymbolCreate failed for ", custom,
                     " Error: ", _LastError);
            return false;
         }
      }
      CustomSymbolSetInteger(custom, SYMBOL_DIGITS, (int)SymbolInfoInteger(base, SYMBOL_DIGITS));
      CustomSymbolSetDouble(custom, SYMBOL_POINT, SymbolInfoDouble(base, SYMBOL_POINT));
      CustomSymbolSetDouble(custom, SYMBOL_TRADE_TICK_SIZE, SymbolInfoDouble(base, SYMBOL_TRADE_TICK_SIZE));
      if(m_chartType != MBP_CHART_RENKO_V3 && !MBP_ResetCustomSymbolForEngineRevision(custom))
         return false;
      return SymbolSelect(custom, true);
   }

   bool EnsureChartOpen(const int maxAttempts = 5)
   {
      long previousChartID = m_chartID;
      m_chartID = (ChartSymbol(0) == m_customSymbol) ? ChartID() : FindChartBySymbol(m_customSymbol);
      if(m_chartID <= 0)
      {
         ResetLastError();
         long openedChartID = ChartOpen(m_customSymbol, PERIOD_M1);
         if(openedChartID > 0) m_chartID = openedChartID;
      }
      if(m_chartID <= 0) return false;

      if(m_externalRenko)
         return true;
      CloseDuplicateChartsForSymbol(m_customSymbol, m_chartID);
      if(ChartPeriod(m_chartID) != PERIOD_M1)
         ChartSetSymbolPeriod(m_chartID, m_customSymbol, PERIOD_M1);
      if(m_chartID != previousChartID)
      {
         ApplyChartStyles(m_chartID);
         ChartSetInteger(m_chartID, CHART_MODE, CHART_CANDLES);
         ChartSetInteger(m_chartID, CHART_SHOW_BID_LINE, true);
         ChartSetInteger(m_chartID, CHART_SHOW_ASK_LINE, true);
         ChartSetInteger(m_chartID, CHART_FOREGROUND, false);
      }
      return true;
   }

   void BindChartToEngine()
   {
      if(m_chartType == MBP_CHART_HEIKEN_ASHI) m_heikenAshi.SetChartID(m_chartID);
      else if(m_chartType == MBP_CHART_CUSTOM_TIME) m_customTime.SetChartID(m_chartID);
      else if(m_chartType == MBP_CHART_RENKO_V3) m_renko.SetChartId(m_chartID);
   }

   bool HasUsableHistory()
   {
      if(m_chartType == MBP_CHART_STANDARD) return true;
      if(m_chartType == MBP_CHART_RENKO_V3 && OwnsRenkoV3Producer())
         return m_renko.Ready();
      if(m_chartType == MBP_CHART_RENKO_V3 && !m_externalRenko && !MBP_RenkoV3FeedReady(m_customSymbol))
         return false;
      if(m_chartType == MBP_CHART_CUSTOM_TIME && !m_customTime.Ready())
         return false;
      if(m_chartType == MBP_CHART_HEIKEN_ASHI && !m_heikenAshi.Ready())
         return false;
      if(!SymbolInfoInteger(m_customSymbol, SYMBOL_CUSTOM)) return false;
      MqlRates rates[];
      ResetLastError();
      return (CopyRates(m_customSymbol, PERIOD_M1, 0, 1, rates) > 0 &&
              ArraySize(rates) > 0 && rates[0].time > 0 &&
              rates[0].open > 0.0 && rates[0].close > 0.0);
   }

   long FindChartBySymbol(const string symbol)
   {
      for(long chart = ChartFirst(); chart >= 0; chart = ChartNext(chart))
         if(StringCompare(ChartSymbol(chart), symbol, false) == 0)
            return chart;
      return 0;
   }

   int CloseDuplicateChartsForSymbol(const string symbol, const long keepChartId)
   {
      int closed = 0;
      for(long chart = ChartFirst(); chart >= 0; )
      {
         long next = ChartNext(chart);
         if(chart != keepChartId && chart != ChartID() && chart != G_MasterHostChartID &&
            StringCompare(ChartSymbol(chart), symbol, false) == 0)
         {
            ResetLastError();
            if(ChartClose(chart) || _LastError == 4102) closed++;
            else if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
               Print("[ChartFactory] Duplicate chart close failed for ", symbol,
                     " chart=", chart, " error=", _LastError);
         }
         chart = next;
      }
      return closed;
   }

   int ResolveVisualSymbolIndex()
   {
      int index = GetPrimarySymbolIndex(m_customSymbol);
      if(index >= 0) return index;
      index = GetPrimarySymbolIndex(m_symbol);
      if(index >= 0) return index;
      string base = GetBaseSymbol(m_symbol);
      return (base != "" && base != m_symbol) ? GetPrimarySymbolIndex(base) : -1;
   }

   void SyncNativeVisuals(const bool allowFullRedraw)
   {
      if(m_chartType == MBP_CHART_STANDARD) return;
      long previousChartID = m_chartID;
      if(m_chartID <= 0 || StringCompare(ChartSymbol(m_chartID), m_customSymbol, false) != 0)
         m_chartID = FindChartBySymbol(m_customSymbol);
      if(m_chartID <= 0) return;
      if(m_chartID != previousChartID) BindChartToEngine();

      ApplyChartStyles(m_chartID);
      int symbolIndex = ResolveVisualSymbolIndex();
      if(symbolIndex >= 0 && symbolIndex < ArraySize(SymbolData) && SymbolData[symbolIndex].active)
      {
         ENUM_TIMEFRAMES period = (ENUM_TIMEFRAMES)ChartPeriod(m_chartID);
         if(period == PERIOD_CURRENT) period = PERIOD_M1;
         if(ShowBoxLines) UpdateBoxLevelsForChart(symbolIndex, m_chartID, m_customSymbol, period);
         else DeleteBoxObjectsForChart(m_chartID);
         RefreshIndicatorOverlayForChart(m_chartID, m_customSymbol, period,
                                         symbolIndex, allowFullRedraw);
      }
      else
      {
         DeleteBoxObjectsForChart(m_chartID);
         DestroyIndicatorOverlayForChart(m_chartID);
      }
      RequestChartRedraw(m_chartID);
   }

   bool GetStandardBar(const string symbol, const int shift, SMBPCustomBar &outBar,
                       const ENUM_TIMEFRAMES timeframe = PERIOD_CURRENT)
   {
      MqlRates rates[];
      if(CopyRates(symbol, timeframe, shift, 1, rates) <= 0) return false;
      outBar.open = rates[0].open;
      outBar.high = rates[0].high;
      outBar.low = rates[0].low;
      outBar.close = rates[0].close;
      outBar.time = rates[0].time;
      outBar.tick_volume = rates[0].tick_volume;
      return true;
   }
};

#endif
