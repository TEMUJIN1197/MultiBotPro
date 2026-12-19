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
   ENUM_MBP_RENKO_V3_SIZE m_mode;
   ENUM_TIMEFRAMES m_timeframe;
   datetime m_cached_closed_bar;
   datetime m_cached_time;
   long m_cached_ticks;

public:
   CRenkoV3Sizing() : m_tick(0), m_point(0), m_value(0), m_digits(0),
                     m_atr(INVALID_HANDLE), m_mode(MBP_RENKO_V3_ATR_PERCENT),
                     m_timeframe(PERIOD_D1), m_cached_closed_bar(0),
                     m_cached_time(0), m_cached_ticks(0) {}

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
      m_symbol = symbol;
      m_mode = mode;
      m_value = value;
      m_timeframe = timeframe;
      m_point = SymbolInfoDouble(symbol, SYMBOL_POINT);
      m_tick = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      m_digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      m_cached_time = 0;
      m_cached_closed_bar = 0;
      m_cached_ticks = 0;
      if(m_tick <= 0 || m_point <= 0 || value <= 0 || !MathIsValidNumber(value))
         return false;
      if(mode != MBP_RENKO_V3_ATR_PERCENT)
         return true;
      if(period <= 0)
         return false;
      m_atr = iATR(symbol, timeframe, period);
      return m_atr != INVALID_HANDLE;
   }

   double TickSize() const { return m_tick; }

   long SizeAt(const datetime event_time)
   {
      if(m_tick <= 0)
         return 0;
      if(m_mode != MBP_RENKO_V3_ATR_PERCENT)
      {
         const double unit = m_mode == MBP_RENKO_V3_PIPS && (m_digits == 3 || m_digits == 5)
                             ? 10 * m_point : m_point;
         return (long)MathMax(1, MathRound(m_value * unit / m_tick));
      }
      if(m_atr == INVALID_HANDLE)
         return 0;
      // Reuse the last closed ATR throughout the same broker timeframe.
      const int seconds = PeriodSeconds(m_timeframe);
      if(m_cached_ticks > 0 && seconds > 0 && seconds <= 86400 &&
         event_time / seconds == m_cached_time / seconds)
         return m_cached_ticks;
      if(event_time == m_cached_time)
         return m_cached_ticks;
      const int current = iBarShift(m_symbol, m_timeframe, event_time, false);
      if(current < 0)
         return 0;
      const datetime closed_bar = iTime(m_symbol, m_timeframe, current + 1);
      if(closed_bar <= 0)
         return 0;
      if(closed_bar != m_cached_closed_bar || m_cached_ticks <= 0)
      {
         double atr[1];
         if(CopyBuffer(m_atr, 0, current + 1, 1, atr) != 1 || atr[0] <= 0 ||
            atr[0] == EMPTY_VALUE || !MathIsValidNumber(atr[0]))
         {
            // Keep live Renko updates flowing during D1 bar rollover if we already
            // have a valid prior ATR (do not advance m_cached_closed_bar so the
            // new D1 ATR is picked up as soon as the buffer is ready).
            if(m_cached_ticks > 0 && event_time >= m_cached_time)
               return m_cached_ticks;

            // During historical warmup, early bars can predate the first calculated
            // ATR value; fall forward to the earliest valid calculated bar so warmup
            // never deadlocks on a symbol with shorter history.
            int calc = BarsCalculated(m_atr);
            if(calc > 0 && current + 1 >= calc)
            {
               bool found = false;
               for(int sh = calc - 1; sh >= 1 && sh >= calc - 5; --sh)
               {
                  if(CopyBuffer(m_atr, 0, sh, 1, atr) == 1 && atr[0] > 0 &&
                     atr[0] != EMPTY_VALUE && MathIsValidNumber(atr[0]))
                  {
                     found = true;
                     break;
                  }
               }
               if(!found)
                  return 0;
            }
            else
            {
               return 0;
            }
         }
         m_cached_ticks = (long)MathMax(1, MathRound(atr[0] * m_value / (100 * m_tick)));
         m_cached_closed_bar = closed_bar;
      }
      m_cached_time = event_time;
      return m_cached_ticks;
   }
};

#endif
