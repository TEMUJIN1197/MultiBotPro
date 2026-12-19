#ifndef MULTIBOTPRO_RENKO_V3_FEED
#define MULTIBOTPRO_RENKO_V3_FEED

#include "MultiBotPro_RenkoV3History.mqh"
#include "MultiBotPro_RenkoV3Publisher.mqh"
#include "MultiBotPro_RenkoV3Checkpoint.mqh"
#include "MultiBotPro_RenkoV3Journal.mqh"

#import "accel.dll"
long MBP_RenkoV3Create(long anchor,long high,long low,long size,long startedMsc,long sequence,int direction,int wicks);
int MBP_RenkoV3Submit(long handle,long &records[],int count);
int MBP_RenkoV3Poll(long handle);
int MBP_RenkoV3Drain(long handle,long &output[],int capacity);
int MBP_RenkoV3Snapshot(long handle,long &state8[]);
int MBP_RenkoV3Destroy(long handle);
#import

class CRenkoV3Feed
{
private:
   CRenkoV3Core m_core;
   long m_dll;
   long m_dllInput[];
   // A bounded batch avoids one MQL-to-DLL transition per market tick while
   // preserving every source tick and its original order.
   long m_tickInput[3072];
   // Drain several history windows' bricks in one native call/publication.
   // The previous 1024-brick cap forced repeated journal writes and full
   // custom-rate updates during startup (the chart visibly caught up in steps).
   // 4096 keeps memory bounded while covering the common multi-day M1 warm-up
   // in a single publish batch.
   long m_dllOutput[28672];
   bool m_lastDrainFull;
   bool m_engineSeeded;
   CRenkoV3Publisher m_publisher;
   SRenkoV3Brick m_batch[4096];
   SRenkoV3Brick m_quote_bricks[1024];
   double m_tick_size;
   bool m_wicks;
   bool m_failed;
   bool m_journaled_pending;
   int m_pending;
   long m_pending_price;
   long m_pending_time;
   long m_pending_size;
   bool m_draining;
   long m_minute_path[3];
   long m_minute_batch[];
   int m_minute_index;
   datetime m_minute_time;
   datetime m_last_minute;
   long m_last_tick_msc;
   long m_last_published_quote_msc;
   int m_ticks_at_last_msc;
   string m_source;
   string m_journal;
   string m_last_failure;

public:
   CRenkoV3Feed() : m_dll(0), m_lastDrainFull(false), m_engineSeeded(false), m_tick_size(0), m_wicks(false), m_failed(false), m_journaled_pending(false), m_pending(0),
                   m_pending_price(0), m_pending_time(0), m_pending_size(0),
                   m_draining(false), m_minute_index(0), m_minute_time(0),
                   m_last_minute(0),
                   m_last_tick_msc(0), m_last_published_quote_msc(0),
                   m_ticks_at_last_msc(0), m_source("") {}

   ~CRenkoV3Feed() { ReleaseDll(); }

   void SetSourceSymbol(const string source_symbol)
   {
      m_source = source_symbol;
      m_publisher.SetSourceSymbol(source_symbol);
   }

   void SetChartId(const long chart_id) { m_publisher.SetChartId(chart_id); }

   bool HasPendingDrain() const { return (m_pending > 0 || m_lastDrainFull || m_draining); }

   void NoteLiveTick() { m_publisher.NoteLiveTick(); }

   void ReleaseDll()
   {
      if(m_dll > 0)
      {
         MBP_RenkoV3Destroy(m_dll);
         m_dll = 0;
      }
   }

   bool SwitchToSyncLiveCore()
   {
      if(m_dll <= 0)
         return true;
      if(!IsSynchronized())
         return false;
      long values[8];
      if(MBP_RenkoV3Snapshot(m_dll, values) != 1 || values[7] != 0 ||
         values[5] != m_publisher.Committed())
         return false;
      SRenkoV3State state;
      state.anchor = values[0];
      state.high = values[1];
      state.low = values[2];
      state.size = values[3];
      state.started_msc = values[4];
      state.sequence = values[5];
      state.direction = (int)values[6];
      if(!m_core.Restore(state))
         return false;
      MBP_RenkoV3Destroy(m_dll);
      m_dll = 0;
      return true;
   }

   void SetJournal(const string path) { m_journal = path; m_last_failure = ""; }

   void Bind(const string owned_symbol, const double tick_size,
             const bool wicks, const datetime display_origin)
   {
      ReleaseDll();
      m_tick_size = tick_size;
      m_wicks = wicks;
      m_engineSeeded = false;
      m_failed = false;
      m_journaled_pending = false;
      m_pending = 0;
      m_draining = false;
      m_lastDrainFull = false;
      m_minute_index = 0;
      m_minute_time = 0;
      m_last_minute = 0;
      m_last_tick_msc = 0;
      m_ticks_at_last_msc = 0;
      m_last_published_quote_msc = 0;
      m_dll = MBP_RenkoV3Create(0,0,0,0,0,0,1,wicks ? 1 : 0);
      m_publisher.Bind(owned_symbol, tick_size, display_origin, 0);
      m_publisher.SetSourceSymbol(m_source);
   }

   // Once accepted, a quote remains the caller's current item until drained.
   // Yield after one batch so a large jump cannot monopolize the event loop.
   bool Flush()
   {
      if(m_pending > 0)
      {
         m_failed = true;
         if(!m_journaled_pending && m_journal != "")
         {
            if(!MBP_WriteRenkoV3Bricks(m_journal, m_batch, m_pending))
            {
               m_last_failure = "brick journal write failed";
               return false;
            }
            m_journaled_pending = true;
         }
         if(!m_publisher.Publish(m_batch, m_pending))
         {
            m_last_failure = m_publisher.LastFailure();
            return false;
         }
         m_failed = false;
         m_journaled_pending = false;
         m_pending = 0;
         m_last_failure = "";
      }
      if(m_dll <= 0)
         return true; // Native MQL core is active after a DLL startup failure.
      const int state = MBP_RenkoV3Poll(m_dll);
      if(state < 0)
      {
         m_last_failure = "DLL poll failed";
         return false;
      }
      if(state == 0)
         return true;
      const int count = MBP_RenkoV3Drain(m_dll, m_dllOutput, ArraySize(m_dllOutput)/7);
      if(count < 0 || count > ArraySize(m_batch))
      {
         m_last_failure = StringFormat("DLL drain failed with count=%d", count);
         return false;
      }
      m_pending = count;
      for(int i=0;i<count;i++)
      {
         int k=i*7;
         m_batch[i].sequence=m_dllOutput[k];
         m_batch[i].open=m_dllOutput[k+1];
         m_batch[i].close=m_dllOutput[k+2];
         m_batch[i].high=m_dllOutput[k+3];
         m_batch[i].low=m_dllOutput[k+4];
         m_batch[i].started_msc=m_dllOutput[k+5];
         m_batch[i].completed_msc=m_dllOutput[k+6];
      }
      m_lastDrainFull = count == ArraySize(m_dllOutput)/7;
      if(m_pending == 0)
         return true;
      m_failed = true;
      if(!m_journaled_pending && m_journal != "")
      {
         if(!MBP_WriteRenkoV3Bricks(m_journal, m_batch, m_pending))
         {
            m_last_failure = "brick journal write failed";
            return false;
         }
         m_journaled_pending = true;
      }
      if(!m_publisher.Publish(m_batch, m_pending))
      {
         m_last_failure = m_publisher.LastFailure();
         return false;
      }
      m_failed = false;
      m_journaled_pending = false;
      m_pending = 0;
      m_last_failure = "";
      return true;
   }

   bool PushQuote(const long price, const long time_msc, const long size_ticks)
   {
      if(price <= 0 || time_msc <= 0 || size_ticks <= 0)
         return false;
      if(m_dll <= 0)
      {
         if(!m_draining)
         {
            m_pending_price=price;m_pending_time=time_msc;m_pending_size=size_ticks;m_draining=true;
         }
         if(price!=m_pending_price || time_msc!=m_pending_time || size_ticks!=m_pending_size)
            return false;
         const int room=MathMin(ArraySize(m_quote_bricks), ArraySize(m_batch)-m_pending);
         if(room<=0)
            return false;
         const int emitted=m_core.ProcessQuote(price,time_msc,size_ticks,m_wicks,m_quote_bricks,room);
         for(int i=0;i<emitted;i++) m_batch[m_pending++]=m_quote_bricks[i];
         m_draining=(emitted==room);
         return !m_draining;
      }
      if(ArrayResize(m_dllInput,3)!=3)
         return false;
      m_dllInput[0]=price;
      m_dllInput[1]=time_msc;
      m_dllInput[2]=size_ticks;
      return MBP_RenkoV3Submit(m_dll,m_dllInput,1)==1;
   }

   bool PushTick(const MqlTick &tick, const long size_ticks)
   {
      if(m_tick_size <= 0 || size_ticks <= 0)
         return false;
      if(tick.bid <= 0 || tick.time_msc <= 0)
         return true;
      return PushQuote((long)MathRound(tick.bid / m_tick_size),
                       tick.time_msc, size_ticks);
   }

   bool PushClosedMinute(const MqlRates &bar, const long size_ticks)
   {
      if(bar.time <= m_last_minute)
         return true;
      if(size_ticks <= 0)
         return false;
      if(m_minute_time != bar.time)
      {
         if(m_minute_time != 0 ||
            MBP_RenkoV3MinutePath(bar, m_tick_size, m_minute_path) != 3)
            return false;
         if(!m_engineSeeded)
         {
            m_core.Seed((long)MathRound(bar.open/m_tick_size),(long)bar.time*1000,
                        size_ticks,bar.close>bar.open ? 1 : -1);
            if(m_dll > 0)
            {
               if(MBP_RenkoV3Destroy(m_dll)!=1) return false;
               m_dll=MBP_RenkoV3Create((long)MathRound(bar.open/m_tick_size),
                  (long)MathRound(bar.open/m_tick_size),(long)MathRound(bar.open/m_tick_size),
                  size_ticks,(long)bar.time*1000,0,bar.close>bar.open ? 1 : -1,m_wicks ? 1 : 0);
            }
            m_engineSeeded=true;
         }
         m_minute_time = bar.time;
         m_minute_index = 0;
      }
      if(m_dll > 0 && m_minute_index < ArraySize(m_minute_path))
      {
         // M1 history always contributes the same three ordered path points.
         // Queue them to the DLL in one call so multi-symbol warm-up spends
         // less time crossing the MQL/DLL boundary for each minute.
         long records[9];
         int count = ArraySize(m_minute_path) - m_minute_index;
         for(int i = 0; i < count; ++i)
         {
            int pathIndex = m_minute_index + i;
            records[i*3] = m_minute_path[pathIndex];
            records[i*3+1] = (long)bar.time * 1000;
            records[i*3+2] = size_ticks;
         }
         if(MBP_RenkoV3Submit(m_dll, records, count) != 1)
            return false;
         m_minute_index = ArraySize(m_minute_path);
      }
      else
      {
         while(m_minute_index < ArraySize(m_minute_path))
         {
            if(!PushQuote(m_minute_path[m_minute_index], (long)bar.time * 1000, size_ticks))
               return false;
            ++m_minute_index;
         }
      }
      m_last_minute = bar.time;
      m_minute_time = 0;
      return true;
   }

   // Submit a complete M1 history window in one DLL call. The DLL accepts
   // price/time/size triples and preserves their order; this removes one
   // MQL-to-DLL transition per source minute while retaining the same three
   // deterministic path points used by PushClosedMinute().
   bool PushClosedMinuteBatch(const MqlRates &bars[], const long &sizes[],
                              const int start, const int count)
   {
      if(start < 0 || count < 0 || start + count > ArraySize(bars) ||
         start + count > ArraySize(sizes))
         return false;
      if(count == 0)
         return true;

      if(m_dll <= 0)
      {
         for(int i = 0; i < count; ++i)
            if(!PushClosedMinute(bars[start+i], sizes[start+i]))
               return false;
         return true;
      }

      int first = start;
      while(first < start + count && bars[first].time <= m_last_minute)
         ++first;
      if(first >= start + count)
         return true;
      const int active = start + count - first;
      const int records = active * 3;
      if(records > 65536 || ArrayResize(m_minute_batch, records * 3) != records * 3)
         return false;

      if(!m_engineSeeded)
      {
         const MqlRates seed = bars[first];
         const long seed_size = sizes[first];
         if(seed_size <= 0)
            return false;
         const long seed_price = (long)MathRound(seed.open / m_tick_size);
         const int direction = seed.close > seed.open ? 1 : -1;
         m_core.Seed(seed_price, (long)seed.time * 1000, seed_size, direction);
         if(MBP_RenkoV3Destroy(m_dll) != 1)
            return false;
         m_dll = MBP_RenkoV3Create(seed_price, seed_price, seed_price, seed_size,
                                   (long)seed.time * 1000, 0, direction,
                                   m_wicks ? 1 : 0);
         if(m_dll <= 0)
            return false;
         m_engineSeeded = true;
      }

      int out = 0;
      for(int i = first; i < start + count; ++i)
      {
         if(sizes[i] <= 0 || bars[i].time <= m_last_minute ||
            MBP_RenkoV3MinutePath(bars[i], m_tick_size, m_minute_path) != 3)
            return false;
         for(int p = 0; p < 3; ++p)
         {
            m_minute_batch[out++] = m_minute_path[p];
            m_minute_batch[out++] = (long)bars[i].time * 1000;
            m_minute_batch[out++] = sizes[i];
         }
      }
      if(out != records * 3 || MBP_RenkoV3Submit(m_dll, m_minute_batch, records) != 1)
         return false;
      m_last_minute = bars[start + count - 1].time;
      m_minute_time = 0;
      m_minute_index = 0;
      return true;
   }

   long PublishedBricks() const { return m_publisher.Committed(); }
   datetime PublishedTime() const { return m_publisher.CommittedTime(); }
   string LastPublishFailure() const { return m_last_failure; }
   bool IsSyncCoreActive() const { return (m_dll <= 0); }

   bool PushLiveQuote(const MqlTick &tick, const long size_ticks)
   {
      if(m_dll > 0 || tick.bid <= 0.0 || tick.time_msc <= 0 || size_ticks <= 0)
         return false;
      if(tick.time_msc < m_last_tick_msc)
         return true;
      const int ordinal = (tick.time_msc == m_last_tick_msc) ? (m_ticks_at_last_msc + 1) : 1;
      if(!PushTick(tick, size_ticks))
         return false;
      m_last_tick_msc = tick.time_msc;
      m_ticks_at_last_msc = ordinal;
      return true;
   }

   bool IsSynchronized()
   {
      if(m_pending > 0 || m_lastDrainFull || m_draining || m_minute_time != 0)
         return false;
      if(m_dll <= 0)
      {
         SRenkoV3State native_state;
         m_core.Snapshot(native_state);
         return native_state.sequence == m_publisher.Committed();
      }
      if(MBP_RenkoV3Poll(m_dll) != 1)
         return false;
      long values[8];
      if(MBP_RenkoV3Snapshot(m_dll, values) != 1 || values[7] != 0)
         return false;
      return values[5] == m_publisher.Committed();
   }

   long LastTickTime() const { return m_last_tick_msc; }
   datetime LastMinute() const { return m_last_minute; }
   int TicksAtLastTime() const { return m_ticks_at_last_msc; }

   // ordinal is the one-based position within the broker millisecond.
   bool PushRecordedTick(const MqlTick &tick, const int ordinal, const long size_ticks)
   {
      if(tick.time_msc < m_last_tick_msc ||
         (tick.time_msc == m_last_tick_msc && ordinal <= m_ticks_at_last_msc))
         return true;
      if(!PushTick(tick, size_ticks))
         return false;
      m_last_tick_msc = tick.time_msc;
      m_ticks_at_last_msc = ordinal;
      return true;
   }

   // Submit a bounded source-tick batch in one DLL call. The existing cursor
   // and same-millisecond ordinal checks remain authoritative, so inclusive
   // CopyTicksRange windows can safely replay their boundary tick.
   bool PushRecordedTickBatch(const MqlTick &ticks[], const int &ordinals[],
                              const long &sizes[], const int start, const int count)
   {
      if(start < 0 || count < 0 || start + count > ArraySize(ticks) ||
         count > ArraySize(ordinals) || count > ArraySize(sizes))
         return false;
      if(count == 0)
         return true;

      if(m_dll <= 0)
      {
         for(int i = 0; i < count; ++i)
            if(!PushRecordedTick(ticks[start+i], ordinals[i], sizes[i]))
               return false;
         return true;
      }

      if(count * 3 > ArraySize(m_tickInput))
         return false;

      long candidateMsc = m_last_tick_msc;
      int candidateOrdinal = m_ticks_at_last_msc;
      int records = 0;
      for(int i = 0; i < count; ++i)
      {
         const MqlTick tick = ticks[start+i];
         const int ordinal = ordinals[i];
         if(tick.time_msc < candidateMsc ||
            (tick.time_msc == candidateMsc && ordinal <= candidateOrdinal))
            continue;
         if(sizes[i] <= 0)
            return false;

         candidateMsc = tick.time_msc;
         candidateOrdinal = ordinal;
         if(tick.bid <= 0.0 || tick.time_msc <= 0)
            continue;

         const int offset = records * 3;
         m_tickInput[offset] = (long)MathRound(tick.bid / m_tick_size);
         m_tickInput[offset+1] = tick.time_msc;
         m_tickInput[offset+2] = sizes[i];
         ++records;
      }

      if(records > 0 && MBP_RenkoV3Submit(m_dll, m_tickInput, records) != 1)
         return false;

      m_last_tick_msc = candidateMsc;
      m_ticks_at_last_msc = candidateOrdinal;
      return true;
   }

   bool Save(const string path)
   {
      SRenkoV3Checkpoint saved;
      saved.display_origin = m_publisher.CommittedTime();
      saved.last_tick_msc = m_last_tick_msc;
      saved.ticks_at_last_msc = m_ticks_at_last_msc;
      return Checkpoint(saved.engine, saved.last_minute) &&
             MBP_SaveRenkoV3Checkpoint(path, saved);
   }

   bool Load(const string path, const string owned_symbol,
             const double tick_size, const bool wicks)
   {
      SRenkoV3Checkpoint saved;
      if(!MBP_LoadRenkoV3Checkpoint(path, saved) || saved.engine.sequence <= 0)
         return false;

      SRenkoV3Brick last;
      if(!MBP_ReadRenkoV3Brick(m_journal, saved.engine.sequence, last) ||
         last.close != saved.engine.anchor)
         return false;
      const datetime slot = saved.display_origin;
      MqlRates bars[];
      const datetime validation_start = slot > 60 ? slot - 60 : 0;
      if(tick_size <= 0 || slot <= 0 ||
         CopyRates(owned_symbol, PERIOD_M1, validation_start, slot+60, bars) <= 0)
         return false;
      bool checkpoint_bar_found = false;
      bool exact_close_found = false;
      for(int i=0; i<ArraySize(bars); ++i)
      {
         // Native custom-symbol M1 series can normalize second-level V3 bar
         // timestamps to the containing minute, and a forming preview brick
         // starting in the same minute overwrites that bar's close while
         // keeping open == last.close (the engine anchor).
         if(MathAbs((long)(bars[i].time-slot)) <= 60)
         {
            const long bar_close = (long)MathRound(bars[i].close / tick_size);
            const long bar_open = (long)MathRound(bars[i].open / tick_size);
            const long bar_high = (long)MathRound(bars[i].high / tick_size);
            const long bar_low = (long)MathRound(bars[i].low / tick_size);
            if(bar_close == last.close)
            {
               checkpoint_bar_found = true;
               exact_close_found = true;
               break;
            }
            if(bar_open == last.close || (bar_low <= last.close && last.close <= bar_high))
            {
               checkpoint_bar_found = true;
            }
         }
      }
      if(!checkpoint_bar_found)
         return false;
      // Remove the former preview and any chart writes after this checkpoint.
      // The restored cursor replays those writes from the original ticks.
      if(CustomTicksDelete(owned_symbol, (long)(slot + 1) * 1000, LONG_MAX) < 0 ||
         CustomRatesDelete(owned_symbol, slot + 1, LONG_MAX) < 0)
         return false;
      if(!exact_close_found)
      {
         MqlRates restore_rate[1];
         ZeroMemory(restore_rate[0]);
         restore_rate[0].time = slot;
         restore_rate[0].open = last.open * tick_size;
         restore_rate[0].high = last.high * tick_size;
         restore_rate[0].low = last.low * tick_size;
         restore_rate[0].close = last.close * tick_size;
         restore_rate[0].tick_volume = m_publisher.EstimateBrickTickVolumeSingle(m_source, last.started_msc, last.completed_msc);
         if(CustomRatesUpdate(owned_symbol, restore_rate, 1) != 1)
            return false;
      }
      if(!Resume(owned_symbol, tick_size, wicks, saved.display_origin,
                 saved.engine, saved.last_minute))
         return false;
      m_last_tick_msc = saved.last_tick_msc;
      m_ticks_at_last_msc = saved.ticks_at_last_msc;
      return true;
   }

   bool Checkpoint(SRenkoV3State &state, datetime &last_minute) const
   {
      if(m_draining || m_minute_time != 0)
         return false;
      if(m_pending>0 || m_lastDrainFull)
         return false;
      if(m_dll>0)
      {
         if(MBP_RenkoV3Poll(m_dll)!=1) return false;
         long values[8];
         if(MBP_RenkoV3Snapshot(m_dll,values)!=1 || values[7]!=0) return false;
         state.anchor=values[0];state.high=values[1];state.low=values[2];
         state.size=values[3];state.started_msc=values[4];
         state.sequence=values[5];state.direction=(int)values[6];
      }
      else m_core.Snapshot(state);
      last_minute = m_last_minute;
      return state.size > 0 && state.sequence == m_publisher.Committed();
   }

   bool Resume(const string owned_symbol, const double tick_size,
               const bool wicks, const datetime display_origin,
               const SRenkoV3State &state, const datetime last_minute)
   {
      if(m_draining || m_minute_time != 0 || owned_symbol == "" ||
         tick_size <= 0 || display_origin <= 0)
         return false;
      if(m_dll>0) MBP_RenkoV3Destroy(m_dll);
      if(!m_core.Restore(state)) return false;
      m_dll=MBP_RenkoV3Create(state.anchor,state.high,state.low,state.size,
         state.started_msc,state.sequence,state.direction,wicks ? 1 : 0);
      m_tick_size = tick_size;
      m_wicks = wicks;
      m_engineSeeded = true;
      m_last_minute = last_minute;
      m_publisher.Bind(owned_symbol, tick_size, display_origin, state.sequence);
      m_publisher.SetSourceSymbol(m_source);
      return true;
   }

   bool PublishPreview(const MqlTick &quote, const bool preview)
   {
      if(!IsSynchronized() || m_tick_size <= 0)
         return false;
      if(m_dll<=0)
      {
         SRenkoV3Brick native_brick;
         bool published = m_core.Preview((long)MathRound(quote.bid/m_tick_size),m_wicks,native_brick)
                          && m_publisher.PublishPreview(native_brick,quote,preview);
         if(!published) m_last_failure = m_publisher.LastFailure();
         else m_last_failure = "";
         if(published) m_last_published_quote_msc = quote.time_msc;
         return published;
      }
      long values[8];
      if(MBP_RenkoV3Snapshot(m_dll,values)!=1 || values[7]!=0) return false;
      SRenkoV3State state;
      state.anchor=values[0];state.high=values[1];state.low=values[2];
      state.size=values[3];state.started_msc=values[4];
      state.sequence=values[5];state.direction=(int)values[6];
      CRenkoV3Core preview_core;
      if(!preview_core.Restore(state)) return false;
      SRenkoV3Brick brick;
      bool published = preview_core.Preview((long)MathRound(quote.bid / m_tick_size), m_wicks, brick)
                       && m_publisher.PublishPreview(brick, quote, preview);
      if(!published) m_last_failure = m_publisher.LastFailure();
      else m_last_failure = "";
      if(published) m_last_published_quote_msc = quote.time_msc;
      return published;
   }

   long LastPublishedQuoteMsc() const { return m_last_published_quote_msc; }
};

#endif
