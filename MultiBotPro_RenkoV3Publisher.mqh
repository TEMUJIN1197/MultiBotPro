#ifndef MULTIBOTPRO_RENKO_V3_PUBLISHER
#define MULTIBOTPRO_RENKO_V3_PUBLISHER

#include "MultiBotPro_RenkoV3Core.mqh"

// Keep each completed Renko brick on its source-time timeline. The V3
// reference advances duplicate timestamps by one second so several bricks
// completed by the same quote remain ordered without inventing M1 intervals.
class CRenkoV3Publisher
{
private:
   string   m_symbol;
   double   m_tick_size;
   datetime m_origin;
   long     m_committed;
   MqlRates m_rates[];
   long     m_last_quote_msc;
   string   m_last_failure;
   bool     m_has_preview_rate;
   datetime m_last_preview_time;
   double   m_last_preview_open;
   double   m_last_preview_high;
   double   m_last_preview_low;
   double   m_last_preview_close;
   double   m_last_custom_bid;
   double   m_last_custom_ask;
   string   m_source;
   long     m_live_seq;
   long     m_live_tick_count;
   long     m_last_preview_tick_vol;
   long     m_chart_id;
   ulong    m_last_preview_redraw_ms;

   void ComputeBatchTickVolumes(const SRenkoV3Brick &bricks[], const int count, long &outVols[])
   {
      if(count <= 0)
         return;
      ArrayResize(outVols, count);
      for(int i = 0; i < count; ++i)
         outVols[i] = 1;

      if(count == 1 && bricks[0].sequence == m_live_seq && m_live_tick_count > 1)
      {
         outVols[0] = m_live_tick_count;
         m_live_tick_count = 0;
         return;
      }

      if(m_source == "")
         return;

      if(count == 1 && bricks[0].completed_msc > 0 && bricks[0].started_msc > 0 &&
         (bricks[0].completed_msc - bricks[0].started_msc) <= 60000)
      {
         outVols[0] = EstimateBrickTickVolumeSingle(m_source, bricks[0].started_msc, bricks[0].completed_msc);
         if(m_live_seq > 0 && bricks[0].sequence >= m_live_seq)
            m_live_tick_count = 0;
         return;
      }

      datetime minMin = 0;
      datetime maxMin = 0;
      for(int i = 0; i < count; ++i)
      {
         long sMsc = bricks[i].started_msc;
         long eMsc = (bricks[i].completed_msc > 0) ? bricks[i].completed_msc : bricks[i].started_msc;
         if(sMsc <= 0) continue;
         if(eMsc < sMsc) eMsc = sMsc;
         datetime sMin = (datetime)(sMsc / 1000); sMin -= (sMin % 60);
         datetime eMin = (datetime)(eMsc / 1000); eMin -= (eMin % 60);
         if(minMin == 0 || sMin < minMin) minMin = sMin;
         if(maxMin == 0 || eMin > maxMin) maxMin = eMin;
      }
      if(minMin <= 0 || maxMin < minMin)
         return;

      MqlRates m1[];
      int nM1 = CopyRates(m_source, PERIOD_M1, minMin, maxMin, m1);
      if(nM1 <= 0)
         return;

      int overlapCount[];
      ArrayResize(overlapCount, nM1);
      ArrayInitialize(overlapCount, 0);
      int bStart[], bEnd[];
      ArrayResize(bStart, count);
      ArrayResize(bEnd, count);

      int mPtr = 0;
      for(int i = 0; i < count; ++i)
      {
         bStart[i] = -1;
         bEnd[i] = -1;
         long sMsc = bricks[i].started_msc;
         long eMsc = (bricks[i].completed_msc > 0) ? bricks[i].completed_msc : bricks[i].started_msc;
         if(sMsc <= 0) continue;
         if(eMsc < sMsc) eMsc = sMsc;
         datetime sMin = (datetime)(sMsc / 1000); sMin -= (sMin % 60);
         datetime eMin = (datetime)(eMsc / 1000); eMin -= (eMin % 60);

         while(mPtr > 0 && m1[mPtr].time > sMin)
            --mPtr;
         while(mPtr < nM1 && m1[mPtr].time < sMin)
            ++mPtr;
         if(mPtr >= nM1 || m1[mPtr].time > eMin)
            continue;

         int sIdx = mPtr;
         int eIdx = mPtr;
         while(eIdx + 1 < nM1 && m1[eIdx + 1].time <= eMin)
            ++eIdx;

         bStart[i] = sIdx;
         bEnd[i] = eIdx;
         for(int m = sIdx; m <= eIdx; ++m)
            overlapCount[m]++;
      }

      for(int i = 0; i < count; ++i)
      {
         if(bStart[i] < 0 || bEnd[i] < bStart[i])
            continue;
         double v = 0.0;
         for(int m = bStart[i]; m <= bEnd[i]; ++m)
            v += (double)MathMax((long)1, m1[m].tick_volume) / (double)MathMax(1, overlapCount[m]);
         outVols[i] = MathMax((long)1, (long)MathRound(v));
      }

      if(m_live_seq > 0 && bricks[count - 1].sequence >= m_live_seq)
         m_live_tick_count = 0;
   }

   datetime BrickTime(const SRenkoV3Brick &brick, const datetime previous) const
   {
      datetime started = brick.started_msc > 0 ? (datetime)(brick.started_msc / 1000) : 0;
      datetime next = previous > 0 ? previous + 1 : 1;
      return started > next ? started : next;
   }

   datetime PreviewTime(const SRenkoV3Brick &brick) const
   {
      // The forming bar keeps the real time at which its Renko interval
      // started. Never place it before the last completed brick.
      return BrickTime(brick, m_committed > 0 ? m_origin : m_origin - 1);
   }

public:
   CRenkoV3Publisher() : m_tick_size(0), m_origin(0), m_committed(0),
                         m_last_quote_msc(0), m_last_failure(""),
                         m_has_preview_rate(false), m_last_preview_time(0),
                         m_last_preview_open(0.0), m_last_preview_high(0.0),
                         m_last_preview_low(0.0), m_last_preview_close(0.0),
                         m_last_custom_bid(0.0), m_last_custom_ask(0.0),
                         m_source(""), m_live_seq(0), m_live_tick_count(0),
                         m_last_preview_tick_vol(0), m_chart_id(0),
                         m_last_preview_redraw_ms(0) {}

   void SetSourceSymbol(const string source_symbol) { m_source = source_symbol; }
   void SetChartId(const long chart_id) { m_chart_id = chart_id; }

   void NoteLiveTick()
   {
      if(m_live_seq > 0 && m_live_tick_count < 100000000)
         m_live_tick_count++;
   }

   long EstimateBrickTickVolumeSingle(const string source_symbol, const long started_msc, const long ended_msc) const
   {
      if(source_symbol == "" || started_msc <= 0 || ended_msc < started_msc)
         return 1;
      if((ended_msc - started_msc) <= 60000)
      {
         MqlTick ticks[];
         int n = CopyTicksRange(source_symbol, ticks, COPY_TICKS_ALL, (ulong)started_msc, (ulong)ended_msc);
         if(n > 0)
            return (long)n;
      }
      datetime t0 = (datetime)(started_msc / 1000);
      t0 -= (t0 % 60);
      datetime t1 = (datetime)(ended_msc / 1000);
      t1 -= (t1 % 60);
      MqlRates m1[];
      int nm1 = CopyRates(source_symbol, PERIOD_M1, t0, t1, m1);
      if(nm1 <= 0)
         return 1;
      long sum = 0;
      for(int k = 0; k < nm1; ++k)
         sum += MathMax((long)1, m1[k].tick_volume);
      return MathMax((long)1, sum);
   }

   void Bind(const string owned_symbol, const double tick_size,
             const datetime display_origin, const long committed)
   {
      m_symbol = owned_symbol;
      m_tick_size = tick_size;
      m_origin = committed > 0 ? display_origin : display_origin - 1;
      m_committed = committed;
      m_last_quote_msc = 0;
      m_last_failure = "";
      m_has_preview_rate = false;
      m_last_preview_time = 0;
      m_last_preview_open = 0.0;
      m_last_preview_high = 0.0;
      m_last_preview_low = 0.0;
      m_last_preview_close = 0.0;
      m_last_custom_bid = 0.0;
      m_last_custom_ask = 0.0;
      m_live_seq = 0;
      m_live_tick_count = 0;
      m_last_preview_tick_vol = 0;
      m_last_preview_redraw_ms = 0;
   }

   string LastFailure() const { return m_last_failure; }

   long Committed() const { return m_committed; }
   datetime CommittedTime() const { return m_committed > 0 ? m_origin : 0; }

   bool PublishPreview(const SRenkoV3Brick &brick, const MqlTick &quote, const bool preview)
   {
      m_last_failure = "";
      if(m_symbol == "" || m_tick_size <= 0 || m_origin <= 0 ||
         brick.sequence != m_committed + 1 || brick.completed_msc != 0)
      {
         m_last_failure = "invalid preview state";
         return false;
      }
      MqlRates rate[1];
      ZeroMemory(rate[0]);
      rate[0].time = PreviewTime(brick);
      if(quote.bid <= 0 || quote.ask <= 0 || quote.time_msc <= 0)
      {
         m_last_failure = StringFormat("invalid source quote bid=%.10f ask=%.10f time_msc=%I64d",
                                       quote.bid, quote.ask, quote.time_msc);
         return false;
      }
      if(m_last_quote_msc > 0 && quote.time_msc < m_last_quote_msc &&
         (m_last_quote_msc - quote.time_msc) > 5000)
      {
         m_last_failure = StringFormat("source quote time moved backwards: current=%I64d prior=%I64d",
                                       quote.time_msc, m_last_quote_msc);
         return false;
      }
      if(brick.sequence != m_live_seq)
      {
         m_live_seq = brick.sequence;
         m_live_tick_count = EstimateBrickTickVolumeSingle(m_source, brick.started_msc, quote.time_msc);
      }
      rate[0].open = brick.open * m_tick_size;
      rate[0].close = brick.close * m_tick_size;
      rate[0].high = brick.high * m_tick_size;
      rate[0].low = brick.low * m_tick_size;
      rate[0].tick_volume = MathMax((long)1, m_live_tick_count);

      const double live_bid = brick.close * m_tick_size;
      const double source_spread = MathMax(0.0, quote.ask - quote.bid);
      const double live_ask = live_bid + source_spread;
      const bool rateChanged = (!m_has_preview_rate ||
                                rate[0].time != m_last_preview_time ||
                                rate[0].open != m_last_preview_open ||
                                rate[0].high != m_last_preview_high ||
                                rate[0].low != m_last_preview_low ||
                                rate[0].close != m_last_preview_close);
      const bool tickChanged = (!m_has_preview_rate ||
                                rate[0].time != m_last_preview_time ||
                                live_bid != m_last_custom_bid ||
                                live_ask != m_last_custom_ask);
      const bool volChanged = (preview && (!m_has_preview_rate || rate[0].tick_volume != m_last_preview_tick_vol));
      if(preview && !rateChanged && !tickChanged && !volChanged)
      {
         m_last_quote_msc = quote.time_msc;
         return true;
      }

      // Match the V3 reference update order: publish the current OHLC first,
      // then publish the quote at the same fixed brick-start timestamp. Adding
      // ticks first can make MT5 briefly synthesize a neighboring live bar
      // before the Renko rate replaces it, leaving a thin visual seam beside
      // the completed brick.
      if(preview && (rateChanged || volChanged))
      {
         ResetLastError();
         int updated = CustomRatesUpdate(m_symbol, rate, 1);
         int update_error = GetLastError();
         if(updated != 1)
         {
            m_last_failure = StringFormat("CustomRatesUpdate returned %d error=%d bar=%s",
                                          updated, update_error,
                                          TimeToString(rate[0].time, TIME_DATE|TIME_MINUTES));
            return false;
         }
         m_last_preview_open = rate[0].open;
         m_last_preview_high = rate[0].high;
         m_last_preview_low = rate[0].low;
         m_last_preview_close = rate[0].close;
         m_last_preview_tick_vol = rate[0].tick_volume;
      }

      // Follow the Renko V3 reference: keep custom ticks on the forming brick's
      // fixed start timestamp and publish its current Renko preview price. If
      // raw broker timestamps/prices are inserted here, MT5 synthesizes normal
      // time-based M1 rates alongside our Renko rates, breaking continuity at
      // the live edge. CustomTicksAdd updates Market Watch from these ticks;
      // the custom quote properties themselves are read-only.
      if(!preview || tickChanged || rateChanged)
      {
         MqlTick custom_tick[1];
         ZeroMemory(custom_tick[0]);
         custom_tick[0].time = rate[0].time;
         custom_tick[0].time_msc = (long)rate[0].time * 1000;
         custom_tick[0].bid = live_bid;
         custom_tick[0].ask = live_ask;
         custom_tick[0].last = live_bid;
         custom_tick[0].volume = quote.volume;
         custom_tick[0].volume_real = quote.volume_real;
         custom_tick[0].flags = TICK_FLAG_BID | TICK_FLAG_ASK;
         if(m_has_preview_rate && rate[0].time == m_last_preview_time)
         {
            const long slotMsc = (long)rate[0].time * 1000;
            CustomTicksDelete(m_symbol, slotMsc, slotMsc + 999);
         }
         ResetLastError();
         int ticks_added = CustomTicksAdd(m_symbol, custom_tick, 1);
         int quote_error = GetLastError();
         if(ticks_added != 1)
         {
            m_last_failure = StringFormat("CustomTicksAdd returned %d error=%d time=%s",
                                          ticks_added, quote_error,
                                          TimeToString(rate[0].time, TIME_DATE|TIME_SECONDS));
            return false;
         }
         m_last_custom_bid = live_bid;
         m_last_custom_ask = live_ask;
      }
      m_last_preview_time = rate[0].time;
      if(quote.time_msc > m_last_quote_msc)
         m_last_quote_msc = quote.time_msc;
      if(!preview)
      {
         m_has_preview_rate = false;
         ResetLastError();
         int deleted = CustomRatesDelete(m_symbol, rate[0].time, rate[0].time);
         int delete_error = GetLastError();
         if(deleted < 0)
         {
            m_last_failure = StringFormat("CustomRatesDelete returned %d error=%d time=%s",
                                          deleted, delete_error,
                                          TimeToString(rate[0].time, TIME_DATE|TIME_MINUTES));
            return false;
         }
         if(m_chart_id > 0 && !MBP_IsTerminalUiPriorityActive())
            ChartRedraw(m_chart_id);
         return true;
      }
      m_has_preview_rate = true;
      if(m_chart_id > 0 && (rateChanged || tickChanged) && !MBP_IsTerminalUiPriorityActive())
      {
         ulong nowMs = GetTickCount64();
         ulong redrawMinMs = (ulong)MBP_Speed_PreviewRedrawMs();
         if(m_last_preview_redraw_ms == 0 || nowMs < m_last_preview_redraw_ms ||
            (nowMs - m_last_preview_redraw_ms) >= redrawMinMs)
         {
            m_last_preview_redraw_ms = nowMs;
            ChartRedraw(m_chart_id);
         }
      }
      return true;
   }

   bool Publish(const SRenkoV3Brick &bricks[], const int count)
   {
      m_last_failure = "";
      if(count < 1 || count > ArraySize(bricks) || m_origin <= 0 ||
         m_tick_size <= 0 || m_symbol == "")
      {
         m_last_failure = "invalid completed-brick batch";
         return false;
      }
      if(ArrayResize(m_rates, count, 256) != count)
      {
         m_last_failure = StringFormat("could not allocate %d rate records", count);
         return false;
      }
      long batchVols[];
      ComputeBatchTickVolumes(bricks, count, batchVols);
      for(int i = 0; i < count; ++i)
      {
         if(bricks[i].sequence != m_committed + i + 1)
         {
            m_last_failure = StringFormat("sequence gap at batch=%d expected=%I64d got=%I64d",
                                          i, m_committed+i+1, bricks[i].sequence);
            return false;
         }
         ZeroMemory(m_rates[i]);
         m_rates[i].time = BrickTime(bricks[i], i == 0 ? m_origin : m_rates[i-1].time);
         m_rates[i].open = bricks[i].open * m_tick_size;
         m_rates[i].close = bricks[i].close * m_tick_size;
         m_rates[i].high = bricks[i].high * m_tick_size;
         m_rates[i].low = bricks[i].low * m_tick_size;
         m_rates[i].tick_volume = (i < ArraySize(batchVols) && batchVols[i] > 0) ? batchVols[i] : 1;
      }
      datetime prior = m_rates[count-1].time;
      ResetLastError();
      int updated = CustomRatesUpdate(m_symbol, m_rates, count);
      int update_error = GetLastError();
      if(updated != count)
      {
         m_last_failure = StringFormat("CustomRatesUpdate returned %d of %d error=%d from=%s to=%s",
                                       updated, count, update_error,
                                       TimeToString(m_rates[0].time, TIME_DATE|TIME_MINUTES),
                                       TimeToString(m_rates[count-1].time, TIME_DATE|TIME_MINUTES));
         return false;
      }
      m_origin = prior;
      m_committed += count;
      m_has_preview_rate = false;
      if(m_chart_id > 0 && !MBP_IsTerminalUiPriorityActive())
         ChartRedraw(m_chart_id);
      return true;
   }
};

#endif
