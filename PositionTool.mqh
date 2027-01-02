//+------------------------------------------------------------------+
//|                                                 PositionTool.mqh |
//|     Interactive MT5 Position Sizing & Execution Tool (Isolated)  |
//|     Spec: MT5 Position Tool Build Spec (For Myke, 1 Jan 2027)    |
//+------------------------------------------------------------------+
#ifndef MBP_POSITION_TOOL_MQH
#define MBP_POSITION_TOOL_MQH

#include <Trade\Trade.mqh>

#define PT_PREFIX         "PT_"
#define PT_ZONE_TP        "PT_ZONE_TP"
#define PT_ZONE_SL        "PT_ZONE_SL"
#define PT_LINE_ENTRY     "PT_LINE_ENTRY"
#define PT_HDL_ENTRY      "PT_HDL_ENTRY"
#define PT_HDL_TP         "PT_HDL_TP"
#define PT_HDL_SL         "PT_HDL_SL"
#define PT_HDL_WIDTH      "PT_HDL_WIDTH"
#define PT_LBL_TP         "PT_LBL_TP"
#define PT_LBL_SL         "PT_LBL_SL"
#define PT_LBL_MID        "PT_LBL_MID"

#define PT_DOCK_BG        "PT_DOCK_BG"
#define PT_DOCK_TITLE     "PT_DOCK_TITLE"
#define PT_BTN_PLACE      "PT_BTN_PLACE"
#define PT_BTN_FLIP       "PT_BTN_FLIP"
#define PT_BTN_MARKET     "PT_BTN_MARKET"
#define PT_BTN_CANCEL     "PT_BTN_CANCEL"
#define PT_BTN_SIZEMODE   "PT_BTN_SIZEMODE"
#define PT_EDIT_SIZEVAL   "PT_EDIT_SIZEVAL"
#define PT_BTN_UNIT       "PT_BTN_UNIT"
#define PT_LBL_ENTRY_TXT  "PT_LBL_ENTRY_TXT"
#define PT_EDIT_ENTRY     "PT_EDIT_ENTRY"
#define PT_LBL_SL_TXT     "PT_LBL_SL_TXT"
#define PT_EDIT_SL        "PT_EDIT_SL"
#define PT_BTN_SLMODE     "PT_BTN_SLMODE"
#define PT_LBL_TP_TXT     "PT_LBL_TP_TXT"
#define PT_EDIT_TP        "PT_EDIT_TP"
#define PT_BTN_TPMODE     "PT_BTN_TPMODE"
#define PT_LBL_SUMMARY    "PT_LBL_SUMMARY"
#define PT_LBL_STATUS     "PT_LBL_STATUS"

enum ENUM_PT_SIZE_MODE
{
   PT_SIZE_FIXED_LOTS   = 0,
   PT_SIZE_PCT_TOTAL_EQ = 1,
   PT_SIZE_PCT_REM_EQ   = 2,
   PT_SIZE_FIXED_AMOUNT = 3
};

enum ENUM_PT_LEVEL_MODE
{
   PT_LVL_BROKER    = 0,
   PT_LVL_VIRTUAL   = 1,
   PT_LVL_CALC_ONLY = 2
};

enum ENUM_PT_DRAG_PART
{
   PT_DRAG_NONE  = 0,
   PT_DRAG_ENTRY = 1,
   PT_DRAG_TP    = 2,
   PT_DRAG_SL    = 3,
   PT_DRAG_WIDTH = 4,
   PT_DRAG_BODY  = 5
};

struct SPTVirtualRecord
{
   ulong              ticket;
   string             symbol;
   bool               isPending;
   bool               isLong;
   double             virtualSL;
   double             virtualTP;
   ENUM_PT_LEVEL_MODE slMode;
   ENUM_PT_LEVEL_MODE tpMode;
};

class CPositionTool
{
private:
   bool               m_visible;
   bool               m_initialized;
   long               m_magic;
   int                m_deviationPts;
   string             m_symbol;
   bool               m_isLong;
   double             m_entry;
   double             m_sl;
   double             m_tp;
   datetime           m_timeStart;
   datetime           m_timeEnd;
   bool               m_marketLocked;

   ENUM_PT_SIZE_MODE  m_sizeMode;
   double             m_sizeValue;
   ENUM_PT_LEVEL_MODE m_slMode;
   ENUM_PT_LEVEL_MODE m_tpMode;
   bool               m_usePointsInput;

   ulong              m_activeTicket;
   bool               m_activeIsPending;

   ENUM_PT_DRAG_PART  m_dragPart;
   bool               m_mouseWasDown;
   int                m_dragStartX;
   int                m_dragStartY;
   double             m_dragStartPrice;
   datetime           m_dragStartTime;
   double             m_dragOrigEntry;
   double             m_dragOrigSL;
   double             m_dragOrigTP;
   datetime           m_dragOrigT1;
   datetime           m_dragOrigT2;

   double             m_calcLots;
   double             m_calcRiskMoney;
   double             m_calcRiskPct;
   double             m_calcRewardMoney;
   double             m_calcRewardPct;
   double             m_calcRR;
   ENUM_ORDER_TYPE    m_calcOrderType;
   bool               m_calcValid;
   string             m_calcWarning;
   string             m_statusMessage;
   color              m_statusColor;

   SPTVirtualRecord   m_virtuals[];
   CTrade             m_trade;
   ulong              m_lastLabelRefreshMs;

   // --- Utility Helpers ---
   double TickSize() const
   {
      double ts = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(ts <= 0.0) ts = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      if(ts <= 0.0) ts = _Point;
      return ts;
   }

   double PointVal() const
   {
      double pt = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      return (pt > 0.0) ? pt : _Point;
   }

   int DigitsVal() const
   {
      return (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
   }

   double RoundToTick(const double price) const
   {
      double ts = TickSize();
      if(ts <= 0.0) return NormalizeDouble(price, DigitsVal());
      return NormalizeDouble(MathRound(price / ts) * ts, DigitsVal());
   }

   double FloorVolumeToStep(double lots) const
   {
      double step = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_STEP);
      if(step <= 0.0) step = 0.01;
      lots = MathFloor((lots + 1e-12) / step) * step;
      int volDigits = 2;
      if(step < 0.001) volDigits = 4;
      else if(step < 0.01) volDigits = 3;
      else if(step < 0.1) volDigits = 2;
      else if(step < 1.0) volDigits = 1;
      else volDigits = 0;
      return NormalizeDouble(lots, volDigits);
   }

   double MinStopDistance() const
   {
      long stopsLevel = SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL);
      double pt = PointVal();
      double ts = TickSize();
      double minDist = MathMax((double)stopsLevel * pt, ts);
      return (minDist > 0.0) ? minDist : pt;
   }

   double MarketTolerance() const
   {
      double pt = PointVal();
      long spreadPts = SymbolInfoInteger(m_symbol, SYMBOL_SPREAD);
      double spreadTol = (spreadPts > 0) ? ((double)spreadPts * pt * 0.5) : 0.0;
      return MathMax(3.0 * pt, spreadTol);
   }

   double LiveRefPrice(const bool isLong) const
   {
      MqlTick tick;
      if(SymbolInfoTick(m_symbol, tick))
         return isLong ? tick.ask : tick.bid;
      return isLong ? SymbolInfoDouble(m_symbol, SYMBOL_ASK) : SymbolInfoDouble(m_symbol, SYMBOL_BID);
   }

   string VirtualFileName() const
   {
      long login = (long)AccountInfoInteger(ACCOUNT_LOGIN);
      return StringFormat("PositionTool_Virtual_%I64d_%I64d.csv", login, m_magic);
   }

   string SizeModeLabel(const ENUM_PT_SIZE_MODE mode) const
   {
      switch(mode)
      {
         case PT_SIZE_FIXED_LOTS:   return "Fixed Lots";
         case PT_SIZE_PCT_TOTAL_EQ: return "% Total Eq";
         case PT_SIZE_PCT_REM_EQ:   return "% Rem Eq";
         case PT_SIZE_FIXED_AMOUNT: return "Fixed $";
      }
      return "% Total Eq";
   }

   string LevelModeLabel(const string tag, const ENUM_PT_LEVEL_MODE mode) const
   {
      string m = "Broker";
      if(mode == PT_LVL_VIRTUAL) m = "Virtual";
      else if(mode == PT_LVL_CALC_ONLY) m = "Calc";
      return tag + ": " + m;
   }

   string OrderTypeLabel(const ENUM_ORDER_TYPE ot) const
   {
      switch(ot)
      {
         case ORDER_TYPE_BUY:        return "Market Buy";
         case ORDER_TYPE_SELL:       return "Market Sell";
         case ORDER_TYPE_BUY_LIMIT:  return "Buy Limit";
         case ORDER_TYPE_SELL_LIMIT: return "Sell Limit";
         case ORDER_TYPE_BUY_STOP:   return "Buy Stop";
         case ORDER_TYPE_SELL_STOP:  return "Sell Stop";
         default:                    return "Order";
      }
   }

   void SetStatus(const string msg, const color clr)
   {
      m_statusMessage = msg;
      m_statusColor   = clr;
   }

   // --- Virtual Level Persistence ---
   int FindVirtualIndex(const ulong ticket) const
   {
      for(int i = 0; i < ArraySize(m_virtuals); i++)
      {
         if(m_virtuals[i].ticket == ticket)
            return i;
      }
      return -1;
   }

   void UpsertVirtualRecord(const ulong ticket,
                            const string symbol,
                            const bool isPending,
                            const bool isLong,
                            const double vSL,
                            const double vTP,
                            const ENUM_PT_LEVEL_MODE slMode,
                            const ENUM_PT_LEVEL_MODE tpMode)
   {
      if(ticket == 0) return;
      int idx = FindVirtualIndex(ticket);
      if(idx < 0)
      {
         idx = ArraySize(m_virtuals);
         ArrayResize(m_virtuals, idx + 1);
      }
      m_virtuals[idx].ticket    = ticket;
      m_virtuals[idx].symbol    = symbol;
      m_virtuals[idx].isPending = isPending;
      m_virtuals[idx].isLong    = isLong;
      m_virtuals[idx].virtualSL = vSL;
      m_virtuals[idx].virtualTP = vTP;
      m_virtuals[idx].slMode    = slMode;
      m_virtuals[idx].tpMode    = tpMode;
      SaveVirtualRecords();
   }

   void RemoveVirtualIndex(const int idx)
   {
      int n = ArraySize(m_virtuals);
      if(idx < 0 || idx >= n) return;
      for(int i = idx; i < n - 1; i++)
         m_virtuals[i] = m_virtuals[i + 1];
      ArrayResize(m_virtuals, n - 1);
   }

   void SaveVirtualRecords() const
   {
      string fname = VirtualFileName();
      int fh = FileOpen(fname, FILE_WRITE | FILE_TXT | FILE_COMMON);
      if(fh == INVALID_HANDLE) return;
      for(int i = 0; i < ArraySize(m_virtuals); i++)
      {
         string line = StringFormat("%I64u,%s,%d,%d,%.10f,%.10f,%d,%d\n",
                                    m_virtuals[i].ticket,
                                    m_virtuals[i].symbol,
                                    m_virtuals[i].isPending ? 1 : 0,
                                    m_virtuals[i].isLong ? 1 : 0,
                                    m_virtuals[i].virtualSL,
                                    m_virtuals[i].virtualTP,
                                    (int)m_virtuals[i].slMode,
                                    (int)m_virtuals[i].tpMode);
         FileWriteString(fh, line);
      }
      FileFlush(fh);
      FileClose(fh);
   }

   void LoadVirtualRecords()
   {
      ArrayResize(m_virtuals, 0);
      string fname = VirtualFileName();
      if(!FileIsExist(fname, FILE_COMMON)) return;
      int fh = FileOpen(fname, FILE_READ | FILE_TXT | FILE_COMMON);
      if(fh == INVALID_HANDLE) return;
      while(!FileIsEnding(fh))
      {
         string line = FileReadString(fh);
         StringTrimLeft(line);
         StringTrimRight(line);
         if(line == "") continue;
         string parts[];
         int cnt = StringSplit(line, ',', parts);
         if(cnt < 8) continue;
         int n = ArraySize(m_virtuals);
         ArrayResize(m_virtuals, n + 1);
         m_virtuals[n].ticket    = (ulong)StringToInteger(parts[0]);
         m_virtuals[n].symbol    = parts[1];
         m_virtuals[n].isPending = (StringToInteger(parts[2]) != 0);
         m_virtuals[n].isLong    = (StringToInteger(parts[3]) != 0);
         m_virtuals[n].virtualSL = StringToDouble(parts[4]);
         m_virtuals[n].virtualTP = StringToDouble(parts[5]);
         m_virtuals[n].slMode    = (ENUM_PT_LEVEL_MODE)StringToInteger(parts[6]);
         m_virtuals[n].tpMode    = (ENUM_PT_LEVEL_MODE)StringToInteger(parts[7]);
      }
      FileClose(fh);
   }

   double LookupVirtualSL(const ulong ticket) const
   {
      int idx = FindVirtualIndex(ticket);
      if(idx >= 0 && m_virtuals[idx].slMode == PT_LVL_VIRTUAL && m_virtuals[idx].virtualSL > 0.0)
         return m_virtuals[idx].virtualSL;
      return 0.0;
   }

   // --- Virtual SL/TP Monitoring (runs every tick even when drawing is hidden) ---
   void MonitorVirtualLevels()
   {
      int total = ArraySize(m_virtuals);
      if(total <= 0) return;

      bool dirty = false;
      for(int i = total - 1; i >= 0; i--)
      {
         ulong tkt = m_virtuals[i].ticket;
         bool isPend = m_virtuals[i].isPending;

         if(isPend)
         {
            // Still pending?
            if(OrderSelect(tkt))
               continue;
            // Did it fill into a position? In MT5 netting/hedging, position ticket often matches order ticket.
            if(PositionSelectByTicket(tkt))
            {
               m_virtuals[i].isPending = false;
               dirty = true;
               // Fall through to monitor immediately
            }
            else
            {
               // Cancelled or expired
               RemoveVirtualIndex(i);
               dirty = true;
               continue;
            }
         }

         if(!PositionSelectByTicket(tkt))
         {
            RemoveVirtualIndex(i);
            dirty = true;
            continue;
         }

         if(PositionGetInteger(POSITION_MAGIC) != m_magic)
            continue;

         string sym = PositionGetString(POSITION_SYMBOL);
         MqlTick tick;
         if(!SymbolInfoTick(sym, tick))
            continue;

         bool isLong = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         double vSL = (m_virtuals[i].slMode == PT_LVL_VIRTUAL) ? m_virtuals[i].virtualSL : 0.0;
         double vTP = (m_virtuals[i].tpMode == PT_LVL_VIRTUAL) ? m_virtuals[i].virtualTP : 0.0;

         bool hitSL = false;
         bool hitTP = false;
         if(isLong)
         {
            if(vSL > 0.0 && tick.bid <= vSL) hitSL = true;
            if(vTP > 0.0 && tick.bid >= vTP) hitTP = true;
         }
         else
         {
            if(vSL > 0.0 && tick.ask >= vSL) hitSL = true;
            if(vTP > 0.0 && tick.ask <= vTP) hitTP = true;
         }

         if(hitSL || hitTP)
         {
            m_trade.SetExpertMagicNumber(m_magic);
            m_trade.SetDeviationInPoints(m_deviationPts);
            if(m_trade.PositionClose(tkt))
            {
               PrintFormat("[PositionTool] Virtual %s hit for #%I64u %s (%s). Closed.",
                           hitSL ? "SL" : "TP", tkt, sym, isLong ? "LONG" : "SHORT");
               if(m_activeTicket == tkt) m_activeTicket = 0;
               RemoveVirtualIndex(i);
               dirty = true;
            }
            else
            {
               PrintFormat("[PositionTool] Virtual %s close FAILED for #%I64u (ret=%u %s).",
                           hitSL ? "SL" : "TP", tkt, m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
            }
         }
      }

      if(dirty) SaveVirtualRecords();
   }

   // --- Default Setup & Ticket Recovery ---
   void InitDefaultGeometry()
   {
      m_symbol = _Symbol;
      m_isLong = true;
      double ask = LiveRefPrice(true);
      if(ask <= 0.0) ask = iClose(m_symbol, _Period, 0);
      if(ask <= 0.0) ask = 1.0;

      // Estimate sensible default stop distance (~1.5x ATR14 or ~200 points)
      double dist = 0.0;
      int hAtr = iATR(m_symbol, _Period, 14);
      if(hAtr != INVALID_HANDLE)
      {
         double buf[1];
         if(CopyBuffer(hAtr, 0, 1, 1, buf) == 1 && buf[0] > 0.0)
            dist = buf[0] * 1.5;
         IndicatorRelease(hAtr);
      }
      double minDist = MinStopDistance() * 3.0;
      if(dist < minDist) dist = MathMax(minDist, PointVal() * 200.0);

      m_entry = RoundToTick(ask);
      m_sl    = RoundToTick(m_entry - dist);
      m_tp    = RoundToTick(m_entry + dist * 1.5);
      m_marketLocked = false;

      datetime barTime = iTime(m_symbol, _Period, 0);
      if(barTime <= 0) barTime = TimeCurrent();
      int sec = PeriodSeconds(_Period);
      if(sec <= 0) sec = 60;
      m_timeStart = barTime;
      m_timeEnd   = barTime + (datetime)(sec * 25);
      m_activeTicket = 0;
      m_activeIsPending = false;
      EnforceLevelRules();
   }

   bool AdoptExistingTicketOnSymbol()
   {
      m_symbol = _Symbol;
      // 1. Check open positions first
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong tkt = PositionGetTicket(i);
         if(!PositionSelectByTicket(tkt)) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;

         m_activeTicket = tkt;
         m_activeIsPending = false;
         m_isLong = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         m_entry  = RoundToTick(PositionGetDouble(POSITION_PRICE_OPEN));
         double bSL = PositionGetDouble(POSITION_SL);
         double bTP = PositionGetDouble(POSITION_TP);

         int vIdx = FindVirtualIndex(tkt);
         if(bSL > 0.0) { m_sl = RoundToTick(bSL); m_slMode = PT_LVL_BROKER; }
         else if(vIdx >= 0 && m_virtuals[vIdx].virtualSL > 0.0) { m_sl = RoundToTick(m_virtuals[vIdx].virtualSL); m_slMode = m_virtuals[vIdx].slMode; }
         else { m_sl = RoundToTick(m_entry + (m_isLong ? -1.0 : 1.0) * MathMax(MinStopDistance() * 3.0, PointVal() * 200.0)); m_slMode = PT_LVL_CALC_ONLY; }

         if(bTP > 0.0) { m_tp = RoundToTick(bTP); m_tpMode = PT_LVL_BROKER; }
         else if(vIdx >= 0 && m_virtuals[vIdx].virtualTP > 0.0) { m_tp = RoundToTick(m_virtuals[vIdx].virtualTP); m_tpMode = m_virtuals[vIdx].tpMode; }
         else { m_tp = RoundToTick(m_entry + (m_isLong ? 1.0 : -1.0) * MathMax(MinStopDistance() * 4.5, PointVal() * 300.0)); m_tpMode = PT_LVL_CALC_ONLY; }

         int sec = PeriodSeconds(_Period);
         if(sec <= 0) sec = 60;
         datetime openT = (datetime)PositionGetInteger(POSITION_TIME);
         m_timeStart = (openT > 0) ? openT : TimeCurrent();
         m_timeEnd   = MathMax(m_timeStart + (datetime)(sec * 20), TimeCurrent() + (datetime)(sec * 10));
         m_marketLocked = false;
         SetStatus(StringFormat("Adopted #%I64u (%s)", tkt, m_isLong ? "LONG" : "SHORT"), clrAqua);
         return true;
      }

      // 2. Check pending orders
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         ulong tkt = OrderGetTicket(i);
         if(!OrderSelect(tkt)) continue;
         if(OrderGetInteger(ORDER_MAGIC) != m_magic) continue;
         if(OrderGetString(ORDER_SYMBOL) != m_symbol) continue;

         ENUM_ORDER_TYPE ot = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
         m_activeTicket = tkt;
         m_activeIsPending = true;
         m_isLong = (ot == ORDER_TYPE_BUY_LIMIT || ot == ORDER_TYPE_BUY_STOP || ot == ORDER_TYPE_BUY_STOP_LIMIT);
         m_entry  = RoundToTick(OrderGetDouble(ORDER_PRICE_OPEN));
         double bSL = OrderGetDouble(ORDER_SL);
         double bTP = OrderGetDouble(ORDER_TP);

         int vIdx = FindVirtualIndex(tkt);
         if(bSL > 0.0) { m_sl = RoundToTick(bSL); m_slMode = PT_LVL_BROKER; }
         else if(vIdx >= 0 && m_virtuals[vIdx].virtualSL > 0.0) { m_sl = RoundToTick(m_virtuals[vIdx].virtualSL); m_slMode = m_virtuals[vIdx].slMode; }
         else { m_sl = RoundToTick(m_entry + (m_isLong ? -1.0 : 1.0) * MathMax(MinStopDistance() * 3.0, PointVal() * 200.0)); m_slMode = PT_LVL_CALC_ONLY; }

         if(bTP > 0.0) { m_tp = RoundToTick(bTP); m_tpMode = PT_LVL_BROKER; }
         else if(vIdx >= 0 && m_virtuals[vIdx].virtualTP > 0.0) { m_tp = RoundToTick(m_virtuals[vIdx].virtualTP); m_tpMode = m_virtuals[vIdx].tpMode; }
         else { m_tp = RoundToTick(m_entry + (m_isLong ? 1.0 : -1.0) * MathMax(MinStopDistance() * 4.5, PointVal() * 300.0)); m_tpMode = PT_LVL_CALC_ONLY; }

         int sec = PeriodSeconds(_Period);
         if(sec <= 0) sec = 60;
         datetime setupT = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
         m_timeStart = (setupT > 0) ? setupT : TimeCurrent();
         m_timeEnd   = MathMax(m_timeStart + (datetime)(sec * 20), TimeCurrent() + (datetime)(sec * 10));
         m_marketLocked = false;
         SetStatus(StringFormat("Adopted pending #%I64u", tkt), clrAqua);
         return true;
      }

      return false;
   }

   // --- Level & Risk Rules ---
   void EnforceLevelRules()
   {
      double minDist = MinStopDistance();
      m_entry = RoundToTick(m_entry);
      m_sl    = RoundToTick(m_sl);
      m_tp    = RoundToTick(m_tp);

      if(m_isLong)
      {
         if(m_sl > m_entry - minDist) m_sl = RoundToTick(m_entry - minDist);
         if(m_tp < m_entry + minDist) m_tp = RoundToTick(m_entry + minDist);
      }
      else
      {
         if(m_tp > m_entry - minDist) m_tp = RoundToTick(m_entry - minDist);
         if(m_sl < m_entry + minDist) m_sl = RoundToTick(m_entry + minDist);
      }

      int sec = PeriodSeconds(_Period);
      if(sec <= 0) sec = 60;
      if(m_timeEnd <= m_timeStart + sec)
         m_timeEnd = m_timeStart + (datetime)(sec * 3);
   }

   bool CalculateOpenRisk(double &outOpenRisk, string &outError) const
   {
      outOpenRisk = 0.0;
      outError = "";

      // Open positions
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong tkt = PositionGetTicket(i);
         if(!PositionSelectByTicket(tkt)) continue;
         string sym = PositionGetString(POSITION_SYMBOL);
         double vol = PositionGetDouble(POSITION_VOLUME);
         double openP = PositionGetDouble(POSITION_PRICE_OPEN);
         double sl = PositionGetDouble(POSITION_SL);
         if(sl <= 0.0) sl = LookupVirtualSL(tkt);
         if(sl <= 0.0)
         {
            outError = StringFormat("BLOCKED: Pos #%I64u (%s) has no SL", tkt, sym);
            return false;
         }
         ENUM_ORDER_TYPE ot = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
                              ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
         double prof = 0.0;
         if(OrderCalcProfit(ot, sym, vol, openP, sl, prof) && prof < 0.0)
            outOpenRisk += MathAbs(prof);
      }

      // Pending orders
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         ulong tkt = OrderGetTicket(i);
         if(!OrderSelect(tkt)) continue;
         string sym = OrderGetString(ORDER_SYMBOL);
         double vol = OrderGetDouble(ORDER_VOLUME_CURRENT);
         double openP = OrderGetDouble(ORDER_PRICE_OPEN);
         double sl = OrderGetDouble(ORDER_SL);
         if(sl <= 0.0) sl = LookupVirtualSL(tkt);
         if(sl <= 0.0)
         {
            outError = StringFormat("BLOCKED: Order #%I64u (%s) has no SL", tkt, sym);
            return false;
         }
         ENUM_ORDER_TYPE rawOt = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
         ENUM_ORDER_TYPE ot = (rawOt == ORDER_TYPE_BUY_LIMIT || rawOt == ORDER_TYPE_BUY_STOP || rawOt == ORDER_TYPE_BUY_STOP_LIMIT)
                              ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
         double prof = 0.0;
         if(OrderCalcProfit(ot, sym, vol, openP, sl, prof) && prof < 0.0)
            outOpenRisk += MathAbs(prof);
      }

      return true;
   }

   void Recalculate()
   {
      m_calcValid = true;
      m_calcWarning = "";
      m_calcLots = 0.0;
      m_calcRiskMoney = 0.0;
      m_calcRiskPct = 0.0;
      m_calcRewardMoney = 0.0;
      m_calcRewardPct = 0.0;
      m_calcRR = 0.0;

      double refPrice = LiveRefPrice(m_isLong);
      if(refPrice <= 0.0) refPrice = m_entry;

      // Order type determination from entry vs Ask (long) / Bid (short)
      double tol = MarketTolerance();
      if(m_marketLocked || MathAbs(m_entry - refPrice) <= tol)
         m_calcOrderType = m_isLong ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      else if(m_entry < refPrice)
         m_calcOrderType = m_isLong ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_STOP;
      else
         m_calcOrderType = m_isLong ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_LIMIT;

      double stopDist = MathAbs(m_entry - m_sl);
      double tpDist   = MathAbs(m_tp - m_entry);
      if(stopDist <= 0.0)
      {
         m_calcValid = false;
         m_calcWarning = "SL distance is 0";
         return;
      }
      m_calcRR = tpDist / stopDist;

      ENUM_ORDER_TYPE calcDir = m_isLong ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      double profSL1 = 0.0, profTP1 = 0.0;
      if(!OrderCalcProfit(calcDir, m_symbol, 1.0, m_entry, m_sl, profSL1))
      {
         m_calcValid = false;
         m_calcWarning = "OrderCalcProfit(SL) failed";
         return;
      }
      if(!OrderCalcProfit(calcDir, m_symbol, 1.0, m_entry, m_tp, profTP1))
         profTP1 = 0.0;
      double loss1Lot = MathAbs(profSL1);
      double gain1Lot = MathAbs(profTP1);
      if(loss1Lot <= 0.0)
      {
         m_calcValid = false;
         m_calcWarning = "Invalid 1-lot SL loss";
         return;
      }

      double equity = AccountInfoDouble(ACCOUNT_EQUITY);
      if(equity <= 0.0) equity = AccountInfoDouble(ACCOUNT_BALANCE);
      double minLot = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
      double maxLot = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MAX);
      if(minLot <= 0.0) minLot = 0.01;
      if(maxLot <= 0.0) maxLot = 100.0;

      if(m_sizeMode == PT_SIZE_FIXED_LOTS)
      {
         double lots = FloorVolumeToStep(m_sizeValue);
         if(lots > maxLot) lots = maxLot;
         m_calcLots = lots;
      }
      else
      {
         double riskMoneyTarget = 0.0;
         if(m_sizeMode == PT_SIZE_PCT_TOTAL_EQ)
            riskMoneyTarget = equity * (m_sizeValue / 100.0);
         else if(m_sizeMode == PT_SIZE_FIXED_AMOUNT)
            riskMoneyTarget = m_sizeValue;
         else if(m_sizeMode == PT_SIZE_PCT_REM_EQ)
         {
            double openRisk = 0.0;
            string err = "";
            if(!CalculateOpenRisk(openRisk, err))
            {
               m_calcValid = false;
               m_calcWarning = err;
               return;
            }
            double remEq = MathMax(0.0, equity - openRisk);
            riskMoneyTarget = remEq * (m_sizeValue / 100.0);
         }

         if(riskMoneyTarget <= 0.0)
         {
            m_calcValid = false;
            m_calcWarning = "Risk amount must be > 0";
            return;
         }
         double rawLots = riskMoneyTarget / loss1Lot;
         double lots = FloorVolumeToStep(rawLots);
         if(lots > maxLot) lots = maxLot;
         m_calcLots = lots;
      }

      if(m_calcLots < minLot)
      {
         m_calcValid = false;
         m_calcWarning = StringFormat("Below min lot (%.2f < %.2f)", m_calcLots, minLot);
      }

      m_calcRiskMoney   = m_calcLots * loss1Lot;
      m_calcRewardMoney = m_calcLots * gain1Lot;
      if(equity > 0.0)
      {
         m_calcRiskPct   = (m_calcRiskMoney / equity) * 100.0;
         m_calcRewardPct = (m_calcRewardMoney / equity) * 100.0;
      }

      // Broker stops level check for pending order placement
      double minDist = MinStopDistance();
      if(m_activeTicket == 0 && m_calcOrderType != ORDER_TYPE_BUY && m_calcOrderType != ORDER_TYPE_SELL)
      {
         if(MathAbs(m_entry - refPrice) < minDist)
         {
            m_calcValid = false;
            m_calcWarning = StringFormat("Entry too close to price (min %.0f pts)", minDist / PointVal());
         }
      }

      // Margin check
      if(m_calcValid && m_calcLots >= minLot)
      {
         double reqMargin = 0.0;
         double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
         if(OrderCalcMargin(m_calcOrderType, m_symbol, m_calcLots, m_entry, reqMargin))
         {
            if(reqMargin > freeMargin)
            {
               m_calcValid = false;
               m_calcWarning = StringFormat("Low margin (need %.2f, free %.2f)", reqMargin, freeMargin);
            }
         }
      }
   }

   // --- Drawing Primitives ---
   void EnsureRect(const string name, const datetime t1, const double p1, const datetime t2, const double p2, const color clr)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, p1, t2, p2);
      ObjectMove(0, name, 0, t1, p1);
      ObjectMove(0, name, 1, t2, p2);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_FILL, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, true);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   void EnsureTrend(const string name, const datetime t1, const double p1, const datetime t2, const double p2, const color clr, const int width)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_TREND, 0, t1, p1, t2, p2);
      ObjectMove(0, name, 0, t1, p1);
      ObjectMove(0, name, 1, t2, p2);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
      ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(0, name, OBJPROP_BACK, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   void EnsureHandle(const string name, const int x, const int y, const int sz, const color bg, const string tip)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_BUTTON, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x - sz / 2);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y - sz / 2);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, sz);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, sz);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrWhite);
      ObjectSetInteger(0, name, OBJPROP_BORDER_COLOR, clrWhite);
      ObjectSetString(0, name, OBJPROP_TEXT, "");
      ObjectSetString(0, name, OBJPROP_TOOLTIP, tip);
      ObjectSetInteger(0, name, OBJPROP_STATE, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   void EnsureChartLabel(const string name, const int x, const int y, const string text, const color clr, const int fsz = 8)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, MathMax(4, x));
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, MathMax(4, y));
      ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fsz);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetString(0, name, OBJPROP_TEXT, text);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   void EnsureDockRect(const string name, const int x, const int y, const int w, const int h, const color bg, const color brd)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
      ObjectSetInteger(0, name, OBJPROP_COLOR, brd);
      ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, name, OBJPROP_BACK, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   void EnsureDockBtn(const string name, const int x, const int y, const int w, const int h, const string text, const color bg, const color fg = clrWhite)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_BUTTON, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
      ObjectSetString(0, name, OBJPROP_FONT, "Arial");
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 8);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
      ObjectSetInteger(0, name, OBJPROP_COLOR, fg);
      ObjectSetInteger(0, name, OBJPROP_BORDER_COLOR, clrDimGray);
      ObjectSetString(0, name, OBJPROP_TEXT, text);
      ObjectSetInteger(0, name, OBJPROP_STATE, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   void EnsureDockEdit(const string name, const int x, const int y, const int w, const int h, const string text)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_EDIT, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
      ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 8);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, C'22,28,34');
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrWhite);
      ObjectSetInteger(0, name, OBJPROP_BORDER_COLOR, clrSlateGray);
      ObjectSetString(0, name, OBJPROP_TEXT, text);
      ObjectSetInteger(0, name, OBJPROP_READONLY, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   void EnsureDockLabel(const string name, const int x, const int y, const string text, const color clr, const int fsz = 8)
   {
      if(ObjectFind(0, name) < 0)
         ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
      ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fsz);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetString(0, name, OBJPROP_TEXT, text);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   }

   string FormatLevelEdit(const double price, const bool isEntry) const
   {
      if(isEntry || !m_usePointsInput)
         return DoubleToString(price, DigitsVal());
      double pts = MathAbs(price - m_entry) / PointVal();
      return DoubleToString(pts, 0);
   }

   void UpdateHandleAndLabelPositions()
   {
      if(!m_visible) return;
      int x1 = 0, yE = 0, x2 = 0, yE2 = 0, xTP = 0, yTP = 0, xSL = 0, ySL = 0;
      datetime tMid = (datetime)(((long)m_timeStart + (long)m_timeEnd) / 2);
      if(!ChartTimePriceToXY(0, 0, m_timeStart, m_entry, x1, yE)) return;
      ChartTimePriceToXY(0, 0, m_timeEnd, m_entry, x2, yE2);
      ChartTimePriceToXY(0, 0, tMid, m_tp, xTP, yTP);
      ChartTimePriceToXY(0, 0, tMid, m_sl, xSL, ySL);

      int sz = 10;
      EnsureHandle(PT_HDL_ENTRY, x1, yE, sz, clrDodgerBlue, "Drag Entry");
      EnsureHandle(PT_HDL_WIDTH, x2, yE, sz, clrGold, "Drag Width");
      EnsureHandle(PT_HDL_TP, xTP, yTP, sz, clrLimeGreen, "Drag TP");
      EnsureHandle(PT_HDL_SL, xSL, ySL, sz, clrCrimson, "Drag SL");

      double equity = AccountInfoDouble(ACCOUNT_EQUITY);
      if(equity <= 0.0) equity = AccountInfoDouble(ACCOUNT_BALANCE);
      double pt = PointVal();
      double tpPts = MathAbs(m_tp - m_entry) / pt;
      double slPts = MathAbs(m_entry - m_sl) / pt;
      double tpDistPct = (m_entry > 0.0) ? (MathAbs(m_tp - m_entry) / m_entry * 100.0) : 0.0;
      double slDistPct = (m_entry > 0.0) ? (MathAbs(m_entry - m_sl) / m_entry * 100.0) : 0.0;

      string tpTxt = StringFormat("TP +%.2f (%.2f%% | %.0f pts)  Bal: %.2f",
                                  m_calcRewardMoney, tpDistPct, tpPts, equity + m_calcRewardMoney);
      string slTxt = StringFormat("SL -%.2f (%.2f%% | %.0f pts)  Bal: %.2f",
                                  m_calcRiskMoney, slDistPct, slPts, equity - m_calcRiskMoney);

      string livePnlStr = "";
      if(m_activeTicket > 0 && !m_activeIsPending && PositionSelectByTicket(m_activeTicket))
      {
         double livePnl = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         livePnlStr = StringFormat("P/L: %+.2f | ", livePnl);
      }
      string midTxt = StringFormat("%sLots: %.2f | R:R %.2f | %s",
                                   livePnlStr, m_calcLots, m_calcRR,
                                   m_isLong ? "LONG" : "SHORT");

      int lblX = x1 + 8;
      int tpLblY = m_isLong ? (yTP - 16) : (yTP + 6);
      int slLblY = m_isLong ? (ySL + 6) : (ySL - 16);
      EnsureChartLabel(PT_LBL_TP, lblX, tpLblY, tpTxt, clrLime);
      EnsureChartLabel(PT_LBL_SL, lblX, slLblY, slTxt, clrTomato);
      EnsureChartLabel(PT_LBL_MID, lblX, yE - 16, midTxt, clrWhite);
   }

   void DrawDock()
   {
      int dockW = 290;
      int dockH = 224;
      int rightX = dockW + 12;
      int topY = 18;

      EnsureDockRect(PT_DOCK_BG, rightX, topY, dockW, dockH, C'18,24,30', clrSlateGray);
      EnsureDockLabel(PT_DOCK_TITLE, rightX - 10, topY + 6,
                      StringFormat("POSITION TOOL [%s] M:%I64d", m_isLong ? "LONG" : "SHORT", m_magic),
                      m_isLong ? clrLime : clrTomato, 8);

      // Row 1: Size mode selector + value input
      int r1 = topY + 26;
      EnsureDockBtn(PT_BTN_SIZEMODE, rightX - 10, r1, 130, 20, SizeModeLabel(m_sizeMode), C'35,55,75');
      EnsureDockEdit(PT_EDIT_SIZEVAL, rightX - 146, r1, 78, 20, DoubleToString(m_sizeValue, (m_sizeMode == PT_SIZE_FIXED_LOTS ? 2 : 2)));
      EnsureDockBtn(PT_BTN_UNIT, rightX - 230, r1, 50, 20, m_usePointsInput ? "Pts" : "Price", C'45,45,60');

      // Row 2: Entry
      int r2 = r1 + 26;
      EnsureDockLabel(PT_LBL_ENTRY_TXT, rightX - 10, r2 + 3, "Entry", clrSilver);
      EnsureDockEdit(PT_EDIT_ENTRY, rightX - 60, r2, 110, 20, FormatLevelEdit(m_entry, true));
      EnsureDockBtn(PT_BTN_MARKET, rightX - 178, r2, 102, 20,
                    m_marketLocked ? "Market: LOCK" : "Market: Free",
                    m_marketLocked ? clrDarkGreen : C'50,50,60');

      // Row 3: SL + 3-way switch
      int r3 = r2 + 25;
      EnsureDockLabel(PT_LBL_SL_TXT, rightX - 10, r3 + 3, "SL", clrTomato);
      EnsureDockEdit(PT_EDIT_SL, rightX - 60, r3, 110, 20, FormatLevelEdit(m_sl, false));
      EnsureDockBtn(PT_BTN_SLMODE, rightX - 178, r3, 102, 20, LevelModeLabel("SL", m_slMode),
                    (m_slMode == PT_LVL_BROKER ? clrMaroon : (m_slMode == PT_LVL_VIRTUAL ? clrDarkOrange : C'55,55,55')));

      // Row 4: TP + 3-way switch
      int r4 = r3 + 25;
      EnsureDockLabel(PT_LBL_TP_TXT, rightX - 10, r4 + 3, "TP", clrLime);
      EnsureDockEdit(PT_EDIT_TP, rightX - 60, r4, 110, 20, FormatLevelEdit(m_tp, false));
      EnsureDockBtn(PT_BTN_TPMODE, rightX - 178, r4, 102, 20, LevelModeLabel("TP", m_tpMode),
                    (m_tpMode == PT_LVL_BROKER ? clrDarkGreen : (m_tpMode == PT_LVL_VIRTUAL ? clrDarkGoldenrod : C'55,55,55')));

      // Row 5: Summary (calculated loss before confirm)
      int r5 = r4 + 26;
      string sumTxt = StringFormat("Lot %.2f | Risk $%.2f (%.2f%%) | R:R %.2f",
                                   m_calcLots, m_calcRiskMoney, m_calcRiskPct, m_calcRR);
      EnsureDockLabel(PT_LBL_SUMMARY, rightX - 10, r5, sumTxt, clrAqua, 7);

      // Row 6: Place / Flip / Cancel
      int r6 = r5 + 20;
      string placeTxt = (m_activeTicket > 0)
                        ? "Modify"
                        : ("Place: " + OrderTypeLabel(m_calcOrderType));
      color placeClr = (m_calcValid || m_activeTicket > 0) ? (m_isLong ? clrForestGreen : clrCrimson) : clrDimGray;
      EnsureDockBtn(PT_BTN_PLACE, rightX - 10, r6, 134, 24, placeTxt, placeClr);
      EnsureDockBtn(PT_BTN_FLIP, rightX - 150, r6, 62, 24, "Flip", clrSteelBlue);
      EnsureDockBtn(PT_BTN_CANCEL, rightX - 218, r6, 62, 24, "Cancel", clrDimGray);

      // Row 7: Status / Warning line
      int r7 = r6 + 30;
      string stat = (!m_calcValid && m_calcWarning != "" && m_activeTicket == 0) ? m_calcWarning : m_statusMessage;
      color statClr = (!m_calcValid && m_calcWarning != "" && m_activeTicket == 0) ? clrOrangeRed : m_statusColor;
      EnsureDockLabel(PT_LBL_STATUS, rightX - 10, r7, stat, statClr, 7);
   }

   void DeleteAllObjects()
   {
      ObjectsDeleteAll(0, PT_PREFIX);
      ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
      ChartRedraw(0);
   }

   // --- Trade Execution & Modification ---
   void PlaceOrder()
   {
      if(m_activeTicket > 0)
      {
         ApplyLiveModification();
         return;
      }
      Recalculate();
      if(!m_calcValid)
      {
         SetStatus("Blocked: " + m_calcWarning, clrOrangeRed);
         Redraw();
         return;
      }

      double brokerSL = (m_slMode == PT_LVL_BROKER) ? RoundToTick(m_sl) : 0.0;
      double brokerTP = (m_tpMode == PT_LVL_BROKER) ? RoundToTick(m_tp) : 0.0;
      double entryP   = RoundToTick(m_entry);

      m_trade.SetExpertMagicNumber(m_magic);
      m_trade.SetDeviationInPoints(m_deviationPts);
      string comment = "PosTool";
      bool ok = false;

      switch(m_calcOrderType)
      {
         case ORDER_TYPE_BUY:        ok = m_trade.Buy(m_calcLots, m_symbol, 0.0, brokerSL, brokerTP, comment); break;
         case ORDER_TYPE_SELL:       ok = m_trade.Sell(m_calcLots, m_symbol, 0.0, brokerSL, brokerTP, comment); break;
         case ORDER_TYPE_BUY_LIMIT:  ok = m_trade.BuyLimit(m_calcLots, entryP, m_symbol, brokerSL, brokerTP, ORDER_TIME_GTC, 0, comment); break;
         case ORDER_TYPE_SELL_LIMIT: ok = m_trade.SellLimit(m_calcLots, entryP, m_symbol, brokerSL, brokerTP, ORDER_TIME_GTC, 0, comment); break;
         case ORDER_TYPE_BUY_STOP:   ok = m_trade.BuyStop(m_calcLots, entryP, m_symbol, brokerSL, brokerTP, ORDER_TIME_GTC, 0, comment); break;
         case ORDER_TYPE_SELL_STOP:  ok = m_trade.SellStop(m_calcLots, entryP, m_symbol, brokerSL, brokerTP, ORDER_TIME_GTC, 0, comment); break;
         default: break;
      }

      uint rc = m_trade.ResultRetcode();
      if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED && rc != TRADE_RETCODE_DONE_PARTIAL))
      {
         SetStatus(StringFormat("ERR %u: %s", rc, m_trade.ResultRetcodeDescription()), clrOrangeRed);
         PrintFormat("[PositionTool] Order failed (%s %.2f %s): ret=%u %s",
                     OrderTypeLabel(m_calcOrderType), m_calcLots, m_symbol, rc, m_trade.ResultRetcodeDescription());
         Redraw();
         return;
      }

      ulong ticket = (m_calcOrderType == ORDER_TYPE_BUY || m_calcOrderType == ORDER_TYPE_SELL)
                     ? m_trade.ResultOrder() : m_trade.ResultOrder();
      bool isPend = (m_calcOrderType != ORDER_TYPE_BUY && m_calcOrderType != ORDER_TYPE_SELL);
      m_activeTicket = ticket;
      m_activeIsPending = isPend;
      m_marketLocked = false;

      if(m_slMode == PT_LVL_VIRTUAL || m_tpMode == PT_LVL_VIRTUAL)
      {
         UpsertVirtualRecord(ticket, m_symbol, isPend, m_isLong,
                             (m_slMode == PT_LVL_VIRTUAL ? m_sl : 0.0),
                             (m_tpMode == PT_LVL_VIRTUAL ? m_tp : 0.0),
                             m_slMode, m_tpMode);
      }

      SetStatus(StringFormat("Placed #%I64u (%s %.2f)", ticket, OrderTypeLabel(m_calcOrderType), m_calcLots), clrLime);
      PrintFormat("[PositionTool] Placed #%I64u %s %.2f %s entry=%.5f sl=%s(%.5f) tp=%s(%.5f)",
                  ticket, OrderTypeLabel(m_calcOrderType), m_calcLots, m_symbol, entryP,
                  LevelModeLabel("", m_slMode), m_sl, LevelModeLabel("", m_tpMode), m_tp);
      Redraw();
   }

   void ApplyLiveModification()
   {
      if(m_activeTicket == 0) return;
      double brokerSL = (m_slMode == PT_LVL_BROKER) ? RoundToTick(m_sl) : 0.0;
      double brokerTP = (m_tpMode == PT_LVL_BROKER) ? RoundToTick(m_tp) : 0.0;

      m_trade.SetExpertMagicNumber(m_magic);
      m_trade.SetDeviationInPoints(m_deviationPts);

      bool ok = true;
      if(m_activeIsPending && OrderSelect(m_activeTicket))
      {
         ok = m_trade.OrderModify(m_activeTicket, RoundToTick(m_entry), brokerSL, brokerTP, ORDER_TIME_GTC, 0);
      }
      else if(PositionSelectByTicket(m_activeTicket))
      {
         m_activeIsPending = false;
         ok = m_trade.PositionModify(m_activeTicket, brokerSL, brokerTP);
      }
      else
      {
         m_activeTicket = 0;
         SetStatus("Active ticket no longer open", clrSilver);
         Redraw();
         return;
      }

      if(m_slMode == PT_LVL_VIRTUAL || m_tpMode == PT_LVL_VIRTUAL)
      {
         UpsertVirtualRecord(m_activeTicket, m_symbol, m_activeIsPending, m_isLong,
                             (m_slMode == PT_LVL_VIRTUAL ? m_sl : 0.0),
                             (m_tpMode == PT_LVL_VIRTUAL ? m_tp : 0.0),
                             m_slMode, m_tpMode);
      }
      else
      {
         int vIdx = FindVirtualIndex(m_activeTicket);
         if(vIdx >= 0) { RemoveVirtualIndex(vIdx); SaveVirtualRecords(); }
      }

      if(ok)
         SetStatus(StringFormat("Modified #%I64u", m_activeTicket), clrLime);
      else
         SetStatus(StringFormat("Mod ERR %u: %s", m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription()), clrOrangeRed);
      Redraw();
   }

   void Flip()
   {
      if(m_activeTicket > 0)
      {
         SetStatus("Flip changes drawing only (live trade kept)", clrGold);
         Redraw();
         return;
      }
      double oldSL = m_sl;
      double oldTP = m_tp;
      double newSL = RoundToTick(m_entry + (m_entry - oldSL));
      double newTP = RoundToTick(m_entry - (oldTP - m_entry));
      m_isLong = !m_isLong;
      m_sl = newSL;
      m_tp = newTP;
      EnforceLevelRules();
      Recalculate();
      SetStatus(StringFormat("Flipped to %s", m_isLong ? "LONG" : "SHORT"), clrAqua);
      Redraw();
   }

   bool HitTestHandle(const string name, const int mx, const int my, const int pad = 8) const
   {
      if(ObjectFind(0, name) < 0) return false;
      int hx = (int)ObjectGetInteger(0, name, OBJPROP_XDISTANCE);
      int hy = (int)ObjectGetInteger(0, name, OBJPROP_YDISTANCE);
      int hw = (int)ObjectGetInteger(0, name, OBJPROP_XSIZE);
      int hh = (int)ObjectGetInteger(0, name, OBJPROP_YSIZE);
      return (mx >= hx - pad && mx <= hx + hw + pad && my >= hy - pad && my <= hy + hh + pad);
   }

   bool HitTestBody(const int mx, const int my) const
   {
      int x1 = 0, x2 = 0, yTP = 0, ySL = 0;
      if(!ChartTimePriceToXY(0, 0, m_timeStart, m_tp, x1, yTP)) return false;
      if(!ChartTimePriceToXY(0, 0, m_timeEnd, m_sl, x2, ySL)) return false;
      int minX = MathMin(x1, x2), maxX = MathMax(x1, x2);
      int minY = MathMin(yTP, ySL), maxY = MathMax(yTP, ySL);
      return (mx >= minX && mx <= maxX && my >= minY && my <= maxY);
   }

public:
   CPositionTool()
   {
      m_visible = false;
      m_initialized = false;
      m_magic = 991234;
      m_deviationPts = 30;
      m_symbol = _Symbol;
      m_isLong = true;
      m_entry = 0.0;
      m_sl = 0.0;
      m_tp = 0.0;
      m_timeStart = 0;
      m_timeEnd = 0;
      m_marketLocked = false;
      m_sizeMode = PT_SIZE_PCT_TOTAL_EQ;
      m_sizeValue = 1.0;
      m_slMode = PT_LVL_BROKER;
      m_tpMode = PT_LVL_BROKER;
      m_usePointsInput = false;
      m_activeTicket = 0;
      m_activeIsPending = false;
      m_dragPart = PT_DRAG_NONE;
      m_mouseWasDown = false;
      m_dragStartX = 0;
      m_dragStartY = 0;
      m_dragStartPrice = 0.0;
      m_dragStartTime = 0;
      m_dragOrigEntry = 0.0;
      m_dragOrigSL = 0.0;
      m_dragOrigTP = 0.0;
      m_dragOrigT1 = 0;
      m_dragOrigT2 = 0;
      m_calcLots = 0.0;
      m_calcRiskMoney = 0.0;
      m_calcRiskPct = 0.0;
      m_calcRewardMoney = 0.0;
      m_calcRewardPct = 0.0;
      m_calcRR = 0.0;
      m_calcOrderType = ORDER_TYPE_BUY;
      m_calcValid = false;
      m_calcWarning = "";
      m_statusMessage = "Ready";
      m_statusColor = clrSilver;
      m_lastLabelRefreshMs = 0;
   }

   bool IsVisible() const { return m_visible; }
   bool HasVirtualRecords() const { return (ArraySize(m_virtuals) > 0); }
   long GetMagic() const { return m_magic; }

   void OnInit(const long magic, const int deviationPts = 30)
   {
      m_magic = magic;
      m_deviationPts = MathMax(1, deviationPts);
      m_symbol = _Symbol;
      m_trade.SetExpertMagicNumber(m_magic);
      m_trade.SetDeviationInPoints(m_deviationPts);
      ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);
      LoadVirtualRecords();
      m_initialized = true;

      if(AdoptExistingTicketOnSymbol())
      {
         m_visible = true;
         Recalculate();
         Redraw();
      }
   }

   void Show()
   {
      if(!m_initialized) return;
      m_symbol = _Symbol;
      ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);
      if(!AdoptExistingTicketOnSymbol())
      {
         InitDefaultGeometry();
         SetStatus("Drag handles or edit values", clrSilver);
      }
      m_visible = true;
      Recalculate();
      Redraw();
   }

   void Hide()
   {
      m_visible = false;
      m_dragPart = PT_DRAG_NONE;
      DeleteAllObjects();
   }

   void Toggle()
   {
      if(m_visible) Hide();
      else Show();
   }

   void OnDeinit()
   {
      SaveVirtualRecords();
      m_visible = false;
      m_dragPart = PT_DRAG_NONE;
      DeleteAllObjects();
   }

   void Redraw()
   {
      if(!m_visible) return;
      EnsureRect(PT_ZONE_TP, m_timeStart, m_entry, m_timeEnd, m_tp, C'18,72,38');
      EnsureRect(PT_ZONE_SL, m_timeStart, m_entry, m_timeEnd, m_sl, C'88,24,28');
      EnsureTrend(PT_LINE_ENTRY, m_timeStart, m_entry, m_timeEnd, m_entry, clrDodgerBlue, 2);
      UpdateHandleAndLabelPositions();
      DrawDock();
      ChartRedraw(0);
   }

   void OnTick()
   {
      if(!m_initialized) return;
      MonitorVirtualLevels();
      if(!m_visible) return;

      // Sync active ticket closure
      if(m_activeTicket > 0)
      {
         if(m_activeIsPending)
         {
            if(!OrderSelect(m_activeTicket))
            {
               if(PositionSelectByTicket(m_activeTicket))
               {
                  m_activeIsPending = false;
                  SetStatus(StringFormat("Filled #%I64u", m_activeTicket), clrLime);
               }
               else
               {
                  m_activeTicket = 0;
                  SetStatus("Pending order closed", clrSilver);
               }
            }
         }
         else if(!PositionSelectByTicket(m_activeTicket))
         {
            m_activeTicket = 0;
            SetStatus("Position closed", clrSilver);
         }
      }

      if(m_marketLocked && m_activeTicket == 0)
      {
         double live = RoundToTick(LiveRefPrice(m_isLong));
         if(live > 0.0)
         {
            m_entry = live;
            EnforceLevelRules();
         }
      }

      ulong nowMs = GetTickCount64();
      if(m_lastLabelRefreshMs == 0 || nowMs < m_lastLabelRefreshMs || (nowMs - m_lastLabelRefreshMs) >= 200)
      {
         m_lastLabelRefreshMs = nowMs;
         Recalculate();
         Redraw();
      }
   }

   bool OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
   {
      if(!m_initialized || !m_visible)
         return false;

      if(id == CHARTEVENT_CHART_CHANGE)
      {
         UpdateHandleAndLabelPositions();
         ChartRedraw(0);
         return false;
      }

      if(id == CHARTEVENT_OBJECT_CLICK)
      {
         if(StringFind(sparam, PT_PREFIX) != 0)
            return false;

         ObjectSetInteger(0, sparam, OBJPROP_STATE, false);

         if(sparam == PT_BTN_CANCEL)
         {
            Hide();
            return true;
         }
         if(sparam == PT_BTN_FLIP)
         {
            Flip();
            return true;
         }
         if(sparam == PT_BTN_MARKET)
         {
            if(m_activeTicket == 0)
            {
               m_marketLocked = !m_marketLocked;
               if(m_marketLocked)
               {
                  m_entry = RoundToTick(LiveRefPrice(m_isLong));
                  EnforceLevelRules();
                  SetStatus("Entry locked to live price", clrLime);
               }
               else
                  SetStatus("Entry unlocked", clrSilver);
               Recalculate();
               Redraw();
            }
            return true;
         }
         if(sparam == PT_BTN_SIZEMODE)
         {
            int next = ((int)m_sizeMode + 1) % 4;
            m_sizeMode = (ENUM_PT_SIZE_MODE)next;
            if(m_sizeMode == PT_SIZE_FIXED_LOTS && m_sizeValue >= 1.0) m_sizeValue = 0.10;
            else if((m_sizeMode == PT_SIZE_PCT_TOTAL_EQ || m_sizeMode == PT_SIZE_PCT_REM_EQ) && m_sizeValue > 10.0) m_sizeValue = 1.0;
            else if(m_sizeMode == PT_SIZE_FIXED_AMOUNT && m_sizeValue < 5.0) m_sizeValue = 100.0;
            Recalculate();
            Redraw();
            return true;
         }
         if(sparam == PT_BTN_SLMODE)
         {
            m_slMode = (ENUM_PT_LEVEL_MODE)(((int)m_slMode + 1) % 3);
            if(m_activeTicket > 0) ApplyLiveModification();
            else { Recalculate(); Redraw(); }
            return true;
         }
         if(sparam == PT_BTN_TPMODE)
         {
            m_tpMode = (ENUM_PT_LEVEL_MODE)(((int)m_tpMode + 1) % 3);
            if(m_activeTicket > 0) ApplyLiveModification();
            else { Recalculate(); Redraw(); }
            return true;
         }
         if(sparam == PT_BTN_UNIT)
         {
            m_usePointsInput = !m_usePointsInput;
            Redraw();
            return true;
         }
         if(sparam == PT_BTN_PLACE)
         {
            PlaceOrder();
            return true;
         }
         return true;
      }

      if(id == CHARTEVENT_OBJECT_ENDEDIT)
      {
         if(StringFind(sparam, PT_PREFIX) != 0)
            return false;

         double val = StringToDouble(ObjectGetString(0, sparam, OBJPROP_TEXT));
         if(sparam == PT_EDIT_SIZEVAL)
         {
            if(val > 0.0) m_sizeValue = val;
         }
         else if(sparam == PT_EDIT_ENTRY)
         {
            if(val > 0.0 && (m_activeTicket == 0 || m_activeIsPending))
            {
               m_entry = RoundToTick(val);
               m_marketLocked = false;
               EnforceLevelRules();
               if(m_activeTicket > 0 && m_activeIsPending) ApplyLiveModification();
            }
         }
         else if(sparam == PT_EDIT_SL)
         {
            if(val > 0.0)
            {
               if(m_usePointsInput)
                  m_sl = RoundToTick(m_entry + (m_isLong ? -1.0 : 1.0) * val * PointVal());
               else
                  m_sl = RoundToTick(val);
               EnforceLevelRules();
               if(m_activeTicket > 0) ApplyLiveModification();
            }
         }
         else if(sparam == PT_EDIT_TP)
         {
            if(val > 0.0)
            {
               if(m_usePointsInput)
                  m_tp = RoundToTick(m_entry + (m_isLong ? 1.0 : -1.0) * val * PointVal());
               else
                  m_tp = RoundToTick(val);
               EnforceLevelRules();
               if(m_activeTicket > 0) ApplyLiveModification();
            }
         }
         Recalculate();
         Redraw();
         return true;
      }

      if(id == CHARTEVENT_MOUSE_MOVE)
      {
         int mx = (int)lparam;
         int my = (int)dparam;
         int flags = (int)StringToInteger(sparam);
         bool leftDown = ((flags & 1) != 0);

         if(leftDown && !m_mouseWasDown)
         {
            ENUM_PT_DRAG_PART hit = PT_DRAG_NONE;
            if(HitTestHandle(PT_HDL_TP, mx, my))         hit = PT_DRAG_TP;
            else if(HitTestHandle(PT_HDL_SL, mx, my))    hit = PT_DRAG_SL;
            else if(HitTestHandle(PT_HDL_ENTRY, mx, my)) hit = PT_DRAG_ENTRY;
            else if(HitTestHandle(PT_HDL_WIDTH, mx, my)) hit = PT_DRAG_WIDTH;
            else if(HitTestBody(mx, my))                 hit = PT_DRAG_BODY;

            if(hit != PT_DRAG_NONE)
            {
               int subwin = 0;
               datetime dt = 0;
               double pr = 0.0;
               if(ChartXYToTimePrice(0, mx, my, subwin, dt, pr))
               {
                  m_dragPart = hit;
                  m_dragStartX = mx;
                  m_dragStartY = my;
                  m_dragStartPrice = pr;
                  m_dragStartTime = dt;
                  m_dragOrigEntry = m_entry;
                  m_dragOrigSL = m_sl;
                  m_dragOrigTP = m_tp;
                  m_dragOrigT1 = m_timeStart;
                  m_dragOrigT2 = m_timeEnd;
                  ChartSetInteger(0, CHART_MOUSE_SCROLL, false);
                  m_mouseWasDown = true;
                  return true;
               }
            }
         }
         else if(leftDown && m_dragPart != PT_DRAG_NONE)
         {
            int subwin = 0;
            datetime dt = 0;
            double pr = 0.0;
            if(ChartXYToTimePrice(0, mx, my, subwin, dt, pr))
            {
               double dP = pr - m_dragStartPrice;
               long   dT = (long)dt - (long)m_dragStartTime;

               if(m_dragPart == PT_DRAG_ENTRY && (m_activeTicket == 0 || m_activeIsPending))
               {
                  m_entry = RoundToTick(pr);
                  m_marketLocked = false;
               }
               else if(m_dragPart == PT_DRAG_TP)
               {
                  m_tp = RoundToTick(pr);
               }
               else if(m_dragPart == PT_DRAG_SL)
               {
                  m_sl = RoundToTick(pr);
               }
               else if(m_dragPart == PT_DRAG_WIDTH)
               {
                  int sec = PeriodSeconds(_Period);
                  if(sec <= 0) sec = 60;
                  if(dt > m_timeStart + sec)
                     m_timeEnd = dt;
               }
               else if(m_dragPart == PT_DRAG_BODY)
               {
                  if(m_activeTicket == 0 || m_activeIsPending)
                  {
                     m_entry = RoundToTick(m_dragOrigEntry + dP);
                     m_sl    = RoundToTick(m_dragOrigSL + dP);
                     m_tp    = RoundToTick(m_dragOrigTP + dP);
                     m_marketLocked = false;
                  }
                  m_timeStart = (datetime)((long)m_dragOrigT1 + dT);
                  m_timeEnd   = (datetime)((long)m_dragOrigT2 + dT);
               }
               EnforceLevelRules();
               Recalculate();
               Redraw();
            }
            m_mouseWasDown = true;
            return true;
         }
         else if(!leftDown && m_dragPart != PT_DRAG_NONE)
         {
            ENUM_PT_DRAG_PART finished = m_dragPart;
            m_dragPart = PT_DRAG_NONE;
            m_mouseWasDown = false;
            ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
            if(m_activeTicket > 0 &&
               (finished == PT_DRAG_SL || finished == PT_DRAG_TP || finished == PT_DRAG_ENTRY || finished == PT_DRAG_BODY))
            {
               ApplyLiveModification();
            }
            return true;
         }

         m_mouseWasDown = leftDown;
      }

      return false;
   }
};

#endif // MBP_POSITION_TOOL_MQH
