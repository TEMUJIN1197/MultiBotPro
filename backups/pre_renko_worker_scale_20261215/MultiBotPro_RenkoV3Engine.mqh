#ifndef MULTIBOTPRO_RENKO_V3_ENGINE
#define MULTIBOTPRO_RENKO_V3_ENGINE

#include "MultiBotPro_RenkoV3Reader.mqh"

class CRenkoV3Engine
{
private:
   CRenkoV3Feed m_feed;
   CRenkoV3Reader m_reader;
   CRenkoV3Sizing m_sizing;
   string m_source;
   string m_output;
   string m_checkpoint;
   datetime m_last_closed;
   bool m_use_minutes;
   bool m_initialized;
   bool m_ready;
   bool m_preview;
   ulong m_last_save;
   long m_last_preview;
   int m_producer_lock;
   long m_announced_sequence;
   ulong m_last_heartbeat;
   ulong m_last_diagnostic;
   ulong m_started_ms;
   long m_last_pumped_quote_msc;
   double m_last_pumped_bid;
   double m_last_pumped_ask;
   double m_last_preview_bid;
   double m_last_preview_ask;

   void ReportWait(const string symbol, const string reason, const int error_code)
   {
      const ulong now = GetTickCount64();
      if(m_last_diagnostic != 0 && now - m_last_diagnostic < 30000)
         return;
      m_last_diagnostic = now;
      Print("[Renko V3] ", symbol, " waiting: ", reason, " (error ", error_code, ")");
   }

   void MarkUnready()
   {
      if(m_ready)
         GlobalVariableDel(MBP_RenkoV3ReadyKey(m_output));
      m_last_heartbeat = 0;
      m_ready = false;
   }

public:
   CRenkoV3Engine() : m_last_closed(0), m_use_minutes(false),
                      m_initialized(false), m_ready(false), m_preview(false),
                      m_last_save(0), m_last_preview(0),
                      m_producer_lock(INVALID_HANDLE),
                      m_announced_sequence(0), m_last_heartbeat(0), m_last_diagnostic(0),
                      m_started_ms(0), m_last_pumped_quote_msc(0),
                      m_last_pumped_bid(0.0), m_last_pumped_ask(0.0),
                      m_last_preview_bid(0.0), m_last_preview_ask(0.0) {}

   ~CRenkoV3Engine() { Stop(); }

   bool Start(const string source, const string output, const string checkpoint,
              const datetime history_start, const bool tick_history,
              const bool rebuild, const bool wicks, const bool preview,
              const ENUM_MBP_RENKO_V3_SIZE mode, const double size,
              const ENUM_TIMEFRAMES atr_timeframe, const int atr_period)
   {
      if(m_initialized)
         return true;
      // Lock the output symbol, not its settings. A different configuration
      // would still write to the same native chart and must wait.
      if(m_producer_lock == INVALID_HANDLE)
         m_producer_lock = FileOpen("RenkoV3_" + output + ".lock",
                                   FILE_BIN | FILE_READ | FILE_WRITE);
      if(m_producer_lock == INVALID_HANDLE)
      {
         ReportWait(source, "could not acquire producer file", GetLastError());
         return false;
      }
      if(history_start <= 0 || !m_sizing.Init(source, mode, size, atr_timeframe, atr_period))
      {
         ReportWait(source, "brick sizing could not initialize", GetLastError());
         return false;
      }
      m_source = source;
      m_output = output;
      m_announced_sequence = 0;
      m_last_heartbeat = 0;
      GlobalVariableDel(MBP_RenkoV3ReadyKey(output));
      m_checkpoint = checkpoint;
      const string journal = checkpoint + ".bricks";
      m_feed.SetJournal(journal);
      m_preview = preview;
      const datetime first_minute = history_start - history_start % 60;
      datetime latest = 0;
      MqlRates closed[1];
      if(!tick_history)
      {
         ResetLastError();
         if(CopyRates(source, PERIOD_M1, 1, 1, closed) != 1 || closed[0].time <= 0)
         {
            ReportWait(source, "closed M1 history unavailable", GetLastError());
            return false;
         }
         latest = closed[0].time;
      }

      if(!rebuild && FileIsExist(journal) &&
         m_feed.Load(checkpoint, output, m_sizing.TickSize(), wicks))
      {
         const long tick_cursor = m_feed.LastTickTime();
         const datetime minute_cursor = m_feed.LastMinute();
         m_last_closed = latest;
         m_use_minutes = !tick_history && tick_cursor == 0;
         m_reader.Start(minute_cursor > 0 ? minute_cursor + 60 : first_minute,
                        tick_cursor > 0 ? tick_cursor :
                        (long)(m_use_minutes ? latest + 60 : first_minute) * 1000);
      }
      else
      {
         ResetLastError();
         if(CustomTicksDelete(output, 0, LONG_MAX) < 0 || CustomRatesDelete(output, 0, LONG_MAX) < 0)
         {
            ReportWait(source, "could not clear the owned chart for rebuilding", GetLastError());
            return false;
         }
         m_feed.Bind(output, m_sizing.TickSize(), wicks, first_minute);
         m_last_closed = latest;
         m_use_minutes = !tick_history;
         m_reader.Start(first_minute,
                        (long)(m_use_minutes ? latest + 60 : first_minute) * 1000);
      }
      m_started_ms = GetTickCount64();
      m_last_pumped_quote_msc = 0;
      m_last_pumped_bid = 0.0;
      m_last_pumped_ask = 0.0;
      m_last_preview = 0;
      m_last_preview_bid = 0.0;
      m_last_preview_ask = 0.0;
      m_initialized = true;
      return true;
   }

   bool Ready() const { return m_ready; }
   bool Started() const { return m_initialized; }

   void Pump()
   {
      if(!m_initialized)
         return;
      if(m_use_minutes)
      {
         const bool minutes_done = m_reader.PumpMinutes(m_source, m_last_closed, m_feed, m_sizing);
         if(!m_feed.Flush())
         {
            ReportWait(m_source, "could not publish the M1 brick batch", GetLastError());
            return;
         }
         if(!minutes_done)
            return;
         m_use_minutes = false;
      }
      MqlTick quote;
      if(!SymbolInfoTick(m_source, quote) || quote.time_msc <= 0)
      {
         MarkUnready();
         return;
      }
      const ulong now = GetTickCount64();
      // The timer may run several times between source quotes. Once history
      // and the live cursor are caught up, avoid repeating tick-history reads,
      // DLL polls and custom-rate publication for an unchanged quote.
      bool unchanged_quote = (quote.time_msc == m_last_pumped_quote_msc &&
                              quote.bid == m_last_pumped_bid &&
                              quote.ask == m_last_pumped_ask);
      if(m_ready && !m_use_minutes && unchanged_quote && m_feed.IsSynchronized())
      {
         // A failed live publication must be retried even when the source
         // quote itself has not changed. Keep the lightweight path and avoid
         // polling the tick reader again for the same source tick.
         bool preview_current = (quote.time_msc == m_last_preview &&
                                 quote.bid == m_last_preview_bid &&
                                 quote.ask == m_last_preview_ask);
         if(!preview_current)
         {
            if(m_feed.PublishPreview(quote, m_preview))
            {
               m_last_preview = quote.time_msc;
               m_last_preview_bid = quote.bid;
               m_last_preview_ask = quote.ask;
            }
            else
               ReportWait(m_source, "custom quote publication failed: " + m_feed.LastPublishFailure(), GetLastError());
         }
         if(now - m_last_heartbeat >= 1000 &&
            GlobalVariableSet(MBP_RenkoV3ReadyKey(m_output), (double)now) != 0)
            m_last_heartbeat = now;
         if(now - m_last_save >= 5000)
         {
            m_last_save = now;
            m_feed.Save(m_checkpoint);
         }
         return;
      }
      const bool caught_up = m_reader.PumpTicks(m_source, quote.time_msc, m_feed, m_sizing);
      if(!m_feed.Flush())
      {
         MarkUnready();
         ReportWait(m_source, "could not publish the tick brick batch: " + m_feed.LastPublishFailure(), GetLastError());
         return;
      }
      if(!caught_up)
      {
         MarkUnready();
         return;
      }
      // DLL history/tick inputs are asynchronous. Do not expose a ready
      // heartbeat or form a preview from a snapshot whose brick sequence has
      // not yet been fully drained to the custom symbol.
      if(!m_feed.IsSynchronized())
      {
         if(!m_ready)
            MarkUnready();
         return;
      }
      if(caught_up)
      {
         m_last_pumped_quote_msc = quote.time_msc;
         m_last_pumped_bid = quote.bid;
         m_last_pumped_ask = quote.ask;
      }
      const long sequence = m_feed.PublishedBricks();
      if(sequence <= 0)
      {
         MarkUnready();
         return;
      }
      const bool was_ready = m_ready;
      const bool quote_changed = (quote.time_msc != m_last_preview ||
                                  quote.bid != m_last_preview_bid ||
                                  quote.ask != m_last_preview_ask);
      if(!m_ready || quote_changed)
      {
         if(m_feed.PublishPreview(quote, m_preview))
         {
            m_last_preview = quote.time_msc;
            m_last_preview_bid = quote.bid;
            m_last_preview_ask = quote.ask;
         }
         else
         {
            ReportWait(m_source, "custom quote publication failed: " + m_feed.LastPublishFailure(), GetLastError());
            // Do not assign a worker until its custom chart has a live quote
            // and the forming Renko bar has been published successfully.
            if(!m_ready)
            {
               MarkUnready();
               return;
            }
         }
      }
      if(!m_ready)
         m_ready = (quote.time_msc == m_last_preview &&
                    quote.bid == m_last_preview_bid &&
                    quote.ask == m_last_preview_ask);
      if(!m_ready)
         return;
      if(m_ready && !was_ready && m_announced_sequence == 0)
         Print("[Renko V3] Feed ready: ", m_source, " -> ", m_output,
               ", completed bricks=", m_feed.PublishedBricks(), ", warmup_ms=", GetTickCount64()-m_started_ms);
      if(m_ready && sequence != m_announced_sequence)
      {
         if(GlobalVariableSet(MBP_RenkoV3CompletedTimeKey(m_output), (double)m_feed.PublishedTime()) != 0 &&
            GlobalVariableSet(MBP_RenkoV3SequenceKey(m_output), (double)sequence) != 0)
            m_announced_sequence = sequence;
      }
      if(m_ready && m_announced_sequence == sequence && now - m_last_heartbeat >= 1000 &&
         GlobalVariableSet(MBP_RenkoV3ReadyKey(m_output), (double)now) != 0)
         m_last_heartbeat = now;
      if(now - m_last_save >= 5000)
      {
         m_last_save = now;
         m_feed.Save(m_checkpoint);
      }
   }

   void Stop()
   {
      if(m_initialized)
      {
         m_feed.Save(m_checkpoint);
         GlobalVariableDel(MBP_RenkoV3ReadyKey(m_output));
      }
      m_sizing.Release();
      if(m_producer_lock != INVALID_HANDLE)
      {
         FileClose(m_producer_lock);
         m_producer_lock = INVALID_HANDLE;
      }
      m_initialized = false;
      m_ready = false;
   }
};

#endif
