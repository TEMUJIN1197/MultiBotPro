#ifndef __MULTIBOTPRO_CUSTOMSYMBOLPUBLISHER_MQH__
#define __MULTIBOTPRO_CUSTOMSYMBOLPUBLISHER_MQH__

// Common, deterministic publishing path for every synthetic chart engine.
// This replaces the old retry/degrade publisher, which could leave a custom
// symbol displaying stale rates after one malformed or out-of-order batch.

#define MBP_CUSTOM_PUBLISHER_MAX_CACHED_RATES 4096
#define MBP_REFERENCE_CHART_ENGINE_REVISION 20261213

bool MBP_ResetCustomSymbolForEngineRevision(const string symbol)
{
   if(symbol == "" || !SymbolInfoInteger(symbol, SYMBOL_CUSTOM))
      return false;

   uint hash = 2166136261;
   for(int i = 0; i < StringLen(symbol); i++)
   {
      hash ^= (uint)StringGetCharacter(symbol, i);
      hash *= 16777619;
   }
   string key = "MBP_CHART_ENGINE_REV_" + IntegerToString((int)(hash & 0x7FFFFFFF));
   double revision = GlobalVariableCheck(key) ? GlobalVariableGet(key) : 0.0;
   if(revision == (double)MBP_REFERENCE_CHART_ENGINE_REVISION)
      return true;

   ResetLastError();
   int ratesDeleted = CustomRatesDelete(symbol, 0, LONG_MAX);
   int ratesError = _LastError;
   ResetLastError();
   int ticksDeleted = CustomTicksDelete(symbol, 0, LONG_MAX);
   int ticksError = _LastError;
   if(ratesDeleted < 0 || ticksDeleted < 0 || ratesError != 0 || ticksError != 0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         Print("[ChartEngine] Could not clear stale custom history for ", symbol,
               " rates_error=", ratesError, " ticks_error=", ticksError);
      return false;
   }

   GlobalVariableSet(key, (double)MBP_REFERENCE_CHART_ENGINE_REVISION);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print("[ChartEngine] Cleared stale custom rates/ticks for ", symbol,
            " before reference engine rebuild.");
   return true;
}

void MBP_SwapCustomRate(MqlRates &left, MqlRates &right, int &leftOrder, int &rightOrder)
{
   MqlRates rate = left;
   left = right;
   right = rate;
   int order = leftOrder;
   leftOrder = rightOrder;
   rightOrder = order;
}

bool MBP_CustomRateBefore(const MqlRates &left, const int leftOrder,
                          const MqlRates &right, const int rightOrder)
{
   if(left.time != right.time)
      return left.time < right.time;
   return leftOrder < rightOrder;
}

void MBP_QuickSortCustomRates(MqlRates &rates[], int &orders[], const int lo, const int hi)
{
   int i = lo;
   int j = hi;
   int pivotIndex = lo + (hi - lo) / 2;
   MqlRates pivot = rates[pivotIndex];
   int pivotOrder = orders[pivotIndex];

   while(i <= j)
   {
      while(MBP_CustomRateBefore(rates[i], orders[i], pivot, pivotOrder)) i++;
      while(MBP_CustomRateBefore(pivot, pivotOrder, rates[j], orders[j])) j--;
      if(i <= j)
      {
         MBP_SwapCustomRate(rates[i], rates[j], orders[i], orders[j]);
         i++;
         j--;
      }
   }

   if(lo < j) MBP_QuickSortCustomRates(rates, orders, lo, j);
   if(i < hi) MBP_QuickSortCustomRates(rates, orders, i, hi);
}

class CCustomSymbolPublisher
{
protected:
   string   m_customSymbol;
   long     m_lastLiveTickMsc;
   bool     m_tickMirroringEnabled;
   int      m_tickMirrorFailureCount;
   ulong    m_tickMirrorRetryAfterMs;
   bool     m_tickMirrorWarningLogged;
   bool     m_flushPending;
   ulong    m_lastFlushTryMs;
   MqlRates m_rateCache[];

public:
   CCustomSymbolPublisher() : m_customSymbol(""),
                              m_lastLiveTickMsc(0),
                              m_tickMirroringEnabled(true),
                              m_tickMirrorFailureCount(0),
                              m_tickMirrorRetryAfterMs(0),
                              m_tickMirrorWarningLogged(false),
                              m_flushPending(false),
                              m_lastFlushTryMs(0)
   {
      ArrayFree(m_rateCache);
   }

   virtual ~CCustomSymbolPublisher() {}

protected:
   void ResetPublisherState()
   {
      m_lastLiveTickMsc = 0;
      m_tickMirroringEnabled = true;
      m_tickMirrorFailureCount = 0;
      m_tickMirrorRetryAfterMs = 0;
      m_tickMirrorWarningLogged = false;
      m_flushPending = false;
      m_lastFlushTryMs = 0;
      ArrayFree(m_rateCache);
   }

   void PublishLiveStateTick(const datetime syntheticTime,
                             long tickTimeMsc,
                             const double sourceBid,
                             const double sourceAsk,
                             const double syntheticLast,
                             const bool allowMirrorDegrade)
   {
      if(m_customSymbol == "")
         return;

      double point = MBP_GetSymbolPointSize(m_customSymbol);
      double bid = (sourceBid > 0.0 ? sourceBid : syntheticLast);
      double ask = (sourceAsk > 0.0 ? sourceAsk : syntheticLast);
      double last = (syntheticLast > 0.0 ? syntheticLast : bid);
      if(point > 0.0)
      {
         double tickSize = SymbolInfoDouble(m_customSymbol, SYMBOL_TRADE_TICK_SIZE);
         if(tickSize <= 0.0) tickSize = point;
         bid = MathRound(bid / tickSize) * tickSize;
         ask = MathRound(ask / tickSize) * tickSize;
         last = MathRound(last / tickSize) * tickSize;
      }

      // Keep quote properties live even if the terminal rejects mirrored ticks.
      ResetLastError();
      CustomSymbolSetDouble(m_customSymbol, SYMBOL_BID, bid);
      CustomSymbolSetDouble(m_customSymbol, SYMBOL_ASK, ask);
      CustomSymbolSetDouble(m_customSymbol, SYMBOL_LAST, last);

      if(!m_tickMirroringEnabled)
         return;

      ulong nowMs = GetTickCount64();
      if(nowMs < m_tickMirrorRetryAfterMs)
         return;

      if(tickTimeMsc <= 0)
         tickTimeMsc = (syntheticTime > 0 ? (long)syntheticTime * 1000 : (long)TimeCurrent() * 1000);
      if(tickTimeMsc <= m_lastLiveTickMsc)
         tickTimeMsc = m_lastLiveTickMsc + 1;

      MqlTick tick[1];
      ZeroMemory(tick[0]);
      tick[0].time_msc = tickTimeMsc;
      tick[0].time = (datetime)(tickTimeMsc / 1000);
      tick[0].bid = bid;
      tick[0].ask = ask;
      tick[0].last = last;
      tick[0].volume = 1;
      tick[0].volume_real = 1.0;
      tick[0].flags = TICK_FLAG_BID | TICK_FLAG_ASK | TICK_FLAG_LAST | TICK_FLAG_VOLUME;

      ResetLastError();
      if(!CustomTicksAdd(m_customSymbol, tick, 1))
      {
         int error = _LastError;
         m_tickMirrorFailureCount++;
         m_tickMirrorRetryAfterMs = nowMs + (allowMirrorDegrade ? 1000 : 250);
         if(!m_tickMirrorWarningLogged && MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         {
            Print("[CustomPublisher] Tick mirror retry for ", m_customSymbol,
                  " error=", error, "; synthetic rates and quote properties remain active.");
            m_tickMirrorWarningLogged = true;
         }
         return;
      }

      m_tickMirrorFailureCount = 0;
      m_tickMirrorRetryAfterMs = 0;
      m_tickMirrorWarningLogged = false;
      m_lastLiveTickMsc = tickTimeMsc;
   }

   bool SafeCustomRatesUpdate(const MqlRates &rates[], const int count)
   {
      if(count <= 0)
         return true;
      if(m_customSymbol == "" || !SymbolInfoInteger(m_customSymbol, SYMBOL_CUSTOM))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[CustomPublisher] Refusing rate publish: symbol is not a custom symbol: ", m_customSymbol);
         return false;
      }

      MqlRates batch[];
      int orders[];
      ArrayResize(batch, count);
      ArrayResize(orders, count);
      int valid = 0;
      for(int i = 0; i < count; i++)
      {
         const MqlRates rate = rates[i];
         if(rate.time <= 0 || !MathIsValidNumber(rate.open) || !MathIsValidNumber(rate.high) ||
            !MathIsValidNumber(rate.low) || !MathIsValidNumber(rate.close) ||
            rate.open <= 0.0 || rate.high <= 0.0 || rate.low <= 0.0 || rate.close <= 0.0)
            continue;

         batch[valid] = rate;
         batch[valid].high = MathMax(rate.high, MathMax(rate.open, rate.close));
         batch[valid].low = MathMin(rate.low, MathMin(rate.open, rate.close));
         orders[valid] = i;
         valid++;
      }
      if(valid <= 0)
         return false;

      ArrayResize(batch, valid);
      ArrayResize(orders, valid);
      if(valid > 1)
         MBP_QuickSortCustomRates(batch, orders, 0, valid - 1);

      // Keep the last supplied update for a duplicate timestamp.
      int unique = 0;
      for(int i = 0; i < valid; i++)
      {
         if(unique > 0 && batch[unique - 1].time == batch[i].time)
            batch[unique - 1] = batch[i];
         else
         {
            batch[unique] = batch[i];
            unique++;
         }
      }
      ArrayResize(batch, unique);

      // Retry the previous failed range together with the new range. Sorting
      // and de-duplication happen again so a retry can never poison the queue.
      if(m_flushPending && ArraySize(m_rateCache) > 0)
      {
         MqlRates combined[];
         int cached = ArraySize(m_rateCache);
         ArrayResize(combined, cached + unique);
         for(int i = 0; i < cached; i++) combined[i] = m_rateCache[i];
         for(int i = 0; i < unique; i++) combined[cached + i] = batch[i];
         int combinedOrder[];
         ArrayResize(combinedOrder, cached + unique);
         for(int i = 0; i < cached + unique; i++) combinedOrder[i] = i;
         if(cached + unique > 1)
            MBP_QuickSortCustomRates(combined, combinedOrder, 0, cached + unique - 1);

         unique = 0;
         for(int i = 0; i < ArraySize(combined); i++)
         {
            if(unique > 0 && combined[unique - 1].time == combined[i].time)
               combined[unique - 1] = combined[i];
            else
            {
               combined[unique] = combined[i];
               unique++;
            }
         }
         ArrayResize(combined, unique);
         ArrayResize(batch, unique);
         for(int i = 0; i < unique; i++)
            batch[i] = combined[i];
      }

      m_lastFlushTryMs = GetTickCount64();
      ResetLastError();
      if(!CustomRatesUpdate(m_customSymbol, batch, ArraySize(batch)))
      {
         int error = _LastError;
         int keep = MathMin(ArraySize(batch), MBP_CUSTOM_PUBLISHER_MAX_CACHED_RATES);
         ArrayResize(m_rateCache, keep);
         for(int i = 0; i < keep; i++)
            m_rateCache[i] = batch[ArraySize(batch) - keep + i];
         m_flushPending = true;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[CustomPublisher] Rate publish failed for ", m_customSymbol,
                  " error=", error, " input=", count, " valid=", valid,
                  " sorted_unique=", ArraySize(batch), "; retry queued.");
         return false;
      }

      ArrayFree(m_rateCache);
      m_flushPending = false;
      return true;
   }
};

#endif
