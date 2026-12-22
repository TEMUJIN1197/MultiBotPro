#ifndef MULTIBOTPRO_RENKO_V3_SIZING
#define MULTIBOTPRO_RENKO_V3_SIZING

enum ENUM_MBP_RENKO_V3_SIZE
{
   MBP_RENKO_V3_ATR_PERCENT,
   MBP_RENKO_V3_POINTS,
   MBP_RENKO_V3_PIPS
};

string MBP_RenkoV3ReadyKey(const string output)
{
   return "SP.RV3." + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "." + output;
}

bool MBP_RenkoV3ExternalSymbol(const string output)
{
   if(!SymbolInfoInteger(output, SYMBOL_CUSTOM))
      return false;
   const string path = SymbolInfoString(output, SYMBOL_PATH);
   // A different Synaptix Prime terminal group is not an external feed.
   return path != "" && StringFind("\\" + path + "\\", "\\SynaptixPrime\\") < 0;
}

string MBP_RenkoV3OutputSymbol(const string source)
{
   const string external = source + "_V3";
   // Market Watch registration is enough to adopt an external producer's
   // custom feed. Requiring its chart to already be open caused the EA to
   // create a second private symbol and ignore the existing V3 rates.
   if(MBP_RenkoV3ExternalSymbol(external) && SymbolSelect(external, true))
      return external;
   return source + "_v3";
}

string MBP_RenkoV3SequenceKey(const string output)
{
   return MBP_RenkoV3ReadyKey(output) + ".S";
}

string MBP_RenkoV3CompletedTimeKey(const string output)
{
   return MBP_RenkoV3ReadyKey(output) + ".T";
}

string MBP_RenkoV3OwnerHighKey(const string output)
{
   return MBP_RenkoV3ReadyKey(output) + ".OH";
}

string MBP_RenkoV3OwnerLowKey(const string output)
{
   return MBP_RenkoV3ReadyKey(output) + ".OL";
}

bool MBP_SetRenkoV3OwnerChartId(const string output, const long chartId)
{
   if(output == "" || chartId <= 0)
      return false;
   const long high = chartId / 1000000;
   const long low = chartId % 1000000;
   return (GlobalVariableSet(MBP_RenkoV3OwnerHighKey(output), (double)high) != 0 &&
           GlobalVariableSet(MBP_RenkoV3OwnerLowKey(output), (double)low) != 0);
}

void MBP_ClearRenkoV3OwnerChartId(const string output)
{
   if(output == "")
      return;
   string hi = MBP_RenkoV3OwnerHighKey(output);
   string lo = MBP_RenkoV3OwnerLowKey(output);
   string legacy = MBP_RenkoV3ReadyKey(output) + ".OWN";
   if(GlobalVariableCheck(hi)) GlobalVariableDel(hi);
   if(GlobalVariableCheck(lo)) GlobalVariableDel(lo);
   if(GlobalVariableCheck(legacy)) GlobalVariableDel(legacy);
}

long MBP_RenkoV3OwnerChartId(const string output)
{
   if(output == "")
      return 0;
   string hi = MBP_RenkoV3OwnerHighKey(output);
   string lo = MBP_RenkoV3OwnerLowKey(output);
   if(!GlobalVariableCheck(hi) || !GlobalVariableCheck(lo))
      return 0;
   const long high = (long)GlobalVariableGet(hi);
   const long low = (long)GlobalVariableGet(lo);
   if(high <= 0 && low <= 0)
      return 0;
   return (high * 1000000) + low;
}

bool MBP_IsRenkoV3WorkerOwner(const string output, const long chartId)
{
   return (chartId > 0 && MBP_RenkoV3OwnerChartId(output) == chartId);
}

int MBP_RenkoV3CompletedShift(const string output, const ENUM_TIMEFRAMES timeframe)
{
   if(MBP_RenkoV3ExternalSymbol(output))
      return iTime(output, timeframe, 1) > 0 ? 1 : -1;
   double completed_time = 0;
   if(!GlobalVariableGet(MBP_RenkoV3CompletedTimeKey(output), completed_time) ||
      completed_time <= 0)
      return -1;
   const datetime completed = (datetime)completed_time;
   if(timeframe == PERIOD_M1)
   {
      int shift = iBarShift(output, PERIOD_M1, completed, true);
      if(shift >= 0)
         return shift;
      // Custom Renko V3 bars carry exact second-level timestamps; scan the
      // newest bars directly before falling back to iBarShift(completed, false)
      // (never truncate to completed_minute, which skips bars after a gap).
      for(int s = 0; s < 16; ++s)
      {
         const datetime t = iTime(output, PERIOD_M1, s);
         if(t <= 0)
            break;
         if(t == completed)
            return s;
         if(t < completed)
            break;
      }
      shift = iBarShift(output, PERIOD_M1, completed, false);
      if(shift < 0)
         return -1;
      const datetime bar_time = iTime(output, PERIOD_M1, shift);
      if(bar_time <= 0 || MathAbs((long)bar_time - (long)completed) > 60)
         return -1;
      return shift;
   }
   const int shift = iBarShift(output, timeframe, completed, false);
   if(shift != 0)
      return shift;
   // A higher timeframe can aggregate the preview and completed brick
   // into the same bar. Use the preceding aggregate in that case.
   return iTime(output, PERIOD_M1, 0) > completed ? 1 : 0;
}

bool MBP_RenkoV3FeedReady(const string output)
{
   if(MBP_RenkoV3ExternalSymbol(output))
      return iTime(output, PERIOD_M1, 1) > 0;
   double heartbeat = 0;
   if(!GlobalVariableGet(MBP_RenkoV3ReadyKey(output), heartbeat) || heartbeat <= 0)
      return false;
   const double age = (double)GetTickCount64() - heartbeat;
    // Timer handlers across charts are serialized and can exceed five seconds
    // while MT5 synchronizes a custom series. A stale *readiness* pulse should
    // not invalidate a feed that already has synchronized bars; sequence and
    // live-quote checks still prevent consuming partial data.
    return age >= 0 && age <= 30000;
}

class CRenkoV3Sizing
{
private:
   string m_symbol;
   double m_tick;
   double m_point;
   double m_value;
   int m_digits;
   int m_atr;
   int m_period;
   ENUM_MBP_RENKO_V3_SIZE m_mode;
   ENUM_TIMEFRAMES m_timeframe;
   datetime m_cached_closed_bar;
   datetime m_cached_time;
   long m_cached_ticks;
   ulong m_last_history_poke_ms;
   ulong m_init_ms;
   bool m_using_fallback_atr;
   string m_last_reason;

   bool ComputeFallbackATR(const MqlRates &rates[], const int count,
                           const datetime event_time, const int period,
                           double &outAtr)
   {
      outAtr = 0.0;
      const int n = MathMin(count, ArraySize(rates));
      if(n < 2 || period <= 0)
         return false;
      int last_closed = n - 2;
      int slot_idx = -1;
      for(int i = n - 1; i >= 0; --i)
      {
         if(rates[i].time <= event_time)
         {
            slot_idx = i;
            break;
         }
      }
      if(slot_idx > 0)
         last_closed = MathMin(slot_idx - 1, n - 2);
      if(last_closed < 0)
         return false;
      const int start_idx = MathMax(0, last_closed - period + 1);
      double sum = 0.0;
      int used = 0;
      for(int i = start_idx; i <= last_closed; ++i)
      {
         double tr = rates[i].high - rates[i].low;
         if(i > 0)
         {
            const double prev_c = rates[i - 1].close;
            if(prev_c > 0.0)
            {
               const double hc = MathAbs(rates[i].high - prev_c);
               const double lc = MathAbs(rates[i].low - prev_c);
               if(hc > tr) tr = hc;
               if(lc > tr) tr = lc;
            }
         }
         if(tr > 0.0 && MathIsValidNumber(tr))
         {
            sum += tr;
            ++used;
         }
      }
      if(used <= 0)
         return false;
      const double avg = sum / (double)used;
      if(avg <= 0.0 || !MathIsValidNumber(avg))
         return false;
      outAtr = avg;
      return true;
   }

public:
   CRenkoV3Sizing() : m_tick(0), m_point(0), m_value(0), m_digits(0),
                     m_atr(INVALID_HANDLE), m_period(0),
                     m_mode(MBP_RENKO_V3_ATR_PERCENT),
                     m_timeframe(PERIOD_D1), m_cached_closed_bar(0),
                     m_cached_time(0), m_cached_ticks(0),
                     m_last_history_poke_ms(0), m_init_ms(0),
                     m_using_fallback_atr(false), m_last_reason("") {}

   ~CRenkoV3Sizing() { Release(); }

   void Release()
   {
      if(m_atr != INVALID_HANDLE)
         IndicatorRelease(m_atr);
      m_atr = INVALID_HANDLE;
   }

   bool Init(const string symbol, const ENUM_MBP_RENKO_V3_SIZE mode,
             const double value, const ENUM_TIMEFRAMES timeframe, const int period)
   {
      Release();
      SymbolSelect(symbol, true);
      m_symbol = symbol;
      m_mode = mode;
      m_value = value;
      m_timeframe = timeframe;
      m_period = period;
      m_point = SymbolInfoDouble(symbol, SYMBOL_POINT);
      m_tick = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      m_digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      m_cached_time = 0;
      m_cached_closed_bar = 0;
      m_cached_ticks = 0;
      m_init_ms = GetTickCount64();
      m_last_history_poke_ms = 0;
      m_using_fallback_atr = false;
      m_last_reason = "";
      if(m_tick <= 0 || m_point <= 0 || value <= 0 || !MathIsValidNumber(value))
      {
         m_last_reason = "invalid tick/point size or brick value";
         return false;
      }
      if(mode != MBP_RENKO_V3_ATR_PERCENT)
         return true;
      if(period <= 0)
      {
         m_last_reason = "ATR period must be > 0";
         return false;
      }
      MqlRates poke[];
      CopyRates(symbol, timeframe, 0, MathMax(period + 32, 64), poke);
      ResetLastError();
      m_atr = iATR(symbol, timeframe, period);
      if(m_atr == INVALID_HANDLE)
         m_last_reason = "iATR handle creation failed (err " + IntegerToString(GetLastError()) + ")";
      return m_atr != INVALID_HANDLE;
   }

   double TickSize() const { return m_tick; }
   string LastReason() const { return m_last_reason; }
   ENUM_TIMEFRAMES Timeframe() const { return m_timeframe; }

   long SizeAt(const datetime event_time)
   {
      if(m_tick <= 0)
      {
         m_last_reason = "invalid tick size";
         return 0;
      }
      if(m_mode != MBP_RENKO_V3_ATR_PERCENT)
      {
         const double unit = m_mode == MBP_RENKO_V3_PIPS && (m_digits == 3 || m_digits == 5)
                             ? 10 * m_point : m_point;
         m_last_reason = "";
         return (long)MathMax(1, MathRound(m_value * unit / m_tick));
      }
      if(m_atr == INVALID_HANDLE)
      {
         m_last_reason = "ATR indicator handle invalid";
         return 0;
      }
      // Reuse the last closed ATR throughout the same broker timeframe unless
      // we are currently on a fallback ATR and due for a real D1/iATR retry.
      const int seconds = PeriodSeconds(m_timeframe);
      const ulong now_ms = GetTickCount64();
      const bool poke_due = (m_last_history_poke_ms == 0 ||
                             now_ms < m_last_history_poke_ms ||
                             (now_ms - m_last_history_poke_ms) >= 1000);
      const bool retry_fallback = (m_using_fallback_atr && poke_due);
      if(!retry_fallback)
      {
         if(m_cached_ticks > 0 && seconds > 0 && seconds <= 86400 &&
            event_time / seconds == m_cached_time / seconds)
            return m_cached_ticks;
         if(m_cached_ticks > 0 && event_time == m_cached_time)
            return m_cached_ticks;
      }

      ResetLastError();
      const int current = iBarShift(m_symbol, m_timeframe, event_time, false);
      const datetime closed_bar = current >= 0 ? iTime(m_symbol, m_timeframe, current + 1) : 0;
      int atr_err = GetLastError();
      if(current >= 0 && closed_bar > 0)
      {
         if(!m_using_fallback_atr && closed_bar == m_cached_closed_bar && m_cached_ticks > 0)
         {
            m_cached_time = event_time;
            m_last_reason = "";
            return m_cached_ticks;
         }
         double atr[1];
         ResetLastError();
         if(CopyBuffer(m_atr, 0, current + 1, 1, atr) == 1 && atr[0] > 0.0 &&
            atr[0] != EMPTY_VALUE && MathIsValidNumber(atr[0]))
         {
            m_cached_ticks = (long)MathMax(1, MathRound(atr[0] * m_value / (100.0 * m_tick)));
            m_cached_closed_bar = closed_bar;
            m_cached_time = event_time;
            m_using_fallback_atr = false;
            m_last_reason = "";
            return m_cached_ticks;
         }
         atr_err = GetLastError();

         // During historical warmup, early bars can predate the first calculated
         // ATR value; fall forward to the earliest valid calculated bar so warmup
         // never deadlocks on a symbol with shorter history.
         const int calc = BarsCalculated(m_atr);
         if(calc > 0 && current + 1 >= calc)
         {
            for(int sh = calc - 1; sh >= 1 && sh >= calc - 5; --sh)
            {
               if(CopyBuffer(m_atr, 0, sh, 1, atr) == 1 && atr[0] > 0.0 &&
                  atr[0] != EMPTY_VALUE && MathIsValidNumber(atr[0]))
               {
                  m_cached_ticks = (long)MathMax(1, MathRound(atr[0] * m_value / (100.0 * m_tick)));
                  m_cached_closed_bar = closed_bar;
                  m_cached_time = event_time;
                  m_using_fallback_atr = false;
                  m_last_reason = "";
                  return m_cached_ticks;
               }
            }
         }
      }

      if(poke_due)
      {
         m_last_history_poke_ms = now_ms;
         SymbolSelect(m_symbol, true);
         MqlRates dRates[];
         ResetLastError();
         const int dCount = CopyRates(m_symbol, m_timeframe, 0, MathMax(m_period + 32, 64), dRates);
         const int sync_err = GetLastError();
         const int availBars = Bars(m_symbol, m_timeframe);
         if(BarsCalculated(m_atr) <= 0 && availBars >= m_period + 2)
         {
            IndicatorRelease(m_atr);
            m_atr = iATR(m_symbol, m_timeframe, m_period);
         }
         if(dCount >= 2)
         {
            double fbAtr = 0.0;
            if(ComputeFallbackATR(dRates, dCount, event_time, m_period, fbAtr))
            {
               m_cached_ticks = (long)MathMax(1, MathRound(fbAtr * m_value / (100.0 * m_tick)));
               if(dCount >= m_period + 2)
               {
                  if(closed_bar > 0)
                     m_cached_closed_bar = closed_bar;
                  else if(dRates[dCount - 2].time > 0)
                     m_cached_closed_bar = dRates[dCount - 2].time;
               }
               m_cached_time = event_time;
               m_using_fallback_atr = true;
               m_last_reason = "";
               return m_cached_ticks;
            }
         }
         if(dCount < 2 && m_timeframe != PERIOD_H1 &&
            m_init_ms > 0 && now_ms >= m_init_ms && (now_ms - m_init_ms) >= 8000)
         {
            MqlRates h1Rates[];
            const int h1Count = CopyRates(m_symbol, PERIOD_H1, 0, 168, h1Rates);
            if(h1Count >= 2)
            {
               double h1Atr = 0.0;
               const int h1Period = MathMin(h1Count - 1, MathMax(24, m_period));
               if(ComputeFallbackATR(h1Rates, h1Count, event_time, h1Period, h1Atr))
               {
                  double scaledAtr = h1Atr;
                  if(seconds > 0 && seconds != 3600)
                     scaledAtr = h1Atr * MathSqrt((double)seconds / 3600.0);
                  if(scaledAtr > 0.0 && MathIsValidNumber(scaledAtr))
                  {
                     m_cached_ticks = (long)MathMax(1, MathRound(scaledAtr * m_value / (100.0 * m_tick)));
                     m_cached_time = event_time;
                     m_using_fallback_atr = true;
                     m_last_reason = "";
                     return m_cached_ticks;
                  }
               }
            }
         }

         if(current < 0)
            m_last_reason = "iBarShift<0 on " + m_symbol + " " + EnumToString(m_timeframe) +
                            " (bars=" + IntegerToString(availBars) +
                            ", copied=" + IntegerToString(dCount) +
                            ", synced=" + IntegerToString((int)SeriesInfoInteger(m_symbol, m_timeframe, SERIES_SYNCHRONIZED)) +
                            ", err=" + IntegerToString(sync_err != 0 ? sync_err : atr_err) + ")";
         else if(closed_bar <= 0)
            m_last_reason = "no closed bar yet on " + m_symbol + " " + EnumToString(m_timeframe) +
                            " (bars=" + IntegerToString(availBars) +
                            ", copied=" + IntegerToString(dCount) +
                            ", shift=" + IntegerToString(current) +
                            ", err=" + IntegerToString(sync_err != 0 ? sync_err : atr_err) + ")";
         else
            m_last_reason = "CopyBuffer(iATR) pending on " + m_symbol + " " + EnumToString(m_timeframe) +
                            " (calc=" + IntegerToString(BarsCalculated(m_atr)) +
                            ", bars=" + IntegerToString(availBars) +
                            ", copied=" + IntegerToString(dCount) +
                            ", shift=" + IntegerToString(current + 1) +
                            ", err=" + IntegerToString(atr_err != 0 ? atr_err : sync_err) + ")";
      }

      // Keep live/warmup Renko updates flowing during transient sync waits or
      // D1 rollover if we already have a valid prior ATR (do not advance
      // m_cached_closed_bar so the real ATR is picked up as soon as ready).
      if(m_cached_ticks > 0)
      {
         m_cached_time = event_time;
         return m_cached_ticks;
      }

      if(m_last_reason == "")
         m_last_reason = "waiting for " + EnumToString(m_timeframe) + " ATR history on " + m_symbol;
      return 0;
   }
};

#endif
