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
                         m_last_custom_bid(0.0), m_last_custom_ask(0.0) {}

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
      if(m_last_quote_msc > 0 && quote.time_msc < m_last_quote_msc)
      {
         m_last_failure = StringFormat("source quote time moved backwards: current=%I64d prior=%I64d",
                                       quote.time_msc, m_last_quote_msc);
         return false;
      }
      rate[0].open = brick.open * m_tick_size;
      rate[0].close = brick.close * m_tick_size;
      rate[0].high = brick.high * m_tick_size;
      rate[0].low = brick.low * m_tick_size;
      rate[0].tick_volume = 1;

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
      if(preview && !rateChanged && !tickChanged)
      {
         m_last_quote_msc = quote.time_msc;
         return true;
      }

      // Match the V3 reference update order: publish the current OHLC first,
      // then publish the quote at the same fixed brick-start timestamp. Adding
      // ticks first can make MT5 briefly synthesize a neighboring live bar
      // before the Renko rate replaces it, leaving a thin visual seam beside
      // the completed brick.
      if(preview)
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
         return true;
      }
      m_has_preview_rate = true;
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
         m_rates[i].tick_volume = 1;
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
      return true;
   }
};

#endif
