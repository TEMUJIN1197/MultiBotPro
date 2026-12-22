#ifndef __MULTIBOTPRO_REFERENCE_CHART_ENGINES_MQH__
#define __MULTIBOTPRO_REFERENCE_CHART_ENGINES_MQH__

#include "MultiBotPro_CustomSymbolPublisher.mqh"

#import "accel.dll"
long MBP_CustomTimeCreate(long anchorStartMsc, long periodMsc);
int  MBP_CustomTimeSubmit(long handle, long &rows[], int count);
int  MBP_CustomTimePoll(long handle);
int  MBP_CustomTimeDrain(long handle, long &out[], int cap);
int  MBP_CustomTimeSnapshot(long handle, long &state10[]);
int  MBP_CustomTimeDestroy(long handle);

long MBP_HeikenAshiCreate(long anchorStartMsc, long periodMsc);
int  MBP_HeikenAshiSubmit(long handle, long &rows[], int count);
int  MBP_HeikenAshiSubmitBars(long handle, long &rows[], int count);
int  MBP_HeikenAshiPoll(long handle);
int  MBP_HeikenAshiDrain(long handle, long &out[], int cap);
int  MBP_HeikenAshiSnapshot(long handle, long &state18[]);
int  MBP_HeikenAshiDestroy(long handle);
#import

#define MBP_REF_MAX_HISTORY_BARS   10000
#define MBP_REF_TRIM_THRESHOLD     12000
#define MBP_REF_DRAIN_CAP          2048
#define MBP_REF_TICK_BATCH_MAX     1024
#define MBP_REF_TICK_WINDOW_SEC    900
#define MBP_REF_M1_WINDOW_BARS     1440
#define MBP_REF_PUMP_BUDGET_US     35000

enum ENUM_MBP_REFERENCE_ENGINE
{
   MBP_REF_HEIKEN_ASHI = 0,
   MBP_REF_CUSTOM_TIME = 1
};

enum ENUM_MBP_REF_WARMUP_PHASE
{
   MBP_REF_PHASE_IDLE = 0,
   MBP_REF_PHASE_MINUTES = 1,
   MBP_REF_PHASE_TICKS = 2,
   MBP_REF_PHASE_DRAIN = 3,
   MBP_REF_PHASE_READY = 4
};

struct SMBPRefBar
{
   long sequence;
   long openTicks;
   long closeTicks;
   long highTicks;
   long lowTicks;
   long startedMsc;
   long completedMsc;
   long volume;
};

long MBP_RefFloorDiv(const long num, const long den)
{
   if(den <= 0)
      return 0;
   long q = num / den;
   long r = num % den;
   if(r != 0 && ((r < 0) != (den < 0)))
      q--;
   return q;
}

long MBP_RefBucketStart(const long timeMsc, const long anchorMsc, const long periodMsc)
{
   return anchorMsc + MBP_RefFloorDiv(timeMsc - anchorMsc, periodMsc) * periodMsc;
}

string MBP_SyntheticReadyKey(const string output)
{
   string key = "SP.SYN." + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "." + output;
   if(StringLen(key) <= 60)
      return key;
   uint hash = 2166136261;
   for(int i = 0; i < StringLen(output); ++i)
   {
      hash ^= (uint)StringGetCharacter(output, i);
      hash *= 16777619;
   }
   return StringSubstr(key, 0, 48) + "_" + StringFormat("%08X", hash);
}

string MBP_SyntheticSequenceKey(const string output)
{
   return MBP_SyntheticReadyKey(output) + ".S";
}

string MBP_SyntheticCompletedTimeKey(const string output)
{
   return MBP_SyntheticReadyKey(output) + ".T";
}

class CReferenceChartEngine : public CCustomSymbolPublisher
{
protected:
   string                    m_sourceSymbol;
   long                      m_chartId;
   ENUM_MBP_REFERENCE_ENGINE m_engine;
   ENUM_TIMEFRAMES           m_haTimeframe;
   int                       m_historyDays;
   int                       m_secondsPerBar;
   datetime                  m_fixedStart;
   int                       m_digits;
   double                    m_point;
   double                    m_tickSize;

   // Warmup & lifecycle state
   ENUM_MBP_REF_WARMUP_PHASE m_phase;
   bool                      m_started;
   bool                      m_ready;
   bool                      m_useDll;
   string                    m_backendName;
   long                      m_dll;
   long                      m_anchorStartMsc;
   long                      m_periodMsc;
   datetime                  m_startTime;
   datetime                  m_lastClosedMin;
   ulong                     m_warmupStartMs;
   ulong                     m_lastDiagnosticMs;
   ulong                     m_lastHeartbeatMs;

   // Cursors for chunked non-blocking warmup
   datetime                  m_minCursor;
   datetime                  m_minEnd;
   int                       m_minEmptyRetries;
   MqlRates                  m_minRates[];
   int                       m_minIndex;
   int                       m_minCount;

   long                      m_tickCursor;
   long                      m_tickEnd;
   long                      m_tickThroughMsc;
   MqlTick                   m_ticks[];
   int                       m_tickIndex;
   int                       m_tickCount;
   int                       m_tickConsecErrors;
   long                      m_totalSubmittedTicks;
   int                       m_tickEmptyCycles;
   ulong                     m_tickEmptyRetryAfterMs;
   bool                      m_m1FallbackLogged;
   bool                      m_usedM1Fallback;

   // Pending DLL submit batch (retained if DLL queue is full)
   long                      m_dllSubmitBuf[];
   int                       m_dllSubmitCount;
   bool                      m_dllSubmitIsBars;
   long                      m_dllPendingNextCursor;
   long                      m_dllDrainBuf[];
   bool                      m_lastDrainFull;

   // History accumulator during warmup
   SMBPRefBar                m_histBars[];
   long                      m_drainedSeq;

   // Unified sync core state (matches accel.dll ABI exactly)
   bool                      m_coreHasLive;
   long                      m_coreOpen;
   long                      m_coreClose;
   long                      m_coreHigh;
   long                      m_coreLow;
   long                      m_coreStartedMsc;
   long                      m_coreLastTimeMsc;
   long                      m_coreVol;
   long                      m_coreSeq;
   long                      m_coreError;

   // Heiken Ashi extra sync core state
   bool                      m_coreHasPrevHA;
   long                      m_corePrevHaOpenTicks;
   long                      m_corePrevHaCloseTicks;
   long                      m_coreRawOpen;
   long                      m_coreRawHigh;
   long                      m_coreRawLow;
   long                      m_coreRawClose;
   long                      m_coreRawVol;

   // Monotonic M1-spaced timeline & live preview bridge
   bool                      m_packedTimeline;
   datetime                  m_lastCommittedSlot;
   datetime                  m_liveSlot;
   long                      m_committedSeq;
   long                      m_announcedSeq;
   bool                      m_hasPreviewRate;
   datetime                  m_lastPreviewSlot;
   double                    m_lastPreviewOpen;
   double                    m_lastPreviewHigh;
   double                    m_lastPreviewLow;
   double                    m_lastPreviewClose;
   long                      m_lastPreviewVol;
   double                    m_lastCustomBid;
   double                    m_lastCustomAsk;
   ulong                     m_lastPreviewPublishMs;
   ulong                     m_lastPreviewRedrawMs;
   ulong                     m_previewIntervalMs;

   // Live quote dedup state (matching CRenkoV3Engine)
   long                      m_lastPumpedQuoteMsc;
   double                    m_lastPumpedBid;
   double                    m_lastPumpedAsk;
   double                    m_lastSpread;
   bool                      m_historyBuilt;

   string EngineTag() const
   {
      return (m_engine == MBP_REF_CUSTOM_TIME ? "[CustomTime]" : "[HeikenAshi]");
   }

   void ReportWait(const string reason, const int errCode = 0)
   {
      ulong now = GetTickCount64();
      if(m_lastDiagnosticMs != 0 && now >= m_lastDiagnosticMs && (now - m_lastDiagnosticMs) < 15000)
         return;
      m_lastDiagnosticMs = now;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(EngineTag(), " ", m_sourceSymbol, " -> ", m_customSymbol,
               " waiting: ", reason, " (error ", errCode, ")");
   }

   void ReleaseDll()
   {
      if(m_dll > 0)
      {
         if(m_engine == MBP_REF_CUSTOM_TIME)
            MBP_CustomTimeDestroy(m_dll);
         else
            MBP_HeikenAshiDestroy(m_dll);
         m_dll = 0;
      }
   }

   void ClearReadyKeys()
   {
      if(m_customSymbol != "")
         GlobalVariableDel(MBP_SyntheticReadyKey(m_customSymbol));
      m_lastHeartbeatMs = 0;
   }

   void RefreshSymbolMetrics()
   {
      if(m_sourceSymbol == "")
         return;
      SymbolSelect(m_sourceSymbol, true);
      int digits = (int)SymbolInfoInteger(m_sourceSymbol, SYMBOL_DIGITS);
      double pt = MBP_GetSymbolPointSize(m_sourceSymbol);
      double ts = SymbolInfoDouble(m_sourceSymbol, SYMBOL_TRADE_TICK_SIZE);
      if(ts <= 0.0) ts = pt;
      if(digits >= 0) m_digits = digits;
      if(pt > 0.0) m_point = pt;
      if(ts > 0.0) m_tickSize = ts;
   }

   long PriceToTicks(const double price) const
   {
      if(m_tickSize <= 0.0)
         return 0;
      return (long)MathRound(price / m_tickSize);
   }

   double TicksToPrice(const long ticks) const
   {
      if(m_tickSize <= 0.0)
         return 0.0;
      return NormalizeDouble((double)ticks * m_tickSize, m_digits);
   }

   double QuotePrice(const MqlTick &tick) const
   {
      if(tick.bid > 0.0) return tick.bid;
      if(tick.last > 0.0) return tick.last;
      return tick.ask;
   }

   double QuoteSpread(const MqlTick &tick) const
   {
      if(tick.ask > tick.bid && tick.bid > 0.0)
         return tick.ask - tick.bid;
      return m_lastSpread;
   }

   long QuoteVolume(const MqlTick &tick) const
   {
      if(tick.volume > 0)
         return (long)tick.volume;
      return 1;
   }

   void ResetCoreState()
   {
      m_coreHasLive = false;
      m_coreOpen = 0;
      m_coreClose = 0;
      m_coreHigh = 0;
      m_coreLow = 0;
      m_coreStartedMsc = 0;
      m_coreLastTimeMsc = 0;
      m_coreVol = 0;
      m_coreSeq = 0;
      m_coreError = 0;
      m_coreHasPrevHA = false;
      m_corePrevHaOpenTicks = 0;
      m_corePrevHaCloseTicks = 0;
      m_coreRawOpen = 0;
      m_coreRawHigh = 0;
      m_coreRawLow = 0;
      m_coreRawClose = 0;
      m_coreRawVol = 0;
   }

   void ResetBuildState()
   {
      ReleaseDll();
      m_phase = MBP_REF_PHASE_IDLE;
      m_started = false;
      m_ready = false;
      m_historyBuilt = false;
      m_useDll = false;
      m_backendName = "MQL";
      m_anchorStartMsc = 0;
      m_periodMsc = (long)MathMax(1, m_secondsPerBar) * 1000;
      m_startTime = 0;
      m_lastClosedMin = 0;
      m_warmupStartMs = 0;
      m_lastDiagnosticMs = 0;
      m_lastHeartbeatMs = 0;
      m_minCursor = 0;
      m_minEnd = 0;
      m_minEmptyRetries = 0;
      m_minIndex = 0;
      m_minCount = 0;
      m_tickCursor = 0;
      m_tickEnd = 0;
      m_tickThroughMsc = 0;
      m_tickIndex = 0;
      m_tickCount = 0;
      m_tickConsecErrors = 0;
      m_totalSubmittedTicks = 0;
      m_tickEmptyCycles = 0;
      m_tickEmptyRetryAfterMs = 0;
      m_m1FallbackLogged = false;
      m_usedM1Fallback = false;
      m_dllSubmitCount = 0;
      m_dllSubmitIsBars = false;
      m_dllPendingNextCursor = 0;
      m_lastDrainFull = false;
      m_drainedSeq = 0;
      m_packedTimeline = false;
      m_lastCommittedSlot = 0;
      m_liveSlot = 0;
      m_committedSeq = 0;
      m_announcedSeq = 0;
      m_hasPreviewRate = false;
      m_lastPreviewSlot = 0;
      m_lastPreviewOpen = 0.0;
      m_lastPreviewHigh = 0.0;
      m_lastPreviewLow = 0.0;
      m_lastPreviewClose = 0.0;
      m_lastPreviewVol = 0;
      m_lastCustomBid = 0.0;
      m_lastCustomAsk = 0.0;
      m_lastPreviewPublishMs = 0;
      m_lastPreviewRedrawMs = 0;
      m_lastPumpedQuoteMsc = 0;
      m_lastPumpedBid = 0.0;
      m_lastPumpedAsk = 0.0;
      m_lastSpread = 0.0;
      ResetCoreState();
      ArrayFree(m_minRates);
      ArrayFree(m_ticks);
      ArrayFree(m_histBars);
      ArrayFree(m_dllSubmitBuf);
   }

   void AppendHistBar(const SMBPRefBar &bar)
   {
      int sz = ArraySize(m_histBars);
      if(sz >= MBP_REF_TRIM_THRESHOLD)
      {
         int keep = MBP_REF_MAX_HISTORY_BARS - 1;
         int drop = sz - keep;
         for(int i = 0; i < keep; ++i)
            m_histBars[i] = m_histBars[i + drop];
         ArrayResize(m_histBars, keep, 1024);
         sz = keep;
      }
      if(ArrayResize(m_histBars, sz + 1, 1024) == sz + 1)
         m_histBars[sz] = bar;
      if(bar.sequence > m_drainedSeq)
         m_drainedSeq = bar.sequence;
   }

   void ComputeHAFromRaw(const long rawO, const long rawH, const long rawL, const long rawC,
                         long &haO, long &haH, long &haL, long &haC) const
   {
      double dO = (double)rawO;
      double dH = (double)rawH;
      double dL = (double)rawL;
      double dC = (double)rawC;
      double dHaC = (dO + dH + dL + dC) / 4.0;
      double dHaO = m_coreHasPrevHA
                    ? ((double)m_corePrevHaOpenTicks + (double)m_corePrevHaCloseTicks) / 2.0
                    : (dO + dC) / 2.0;
      double dHaH = MathMax(dH, MathMax(dHaO, dHaC));
      double dHaL = MathMin(dL, MathMin(dHaO, dHaC));
      haO = (long)MathRound(dHaO);
      haC = (long)MathRound(dHaC);
      haH = (long)MathRound(dHaH);
      haL = (long)MathRound(dHaL);
   }

   bool CorePushTick(const long priceTicks, const long timeMsc, const long vol, SMBPRefBar &completedOut)
   {
      if(priceTicks <= 0 || timeMsc <= 0)
      {
         m_coreError = 1;
         return false;
      }
      long effVol = (vol > 0 ? vol : 1);
      long bucketStart = MBP_RefBucketStart(timeMsc, m_anchorStartMsc, m_periodMsc);

      if(m_engine == MBP_REF_CUSTOM_TIME)
      {
         if(!m_coreHasLive)
         {
            m_coreHasLive = true;
            m_coreOpen = priceTicks;
            m_coreClose = priceTicks;
            m_coreHigh = priceTicks;
            m_coreLow = priceTicks;
            m_coreStartedMsc = bucketStart;
            m_coreLastTimeMsc = timeMsc;
            m_coreVol = effVol;
            return false;
         }
         if(timeMsc >= m_coreStartedMsc + m_periodMsc)
         {
            m_coreSeq++;
            completedOut.sequence = m_coreSeq;
            completedOut.openTicks = m_coreOpen;
            completedOut.closeTicks = m_coreClose;
            completedOut.highTicks = m_coreHigh;
            completedOut.lowTicks = m_coreLow;
            completedOut.startedMsc = m_coreStartedMsc;
            completedOut.completedMsc = m_coreLastTimeMsc;
            completedOut.volume = m_coreVol;

            m_coreOpen = priceTicks;
            m_coreClose = priceTicks;
            m_coreHigh = priceTicks;
            m_coreLow = priceTicks;
            m_coreStartedMsc = bucketStart;
            m_coreLastTimeMsc = timeMsc;
            m_coreVol = effVol;
            return true;
         }
         if(priceTicks > m_coreHigh) m_coreHigh = priceTicks;
         if(priceTicks < m_coreLow) m_coreLow = priceTicks;
         m_coreClose = priceTicks;
         m_coreVol += effVol;
         if(timeMsc > m_coreLastTimeMsc) m_coreLastTimeMsc = timeMsc;
         return false;
      }

      // Heiken Ashi tick processing
      if(!m_coreHasLive)
      {
         m_coreHasLive = true;
         m_coreRawOpen = priceTicks;
         m_coreRawHigh = priceTicks;
         m_coreRawLow = priceTicks;
         m_coreRawClose = priceTicks;
         m_coreRawVol = effVol;
         m_coreStartedMsc = bucketStart;
         m_coreLastTimeMsc = timeMsc;
         ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                          m_coreOpen, m_coreHigh, m_coreLow, m_coreClose);
         m_coreVol = m_coreRawVol;
         return false;
      }
      if(timeMsc >= m_coreStartedMsc + m_periodMsc)
      {
         long haO, haH, haL, haC;
         ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                          haO, haH, haL, haC);
         m_coreSeq++;
         completedOut.sequence = m_coreSeq;
         completedOut.openTicks = haO;
         completedOut.closeTicks = haC;
         completedOut.highTicks = haH;
         completedOut.lowTicks = haL;
         completedOut.startedMsc = m_coreStartedMsc;
         completedOut.completedMsc = m_coreLastTimeMsc;
         completedOut.volume = m_coreRawVol;

         m_corePrevHaOpenTicks = haO;
         m_corePrevHaCloseTicks = haC;
         m_coreHasPrevHA = true;

         m_coreRawOpen = priceTicks;
         m_coreRawHigh = priceTicks;
         m_coreRawLow = priceTicks;
         m_coreRawClose = priceTicks;
         m_coreRawVol = effVol;
         m_coreStartedMsc = bucketStart;
         m_coreLastTimeMsc = timeMsc;
         ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                          m_coreOpen, m_coreHigh, m_coreLow, m_coreClose);
         m_coreVol = m_coreRawVol;
         return true;
      }
      if(priceTicks > m_coreRawHigh) m_coreRawHigh = priceTicks;
      if(priceTicks < m_coreRawLow) m_coreRawLow = priceTicks;
      m_coreRawClose = priceTicks;
      m_coreRawVol += effVol;
      if(timeMsc > m_coreLastTimeMsc) m_coreLastTimeMsc = timeMsc;
      ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                       m_coreOpen, m_coreHigh, m_coreLow, m_coreClose);
      m_coreVol = m_coreRawVol;
      return false;
   }

   bool CorePushBar(const long openTicks, const long highTicks, const long lowTicks,
                    const long closeTicks, const long timeMsc, const long vol,
                    SMBPRefBar &completedOut)
   {
      if(openTicks <= 0 || highTicks <= 0 || lowTicks <= 0 || closeTicks <= 0 || timeMsc <= 0)
      {
         m_coreError = 1;
         return false;
      }
      long normH = MathMax(highTicks, MathMax(openTicks, closeTicks));
      long normL = MathMin(lowTicks, MathMin(openTicks, closeTicks));
      long effVol = (vol > 0 ? vol : 1);
      long bucketStart = MBP_RefBucketStart(timeMsc, m_anchorStartMsc, m_periodMsc);

      if(m_engine == MBP_REF_CUSTOM_TIME)
      {
         if(!m_coreHasLive)
         {
            m_coreHasLive = true;
            m_coreOpen = openTicks;
            m_coreHigh = normH;
            m_coreLow = normL;
            m_coreClose = closeTicks;
            m_coreStartedMsc = bucketStart;
            m_coreLastTimeMsc = timeMsc;
            m_coreVol = effVol;
            return false;
         }
         if(timeMsc >= m_coreStartedMsc + m_periodMsc)
         {
            m_coreSeq++;
            completedOut.sequence = m_coreSeq;
            completedOut.openTicks = m_coreOpen;
            completedOut.closeTicks = m_coreClose;
            completedOut.highTicks = m_coreHigh;
            completedOut.lowTicks = m_coreLow;
            completedOut.startedMsc = m_coreStartedMsc;
            completedOut.completedMsc = m_coreLastTimeMsc;
            completedOut.volume = m_coreVol;

            m_coreOpen = openTicks;
            m_coreHigh = normH;
            m_coreLow = normL;
            m_coreClose = closeTicks;
            m_coreStartedMsc = bucketStart;
            m_coreLastTimeMsc = timeMsc;
            m_coreVol = effVol;
            return true;
         }
         if(normH > m_coreHigh) m_coreHigh = normH;
         if(normL < m_coreLow) m_coreLow = normL;
         m_coreClose = closeTicks;
         m_coreVol += effVol;
         if(timeMsc > m_coreLastTimeMsc) m_coreLastTimeMsc = timeMsc;
         return false;
      }

      // Heiken Ashi raw bar processing
      if(!m_coreHasLive)
      {
         m_coreHasLive = true;
         m_coreRawOpen = openTicks;
         m_coreRawHigh = normH;
         m_coreRawLow = normL;
         m_coreRawClose = closeTicks;
         m_coreRawVol = effVol;
         m_coreStartedMsc = bucketStart;
         m_coreLastTimeMsc = timeMsc;
         ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                          m_coreOpen, m_coreHigh, m_coreLow, m_coreClose);
         m_coreVol = m_coreRawVol;
         return false;
      }
      if(timeMsc >= m_coreStartedMsc + m_periodMsc)
      {
         long haO, haH, haL, haC;
         ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                          haO, haH, haL, haC);
         m_coreSeq++;
         completedOut.sequence = m_coreSeq;
         completedOut.openTicks = haO;
         completedOut.closeTicks = haC;
         completedOut.highTicks = haH;
         completedOut.lowTicks = haL;
         completedOut.startedMsc = m_coreStartedMsc;
         completedOut.completedMsc = m_coreLastTimeMsc;
         completedOut.volume = m_coreRawVol;

         m_corePrevHaOpenTicks = haO;
         m_corePrevHaCloseTicks = haC;
         m_coreHasPrevHA = true;

         m_coreRawOpen = openTicks;
         m_coreRawHigh = normH;
         m_coreRawLow = normL;
         m_coreRawClose = closeTicks;
         m_coreRawVol = effVol;
         m_coreStartedMsc = bucketStart;
         m_coreLastTimeMsc = timeMsc;
         ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                          m_coreOpen, m_coreHigh, m_coreLow, m_coreClose);
         m_coreVol = m_coreRawVol;
         return true;
      }
      if(normH > m_coreRawHigh) m_coreRawHigh = normH;
      if(normL < m_coreRawLow) m_coreRawLow = normL;
      m_coreRawClose = closeTicks;
      m_coreRawVol += effVol;
      if(timeMsc > m_coreLastTimeMsc) m_coreLastTimeMsc = timeMsc;
      ComputeHAFromRaw(m_coreRawOpen, m_coreRawHigh, m_coreRawLow, m_coreRawClose,
                       m_coreOpen, m_coreHigh, m_coreLow, m_coreClose);
      m_coreVol = m_coreRawVol;
      return false;
   }

   bool FallbackDllToMql(const string reason)
   {
      if(m_dll > 0 && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(EngineTag(), " Falling back from accel.dll to native MQL5 for ",
               m_customSymbol, ": ", reason);
      ReleaseDll();
      m_useDll = false;
      m_backendName = "MQL";
      return false;
   }

   bool DrainDll()
   {
      if(m_dll <= 0)
         return true;
      int poll = (m_engine == MBP_REF_CUSTOM_TIME)
                 ? MBP_CustomTimePoll(m_dll)
                 : MBP_HeikenAshiPoll(m_dll);
      if(poll < 0)
      {
         ReportWait("DLL poll error", poll);
         return false;
      }
      if(poll == 0)
         return true;
      int count = (m_engine == MBP_REF_CUSTOM_TIME)
                  ? MBP_CustomTimeDrain(m_dll, m_dllDrainBuf, MBP_REF_DRAIN_CAP)
                  : MBP_HeikenAshiDrain(m_dll, m_dllDrainBuf, MBP_REF_DRAIN_CAP);
      if(count < 0 || count > MBP_REF_DRAIN_CAP)
      {
         ReportWait("DLL drain error", count);
         return false;
      }
      for(int i = 0; i < count; ++i)
      {
         int k = i * 8;
         SMBPRefBar bar;
         bar.sequence = m_dllDrainBuf[k];
         bar.openTicks = m_dllDrainBuf[k + 1];
         bar.closeTicks = m_dllDrainBuf[k + 2];
         bar.highTicks = m_dllDrainBuf[k + 3];
         bar.lowTicks = m_dllDrainBuf[k + 4];
         bar.startedMsc = m_dllDrainBuf[k + 5];
         bar.completedMsc = m_dllDrainBuf[k + 6];
         bar.volume = m_dllDrainBuf[k + 7];
         AppendHistBar(bar);
      }
      m_lastDrainFull = (count == MBP_REF_DRAIN_CAP);
      return true;
   }

   bool FlushPendingDllSubmit()
   {
      if(m_dll <= 0 || m_dllSubmitCount <= 0)
         return true;
      int res = 0;
      if(m_engine == MBP_REF_CUSTOM_TIME)
         res = MBP_CustomTimeSubmit(m_dll, m_dllSubmitBuf, m_dllSubmitCount);
      else if(m_dllSubmitIsBars)
         res = MBP_HeikenAshiSubmitBars(m_dll, m_dllSubmitBuf, m_dllSubmitCount);
      else
         res = MBP_HeikenAshiSubmit(m_dll, m_dllSubmitBuf, m_dllSubmitCount);
      if(res == 1)
      {
         m_dllSubmitCount = 0;
         return true;
      }
      if(res < 0)
      {
         ReportWait("DLL submit failed", res);
         return false;
      }
      // Queue full: retry after draining
      DrainDll();
      return false;
   }

   bool IsDllSynchronized()
   {
      if(m_dllSubmitCount > 0 || m_lastDrainFull)
         return false;
      if(m_dll <= 0)
         return true;
      int poll = (m_engine == MBP_REF_CUSTOM_TIME)
                 ? MBP_CustomTimePoll(m_dll)
                 : MBP_HeikenAshiPoll(m_dll);
      if(poll != 1)
         return false;
      if(m_engine == MBP_REF_CUSTOM_TIME)
      {
         long st[10];
         if(MBP_CustomTimeSnapshot(m_dll, st) != 1)
            return false;
         if(st[9] != 0)
         {
            ReportWait("CustomTime DLL engine error flag", (int)st[9]);
            return false;
         }
         return (st[8] == m_drainedSeq);
      }
      long st18[18];
      if(MBP_HeikenAshiSnapshot(m_dll, st18) != 1)
         return false;
      if(st18[9] != 0)
      {
         ReportWait("HeikenAshi DLL engine error flag", (int)st18[9]);
         return false;
      }
      return (st18[8] == m_drainedSeq);
   }

   bool SwitchToSyncLiveCore()
   {
      if(m_dll <= 0)
         return true;
      if(!IsDllSynchronized())
         return false;
      if(m_engine == MBP_REF_CUSTOM_TIME)
      {
         long st[10];
         if(MBP_CustomTimeSnapshot(m_dll, st) != 1 || st[9] != 0 || st[8] != m_drainedSeq)
            return false;
         m_coreHasLive = (st[0] != 0);
         m_coreOpen = st[1];
         m_coreClose = st[2];
         m_coreHigh = st[3];
         m_coreLow = st[4];
         m_coreStartedMsc = st[5];
         m_coreLastTimeMsc = st[6];
         m_coreVol = st[7];
         m_coreSeq = st[8];
         m_coreError = st[9];
         MBP_CustomTimeDestroy(m_dll);
         m_dll = 0;
         return true;
      }
      long st18[18];
      if(MBP_HeikenAshiSnapshot(m_dll, st18) != 1 || st18[9] != 0 || st18[8] != m_drainedSeq)
         return false;
      m_coreHasLive = (st18[0] != 0);
      m_coreOpen = st18[1];
      m_coreClose = st18[2];
      m_coreHigh = st18[3];
      m_coreLow = st18[4];
      m_coreStartedMsc = st18[5];
      m_coreLastTimeMsc = st18[6];
      m_coreVol = st18[7];
      m_coreSeq = st18[8];
      m_coreError = st18[9];
      m_coreHasPrevHA = (st18[10] != 0);
      m_corePrevHaOpenTicks = st18[11];
      m_corePrevHaCloseTicks = st18[12];
      m_coreRawOpen = st18[13];
      m_coreRawHigh = st18[14];
      m_coreRawLow = st18[15];
      m_coreRawClose = st18[16];
      m_coreRawVol = st18[17];
      MBP_HeikenAshiDestroy(m_dll);
      m_dll = 0;
      return true;
   }

   void FillRateFromRefBar(const SMBPRefBar &bar, const datetime slot, MqlRates &rate) const
   {
      ZeroMemory(rate);
      rate.time = slot;
      rate.open = TicksToPrice(bar.openTicks);
      rate.close = TicksToPrice(bar.closeTicks);
      rate.high = TicksToPrice(MathMax(bar.highTicks, MathMax(bar.openTicks, bar.closeTicks)));
      rate.low = TicksToPrice(MathMin(bar.lowTicks, MathMin(bar.openTicks, bar.closeTicks)));
      rate.tick_volume = (bar.volume > 0 ? bar.volume : 1);
      rate.spread = 0;
      rate.real_volume = 0;
   }

   void FillLiveRate(MqlRates &rate) const
   {
      ZeroMemory(rate);
      rate.time = m_liveSlot;
      rate.open = TicksToPrice(m_coreOpen);
      rate.close = TicksToPrice(m_coreClose);
      rate.high = TicksToPrice(MathMax(m_coreHigh, MathMax(m_coreOpen, m_coreClose)));
      rate.low = TicksToPrice(MathMin(m_coreLow, MathMin(m_coreOpen, m_coreClose)));
      rate.tick_volume = (m_coreVol > 0 ? m_coreVol : 1);
      rate.spread = 0;
      rate.real_volume = 0;
   }

   bool PublishLivePreviewBar(const double sourceSpread, const bool barCompleted)
   {
      if(!m_coreHasLive || m_liveSlot <= 0 || m_customSymbol == "")
         return false;
      MqlRates rate[1];
      FillLiveRate(rate[0]);
      if(rate[0].open <= 0.0 || rate[0].close <= 0.0)
         return false;

      double effSpread = MathMax(0.0, sourceSpread);
      double liveBid = rate[0].close;
      double liveAsk = NormalizeDouble(liveBid + effSpread, m_digits);

      bool rateChanged = (!m_hasPreviewRate ||
                          rate[0].time != m_lastPreviewSlot ||
                          rate[0].open != m_lastPreviewOpen ||
                          rate[0].high != m_lastPreviewHigh ||
                          rate[0].low != m_lastPreviewLow ||
                          rate[0].close != m_lastPreviewClose);
      bool volChanged = (!m_hasPreviewRate || rate[0].tick_volume != m_lastPreviewVol);
      bool tickChanged = (!m_hasPreviewRate ||
                          rate[0].time != m_lastPreviewSlot ||
                          liveBid != m_lastCustomBid ||
                          liveAsk != m_lastCustomAsk);
      if(!barCompleted && !rateChanged && !volChanged && !tickChanged)
         return true;

      // Exact Renko V3 ordering: CustomRatesUpdate FIRST, CustomTicksAdd SECOND
      // at the SAME m_liveSlot timestamp so MT5 never synthesizes phantom M1 bars.
      if(barCompleted || rateChanged || volChanged)
      {
         ResetLastError();
         int updated = CustomRatesUpdate(m_customSymbol, rate, 1);
         if(updated != 1)
         {
            ReportWait("CustomRatesUpdate preview failed", GetLastError());
            return false;
         }
         m_lastPreviewOpen = rate[0].open;
         m_lastPreviewHigh = rate[0].high;
         m_lastPreviewLow = rate[0].low;
         m_lastPreviewClose = rate[0].close;
         m_lastPreviewVol = rate[0].tick_volume;
      }

      if(barCompleted || tickChanged || rateChanged)
      {
         MqlTick customTick[1];
         ZeroMemory(customTick[0]);
         customTick[0].time = m_liveSlot;
         customTick[0].time_msc = (long)m_liveSlot * 1000;
         customTick[0].bid = liveBid;
         customTick[0].ask = liveAsk;
         customTick[0].last = liveBid;
         customTick[0].volume = 1;
         customTick[0].volume_real = 1.0;
         customTick[0].flags = TICK_FLAG_BID | TICK_FLAG_ASK;
         ResetLastError();
         int added = CustomTicksAdd(m_customSymbol, customTick, 1);
         if(added != 1)
         {
            ReportWait("CustomTicksAdd preview failed", GetLastError());
            return false;
         }
         m_lastCustomBid = liveBid;
         m_lastCustomAsk = liveAsk;
      }

      m_lastPreviewSlot = m_liveSlot;
      m_hasPreviewRate = true;
      ulong nowMs = GetTickCount64();
      m_lastPreviewPublishMs = nowMs;
      if(m_chartId > 0 && (barCompleted || rateChanged || tickChanged) && !MBP_IsTerminalUiPriorityActive())
      {
         int p = MBP_Gov_PressureState();
         ulong redrawMinMs = (p >= MBP_GOV_PRESSURE_RED) ? 1000 : ((p == MBP_GOV_PRESSURE_ORANGE) ? 500 : 250);
         if(barCompleted || m_lastPreviewRedrawMs == 0 || nowMs < m_lastPreviewRedrawMs ||
            (nowMs - m_lastPreviewRedrawMs) >= redrawMinMs)
         {
            m_lastPreviewRedrawMs = nowMs;
            ChartRedraw(m_chartId);
         }
      }
      return true;
   }

   void PublishReadinessGlobals(const bool forceHeartbeat)
   {
      if(!m_ready || m_customSymbol == "")
         return;
      if(m_committedSeq != m_announcedSeq)
      {
         if(GlobalVariableSet(MBP_SyntheticCompletedTimeKey(m_customSymbol), (double)m_lastCommittedSlot) != 0 &&
            GlobalVariableSet(MBP_SyntheticSequenceKey(m_customSymbol), (double)m_committedSeq) != 0)
            m_announcedSeq = m_committedSeq;
      }
      ulong nowMs = GetTickCount64();
      if(forceHeartbeat || m_lastHeartbeatMs == 0 || nowMs < m_lastHeartbeatMs || (nowMs - m_lastHeartbeatMs) >= 3000)
      {
         if(GlobalVariableSet(MBP_SyntheticReadyKey(m_customSymbol), (double)nowMs) != 0)
            m_lastHeartbeatMs = nowMs;
      }
   }

   bool FinalizeWarmup()
   {
      if(m_dll > 0 && (!FlushPendingDllSubmit() || !DrainDll()))
         return false;
      if(m_dll > 0)
      {
         if(!IsDllSynchronized())
            return false;
         if(!SwitchToSyncLiveCore())
            return false;
      }

      int histCount = ArraySize(m_histBars);
      if(histCount <= 0 && !m_coreHasLive)
      {
         ReportWait("warmup completed with 0 bars available", GetLastError());
         return false;
      }

      datetime now = TimeCurrent();
      datetime nowMin = now - (now % 60);

      // Detect whether timestamps collide or sub-minute CustomTime requires packed M1 spacing
      bool collide = (m_engine == MBP_REF_CUSTOM_TIME && m_secondsPerBar < 60);
      if(!collide && histCount > 1)
      {
         long prevMin = -1;
         for(int i = 0; i < histCount; ++i)
         {
            long curMin = (m_histBars[i].startedMsc / 1000) / 60;
            if(curMin <= prevMin)
            {
               collide = true;
               break;
            }
            prevMin = curMin;
         }
         if(!collide && m_coreHasLive)
         {
            long liveMin = (m_coreStartedMsc / 1000) / 60;
            if(liveMin <= prevMin)
               collide = true;
         }
      }
      m_packedTimeline = collide;

      MqlRates output[];
      if(histCount > 0)
      {
         ArrayResize(output, histCount);
         if(m_packedTimeline)
         {
            datetime baseSlot = nowMin - (datetime)histCount * 60;
            for(int k = 0; k < histCount; ++k)
               FillRateFromRefBar(m_histBars[k], baseSlot + (datetime)k * 60, output[k]);
            m_lastCommittedSlot = baseSlot + (datetime)(histCount - 1) * 60;
            m_liveSlot = m_lastCommittedSlot + 60;
         }
         else
         {
            datetime prevSlot = 0;
            for(int k = 0; k < histCount; ++k)
            {
               datetime rawSec = (datetime)(m_histBars[k].startedMsc / 1000);
               datetime slot = rawSec - (rawSec % 60);
               if(k > 0 && slot <= prevSlot)
                  slot = prevSlot + 60;
               FillRateFromRefBar(m_histBars[k], slot, output[k]);
               prevSlot = slot;
            }
            m_lastCommittedSlot = prevSlot;
            datetime liveBucketMin = m_coreHasLive
                                     ? (datetime)((m_coreStartedMsc / 1000) - ((m_coreStartedMsc / 1000) % 60))
                                     : nowMin;
            m_liveSlot = (liveBucketMin > m_lastCommittedSlot) ? liveBucketMin : (m_lastCommittedSlot + 60);
         }
      }
      else
      {
         m_lastCommittedSlot = nowMin - 60;
         m_liveSlot = nowMin;
      }

      // Wipe Coordinator's temporary seed cleanly before publishing history
      ResetLastError();
      CustomRatesDelete(m_customSymbol, 0, LONG_MAX);
      CustomTicksDelete(m_customSymbol, 0, LONG_MAX);

      if(histCount > 0)
      {
         ResetLastError();
         int updated = CustomRatesUpdate(m_customSymbol, output, histCount);
         if(updated != histCount)
         {
            ReportWait("initial history CustomRatesUpdate failed", GetLastError());
            return false;
         }
      }

      // Seed live quote cache from current broker quote so initial preview has real spread
      MqlTick quote;
      ZeroMemory(quote);
      if(SymbolInfoTick(m_sourceSymbol, quote) && quote.time_msc > 0)
      {
         double qPrice = QuotePrice(quote);
         m_lastPumpedQuoteMsc = quote.time_msc;
         m_lastPumpedBid = qPrice;
         m_lastPumpedAsk = (quote.ask > 0.0 ? quote.ask : qPrice);
         m_lastSpread = (quote.ask > quote.bid && quote.bid > 0.0) ? (quote.ask - quote.bid) : 0.0;
      }

      m_committedSeq = (m_coreSeq > 0 ? m_coreSeq : (long)histCount);
      m_announcedSeq = 0;
      m_hasPreviewRate = false;

      if(m_coreHasLive)
         PublishLivePreviewBar(m_lastSpread, true);

      int totalPublished = histCount + (m_coreHasLive ? 1 : 0);
      m_ready = true;
      m_historyBuilt = true;
      m_phase = MBP_REF_PHASE_READY;
      ArrayFree(m_histBars);
      ArrayFree(m_minRates);
      ArrayFree(m_ticks);
      ArrayFree(m_dllSubmitBuf);

      PublishReadinessGlobals(true);
      if(m_chartId > 0 && !MBP_IsTerminalUiPriorityActive())
         ChartRedraw(m_chartId);

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(EngineTag(), " Feed ready: ", m_sourceSymbol, " -> ", m_customSymbol,
               ", bars=", totalPublished, ", backend=", m_backendName,
               ", period=", m_secondsPerBar, "s, warmup_ms=", (GetTickCount64() - m_warmupStartMs),
               (m_usedM1Fallback ? ", source=M1_fallback" : ""));
      return true;
   }

   bool FallbackCustomTimeToM1()
   {
      m_usedM1Fallback = true;
      if(!m_m1FallbackLogged && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      {
         Print(EngineTag(), " Broker returned 0 ticks for ", m_sourceSymbol,
               "; falling back to M1 history warmup (live updates remain 100% tick-driven).");
         m_m1FallbackLogged = true;
      }
      // Switch cleanly to sync MQL5 core for the fallback load
      ReleaseDll();
      m_useDll = false;
      m_backendName = "MQL";
      ResetCoreState();
      ArrayFree(m_histBars);
      m_drainedSeq = 0;

      datetime now = TimeCurrent();
      datetime nowMin = now - (now % 60);
      MqlRates rates[];
      ArraySetAsSeries(rates, false);
      int copied = CopyRates(m_sourceSymbol, PERIOD_M1, m_startTime, nowMin, rates);
      if(copied <= 0)
         copied = CopyRates(m_sourceSymbol, PERIOD_M1, 0, 500, rates);
      if(copied <= 0)
      {
         ReportWait("M1 fallback history unavailable", GetLastError());
         return false;
      }

      if(m_secondsPerBar < 60)
      {
         // Append real M1 bars directly without inventing fake intra-minute sub-bars
         for(int i = 0; i < copied; ++i)
         {
            long o = PriceToTicks(rates[i].open);
            long h = PriceToTicks(rates[i].high);
            long l = PriceToTicks(rates[i].low);
            long c = PriceToTicks(rates[i].close);
            if(o <= 0 || c <= 0) continue;
            m_coreSeq++;
            SMBPRefBar bar;
            bar.sequence = m_coreSeq;
            bar.openTicks = o;
            bar.closeTicks = c;
            bar.highTicks = MathMax(h, MathMax(o, c));
            bar.lowTicks = MathMin(l, MathMin(o, c));
            bar.startedMsc = (long)rates[i].time * 1000;
            bar.completedMsc = bar.startedMsc + 59000;
            bar.volume = (rates[i].tick_volume > 0 ? rates[i].tick_volume : 1);
            AppendHistBar(bar);
         }
         m_coreHasLive = false;
      }
      else
      {
         for(int i = 0; i < copied; ++i)
         {
            long o = PriceToTicks(rates[i].open);
            long h = PriceToTicks(rates[i].high);
            long l = PriceToTicks(rates[i].low);
            long c = PriceToTicks(rates[i].close);
            if(o <= 0 || c <= 0) continue;
            SMBPRefBar done;
            if(CorePushBar(o, h, l, c, (long)rates[i].time * 1000, rates[i].tick_volume, done))
               AppendHistBar(done);
         }
      }
      m_phase = MBP_REF_PHASE_DRAIN;
      return true;
   }

   bool PumpMinutesPhase()
   {
      if(!FlushPendingDllSubmit())
         return false;
      if(m_minCursor > m_lastClosedMin)
         return true;
      ulong deadline = GetMicrosecondCount() + MBP_REF_PUMP_BUDGET_US;
      while(m_minCursor <= m_lastClosedMin)
      {
         if(!FlushPendingDllSubmit())
            return false;
         if(m_minIndex >= m_minCount)
         {
            m_minEnd = (datetime)MathMin(m_lastClosedMin, m_minCursor + (MBP_REF_M1_WINDOW_BARS - 1) * 60);
            ResetLastError();
            m_minCount = CopyRates(m_sourceSymbol, PERIOD_M1, m_minCursor, m_minEnd, m_minRates);
            int err = GetLastError();
            if(m_minCount <= 0)
            {
               bool synced = (SeriesInfoInteger(m_sourceSymbol, PERIOD_M1, SERIES_SYNCHRONIZED) != 0);
               if(m_minEnd < m_lastClosedMin && (synced || ++m_minEmptyRetries >= 10))
               {
                  m_minCursor = m_minEnd + 60;
                  m_minEmptyRetries = 0;
                  m_minCount = 0;
                  m_minIndex = 0;
                  if(GetMicrosecondCount() >= deadline)
                     return false;
                  continue;
               }
               MqlRates probe[];
               CopyRates(m_sourceSymbol, PERIOD_M1, 0, 100, probe);
               ReportWait("waiting for M1 history sync", err);
               return false;
            }
            m_minEmptyRetries = 0;
            m_minIndex = 0;
         }

         int batchCount = MathMin(MBP_REF_M1_WINDOW_BARS, m_minCount - m_minIndex);
         if(m_dll > 0)
         {
            if(ArrayResize(m_dllSubmitBuf, batchCount * 6) != batchCount * 6)
               return false;
            int out = 0;
            int validRows = 0;
            for(int i = 0; i < batchCount; ++i)
            {
               MqlRates bar = m_minRates[m_minIndex + i];
               long o = PriceToTicks(bar.open);
               long h = PriceToTicks(bar.high);
               long l = PriceToTicks(bar.low);
               long c = PriceToTicks(bar.close);
               if(o <= 0 || h <= 0 || l <= 0 || c <= 0 || bar.time <= 0)
                  continue;
               m_dllSubmitBuf[out++] = o;
               m_dllSubmitBuf[out++] = h;
               m_dllSubmitBuf[out++] = l;
               m_dllSubmitBuf[out++] = c;
               m_dllSubmitBuf[out++] = (long)bar.time * 1000;
               m_dllSubmitBuf[out++] = (bar.tick_volume > 0 ? bar.tick_volume : 1);
               validRows++;
            }
            m_minIndex += batchCount;
            if(validRows > 0)
            {
               m_dllSubmitCount = validRows;
               m_dllSubmitIsBars = true;
               if(!FlushPendingDllSubmit())
               {
                  if(m_minIndex >= m_minCount)
                     m_minCursor = m_minEnd + 60;
                  return false;
               }
            }
         }
         else
         {
            for(int i = 0; i < batchCount; ++i)
            {
               MqlRates bar = m_minRates[m_minIndex + i];
               long o = PriceToTicks(bar.open);
               long h = PriceToTicks(bar.high);
               long l = PriceToTicks(bar.low);
               long c = PriceToTicks(bar.close);
               if(o <= 0 || h <= 0 || l <= 0 || c <= 0 || bar.time <= 0)
                  continue;
               SMBPRefBar done;
               if(CorePushBar(o, h, l, c, (long)bar.time * 1000, bar.tick_volume, done))
                  AppendHistBar(done);
            }
            m_minIndex += batchCount;
         }

         if(m_minIndex >= m_minCount)
            m_minCursor = m_minEnd + 60;
         if(m_dll > 0)
            DrainDll();
         if(GetMicrosecondCount() >= deadline)
            return false;
      }
      return true;
   }

   bool PumpTicksPhase(const long throughMsc)
   {
      if(m_tickEmptyRetryAfterMs > 0 && GetTickCount64() < m_tickEmptyRetryAfterMs)
         return false;
      m_tickEmptyRetryAfterMs = 0;

      ulong deadline = GetMicrosecondCount() + MBP_REF_PUMP_BUDGET_US;
      long windowMsc = (long)MBP_REF_TICK_WINDOW_SEC * 1000;

      while(true)
      {
         if(!FlushPendingDllSubmit())
            return false;
         if(m_indexReadyForNextTickWindow())
         {
            if(m_tickCursor > throughMsc)
               break;
            m_tickEnd = (long)MathMin(throughMsc, m_tickCursor + windowMsc - 1);
            ResetLastError();
            m_tickCount = CopyTicksRange(m_sourceSymbol, m_ticks, COPY_TICKS_ALL,
                                         (ulong)m_tickCursor, (ulong)m_tickEnd);
            int err = GetLastError();
            if(m_tickCount > 0 && err == 0)
            {
               m_tickConsecErrors = 0;
               m_tickIndex = 0;
            }
            else if(m_tickCount == 0 && (err == 0 || err == 4401))
            {
               m_tickConsecErrors = 0;
               m_tickIndex = 0;
               if(m_tickEnd >= throughMsc)
               {
                  m_tickCursor = m_tickEnd + 1;
                  break;
               }
               m_tickCursor = m_tickEnd + 1;
               if(GetMicrosecondCount() >= deadline)
                  return false;
               continue;
            }
            else
            {
               m_tickConsecErrors++;
               m_tickCount = 0;
               m_tickIndex = 0;
               if(m_tickConsecErrors >= 40)
               {
                  m_tickConsecErrors = 0;
                  if(m_tickEnd >= throughMsc)
                  {
                     m_tickCursor = throughMsc + 1;
                     break;
                  }
                  m_tickCursor = m_tickEnd + 1;
               }
               else
               {
                  ReportWait("waiting for tick history sync", err);
                  return false;
               }
            }
         }

         int batchCount = MathMin(MBP_REF_TICK_BATCH_MAX, m_tickCount - m_tickIndex);
         if(batchCount > 0)
         {
            if(m_dll > 0)
            {
               if(ArrayResize(m_dllSubmitBuf, batchCount * 3) != batchCount * 3)
                  return false;
               int out = 0;
               int validRows = 0;
               for(int i = 0; i < batchCount; ++i)
               {
                  MqlTick t = m_ticks[m_tickIndex + i];
                  double p = QuotePrice(t);
                  long pTicks = PriceToTicks(p);
                  if(pTicks <= 0 || t.time_msc <= 0)
                     continue;
                  m_dllSubmitBuf[out++] = pTicks;
                  m_dllSubmitBuf[out++] = t.time_msc;
                  m_dllSubmitBuf[out++] = QuoteVolume(t);
                  validRows++;
               }
               m_tickIndex += batchCount;
               m_totalSubmittedTicks += validRows;
               if(validRows > 0)
               {
                  m_dllSubmitCount = validRows;
                  m_dllSubmitIsBars = false;
                  if(!FlushPendingDllSubmit())
                  {
                     if(m_tickIndex >= m_tickCount)
                        m_tickCursor = m_tickEnd + 1;
                     return false;
                  }
               }
            }
            else
            {
               for(int i = 0; i < batchCount; ++i)
               {
                  MqlTick t = m_ticks[m_tickIndex + i];
                  double p = QuotePrice(t);
                  long pTicks = PriceToTicks(p);
                  if(pTicks <= 0 || t.time_msc <= 0)
                     continue;
                  SMBPRefBar done;
                  if(CorePushTick(pTicks, t.time_msc, QuoteVolume(t), done))
                     AppendHistBar(done);
                  m_totalSubmittedTicks++;
               }
               m_tickIndex += batchCount;
            }
         }

         if(m_tickIndex >= m_tickCount)
         {
            m_tickCursor = m_tickEnd + 1;
            if(m_tickEnd >= throughMsc)
               break;
         }
         if(m_dll > 0)
            DrainDll();
         if(GetMicrosecondCount() >= deadline)
            return false;
      }

      // Handle broker returning 0 ticks for the entire CustomTime range
      if(m_engine == MBP_REF_CUSTOM_TIME && m_totalSubmittedTicks == 0)
      {
         m_tickEmptyCycles++;
         if(m_tickEmptyCycles < 3)
         {
            m_tickCursor = (long)m_startTime * 1000;
            m_tickEmptyRetryAfterMs = GetTickCount64() + 500;
            ReportWait("tick history empty, retrying (" + IntegerToString(m_tickEmptyCycles) + "/3)", GetLastError());
            return false;
         }
         return FallbackCustomTimeToM1();
      }
      return true;
   }

   bool m_indexReadyForNextTickWindow() const
   {
      return (m_tickIndex >= m_tickCount || ArraySize(m_ticks) == 0);
   }

public:
   CReferenceChartEngine() : m_sourceSymbol(""), m_chartId(0),
      m_engine(MBP_REF_HEIKEN_ASHI), m_haTimeframe(PERIOD_M1),
      m_historyDays(5), m_secondsPerBar(60), m_fixedStart(0),
      m_digits(0), m_point(0.0), m_tickSize(0.0),
      m_phase(MBP_REF_PHASE_IDLE), m_started(false), m_ready(false),
      m_useDll(false), m_backendName("MQL"), m_dll(0),
      m_anchorStartMsc(0), m_periodMsc(60000),
      m_startTime(0), m_lastClosedMin(0),
      m_warmupStartMs(0), m_lastDiagnosticMs(0), m_lastHeartbeatMs(0),
      m_minCursor(0), m_minEnd(0), m_minEmptyRetries(0), m_minIndex(0), m_minCount(0),
      m_tickCursor(0), m_tickEnd(0), m_tickThroughMsc(0), m_tickIndex(0), m_tickCount(0),
      m_tickConsecErrors(0), m_totalSubmittedTicks(0), m_tickEmptyCycles(0),
      m_tickEmptyRetryAfterMs(0), m_m1FallbackLogged(false), m_usedM1Fallback(false),
      m_dllSubmitCount(0), m_dllSubmitIsBars(false), m_dllPendingNextCursor(0),
      m_lastDrainFull(false), m_drainedSeq(0),
      m_coreHasLive(false), m_coreOpen(0), m_coreClose(0), m_coreHigh(0), m_coreLow(0),
      m_coreStartedMsc(0), m_coreLastTimeMsc(0), m_coreVol(0), m_coreSeq(0), m_coreError(0),
      m_coreHasPrevHA(false), m_corePrevHaOpenTicks(0), m_corePrevHaCloseTicks(0),
      m_coreRawOpen(0), m_coreRawHigh(0), m_coreRawLow(0), m_coreRawClose(0), m_coreRawVol(0),
      m_packedTimeline(false), m_lastCommittedSlot(0), m_liveSlot(0),
      m_committedSeq(0), m_announcedSeq(0), m_hasPreviewRate(false),
      m_lastPreviewSlot(0), m_lastPreviewOpen(0.0), m_lastPreviewHigh(0.0),
      m_lastPreviewLow(0.0), m_lastPreviewClose(0.0), m_lastPreviewVol(0),
      m_lastCustomBid(0.0), m_lastCustomAsk(0.0), m_lastPreviewPublishMs(0),
      m_lastPreviewRedrawMs(0), m_previewIntervalMs(200), m_lastPumpedQuoteMsc(0), m_lastPumpedBid(0.0),
      m_lastPumpedAsk(0.0), m_lastSpread(0.0), m_historyBuilt(false)
   {
      ArrayFree(m_minRates);
      ArrayFree(m_ticks);
      ArrayFree(m_histBars);
      ArrayFree(m_dllSubmitBuf);
      ArrayResize(m_dllDrainBuf, MBP_REF_DRAIN_CAP * 8);
   }

   ~CReferenceChartEngine() { Deinit(); }

   void Configure(const string source, const string custom,
                  const ENUM_MBP_REFERENCE_ENGINE engine,
                  const int historyDays, const int secondsPerBar = 60,
                  const datetime fixedStart = 0)
   {
      ResetPublisherState();
      ResetBuildState();
      m_sourceSymbol = source;
      m_customSymbol = custom;
      m_engine = engine;
      m_historyDays = MathMax(1, historyDays);
      m_secondsPerBar = MathMax(1, secondsPerBar);
      m_fixedStart = fixedStart;
      m_periodMsc = (long)m_secondsPerBar * 1000;
      m_chartId = 0;
      RefreshSymbolMetrics();
   }

   bool PrepareStartup(const int daysBack = 0)
   {
      if(daysBack > 0)
         m_historyDays = daysBack;
      ResetBuildState();
      ClearReadyKeys();
      RefreshSymbolMetrics();
      m_previewIntervalMs = (ulong)MathMax(25, MathMin(1000, InpRenkoV3LivePublishMs));
      m_warmupStartMs = GetTickCount64();
      m_started = true;

      if(m_sourceSymbol == "" || m_customSymbol == "")
         return false;

      // Trigger non-blocking server M1 history sync immediately
      MqlRates poke[];
      CopyRates(m_sourceSymbol, PERIOD_M1, 0, 500, poke);

      datetime now = TimeCurrent();
      datetime nowMin = now - (now % 60);
      long periodSec = (long)MathMax(1, m_secondsPerBar);

      if(m_fixedStart > 0 && m_fixedStart < now)
      {
         m_startTime = (datetime)((long)m_fixedStart - ((long)m_fixedStart % periodSec));
      }
      else if(m_engine == MBP_REF_CUSTOM_TIME && m_secondsPerBar < 60)
      {
         long maxSubMinSpan = (long)MathMax(86400, m_secondsPerBar * 4000);
         long spanSec = MathMin((long)m_historyDays * 86400, maxSubMinSpan);
         long rawStart = (long)now - spanSec;
         m_startTime = (datetime)(rawStart - (rawStart % periodSec));
      }
      else
      {
         long rawStart = (long)now - (long)m_historyDays * 86400;
         m_startTime = (datetime)(rawStart - (rawStart % periodSec));
      }
      if(m_startTime < 0)
         m_startTime = 0;

      m_anchorStartMsc = (long)m_startTime * 1000;
      m_periodMsc = periodSec * 1000;
      m_lastClosedMin = nowMin - 60;

      // Open accel.dll handle when backend != NATIVE, else pure MQL5 sync fallback
      bool wantDll = (InpPrimaryComputeBackend != COMPUTE_BACKEND_NATIVE);
      m_dll = 0;
      m_useDll = false;
      m_backendName = "MQL";
      if(wantDll)
      {
         if(m_engine == MBP_REF_CUSTOM_TIME)
            m_dll = MBP_CustomTimeCreate(m_anchorStartMsc, m_periodMsc);
         else
            m_dll = MBP_HeikenAshiCreate(m_anchorStartMsc, m_periodMsc);

         if(m_dll > 0)
         {
            m_useDll = true;
            m_backendName = "DLL";
         }
         else
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print(EngineTag(), " accel.dll handle creation returned 0 for ",
                     m_customSymbol, "; using seamless native MQL5 fallback.");
         }
      }

      if(m_engine == MBP_REF_HEIKEN_ASHI)
      {
         m_minCursor = m_startTime - (m_startTime % 60);
         m_tickCursor = (long)(m_lastClosedMin + 60) * 1000;
         m_phase = MBP_REF_PHASE_MINUTES;
      }
      else
      {
         m_tickCursor = (long)m_startTime * 1000;
         m_phase = MBP_REF_PHASE_TICKS;
      }
      return true;
   }

   bool BuildHistory(const int daysBack = 0)
   {
      if(!m_started)
         PrepareStartup(daysBack);
      Pump();
      return m_ready;
   }

   bool Ready() const { return m_ready; }
   bool Started() const { return m_started; }
   bool IsHistoryPending() const { return !m_ready; }

   void Pump()
   {
      if(!m_started)
         return;
      if(m_ready)
      {
         MqlTick liveQuote;
         if(SymbolInfoTick(m_sourceSymbol, liveQuote) && liveQuote.time_msc > 0)
            ProcessLiveTick(liveQuote);
         else
            PublishReadinessGlobals(false);
         return;
      }

      if(m_tickSize <= 0.0)
      {
         RefreshSymbolMetrics();
         if(m_tickSize <= 0.0)
         {
            ReportWait("source symbol tick size unavailable", GetLastError());
            return;
         }
      }

      if(m_dll > 0 && (!DrainDll() || !FlushPendingDllSubmit()))
         return;

      if(m_phase == MBP_REF_PHASE_MINUTES)
      {
         if(!PumpMinutesPhase())
            return;
         // Transition to live-minute tick catch-up for Heiken Ashi
         MqlTick quote;
         if(SymbolInfoTick(m_sourceSymbol, quote) && quote.time_msc > 0)
            m_tickThroughMsc = quote.time_msc;
         else
            m_tickThroughMsc = (long)TimeCurrent() * 1000;
         m_tickCursor = (long)(m_lastClosedMin + 60) * 1000;
         m_phase = MBP_REF_PHASE_TICKS;
      }

      if(m_phase == MBP_REF_PHASE_TICKS)
      {
         MqlTick quote;
         if(SymbolInfoTick(m_sourceSymbol, quote) && quote.time_msc > 0)
            m_tickThroughMsc = quote.time_msc;
         else if(m_tickThroughMsc <= 0)
            m_tickThroughMsc = (long)TimeCurrent() * 1000;

         if(!PumpTicksPhase(m_tickThroughMsc))
            return;
         if(m_phase == MBP_REF_PHASE_TICKS)
            m_phase = MBP_REF_PHASE_DRAIN;
      }

      if(m_phase == MBP_REF_PHASE_DRAIN)
         FinalizeWarmup();
   }

   bool ProcessLiveTick(const MqlTick &quote)
   {
      if(!m_ready)
      {
         Pump();
         return m_ready;
      }
      if(quote.time_msc <= 0)
         return true;
      double price = QuotePrice(quote);
      if(price <= 0.0)
         return true;

      MqlTick effQuote = quote;
      if(m_lastPumpedQuoteMsc > 0 && effQuote.time_msc < m_lastPumpedQuoteMsc)
      {
         if((m_lastPumpedQuoteMsc - effQuote.time_msc) <= 5000 && price != m_lastPumpedBid)
            effQuote.time_msc = m_lastPumpedQuoteMsc;
         else if((m_lastPumpedQuoteMsc - effQuote.time_msc) > 5000)
            return true;
      }

      double ask = (effQuote.ask > 0.0 ? effQuote.ask : price);
      double spread = (ask > price ? (ask - price) : m_lastSpread);
      bool identical = (effQuote.time_msc == m_lastPumpedQuoteMsc &&
                        price == m_lastPumpedBid &&
                        ask == m_lastPumpedAsk);
      if(identical)
      {
         PublishReadinessGlobals(false);
         return true;
      }

      bool askOnly = (m_lastPumpedBid > 0.0 &&
                      price == m_lastPumpedBid &&
                      effQuote.time_msc >= m_lastPumpedQuoteMsc &&
                      (effQuote.time_msc - m_lastPumpedQuoteMsc) < 60000);

      bool barCompleted = false;
      SMBPRefBar completedBar;

      if(!askOnly)
      {
         long pTicks = PriceToTicks(price);
         if(pTicks > 0)
         {
            barCompleted = CorePushTick(pTicks, effQuote.time_msc, QuoteVolume(effQuote), completedBar);
            if(barCompleted)
            {
               MqlRates doneRate[1];
               FillRateFromRefBar(completedBar, m_liveSlot, doneRate[0]);
               ResetLastError();
               if(CustomRatesUpdate(m_customSymbol, doneRate, 1) == 1)
               {
                  m_lastCommittedSlot = m_liveSlot;
                  m_committedSeq = completedBar.sequence;
                  if(m_packedTimeline)
                     m_liveSlot = m_lastCommittedSlot + 60;
                  else
                  {
                     datetime nextMin = (datetime)((m_coreStartedMsc / 1000) - ((m_coreStartedMsc / 1000) % 60));
                     m_liveSlot = (nextMin > m_lastCommittedSlot) ? nextMin : (m_lastCommittedSlot + 60);
                  }
                  m_hasPreviewRate = false;
               }
               else
                  ReportWait("completed bar CustomRatesUpdate failed", GetLastError());
            }
         }
         m_lastPumpedBid = price;
      }

      m_lastPumpedQuoteMsc = effQuote.time_msc;
      m_lastPumpedAsk = ask;
      m_lastSpread = spread;

      ulong nowMs = GetTickCount64();
      int pressure = MBP_Gov_PressureState();
      ulong effPreviewMs = (ulong)MathMax(150, MathMin(1000, (long)m_previewIntervalMs));
      if(pressure >= MBP_GOV_PRESSURE_RED)
         effPreviewMs = (ulong)MathMax(600, (long)(effPreviewMs * 3));
      else if(pressure == MBP_GOV_PRESSURE_ORANGE)
         effPreviewMs = (ulong)MathMax(350, (long)(effPreviewMs * 2));
      bool previewDue = (m_lastPreviewPublishMs == 0 ||
                         nowMs < m_lastPreviewPublishMs ||
                         (nowMs - m_lastPreviewPublishMs) >= effPreviewMs);
      if(barCompleted || (previewDue && !MBP_IsTerminalUiPriorityActive()))
         PublishLivePreviewBar(spread, barCompleted);

      PublishReadinessGlobals(barCompleted);
      return true;
   }

   void SetChartID(const long chartId) { m_chartId = chartId; }

   void Deinit()
   {
      ReleaseDll();
      ClearReadyKeys();
      m_chartId = 0;
      m_started = false;
      m_ready = false;
      m_historyBuilt = false;
      m_phase = MBP_REF_PHASE_IDLE;
      ArrayFree(m_minRates);
      ArrayFree(m_ticks);
      ArrayFree(m_histBars);
      ArrayFree(m_dllSubmitBuf);
      ResetCoreState();
   }

   void ProcessTick(const MqlTick &tick) { ProcessLiveTick(tick); }

   int ProcessTickBatch(const MqlTick &ticks[], const int start, const int count)
   {
      if(start < 0 || count <= 0) return 0;
      int limit = MathMin(count, ArraySize(ticks) - start);
      for(int i = 0; i < limit; i++)
         ProcessLiveTick(ticks[start + i]);
      return limit;
   }

   void ProcessTimer(const MqlTick &tick, const bool hasTick)
   {
      if(!m_started)
         PrepareStartup(m_historyDays);
      if(!m_ready)
      {
         Pump();
         return;
      }
      if(hasTick)
         ProcessLiveTick(tick);
      else
         Pump();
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
};

class CHeikenAshiEngine : public CReferenceChartEngine
{
public:
   void Init(const string symbol, const string customSymbol,
             const ENUM_TIMEFRAMES timeframe, const int historyDays,
             const datetime fixedStart = 0)
   {
      ENUM_TIMEFRAMES tf = (timeframe == PERIOD_CURRENT ? PERIOD_M1 : timeframe);
      m_haTimeframe = tf;
      int sec = PeriodSeconds(tf);
      if(sec <= 0) sec = 60;
      Configure(symbol, customSymbol, MBP_REF_HEIKEN_ASHI, historyDays, sec, fixedStart);
   }
};

class CCustomTimeEngine : public CReferenceChartEngine
{
public:
   void Init(const string symbol, const string customSymbol,
             const int seconds, const int historyDays,
             const datetime fixedStart = 0)
   {
      Configure(symbol, customSymbol, MBP_REF_CUSTOM_TIME,
                historyDays, MathMax(1, seconds), fixedStart);
   }
};

#endif
