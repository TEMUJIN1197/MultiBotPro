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
   datetime m_next_minute;
   long m_next_tick;
   datetime m_end_minute;
   long m_end_tick;
   int m_index;
   int m_count;
   long m_ordinal_time;
   int m_ordinal;
   bool m_pending_minute;

public:
   CRenkoV3Reader() : m_next_minute(0), m_next_tick(0), m_end_minute(0),
                      m_end_tick(0), m_index(0), m_count(0), m_ordinal_time(0),
                      m_ordinal(0), m_pending_minute(false) {}

   void Start(const datetime history_start, const long tick_start)
   {
      m_next_minute = history_start;
      m_next_tick = tick_start;
   }

   // Advance at most one history window per call. Keep the current item
   // buffered when a publication must be retried or a large jump must drain.
   bool PumpMinutes(const string symbol, const datetime last_closed,
                    CRenkoV3Feed &feed, CRenkoV3Sizing &sizing)
   {
      if(m_next_minute > last_closed)
         return true;
      if(!m_pending_minute)
      {
         m_end_minute = (datetime)MathMin(last_closed, m_next_minute + 1439 * 60);
         m_count = CopyRates(symbol, PERIOD_M1, m_next_minute, m_end_minute, m_minutes);
         if(!SeriesInfoInteger(symbol, PERIOD_M1, SERIES_SYNCHRONIZED))
            return false;
         if(m_count < 0)
         {
            // CopyRates can report failure for an empty requested interval.
            // Skip it only when synchronized series data proves there is
            // no bar between the window boundaries.
            const int nearest = iBarShift(symbol, PERIOD_M1, m_end_minute, false);
            const datetime nearest_time = nearest >= 0 ? iTime(symbol, PERIOD_M1, nearest) : 0;
            const datetime first = (datetime)SeriesInfoInteger(symbol, PERIOD_M1, SERIES_FIRSTDATE);
            if(!(nearest_time > 0 && nearest_time < m_next_minute) &&
               !(first > 0 && first > m_end_minute))
               return false;
            m_count = 0;
         }
         m_index = 0;
         if(ArrayResize(m_minute_sizes, m_count) != m_count)
            return false;
         m_pending_minute = true;
      }
      const ulong deadline = GetMicrosecondCount() + 12000;
      for(int steps = 0; m_index < m_count && steps < 1440; ++steps)
      {
         if(steps > 0 && steps % 32 == 0 && GetMicrosecondCount() >= deadline)
            return false;
         m_minute_sizes[m_index] = sizing.SizeAt(m_minutes[m_index].time);
         if(m_minute_sizes[m_index] <= 0)
            return false;
         ++m_index;
      }
      if(m_index < m_count)
         return false;
      if(m_count > 0 && !feed.PushClosedMinuteBatch(m_minutes, m_minute_sizes, 0, m_count))
         return false;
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
         if(m_next_tick > through_msc)
            return true;
         const long window_msc = (long)MathMax(1, window_seconds) * 1000;
         m_end_tick = (long)MathMin(through_msc, m_next_tick + window_msc - 1);
         ResetLastError();
         m_count = CopyTicksRange(symbol, m_ticks, COPY_TICKS_ALL,
                                 (ulong)m_next_tick, (ulong)m_end_tick);
         if(m_count < 0 || GetLastError() != 0)
         {
            m_count = 0;
            m_index = 0;
            return false;
         }
         m_index = 0;
         m_ordinal_time = 0;
         m_ordinal = 0;
      }
      for(int steps = 0; m_index < m_count && steps < 1024; ++steps)
      {
         const long stamp = m_ticks[m_index].time_msc;
         const int ordinal = stamp == m_ordinal_time ? m_ordinal + 1 : 1;
         const long size_ticks = sizing.SizeAt(m_ticks[m_index].time);
         if(!feed.PushRecordedTick(m_ticks[m_index], ordinal, size_ticks))
            return false;
         m_ordinal_time = stamp;
         m_ordinal = ordinal;
         ++m_index;
      }
      if(m_index < m_count)
         return false;
      m_next_tick = m_end_tick + 1;
      return m_next_tick > through_msc;
   }
};

#endif
