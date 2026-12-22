#ifndef __MULTIBOTPRO_REFERENCE_CHART_ENGINES_MQH__
#define __MULTIBOTPRO_REFERENCE_CHART_ENGINES_MQH__

#include "MultiBotPro_CustomSymbolPublisher.mqh"

enum ENUM_MBP_REFERENCE_ENGINE
{
   MBP_REF_HEIKEN_ASHI = 0,
   MBP_REF_CUSTOM_TIME = 1
};

class CReferenceChartEngine : public CCustomSymbolPublisher
{
protected:
   string                    m_sourceSymbol;
   long                      m_chartId;
   ENUM_MBP_REFERENCE_ENGINE m_engine;
   ENUM_TIMEFRAMES           m_haTimeframe;
   int                       m_historyDays;
   int                       m_secondsPerBar;
   int                       m_digits;
   double                    m_point;
   double                    m_tickSize;
   double                    m_prevHAOpen;
   double                    m_prevHAClose;
   double                    m_rawHAOpen;
   double                    m_rawHAHigh;
   double                    m_rawHALow;
   double                    m_rawHAClose;
   long                      m_rawHAVolume;
   datetime                  m_rawHATime;
   datetime                  m_lastClosedTime;
   datetime                  m_liveInterval;
   datetime                  m_liveBucket;
   SMBPCustomBar             m_closed[];
   SMBPCustomBar             m_pending[];
   SMBPCustomBar             m_live;
   bool                      m_hasLive;
   bool                      m_historyBuilt;
   int                       m_historyRetries;
   ulong                     m_lastHistoryTryMs;

public:
   CReferenceChartEngine() : m_sourceSymbol(""), m_chartId(0),
      m_engine(MBP_REF_HEIKEN_ASHI), m_haTimeframe(PERIOD_M1),
      m_historyDays(5), m_secondsPerBar(60), m_digits(0),
      m_point(0.0), m_tickSize(0.0), m_prevHAOpen(0.0),
      m_prevHAClose(0.0), m_rawHAOpen(0.0), m_rawHAHigh(0.0),
      m_rawHALow(0.0), m_rawHAClose(0.0), m_rawHAVolume(0),
      m_rawHATime(0), m_lastClosedTime(0), m_liveInterval(0), m_liveBucket(0), m_hasLive(false),
      m_historyBuilt(false), m_historyRetries(0), m_lastHistoryTryMs(0)
   {
      ArrayFree(m_closed);
      ArrayFree(m_pending);
   }

   ~CReferenceChartEngine() { Deinit(); }

   void Configure(const string source, const string custom,
                  const ENUM_MBP_REFERENCE_ENGINE engine,
                  const int historyDays, const int secondsPerBar = 60)
   {
      ResetPublisherState();
      m_sourceSymbol = source;
      m_customSymbol = custom;
      m_engine = engine;
      m_historyDays = MathMax(1, historyDays);
      m_secondsPerBar = MathMax(1, secondsPerBar);
      m_chartId = 0;
      m_digits = (int)SymbolInfoInteger(source, SYMBOL_DIGITS);
      m_point = MBP_GetSymbolPointSize(source);
      m_tickSize = SymbolInfoDouble(source, SYMBOL_TRADE_TICK_SIZE);
      if(m_tickSize <= 0.0) m_tickSize = m_point;
      m_historyRetries = 0;
      m_lastHistoryTryMs = 0;
      ResetBuildState();
   }

   bool PrepareStartup(const int daysBack = 0)
   {
      if(daysBack > 0) m_historyDays = daysBack;
      return BuildHistory(m_historyDays);
   }

   bool IsHistoryPending() const { return !m_historyBuilt; }

   bool BuildHistory(const int daysBack = 0)
   {
      int days = (daysBack > 0 ? daysBack : m_historyDays);
      datetime endTime = TimeCurrent();
      datetime startTime = endTime - (datetime)days * 86400;
      m_lastHistoryTryMs = GetTickCount64();
      ResetBuildState();

      if(m_engine == MBP_REF_CUSTOM_TIME && m_secondsPerBar < 60)
      {
         long maxSubMinSpan = (long)MathMax(3600, m_secondsPerBar * 1500);
         long spanSec = MathMin((long)days * 86400, maxSubMinSpan);
         datetime tickStartTime = endTime - (datetime)spanSec;
         MqlTick ticks[];
         int copiedTicks = CopyTicksRange(m_sourceSymbol, ticks, COPY_TICKS_ALL,
                                          (ulong)tickStartTime * 1000,
                                          (ulong)endTime * 1000);
         if(copiedTicks <= 0)
         {
            m_historyRetries++;
            if(m_historyRetries < 3)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                  Print("[ChartEngine] tick history syncing for ", m_sourceSymbol,
                        " (attempt ", m_historyRetries, "/3, err=", GetLastError(), "); will retry.");
               return false;
            }
            MqlRates fallbackRates[];
            ArraySetAsSeries(fallbackRates, false);
            int copiedFallback = CopyRates(m_sourceSymbol, PERIOD_M1, tickStartTime, endTime, fallbackRates);
            if(copiedFallback <= 0)
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                  Print("[ChartEngine] fallback M1 history unavailable for custom-time source ",
                        m_sourceSymbol, " error=", GetLastError());
               return false;
            }
            datetime nowMin = endTime - (endTime % 60);
            for(int i = 0; i < copiedFallback; i++)
            {
               const MqlRates bar = fallbackRates[i];
               datetime slot = nowMin - (datetime)(copiedFallback - 1 - i) * 60;
               if(i < copiedFallback - 1)
               {
                  SMBPCustomBar cb;
                  cb.time = slot;
                  cb.open = bar.open;
                  cb.high = bar.high;
                  cb.low = bar.low;
                  cb.close = bar.close;
                  cb.tick_volume = MathMax(1, bar.tick_volume);
                  PushClosed(cb);
               }
               else
               {
                  m_liveBucket = bar.time - (bar.time % MathMax(1, m_secondsPerBar));
                  m_liveInterval = slot;
                  SetLive(slot, bar.open, bar.high, bar.low, bar.close, MathMax(1, bar.tick_volume));
               }
            }
            bool fbOk = PublishFullHistory();
            if(fbOk)
            {
               m_historyBuilt = true;
               m_historyRetries = 0;
            }
            return fbOk;
         }
         for(int i = 0; i < copiedTicks; i++)
            ProcessTickInternal(ticks[i], false);

         int closedCount = ArraySize(m_closed);
         int totalBars = closedCount + (m_hasLive ? 1 : 0);
         if(totalBars > 0)
         {
            datetime nowMin = endTime - (endTime % 60);
            for(int k = 0; k < closedCount; k++)
               m_closed[k].time = nowMin - (datetime)(totalBars - 1 - k) * 60;
            m_lastClosedTime = (closedCount > 0 ? m_closed[closedCount - 1].time : 0);
            if(m_hasLive)
            {
               m_live.time = nowMin;
               m_liveInterval = nowMin;
            }
         }
         bool ok = PublishFullHistory();
         if(ok)
         {
            m_historyBuilt = true;
            m_historyRetries = 0;
         }
         return ok;
      }

      if(m_engine == MBP_REF_CUSTOM_TIME)
      {
         MqlRates sourceRates[];
         ArraySetAsSeries(sourceRates, false);
         int copied = CopyRates(m_sourceSymbol, PERIOD_M1, startTime, endTime, sourceRates);
         if(copied <= 0)
         {
            m_historyRetries++;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
               Print("[ChartEngine] source history unavailable for ", m_sourceSymbol,
                     " timeframe=PERIOD_M1 attempt=", m_historyRetries,
                     " error=", GetLastError(), "; will retry.");
            return false;
         }

         int period = MathMax(60, m_secondsPerBar);
         for(int i = 0; i < copied; i++)
         {
            const MqlRates bar = sourceRates[i];
            datetime bucket = bar.time - (bar.time % period);
            if(!m_hasLive || bucket > m_liveBucket)
            {
               if(m_hasLive) PushClosed(m_live);
               datetime slot = bucket - (bucket % 60);
               if(slot <= m_lastClosedTime) slot = m_lastClosedTime + 60;
               m_liveBucket = bucket;
               m_liveInterval = slot;
               SetLive(slot, bar.open, bar.high, bar.low, bar.close, MathMax(1, bar.tick_volume));
            }
            else
            {
               SetLive(m_liveInterval, m_live.open,
                       MathMax(m_live.high, bar.high),
                       MathMin(m_live.low, bar.low),
                       bar.close,
                       m_live.tick_volume + MathMax(1, bar.tick_volume));
            }
         }
         bool ok = PublishFullHistory();
         if(ok)
         {
            m_historyBuilt = true;
            m_historyRetries = 0;
         }
         return ok;
      }

      m_haTimeframe = PERIOD_M1;
      MqlRates sourceRates[];
      ArraySetAsSeries(sourceRates, false);
      int copied = CopyRates(m_sourceSymbol, PERIOD_M1, startTime, endTime, sourceRates);
      if(copied <= 0)
      {
         m_historyRetries++;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("[ChartEngine] source history unavailable for ", m_sourceSymbol,
                  " timeframe=PERIOD_M1 attempt=", m_historyRetries,
                  " error=", GetLastError(), "; will retry.");
         return false;
      }

      for(int i = 0; i < copied; i++)
      {
         const MqlRates bar = sourceRates[i];
         bool completed = (i < copied - 1);
         if(!completed)
         {
            m_rawHATime = bar.time - (bar.time % 60);
            m_rawHAOpen = bar.open;
            m_rawHAHigh = bar.high;
            m_rawHALow = bar.low;
            m_rawHAClose = bar.close;
            m_rawHAVolume = MathMax(1, bar.tick_volume);
         }
         BuildHeikenAshi(bar, completed);
      }
      bool ok = PublishFullHistory();
      if(ok)
      {
         m_historyBuilt = true;
         m_historyRetries = 0;
      }
      return ok;
   }

   void SetChartID(const long chartId) { m_chartId = chartId; }

   void Deinit()
   {
      m_chartId = 0;
      ArrayFree(m_closed);
      ArrayFree(m_pending);
      m_hasLive = false;
   }

   void ProcessTick(const MqlTick &tick) { ProcessTickInternal(tick, true); }

   int ProcessTickBatch(const MqlTick &ticks[], const int start, const int count)
   {
      if(start < 0 || count <= 0) return 0;
      int limit = MathMin(count, ArraySize(ticks) - start);
      for(int i = 0; i < limit; i++)
         ProcessTick(ticks[start + i]);
      return limit;
   }

   void ProcessTimer(const MqlTick &tick, const bool hasTick)
   {
      if(!m_historyBuilt)
      {
         ulong nowMs = GetTickCount64();
         if(m_lastHistoryTryMs == 0 || nowMs < m_lastHistoryTryMs || (nowMs - m_lastHistoryTryMs) >= 3000)
            BuildHistory(m_historyDays);
         if(!m_historyBuilt)
            return;
      }
      if(hasTick) ProcessTick(tick);
      else if(m_hasLive) PublishChanged();
   }

   void ProcessTimer()
   {
      MqlTick emptyTick;
      ZeroMemory(emptyTick);
      ProcessTimer(emptyTick, false);
   }

   void DrawVisuals(const long magic) { }

   bool GetBar(const int shift, SMBPCustomBar &outBar)
   {
      if(shift < 0) return false;
      MqlRates rate[1];
      if(CopyRates(m_customSymbol, PERIOD_M1, shift, 1, rate) != 1)
         return false;
      outBar.time = rate[0].time;
      outBar.open = rate[0].open;
      outBar.high = rate[0].high;
      outBar.low = rate[0].low;
      outBar.close = rate[0].close;
      outBar.tick_volume = rate[0].tick_volume;
      return true;
   }

protected:
   void ResetBuildState()
   {
      ArrayFree(m_closed);
      ArrayFree(m_pending);
      m_prevHAOpen = 0.0;
      m_prevHAClose = 0.0;
      m_rawHAOpen = 0.0;
      m_rawHAHigh = 0.0;
      m_rawHALow = 0.0;
      m_rawHAClose = 0.0;
      m_rawHAVolume = 0;
      m_rawHATime = 0;
      m_lastClosedTime = 0;
      m_liveInterval = 0;
      m_liveBucket = 0;
      m_hasLive = false;
      m_historyBuilt = false;
   }

   double NormalizePrice(const double price) const
   {
      double step = (m_tickSize > 0.0 ? m_tickSize : m_point);
      if(step <= 0.0) return NormalizeDouble(price, m_digits);
      return NormalizeDouble(MathRound(price / step) * step, m_digits);
   }

   void PushClosed(const SMBPCustomBar &inputBar)
   {
      SMBPCustomBar bar = inputBar;
      if(bar.time % 60 != 0)
         bar.time -= (bar.time % 60);
      if(bar.time <= m_lastClosedTime)
         bar.time = m_lastClosedTime + 60;
      int closedCount = ArraySize(m_closed);
      ArrayResize(m_closed, closedCount + 1, 512);
      m_closed[closedCount] = bar;
      int pendingCount = ArraySize(m_pending);
      ArrayResize(m_pending, pendingCount + 1, 32);
      m_pending[pendingCount] = bar;
      m_lastClosedTime = bar.time;
   }

   void SetLive(const datetime time, const double open, const double high,
                const double low, const double close, const long volume)
   {
      m_live.time = time;
      m_live.open = NormalizePrice(open);
      m_live.close = NormalizePrice(close);
      m_live.high = NormalizePrice(MathMax(high, MathMax(open, close)));
      m_live.low = NormalizePrice(MathMin(low, MathMin(open, close)));
      m_live.tick_volume = MathMax(1, volume);
      m_hasLive = true;
   }

   void BuildHeikenAshi(const MqlRates &source, const bool completed)
   {
      double close = (source.open + source.high + source.low + source.close) / 4.0;
      double open = (m_prevHAOpen == 0.0
                     ? (source.open + source.close) / 2.0
                     : (m_prevHAOpen + m_prevHAClose) / 2.0);
      SMBPCustomBar bar;
      bar.time = source.time;
      if(bar.time % 60 != 0) bar.time -= (bar.time % 60);
      if(bar.time <= m_lastClosedTime) bar.time = m_lastClosedTime + 60;
      bar.open = NormalizePrice(open);
      bar.close = NormalizePrice(close);
      bar.high = NormalizePrice(MathMax(source.high, MathMax(bar.open, bar.close)));
      bar.low = NormalizePrice(MathMin(source.low, MathMin(bar.open, bar.close)));
      bar.tick_volume = MathMax(1, source.tick_volume);
      if(completed)
      {
         PushClosed(bar);
         m_prevHAOpen = bar.open;
         m_prevHAClose = bar.close;
      }
      SetLive(bar.time, bar.open, bar.high, bar.low, bar.close, bar.tick_volume);
   }

   void ProcessTimedPrice(const double price, const datetime time, const long volume)
   {
      if(price <= 0.0) return;
      int period = MathMax(1, m_secondsPerBar);
      datetime bucket = time - (time % period);
      if(!m_hasLive || bucket > m_liveBucket)
      {
         if(m_hasLive) PushClosed(m_live);
         datetime nextSlot;
         if(period < 60)
            nextSlot = (m_lastClosedTime > 0 ? m_lastClosedTime + 60 : (time - (time % 60)));
         else
         {
            nextSlot = bucket - (bucket % 60);
            if(nextSlot <= m_lastClosedTime) nextSlot = m_lastClosedTime + 60;
         }
         m_liveBucket = bucket;
         m_liveInterval = nextSlot;
         SetLive(nextSlot, price, price, price, price, MathMax(1, volume));
      }
      else
      {
         SetLive(m_liveInterval, m_live.open, MathMax(m_live.high, price),
                 MathMin(m_live.low, price), price,
                 m_live.tick_volume + MathMax(1, volume));
      }
   }

   void ProcessTickInternal(const MqlTick &tick, const bool publish)
   {
      double price = (tick.bid > 0.0 ? tick.bid : (tick.last > 0.0 ? tick.last : tick.ask));
      if(price <= 0.0) return;
      datetime time = (tick.time > 0 ? tick.time : TimeCurrent());

      if(m_engine == MBP_REF_CUSTOM_TIME)
         ProcessTimedPrice(price, time, (long)MathMax(1.0, tick.volume));
      else
      {
         int period = PeriodSeconds(m_haTimeframe);
         if(period <= 0) period = 60;
         datetime interval = time - (time % period);
         if(m_rawHATime <= 0 || interval > m_rawHATime)
         {
            if(m_hasLive)
            {
               PushClosed(m_live);
               m_prevHAOpen = m_live.open;
               m_prevHAClose = m_live.close;
            }
            m_rawHATime = interval;
            m_rawHAOpen = price;
            m_rawHAHigh = price;
            m_rawHALow = price;
            m_rawHAClose = price;
            m_rawHAVolume = 1;
         }
         else
         {
            m_rawHAHigh = MathMax(m_rawHAHigh, price);
            m_rawHALow = MathMin(m_rawHALow, price);
            m_rawHAClose = price;
            m_rawHAVolume++;
         }
         MqlRates raw;
         raw.time = m_rawHATime;
         raw.open = m_rawHAOpen;
         raw.high = m_rawHAHigh;
         raw.low = m_rawHALow;
         raw.close = m_rawHAClose;
         raw.tick_volume = MathMax(1, m_rawHAVolume);
         BuildHeikenAshi(raw, false);
      }

      if(publish && m_hasLive)
      {
         PublishChanged();
         double spread = (tick.ask > tick.bid && tick.bid > 0.0) ? (tick.ask - tick.bid) : 0.0;
         PublishLiveStateTick(m_live.time, (long)m_live.time * 1000,
                              m_live.close, m_live.close + spread, m_live.close, true);
         if(m_chartId > 0 && !MBP_IsTerminalUiPriorityActive())
            ChartRedraw(m_chartId);
      }
   }

   void PublishChanged()
   {
      int pending = ArraySize(m_pending);
      int total = pending + (m_hasLive ? 1 : 0);
      if(total <= 0) return;
      MqlRates output[];
      ArrayResize(output, total);
      int at = 0;
      for(int i = 0; i < pending; i++, at++)
         ToRate(m_pending[i], output[at]);
      if(m_hasLive) ToRate(m_live, output[at]);
      if(SafeCustomRatesUpdate(output, total))
         ArrayFree(m_pending);
   }

   bool PublishFullHistory()
   {
      int closedCount = ArraySize(m_closed);
      int total = closedCount + (m_hasLive ? 1 : 0);
      if(total <= 0) return false;
      MqlRates output[];
      ArrayResize(output, total);
      for(int i = 0; i < closedCount; i++)
         ToRate(m_closed[i], output[i]);
      if(m_hasLive) ToRate(m_live, output[total - 1]);
      ResetLastError();
      CustomRatesDelete(m_customSymbol, 0, LONG_MAX);
      CustomTicksDelete(m_customSymbol, 0, LONG_MAX);
      bool updated = SafeCustomRatesUpdate(output, total);
      if(updated)
      {
         ArrayFree(m_pending);
         if(m_chartId > 0) ChartRedraw(m_chartId);
      }
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[ChartEngine] published ", total, " transformed bars to ",
               m_customSymbol, " from ", m_sourceSymbol);
      return updated;
   }

   void ToRate(const SMBPCustomBar &bar, MqlRates &rate)
   {
      rate.time = bar.time;
      rate.open = bar.open;
      rate.high = bar.high;
      rate.low = bar.low;
      rate.close = bar.close;
      rate.tick_volume = bar.tick_volume;
      rate.spread = 0;
      rate.real_volume = 0;
   }
};

class CHeikenAshiEngine : public CReferenceChartEngine
{
public:
   void Init(const string symbol, const string customSymbol,
             const ENUM_TIMEFRAMES timeframe, const int historyDays)
   {
      m_haTimeframe = (timeframe == PERIOD_CURRENT ? PERIOD_M1 : timeframe);
      Configure(symbol, customSymbol, MBP_REF_HEIKEN_ASHI, historyDays, 60);
   }
};

class CCustomTimeEngine : public CReferenceChartEngine
{
public:
   void Init(const string symbol, const string customSymbol,
             const int seconds, const int historyDays)
   {
      Configure(symbol, customSymbol, MBP_REF_CUSTOM_TIME,
                historyDays, MathMax(1, seconds));
   }
};

#endif
