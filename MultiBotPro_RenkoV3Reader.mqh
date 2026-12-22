#ifndef MULTIBOTPRO_RENKO_V3_READER
#define MULTIBOTPRO_RENKO_V3_READER

#include "MultiBotPro_RenkoV3Feed.mqh"
#include "MultiBotPro_RenkoV3Sizing.mqh"

class CRenkoV3Reader
{
private:
   MqlRates m_minutes[];
   long m_minute_sizes[];
   MqlTick m_ticks[];
   long m_tick_sizes[1024];
   int m_tick_ordinals[1024];
   datetime m_next_minute;
   long m_next_tick;
   datetime m_end_minute;
   long m_end_tick;
   int m_index;
   int m_count;
   long m_ordinal_time;
   int m_ordinal;
   bool m_pending_minute;
   int m_consecutive_tick_errors;
   string m_last_wait_reason;
   int m_minute_empty_retries;

public:
   CRenkoV3Reader() : m_next_minute(0), m_next_tick(0), m_end_minute(0),
                      m_end_tick(0), m_index(0), m_count(0), m_ordinal_time(0),
                      m_ordinal(0), m_pending_minute(false),
                      m_consecutive_tick_errors(0),
                      m_last_wait_reason(""), m_minute_empty_retries(0) {}

   string LastWaitReason() const { return m_last_wait_reason; }

   void Start(const datetime history_start, const long tick_start)
   {
      m_next_minute = history_start;
      m_next_tick = tick_start;
      m_index = 0;
      m_count = 0;
      m_ordinal_time = 0;
      m_ordinal = 0;
      m_pending_minute = false;
      m_consecutive_tick_errors = 0;
      m_last_wait_reason = "";
      m_minute_empty_retries = 0;
   }

   void AdvanceLiveCursor(const long tick_msc)
   {
      if(tick_msc > m_next_tick)
         m_next_tick = tick_msc;
      m_index = 0;
      m_count = 0;
   }

   // Advance at most one history window per call. Keep the current item
   // buffered when a publication must be retried or a large jump must drain.
   bool PumpMinutes(const string symbol, const datetime last_closed,
                    CRenkoV3Feed &feed, CRenkoV3Sizing &sizing)
   {
      if(m_next_minute > last_closed)
      {
         m_last_wait_reason = "";
         return true;
      }
      SymbolSelect(symbol, true);
      if(!m_pending_minute)
      {
         m_end_minute = (datetime)MathMin(last_closed, m_next_minute + 1439 * 60);
         ResetLastError();
         m_count = CopyRates(symbol, PERIOD_M1, m_next_minute, m_end_minute, m_minutes);
         const int err = GetLastError();
         if(m_count <= 0)
         {
            const bool synced = (bool)SeriesInfoInteger(symbol, PERIOD_M1, SERIES_SYNCHRONIZED);
            // Skip weekend/holiday empty M1 windows (e.g., Sat/Sun on forex
            // while last_closed is later) so warmup never deadlocks.
            if(m_count == 0 && (err == 0 || err == 4401) && m_end_minute < last_closed &&
               (synced || ++m_minute_empty_retries >= 10))
            {
               m_next_minute = m_end_minute + 60;
               m_minute_empty_retries = 0;
               m_pending_minute = false;
               m_last_wait_reason = "";
               return m_next_minute > last_closed;
            }
            if(m_count < 0 && synced)
            {
               // CopyRates can report failure for an empty requested interval.
               // Skip it only when synchronized series data proves there is
               // no bar between the window boundaries.
               const int nearest = iBarShift(symbol, PERIOD_M1, m_end_minute, false);
               const datetime nearest_time = nearest >= 0 ? iTime(symbol, PERIOD_M1, nearest) : 0;
               const datetime first = (datetime)SeriesInfoInteger(symbol, PERIOD_M1, SERIES_FIRSTDATE);
               if((nearest_time > 0 && nearest_time < m_next_minute) ||
                  (first > 0 && first > m_end_minute))
               {
                  m_next_minute = m_end_minute + 60;
                  m_minute_empty_retries = 0;
                  m_pending_minute = false;
                  m_last_wait_reason = "";
                  return m_next_minute > last_closed;
               }
            }
            if(m_count == 0 && (err == 0 || err == 4401) && m_end_minute >= last_closed && synced)
            {
               m_next_minute = m_end_minute + 60;
               m_minute_empty_retries = 0;
               m_pending_minute = false;
               m_last_wait_reason = "";
               return true;
            }
            MqlRates probe[];
            CopyRates(symbol, PERIOD_M1, 0, 100, probe);
            m_last_wait_reason = "waiting for M1 history sync (" + symbol + ")";
            return false;
         }
         m_minute_empty_retries = 0;
         m_index = 0;
         if(ArrayResize(m_minute_sizes, m_count) != m_count)
         {
            m_last_wait_reason = "failed to resize M1 sizing buffer (" + symbol + ")";
            return false;
         }
         m_pending_minute = true;
      }
      const ulong deadline = GetMicrosecondCount() + 40000;
      for(int steps = 0; m_index < m_count && steps < 1440; ++steps)
      {
         if(steps > 0 && steps % 32 == 0 && GetMicrosecondCount() >= deadline)
         {
            m_last_wait_reason = "";
            return false;
         }
         m_minute_sizes[m_index] = sizing.SizeAt(m_minutes[m_index].time);
         if(m_minute_sizes[m_index] <= 0)
         {
            m_last_wait_reason = "waiting for ATR brick sizing (" +
                                 EnumToString(sizing.Timeframe()) + ": " +
                                 sizing.LastReason() + ")";
            return false;
         }
         ++m_index;
      }
      if(m_index < m_count)
      {
         m_last_wait_reason = "";
         return false;
      }
      if(m_count > 0 && !feed.PushClosedMinuteBatch(m_minutes, m_minute_sizes, 0, m_count))
      {
         m_last_wait_reason = "waiting to push M1 brick batch (" + symbol + ")";
         return false;
      }
      m_last_wait_reason = "";
      m_pending_minute = false;
      m_next_minute = m_end_minute + 60;
      return m_next_minute > last_closed;
   }

   bool PumpTicks(const string symbol, const long through_msc,
                  CRenkoV3Feed &feed, CRenkoV3Sizing &sizing,
                  const int window_seconds = 300)
   {
      if(m_index >= m_count || ArraySize(m_ticks) == 0)
      {
         const ulong startUs = GetMicrosecondCount();
         const long window_msc = (long)MathMax(1, window_seconds) * 1000;
         for(int skip = 0; skip < 8; ++skip)
         {
            if(m_next_tick > through_msc)
            {
               m_consecutive_tick_errors = 0;
               m_last_wait_reason = "";
               return true;
            }
            m_end_tick = (long)MathMin(through_msc, m_next_tick + window_msc - 1);
            ResetLastError();
            m_count = CopyTicksRange(symbol, m_ticks, COPY_TICKS_ALL,
                                    (ulong)m_next_tick, (ulong)m_end_tick);
            int err = GetLastError();
            if(m_count > 0 && err == 0)
            {
               m_consecutive_tick_errors = 0;
               m_last_wait_reason = "";
               m_index = 0;
               m_ordinal_time = 0;
               m_ordinal = 0;
               break;
            }
            if(m_count == 0 && (err == 0 || err == 4401))
            {
               m_consecutive_tick_errors = 0;
               m_last_wait_reason = "";
               m_index = 0;
               if(m_end_tick >= through_msc)
               {
                  m_next_tick = m_end_tick;
                  return true;
               }
               m_next_tick = m_end_tick + 1;
               if((GetMicrosecondCount() - startUs) >= 5000)
                  return false;
               continue;
            }

            m_consecutive_tick_errors++;
            m_count = 0;
            m_index = 0;
            m_last_wait_reason = "waiting for tick history sync (" + symbol +
                                 ", err=" + IntegerToString(err) + ")";
            if(m_consecutive_tick_errors >= 40)
            {
               m_consecutive_tick_errors = 0;
               if(m_end_tick >= through_msc)
               {
                  m_next_tick = through_msc;
                  m_last_wait_reason = "";
                  return true;
               }
               m_next_tick = m_end_tick + 1;
            }
            return false;
         }
         if(m_count <= 0)
            return false;
      }
      const int batch_count = MathMin(1024, m_count - m_index);
      long ordinal_time = m_ordinal_time;
      int ordinal = m_ordinal;
      for(int i = 0; i < batch_count; ++i)
      {
         const MqlTick tick = m_ticks[m_index+i];
         const long stamp = tick.time_msc;
         ordinal = stamp == ordinal_time ? ordinal + 1 : 1;
         ordinal_time = stamp;
         m_tick_ordinals[i] = ordinal;
         m_tick_sizes[i] = sizing.SizeAt(tick.time);
         if(m_tick_sizes[i] <= 0)
         {
            m_last_wait_reason = "waiting for ATR brick sizing (" +
                                 EnumToString(sizing.Timeframe()) + ": " +
                                 sizing.LastReason() + ")";
            return false;
         }
      }
      if(!feed.PushRecordedTickBatch(m_ticks, m_tick_ordinals, m_tick_sizes,
                                     m_index, batch_count))
      {
         m_last_wait_reason = "waiting to push tick brick batch (" + symbol + ")";
         return false;
      }
      m_last_wait_reason = "";
      m_ordinal_time = ordinal_time;
      m_ordinal = ordinal;
      m_index += batch_count;
      if(m_index < m_count)
         return false;
      // Keep the last millisecond as the next range's inclusive cursor. Some
      // feeds deliver another quote with the same millisecond after the
      // previous timer pass. PushRecordedTick filters the already-consumed
      // ordinals while allowing that newly arrived quote through.
      m_next_tick = m_end_tick;
      return m_end_tick >= through_msc;
   }
};

#endif
