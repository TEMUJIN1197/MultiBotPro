#ifndef MULTIBOTPRO_RENKO_V3_PUBLISHER
#define MULTIBOTPRO_RENKO_V3_PUBLISHER

#include "MultiBotPro_RenkoV3Core.mqh"

// Prefer the broker start minute. Pack collisions backwards within a batch.
// Exact source times always remain in the sequence journal.
class CRenkoV3Publisher
{
private:
   string   m_symbol;
   double   m_tick_size;
   datetime m_origin;
   long     m_committed;
   MqlRates m_rates[];

   MqlRates m_tail[];
   MqlRates m_retry[];
   datetime m_replace_from;
   datetime m_replace_to;
   long     m_last_quote_msc;
   string   m_last_failure;

   // Reserve the current broker minute for the preview. Only when a burst
   // exhausts the free M1 slots do we shift the colliding tail backwards.
   // Keep a failed replacement intact so a partial write cannot be reread.
   bool PackTail(const int count, const datetime ceiling)
   {
      if(ArraySize(m_retry) == 0)
      {
         int used = 0;
         datetime limit = ceiling - 60;
         int request = 32;
         while(used < m_committed && CommittedTime() > limit)
         {
            int n = (int)MathMin(m_committed, request);
            if(CopyRates(m_symbol, PERIOD_M1, CommittedTime(), n, m_tail) != n ||
               m_tail[n-1].time != CommittedTime())
               return false;
            used = 0;
            limit = ceiling - 60;
            while(used < n && m_tail[n-1-used].time > limit)
            {
               ++used;
               limit -= 60;
            }
            if(used < n || n == m_committed) break;
            request *= 2;
         }
         if(ArrayResize(m_retry, used + count) != used + count) return false;
         for(int i = 0; i < used; ++i)
            m_retry[i] = m_tail[ArraySize(m_tail)-used+i];
         for(int i = 0; i < count; ++i)
            m_retry[used+i] = m_rates[i];
         for(int i = 0; i < used; ++i)
            m_retry[i].time = ceiling - (used-i)*60;
         m_replace_from = m_retry[0].time;
         m_replace_to = (datetime)MathMax(m_rates[count-1].time, CommittedTime());
      }
      int total = ArraySize(m_retry);
      if(CustomRatesReplace(m_symbol, m_replace_from, m_replace_to, m_retry, total) != total)
         return false;
      m_origin = m_retry[total-1].time;
      m_committed += count;
      ArrayResize(m_retry, 0);
      return true;
   }

   datetime StartMinute(const SRenkoV3Brick &brick) const
   {
      return (datetime)(brick.started_msc / 60000 * 60);
   }

public:
   CRenkoV3Publisher() : m_tick_size(0), m_origin(0), m_committed(0),
                         m_last_quote_msc(0), m_last_failure("") {}

   void Bind(const string owned_symbol, const double tick_size,
             const datetime display_origin, const long committed)
   {
      m_symbol = owned_symbol;
      m_tick_size = tick_size;
      m_origin = display_origin - display_origin % 60;
      m_committed = committed;
      m_last_quote_msc = 0;
      m_last_failure = "";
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
      rate[0].time = (datetime)MathMax(m_origin + 60, StartMinute(brick));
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
      // Keep the M1 rate inside its Renko display slot, but use the real
      // source quote time for Market Watch and the custom symbol tick stream.
      MqlTick live[1];
      ZeroMemory(live[0]);
      live[0].time = quote.time;
      live[0].time_msc = quote.time_msc;
      live[0].bid = quote.bid;
      live[0].ask = quote.ask;
      live[0].flags = TICK_FLAG_BID | TICK_FLAG_ASK;
      ResetLastError();
      int ticks_added = CustomTicksAdd(m_symbol, live, 1);
      int ticks_error = GetLastError();
      if(ticks_added != 1)
      {
         m_last_failure = StringFormat("CustomTicksAdd returned %d error=%d time_msc=%I64d last=%I64d",
                                       ticks_added, ticks_error, quote.time_msc, m_last_quote_msc);
         return false;
      }
      m_last_quote_msc = quote.time_msc;
      // CustomTicksAdd can generate a native rate. Restore the engine OHLC
      // or remove the forming slot if the user selected completed bars only.
      if(!preview)
      {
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
      rate[0].open = brick.open * m_tick_size;
      rate[0].close = brick.close * m_tick_size;
      rate[0].high = brick.high * m_tick_size;
      rate[0].low = brick.low * m_tick_size;
      rate[0].tick_volume = 1;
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
         m_rates[i].time = StartMinute(bricks[i]);
         m_rates[i].open = bricks[i].open * m_tick_size;
         m_rates[i].close = bricks[i].close * m_tick_size;
         m_rates[i].high = bricks[i].high * m_tick_size;
         m_rates[i].low = bricks[i].low * m_tick_size;
         m_rates[i].tick_volume = 1;
      }
      const datetime ceiling = (datetime)(bricks[count-1].completed_msc / 60000 * 60 - 60);
      if(m_rates[count-1].time > ceiling) m_rates[count-1].time = ceiling;
      for(int i = count - 2; i >= 0; --i)
         if(m_rates[i].time >= m_rates[i+1].time)
            m_rates[i].time = m_rates[i+1].time - 60;
      if(m_rates[0].time <= CommittedTime() || ArraySize(m_retry) > 0)
         return PackTail(count, m_rates[0].time);
      datetime prior = m_rates[count-1].time;
      // A retry uses the same slot times, replacing any partial write.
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
      return true;
   }
};

#endif
