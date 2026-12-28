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
   ulong m_last_preview_publish_ms;
   ulong m_preview_interval_ms;
   long m_saved_sequence;
   long m_saved_tick_msc;
   long m_last_sweep_quote_msc;

   void MaybeSaveCheckpoint(const ulong now)
   {
      const long seq = m_feed.PublishedBricks();
      const long tick_msc = m_feed.LastTickTime();
      const bool dirty_brick = (seq != m_saved_sequence &&
                                (m_last_save == 0 || now - m_last_save >= MBP_Speed_RenkoCheckpointBrickMs()));
      const bool dirty_tick = (tick_msc != m_saved_tick_msc &&
                               (m_last_save == 0 || now - m_last_save >= MBP_Speed_RenkoCheckpointTickMs()));
      if(!dirty_brick && !dirty_tick)
         return;
      m_last_save = now;
      if(m_feed.Save(m_checkpoint))
      {
         m_saved_sequence = seq;
         m_saved_tick_msc = tick_msc;
      }
   }

   void ReportWait(const string symbol, const string reason, const int error_code)
   {
      const ulong now = GetTickCount64();
      if(m_last_diagnostic != 0 && now - m_last_diagnostic < 15000)
         return;
      m_last_diagnostic = now;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[Renko V3] ", symbol, " waiting: ", reason, " (error ", error_code, ")");
   }

   void ReleaseProducerLock()
   {
      if(m_producer_lock != INVALID_HANDLE)
      {
         FileClose(m_producer_lock);
         m_producer_lock = INVALID_HANDLE;
      }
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
                      m_last_preview_bid(0.0), m_last_preview_ask(0.0),
                      m_last_preview_publish_ms(0), m_preview_interval_ms(100),
                      m_saved_sequence(0), m_saved_tick_msc(0),
                      m_last_sweep_quote_msc(0) {}

   ~CRenkoV3Engine() { Stop(); }

   void SetPreviewIntervalMs(const ulong interval_ms)
   {
      m_preview_interval_ms = (ulong)MathMax(25, MathMin(1000, (long)interval_ms));
   }

   void SetChartId(const long chart_id) { m_feed.SetChartId(chart_id); }

   bool Start(const string source, const string output, const string checkpoint,
              const datetime history_start, const bool tick_history,
              const bool rebuild, const bool wicks, const bool preview,
              const ENUM_MBP_RENKO_V3_SIZE mode, const double size,
              const ENUM_TIMEFRAMES atr_timeframe, const int atr_period,
              const bool preserve_ready = false,
              const int min_bricks = 0)
   {
      if(m_initialized)
         return true;
      SymbolSelect(source, true);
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
         ReleaseProducerLock();
         ReportWait(source, "brick sizing could not initialize", GetLastError());
         return false;
      }
      m_source = source;
      m_output = output;
      m_announced_sequence = 0;
      m_last_heartbeat = 0;
      m_checkpoint = checkpoint;
      const string journal = checkpoint + ".bricks";
      if(!preserve_ready || rebuild || !FileIsExist(journal))
         GlobalVariableDel(MBP_RenkoV3ReadyKey(output));
      m_feed.SetJournal(journal);
      m_feed.SetSourceSymbol(source);
      m_preview = preview;
      const datetime first_minute = history_start - history_start % 60;
      datetime latest = 0;
      MqlRates closed[1];
      if(!tick_history)
      {
         SymbolSelect(source, true);
         MqlRates m1Warm[];
         CopyRates(source, PERIOD_M1, 0, 500, m1Warm);
         ResetLastError();
         if(CopyRates(source, PERIOD_M1, 1, 1, closed) != 1 || closed[0].time <= 0)
         {
            m_sizing.Release();
            ReleaseProducerLock();
            ReportWait(source, "closed M1 history unavailable", GetLastError());
            return false;
         }
         latest = closed[0].time;
      }

      bool resumed = false;
      if(!rebuild && FileIsExist(journal) &&
         m_feed.Load(checkpoint, output, m_sizing.TickSize(), wicks))
      {
         const long tick_cursor = m_feed.LastTickTime();
         const datetime minute_cursor = m_feed.LastMinute();
         const long stale_gap_sec = (tick_cursor > 0 && latest > 0)
                                    ? ((long)latest - (tick_cursor / 1000))
                                    : 0;
         const bool underfilled_checkpoint = (!tick_history && !preserve_ready &&
                                              min_bricks > 0 &&
                                              m_feed.PublishedBricks() < (long)min_bricks);
         if(!tick_history && !preserve_ready && (stale_gap_sec > 1800 || underfilled_checkpoint))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print("[Renko V3] ", source,
                     (underfilled_checkpoint
                      ? StringFormat(" checkpoint underfilled (%I64d < %d bricks); performing fast M1 rebuild.", m_feed.PublishedBricks(), min_bricks)
                      : StringFormat(" checkpoint stale (%I64ds behind); performing fast M1 rebuild.", stale_gap_sec)));
         }
         else
         {
            m_last_closed = latest;
            m_use_minutes = !tick_history && tick_cursor == 0;
            m_reader.Start(minute_cursor > 0 ? minute_cursor + 60 : first_minute,
                           tick_cursor > 0 ? tick_cursor :
                           (long)(m_use_minutes ? latest + 60 : first_minute) * 1000);
            resumed = true;
         }
      }
      if(!resumed)
      {
         if(preserve_ready && !rebuild)
         {
            m_sizing.Release();
            ReleaseProducerLock();
            ReportWait(source, "checkpoint resume failed during live handoff; keeping existing feed intact", GetLastError());
            return false;
         }
         GlobalVariableDel(MBP_RenkoV3ReadyKey(output));
         ResetLastError();
         if(CustomTicksDelete(output, 0, LONG_MAX) < 0 || CustomRatesDelete(output, 0, LONG_MAX) < 0)
         {
            m_sizing.Release();
            ReleaseProducerLock();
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
      m_last_save = 0;
      m_saved_sequence = m_feed.PublishedBricks();
      m_saved_tick_msc = m_feed.LastTickTime();
      m_last_pumped_quote_msc = 0;
      m_last_pumped_bid = 0.0;
      m_last_pumped_ask = 0.0;
      m_last_preview = 0;
      m_last_preview_bid = 0.0;
      m_last_preview_ask = 0.0;
      m_last_preview_publish_ms = 0;
      m_last_sweep_quote_msc = 0;
      m_initialized = true;
      return true;
   }

   bool HandoffPause()
   {
      if(!m_initialized)
         return true;
      if(m_ready)
      {
         if(!m_feed.Flush() || !m_feed.IsSynchronized())
            return false;
         if(!m_feed.Save(m_checkpoint))
            return false;
         m_saved_sequence = m_feed.PublishedBricks();
         m_saved_tick_msc = m_feed.LastTickTime();
         m_last_save = GetTickCount64();
      }
      m_feed.ReleaseDll();
      m_sizing.Release();
      ReleaseProducerLock();
      m_initialized = false;
      m_ready = false;
      return true;
   }

   bool Ready() const { return m_ready; }
   bool Started() const { return m_initialized; }

   bool ProcessLiveTick(const MqlTick &quote)
   {
      if(!m_initialized || !m_ready || m_use_minutes ||
         !m_feed.IsSyncCoreActive() || !m_feed.IsSynchronized())
      {
         Pump();
         return m_ready;
      }
      if(quote.time_msc <= 0 || quote.bid <= 0.0 || quote.ask <= 0.0)
         return false;

      MqlTick effQuote = quote;
      if(effQuote.time_msc < m_last_pumped_quote_msc)
      {
         if((m_last_pumped_quote_msc - effQuote.time_msc) <= 5000 && effQuote.bid != m_last_pumped_bid)
            effQuote.time_msc = m_last_pumped_quote_msc;
         else if((m_last_pumped_quote_msc - effQuote.time_msc) > 5000)
            return true;
      }
      if(m_last_pumped_quote_msc == 0 || (effQuote.time_msc - m_last_pumped_quote_msc) >= 60000)
      {
         Pump();
         return m_ready;
      }

      const bool quoteIdentical = (effQuote.time_msc == m_last_pumped_quote_msc &&
                                   effQuote.bid == m_last_pumped_bid &&
                                   effQuote.ask == m_last_pumped_ask);
      const ulong now = GetTickCount64();
      if(!quoteIdentical)
      {
         m_feed.NoteLiveTick();
         if(effQuote.bid != m_last_pumped_bid)
         {
            const long size = m_sizing.SizeAt((datetime)(effQuote.time_msc / 1000));
            if(size <= 0 || !m_feed.PushLiveQuote(effQuote, size) || !m_feed.Flush())
            {
               Pump();
               return m_ready;
            }
            m_reader.AdvanceLiveCursor(effQuote.time_msc);
            m_last_pumped_quote_msc = effQuote.time_msc;
            m_last_pumped_bid = effQuote.bid;
            m_last_pumped_ask = effQuote.ask;
            m_last_sweep_quote_msc = effQuote.time_msc;
         }
         else
         {
            m_reader.AdvanceLiveCursor(effQuote.time_msc);
            m_last_pumped_quote_msc = effQuote.time_msc;
            m_last_pumped_ask = effQuote.ask;
         }
      }

      const long sequence = m_feed.PublishedBricks();
      if(sequence <= 0)
      {
         MarkUnready();
         return false;
      }
      const bool quote_changed = (effQuote.time_msc != m_last_preview ||
                                  effQuote.bid != m_last_preview_bid ||
                                  effQuote.ask != m_last_preview_ask);
      const bool brick_completed = (sequence != m_announced_sequence);
      const ulong eff_preview_ms = (ulong)MBP_Speed_PreviewPublishMs();
      const bool preview_due = (m_last_preview_publish_ms == 0 ||
                                now < m_last_preview_publish_ms ||
                                (now - m_last_preview_publish_ms) >= eff_preview_ms);
      if(brick_completed || (quote_changed && preview_due && !MBP_IsTerminalUiPriorityActive()))
      {
         if(m_feed.PublishPreview(effQuote, m_preview))
         {
            m_last_preview = effQuote.time_msc;
            m_last_preview_bid = effQuote.bid;
            m_last_preview_ask = effQuote.ask;
            m_last_preview_publish_ms = now;
         }
         else
            ReportWait(m_source, "custom quote publication failed: " + m_feed.LastPublishFailure(), GetLastError());
      }
      if(brick_completed)
      {
         if(GlobalVariableSet(MBP_RenkoV3CompletedTimeKey(m_output), (double)m_feed.PublishedTime()) != 0 &&
            GlobalVariableSet(MBP_RenkoV3SequenceKey(m_output), (double)sequence) != 0)
            m_announced_sequence = sequence;
      }
      if(m_announced_sequence == sequence && now - m_last_heartbeat >= MBP_Speed_ReadyHeartbeatMs() &&
         GlobalVariableSet(MBP_RenkoV3ReadyKey(m_output), (double)now) != 0)
         m_last_heartbeat = now;
      MaybeSaveCheckpoint(now);
      return true;
   }

   void Pump()
   {
      if(!m_initialized)
         return;
      if(m_use_minutes)
      {
         const bool minutes_done = m_reader.PumpMinutes(m_source, m_last_closed, m_feed, m_sizing);
         const int minutes_err = GetLastError();
         if(!m_feed.Flush())
         {
            ReportWait(m_source, "could not publish the M1 brick batch", GetLastError());
            return;
         }
         if(!minutes_done)
         {
            if(m_reader.LastWaitReason() != "")
               ReportWait(m_source, m_reader.LastWaitReason(), minutes_err);
            return;
         }
         m_use_minutes = false;
      }
      if(m_feed.HasPendingDrain())
      {
         if(!m_feed.Flush())
         {
            MarkUnready();
            ReportWait(m_source, "could not drain pending bricks: " + m_feed.LastPublishFailure(), GetLastError());
            return;
         }
         if(m_feed.HasPendingDrain())
            return;
      }
      MqlTick quote;
      if(!SymbolInfoTick(m_source, quote) || quote.time_msc <= 0)
      {
         SymbolSelect(m_source, true);
         MarkUnready();
         return;
      }
      const ulong now = GetTickCount64();
      // The timer may run several times between source quotes, or receive pure
      // ask-only spread flickers while bid stays unchanged. Once caught up, skip
      // CopyTicksRange until bid moves or the 1000ms sweep interval elapses.
      bool unchanged_quote = (quote.time_msc == m_last_pumped_quote_msc &&
                              quote.bid == m_last_pumped_bid &&
                              quote.ask == m_last_pumped_ask);
      bool ask_only_live = (quote.bid == m_last_pumped_bid &&
                            m_last_sweep_quote_msc > 0 &&
                            quote.time_msc >= m_last_sweep_quote_msc &&
                            (quote.time_msc - m_last_sweep_quote_msc) < 1000);
      if(m_ready && !m_use_minutes && (unchanged_quote || ask_only_live) && m_feed.IsSynchronized())
      {
         m_feed.SwitchToSyncLiveCore();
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
               m_last_preview_publish_ms = now;
            }
            else
               ReportWait(m_source, "custom quote publication failed: " + m_feed.LastPublishFailure(), GetLastError());
         }
         if(now - m_last_heartbeat >= MBP_Speed_ReadyHeartbeatMs() &&
            GlobalVariableSet(MBP_RenkoV3ReadyKey(m_output), (double)now) != 0)
            m_last_heartbeat = now;
         MaybeSaveCheckpoint(now);
         return;
      }
      const bool caught_up = m_reader.PumpTicks(m_source, quote.time_msc, m_feed, m_sizing);
      const int ticks_err = GetLastError();
      if(!m_feed.Flush())
      {
         MarkUnready();
         ReportWait(m_source, "could not publish the tick brick batch: " + m_feed.LastPublishFailure(), GetLastError());
         return;
      }
      if(!caught_up)
      {
         if(!m_ready)
            MarkUnready();
         if(m_reader.LastWaitReason() != "")
            ReportWait(m_source, m_reader.LastWaitReason(), ticks_err);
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
      if(m_feed.IsSyncCoreActive() && quote.bid > 0.0 && quote.ask > 0.0 &&
         (quote.time_msc > m_feed.LastTickTime() ||
          (quote.time_msc == m_feed.LastTickTime() && quote.bid != m_last_pumped_bid)))
      {
         const long liveSize = m_sizing.SizeAt((datetime)(quote.time_msc / 1000));
         if(liveSize > 0 && m_feed.PushLiveQuote(quote, liveSize) && m_feed.Flush())
            m_reader.AdvanceLiveCursor(quote.time_msc);
      }
      if(caught_up)
      {
         m_last_pumped_quote_msc = quote.time_msc;
         m_last_pumped_bid = quote.bid;
         m_last_pumped_ask = quote.ask;
         m_last_sweep_quote_msc = quote.time_msc;
      }
      if(m_ready && !m_use_minutes)
         m_feed.SwitchToSyncLiveCore();
      const long sequence = m_feed.PublishedBricks();
      if(sequence <= 0)
      {
         MarkUnready();
         ReportWait(m_source, "caught up with history/ticks but 0 completed bricks formed yet (check brick size vs recent price range)", GetLastError());
         return;
      }
      const bool was_ready = m_ready;
      const bool quote_changed = (quote.time_msc != m_last_preview ||
                                  quote.bid != m_last_preview_bid ||
                                  quote.ask != m_last_preview_ask);
      const bool brick_completed = (sequence != m_announced_sequence);
      if(!m_ready || brick_completed || quote_changed)
      {
         if(m_feed.PublishPreview(quote, m_preview))
         {
            m_last_preview = quote.time_msc;
            m_last_preview_bid = quote.bid;
            m_last_preview_ask = quote.ask;
            m_last_preview_publish_ms = now;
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
      if(!m_use_minutes)
         m_feed.SwitchToSyncLiveCore();
      if(m_ready && !was_ready && m_announced_sequence == 0 && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[Renko V3] Feed ready: ", m_source, " -> ", m_output,
               ", completed bricks=", m_feed.PublishedBricks(), ", warmup_ms=", GetTickCount64()-m_started_ms);
      if(m_ready && sequence != m_announced_sequence)
      {
         if(GlobalVariableSet(MBP_RenkoV3CompletedTimeKey(m_output), (double)m_feed.PublishedTime()) != 0 &&
            GlobalVariableSet(MBP_RenkoV3SequenceKey(m_output), (double)sequence) != 0)
            m_announced_sequence = sequence;
      }
      if(m_ready && m_announced_sequence == sequence && now - m_last_heartbeat >= MBP_Speed_ReadyHeartbeatMs() &&
         GlobalVariableSet(MBP_RenkoV3ReadyKey(m_output), (double)now) != 0)
         m_last_heartbeat = now;
      MaybeSaveCheckpoint(now);
   }

   void Stop()
   {
      if(m_initialized)
      {
         m_feed.Save(m_checkpoint);
         GlobalVariableDel(MBP_RenkoV3ReadyKey(m_output));
      }
      m_feed.ReleaseDll();
      m_sizing.Release();
      ReleaseProducerLock();
      m_initialized = false;
      m_ready = false;
   }
};

#endif
