#ifndef __MULTIBOTPRO_INDICATORS_MQH__
#define __MULTIBOTPRO_INDICATORS_MQH__
//+------------------------------------------------------------------+
//|                                       MultiBotPro_Indicators.mqh |
//|                                  Copyright 2025, MetaQuotes Ltd. |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, MetaQuotes Ltd."
#property link      "https://discord.com/channels/929723953415589918/929723953415589920"
ENUM_TIMEFRAMES GridATRTimeframe(const string baseSymbol, const int symbolIndex = -1)
{
   if(ATR_Timeframe==PERIOD_CURRENT)
   {
      if(symbolIndex >= 0 && symbolIndex < ArraySize(SymbolData))
         return GetManagedSeriesTimeframe(symbolIndex);
      if(baseSymbol!=_Symbol &&
         (Period()>PERIOD_MN1 || Period()==PERIOD_M2 || Period()==PERIOD_M3 ||
          Period()==PERIOD_M4 || Period()==PERIOD_M6)) return PERIOD_M1;
   }
   return ATR_Timeframe;
}

bool EnsureStableATRHandle(const int index)
{
   if(index < 0 || index >= ArraySize(SymbolData) || !SymbolData[index].active ||
      IsParallelCoordinatorMode())
      return false;

   if(SymbolData[index].ATR_Handle != INVALID_HANDLE)
      return true;

   const ulong now=GetTickCount64();
   const ulong retryIntervalMs=(SymbolData[index].DataMode==MBP_DATA_RENKO_V3) ? 1000 : 5000;
   if(SymbolData[index].ATR_LastAttemptMs>0 &&
      now-SymbolData[index].ATR_LastAttemptMs<retryIntervalMs)
      return false;
   SymbolData[index].ATR_LastAttemptMs=now;

   string symbol=(StringLen(SymbolData[index].AnalysisSymbol)>0) ?
                 SymbolData[index].AnalysisSymbol : SymbolData[index].symbol;
   ENUM_TIMEFRAMES timeframe=GridATRTimeframe(SymbolData[index].BaseSymbol, index);
   ResetLastError();
   if(!SymbolSelect(symbol,true))
   {
      if(now-SymbolData[index].ATR_LastWarnMs>=30000)
      {
         SymbolData[index].ATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("ATR waiting for symbol %s to become selectable; retry in 5s.",symbol);
      }
      return false;
   }
   long synchronized=0;
   const int bars=Bars(symbol,timeframe);
   if(!SeriesInfoInteger(symbol,timeframe,SERIES_SYNCHRONIZED,synchronized) ||
      synchronized==0 || bars<ATR_Period+1)
   {
      if(now-SymbolData[index].ATR_LastWarnMs>=30000)
      {
         SymbolData[index].ATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("ATR waiting for synchronized history: %s %s bars=%d required=%d.",
               symbol,EnumToString(timeframe),bars,ATR_Period+1);
      }
      return false;
   }

   ResetLastError();
   int handle=iATR(symbol,timeframe,ATR_Period);
   if(handle==INVALID_HANDLE)
   {
      const int error=GetLastError();
      if(now-SymbolData[index].ATR_LastWarnMs>=30000)
      {
         SymbolData[index].ATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("ATR handle unavailable for %s (%s, period=%d, error=%d); retry in 5s.",
                        symbol,EnumToString(timeframe),ATR_Period,error);
      }
      return false;
   }

   SymbolData[index].ATR_Handle=handle;
   SymbolData[index].ATR_ClosedReady=false;
   SymbolData[index].ATR_ClosedValue=0.0;
   SymbolData[index].ATR_ClosedBarTime=0;
   SymbolData[index].ATR_LastAttemptMs=0;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
      PrintFormat("ATR handle recovered for %s (%s, period=%d).",
                  symbol,EnumToString(timeframe),ATR_Period);
   return true;
}

// The trading ATR is sampled only from the last completed ATR-timeframe bar.
// RefreshStableATRCache is called from the timer and once after handle creation;
// trading/tick paths only read this stable snapshot.
bool RefreshStableATRCache(const int index, const bool force=false)
{
   if(index < 0 || index >= ArraySize(SymbolData) || !SymbolData[index].active)
      return false;
   if(IsParallelCoordinatorMode())
      return false;
   if(!EnsureStableATRHandle(index))
      return false;
   int handle=SymbolData[index].ATR_Handle;

   string symbol=(StringLen(SymbolData[index].AnalysisSymbol)>0) ? SymbolData[index].AnalysisSymbol : SymbolData[index].symbol;
   ENUM_TIMEFRAMES timeframe=GridATRTimeframe(SymbolData[index].BaseSymbol, index);
   datetime closedBar=iTime(symbol,timeframe,1);
   if(closedBar<=0)
      return false;
   if(!force && SymbolData[index].ATR_ClosedReady && SymbolData[index].ATR_ClosedBarTime==closedBar)
      return true;

   ulong now=GetTickCount64();
   if(!force && SymbolData[index].ATR_LastAttemptMs>0 && now-SymbolData[index].ATR_LastAttemptMs<1000)
      return false;
   SymbolData[index].ATR_LastAttemptMs=now;

   double value[1];
   if(BarsCalculated(handle)<ATR_Period+1 || CopyBuffer(handle,0,1,1,value)!=1 ||
      !MathIsValidNumber(value[0]) || value[0]<=0.0 || value[0]==EMPTY_VALUE)
   {
      if(now-SymbolData[index].ATR_LastWarnMs>=30000)
      {
         SymbolData[index].ATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("ATR refresh pending for %s (%s): waiting for closed-bar data; %s.",
               symbol,EnumToString(timeframe),SymbolData[index].ATR_ClosedReady ?
               "retaining the last valid ATR snapshot" : "no valid snapshot exists yet");
      }
      return SymbolData[index].ATR_ClosedReady;
   }

   SymbolData[index].ATR_ClosedValue=value[0];
   SymbolData[index].ATR_ClosedBarTime=closedBar;
   SymbolData[index].ATR_ClosedReady=true;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
      PrintFormat("ATR cache refreshed: symbol=%s timeframe=%s completed_bar=%s value=%.*f",
         symbol,EnumToString(timeframe),TimeToString(closedBar,TIME_DATE|TIME_MINUTES),
         (int)SymbolInfoInteger(symbol,SYMBOL_DIGITS),value[0]);

   // Also cache higher-timeframe (> M1) ATR on the base/execution symbol when
   // analyzing on a synthetic/custom symbol so TARGET_PROFIT_ATR can compare both
   // and select the larger (more profitable) distance.
   string baseSym = (StringLen(SymbolData[index].BaseSymbol) > 0)
                    ? SymbolData[index].BaseSymbol
                    : GetBaseSymbol(symbol);
   if(timeframe > PERIOD_M1 && baseSym != "" && StringCompare(symbol, baseSym, false) != 0)
   {
      if(SymbolData[index].BaseATR_Handle == INVALID_HANDLE)
      {
         if(SymbolData[index].BaseATR_LastAttemptMs == 0 ||
            now < SymbolData[index].BaseATR_LastAttemptMs ||
            (now - SymbolData[index].BaseATR_LastAttemptMs) >= 5000)
         {
            SymbolData[index].BaseATR_LastAttemptMs = now;
            if(SymbolSelect(baseSym, true))
            {
               long baseSync = 0;
               if(SeriesInfoInteger(baseSym, timeframe, SERIES_SYNCHRONIZED, baseSync) &&
                  baseSync != 0 && Bars(baseSym, timeframe) >= ATR_Period + 1)
               {
                  SymbolData[index].BaseATR_Handle = iATR(baseSym, timeframe, ATR_Period);
               }
            }
         }
      }
      if(SymbolData[index].BaseATR_Handle != INVALID_HANDLE)
      {
         datetime baseClosedBar = iTime(baseSym, timeframe, 1);
         if(baseClosedBar > 0 &&
            (force || !SymbolData[index].BaseATR_ClosedReady ||
             SymbolData[index].BaseATR_ClosedBarTime != baseClosedBar))
         {
            double baseVal[1];
            if(BarsCalculated(SymbolData[index].BaseATR_Handle) >= ATR_Period + 1 &&
               CopyBuffer(SymbolData[index].BaseATR_Handle, 0, 1, 1, baseVal) == 1 &&
               MathIsValidNumber(baseVal[0]) && baseVal[0] > 0.0 && baseVal[0] != EMPTY_VALUE)
            {
               SymbolData[index].BaseATR_ClosedValue = baseVal[0];
               SymbolData[index].BaseATR_ClosedBarTime = baseClosedBar;
               SymbolData[index].BaseATR_ClosedReady = true;
            }
         }
      }
   }
   return true;
}

bool GetStableATR(const int index, double &value)
{
   value=0.0;
   if(index < 0 || index >= ArraySize(SymbolData) || !SymbolData[index].ATR_ClosedReady)
      return false;
   if(!MathIsValidNumber(SymbolData[index].ATR_ClosedValue) || SymbolData[index].ATR_ClosedValue<=0.0)
      return false;
   value=SymbolData[index].ATR_ClosedValue;
   return true;
}

bool GetTargetProfitATR(const int index, double &value)
{
   if(!GetStableATR(index, value))
      return false;
   ENUM_TIMEFRAMES tf = GridATRTimeframe(SymbolData[index].BaseSymbol, index);
   if(tf > PERIOD_M1 &&
      index >= 0 && index < ArraySize(SymbolData) &&
      SymbolData[index].BaseATR_ClosedReady &&
      MathIsValidNumber(SymbolData[index].BaseATR_ClosedValue) &&
      SymbolData[index].BaseATR_ClosedValue > value)
   {
      value = SymbolData[index].BaseATR_ClosedValue;
   }
   return true;
}

bool EnsureDailyATRHandle(const int index)
{
   if(index < 0 || index >= ArraySize(SymbolData) || !SymbolData[index].active ||
      IsParallelCoordinatorMode())
      return false;
   if(SymbolData[index].DailyATR_Handle != INVALID_HANDLE)
      return true;

   // Grid-cap ATR is defined on the executable broker symbol (daily bars),
   // never on a synthetic/custom analysis feed. Custom feeds may not publish
   // D1 history and their names can appear before their producer is ready.
   string symbol=GetManagedBaseSymbol(index);
   if(symbol=="")
      symbol=(StringLen(SymbolData[index].BaseSymbol)>0) ?
             SymbolData[index].BaseSymbol : SymbolData[index].symbol;
   if(MaxGridDistanceATRPeriod<=0)
   {
      ulong now=GetTickCount64();
      if(now-SymbolData[index].DailyATR_LastWarnMs>=30000)
      {
         SymbolData[index].DailyATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print("Grid-cap Daily ATR period must be greater than zero.");
      }
      return false;
   }
   // A failed iATR handle was previously retried on every timer pass
   // (125 ms), flooding the terminal journal while a custom chart/source was
   // starting. Rate-limit handle creation; cache reads can still proceed from
   // the last valid daily snapshot during this retry window.
   const ulong now=GetTickCount64();
   if(SymbolData[index].DailyATR_LastAttemptMs>0 &&
      now>=SymbolData[index].DailyATR_LastAttemptMs &&
      now-SymbolData[index].DailyATR_LastAttemptMs<5000)
      return false;
   SymbolData[index].DailyATR_LastAttemptMs=now;

   ResetLastError();
   if(!SymbolSelect(symbol,true))
   {
      if(now-SymbolData[index].DailyATR_LastWarnMs>=30000)
      {
         SymbolData[index].DailyATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("Grid-cap daily ATR waiting for executable symbol %s to become selectable; retry in 5s.",symbol);
      }
      return false;
   }

   int handle=iATR(symbol,PERIOD_D1,MaxGridDistanceATRPeriod);
   if(handle==INVALID_HANDLE)
   {
      if(now-SymbolData[index].DailyATR_LastWarnMs>=30000)
      {
         SymbolData[index].DailyATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("Grid-cap daily ATR handle unavailable for %s (D1, period=%d); will retry.",
                        symbol,MaxGridDistanceATRPeriod);
      }
      return false;
   }

   SymbolData[index].DailyATR_Handle=handle;
   SymbolData[index].DailyATR_LastAttemptMs=0;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
      PrintFormat("Grid-cap daily ATR handle ready: symbol=%s timeframe=D1 period=%d.",
                  symbol,MaxGridDistanceATRPeriod);
   return true;
}

bool RefreshDailyATRCache(const int index,const bool force=false)
{
   if(MaxGridDistanceDailyATR<=0.0 || index < 0 || index >= ArraySize(SymbolData) || !SymbolData[index].active ||
      IsParallelCoordinatorMode() || !EnsureDailyATRHandle(index))
      return false;

   string symbol=(StringLen(SymbolData[index].AnalysisSymbol)>0) ?
                 SymbolData[index].AnalysisSymbol : SymbolData[index].symbol;
   if(SymbolData[index].DataMode == MBP_DATA_RENKO_V3 ||
      MBP_IsExternalCustomAnalysisSymbol(symbol))
      symbol = GetManagedBaseSymbol(index);
   datetime closedBar=iTime(symbol,PERIOD_D1,1);
   if(closedBar<=0)
   {
      ulong now=GetTickCount64();
      if(now-SymbolData[index].DailyATR_LastWarnMs>=30000)
      {
         SymbolData[index].DailyATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("Grid-cap Daily ATR waiting for D1 history for %s (period=%d); retrying.",
                        symbol,MaxGridDistanceATRPeriod);
      }
      return SymbolData[index].DailyATR_ClosedReady;
   }
   if(!force && SymbolData[index].DailyATR_ClosedReady &&
      SymbolData[index].DailyATR_ClosedBarTime==closedBar)
      return true;

   ulong now=GetTickCount64();
   if(!force && SymbolData[index].DailyATR_LastAttemptMs>0 &&
      now-SymbolData[index].DailyATR_LastAttemptMs<1000)
      return SymbolData[index].DailyATR_ClosedReady;
   SymbolData[index].DailyATR_LastAttemptMs=now;

   double value[1];
   int handle=SymbolData[index].DailyATR_Handle;
   if(BarsCalculated(handle)<MaxGridDistanceATRPeriod+1 || CopyBuffer(handle,0,1,1,value)!=1 ||
      !MathIsValidNumber(value[0]) || value[0]<=0.0 || value[0]==EMPTY_VALUE)
   {
      if(now-SymbolData[index].DailyATR_LastWarnMs>=30000)
      {
         SymbolData[index].DailyATR_LastWarnMs=now;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("Grid-cap daily ATR refresh pending for %s (D1, period=%d): %s.",
               symbol,MaxGridDistanceATRPeriod,SymbolData[index].DailyATR_ClosedReady ?
               "retaining last valid daily snapshot" : "waiting for historical data");
      }
      return SymbolData[index].DailyATR_ClosedReady;
   }

   SymbolData[index].DailyATR_ClosedValue=value[0];
   SymbolData[index].DailyATR_ClosedBarTime=closedBar;
   SymbolData[index].DailyATR_ClosedReady=true;
   if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
      PrintFormat("Grid-cap daily ATR cache refreshed: symbol=%s timeframe=D1 period=%d completed_bar=%s value=%.*f",
         symbol,MaxGridDistanceATRPeriod,TimeToString(closedBar,TIME_DATE|TIME_MINUTES),
         (int)SymbolInfoInteger(symbol,SYMBOL_DIGITS),value[0]);
   return true;
}

bool GetStableDailyATR(const int index,double &value)
{
   value=0.0;
   if(index < 0 || index >= ArraySize(SymbolData) ||
      !SymbolData[index].DailyATR_ClosedReady ||
      !MathIsValidNumber(SymbolData[index].DailyATR_ClosedValue) ||
      SymbolData[index].DailyATR_ClosedValue<=0.0)
      return false;
   value=SymbolData[index].DailyATR_ClosedValue;
   return true;
}

void RefreshDailyATRCacheAll()
{
   if(MaxGridDistanceDailyATR<=0.0 || IsParallelCoordinatorMode())
      return;
   for(int i=0;i<ArraySize(SymbolData);i++)
      if(SymbolData[i].active)
         RefreshDailyATRCache(i,false);
}

bool GetMaxGridDistancePrice(const int index,double &maxPriceDistance,double &dailyATR)
{
   maxPriceDistance=0.0;
   dailyATR=0.0;
   if(MaxGridDistanceDailyATR<=0.0)
      return true;

   RefreshDailyATRCache(index,false);
   if(!GetStableDailyATR(index,dailyATR))
      return false;
   maxPriceDistance=dailyATR*MaxGridDistanceDailyATR;
   return MathIsValidNumber(maxPriceDistance) && maxPriceDistance>0.0;
}

void RefreshStableATRCacheAll()
{
   if(IsParallelCoordinatorMode())
      return;
   for(int i=0;i<ArraySize(SymbolData);i++)
      if(SymbolData[i].active)
         RefreshStableATRCache(i,false);
}

int GetDefaultMAPeriod(const int maSlot)
  {
   switch(maSlot)
     {
      case 0:
         return (G_MA1_Period > 0) ? G_MA1_Period : ((MA1_Period > 0) ? MA1_Period : 14);
      case 1:
         return (G_MA2_Period > 0) ? G_MA2_Period : ((MA2_Period > 0) ? MA2_Period : 21);
      case 2:
         return (MA3_Period > 0) ? MA3_Period : 50;
      case 3:
         return (MA4_Period > 0) ? MA4_Period : 100;
      case 4:
         return (MA5_Period > 0) ? MA5_Period : 200;
     }
   return 14;
  }

int GetActiveMAPeriod(const int symbolIndex, const int maSlot)
  {
   int fallback = GetDefaultMAPeriod(maSlot);
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return fallback;
   if(!InpEnableShadowMaster)
      return fallback;

   switch(maSlot)
     {
      case 0:
         return (SymbolData[symbolIndex].Dyn_MA1_Period > 0) ? SymbolData[symbolIndex].Dyn_MA1_Period : fallback;
      case 1:
         return (SymbolData[symbolIndex].Dyn_MA2_Period > 0) ? SymbolData[symbolIndex].Dyn_MA2_Period : fallback;
     }

   return fallback;
  }

bool NeedVWAP1Runtime()
  {
   return (UseVWAP1 && (UseVWAP || (InpShowIndicatorOverlay && InpShowVWAP1Overlay)));
  }

bool NeedVWAP3Runtime()
  {
   return (UseVWAP3 && (UseVWAP || (InpShowIndicatorOverlay && InpShowVWAP3Overlay)));
  }

bool NeedVWAP2Runtime()
  {
   return (UseVWAP2 &&
           (UseVWAP || (InpShowIndicatorOverlay &&
                        (InpShowVWAPHighOverlay || InpShowVWAPLowOverlay || InpShowVWAPCloud))));
  }

bool ShouldUpdateVWAPRuntime()
  {
   return (NeedVWAP1Runtime() || NeedVWAP3Runtime() || NeedVWAP2Runtime());
  }

bool ShouldRenderBoxObjectsForIndex(const int symbolIndex)
  {
   if(!ShowBoxLines)
      return false;

   int chartIndex = ResolveDashboardHostFocusSymbolIndex(_Symbol);
   if(chartIndex < 0)
      return (symbolIndex >= 0 && symbolIndex < ArraySize(SymbolData) &&
              GetManagedAnalysisSymbol(symbolIndex) == _Symbol);

   return (chartIndex == symbolIndex);
  }

void DeleteBoxObjectsForChart(const long chartID)
{
   ObjectsDeleteAll(chartID, "BoxSeg_", -1, -1);
   ObjectsDeleteAll(chartID, "BoxVert_", -1, -1);
   ObjectDelete(chartID, "BoxLine_H_Live");
   ObjectDelete(chartID, "BoxLine_L_Live");
}

void SyncSharedSymbolRuntimeToBasketClones(const int sourceIndex)
  {
   if(!InpEnableMultiBaskets)
      return;

   if(sourceIndex < 0 || sourceIndex >= ArraySize(SymbolData))
      return;

   if(!SymbolData[sourceIndex].IsPrimaryBasket)
      return;

   string symbol = SymbolData[sourceIndex].symbol;
   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(i == sourceIndex)
         continue;
      if(!SymbolData[i].active)
         continue;
      if(SymbolData[i].IsPrimaryBasket)
         continue;
      if(SymbolData[i].symbol != symbol)
         continue;

      SymbolData[i].VWAP1 = SymbolData[sourceIndex].VWAP1;
      SymbolData[i].VWAP2_High = SymbolData[sourceIndex].VWAP2_High;
      SymbolData[i].VWAP2_Low = SymbolData[sourceIndex].VWAP2_Low;
      SymbolData[i].VWAP3 = SymbolData[sourceIndex].VWAP3;
      SymbolData[i].LastVWAPUpdate = SymbolData[sourceIndex].LastVWAPUpdate;
      SymbolData[i].NewVWAPHighLowSet = SymbolData[sourceIndex].NewVWAPHighLowSet;
      SymbolData[i].BoxHighCount = SymbolData[sourceIndex].BoxHighCount;
      SymbolData[i].BoxLowCount = SymbolData[sourceIndex].BoxLowCount;

      for(int j = 0; j < 100; j++)
        {
         SymbolData[i].BoxHigh[j] = SymbolData[sourceIndex].BoxHigh[j];
         SymbolData[i].BoxLow[j] = SymbolData[sourceIndex].BoxLow[j];
        }
      if(SymbolData[sourceIndex].ATR_ClosedReady)
        {
         SymbolData[i].ATR_ClosedReady = true;
         SymbolData[i].ATR_ClosedValue = SymbolData[sourceIndex].ATR_ClosedValue;
         SymbolData[i].ATR_ClosedBarTime = SymbolData[sourceIndex].ATR_ClosedBarTime;
        }
      if(SymbolData[sourceIndex].BaseATR_ClosedReady)
        {
         SymbolData[i].BaseATR_ClosedReady = true;
         SymbolData[i].BaseATR_ClosedValue = SymbolData[sourceIndex].BaseATR_ClosedValue;
         SymbolData[i].BaseATR_ClosedBarTime = SymbolData[sourceIndex].BaseATR_ClosedBarTime;
        }
     }
  }

string GetBoxHistoryCacheFileName()
  {
   return StringFormat("MBP_BoxCache_%d_%s_%I64d.bin", MagicNumber, MBP_SanitizeRuntimeToken(MBP_GetPrimaryBridgeChannel()), ChartID());
  }

bool SaveBoxHistoryCache()
  {
   int handle = FileOpen(GetBoxHistoryCacheFileName(), FILE_WRITE|FILE_BIN);
   if(handle == INVALID_HANDLE)
      return false;

   int symbolCount = ArraySize(SymbolData);
   FileWriteInteger(handle, symbolCount, INT_VALUE);
   for(int i = 0; i < symbolCount; i++)
     {
      string symbol = SymbolData[i].symbol;
      int nameLen = StringLen(symbol);
      FileWriteInteger(handle, nameLen, INT_VALUE);
      if(nameLen > 0)
         FileWriteString(handle, symbol, nameLen);

      FileWriteInteger(handle, SymbolData[i].BoxHighCount, INT_VALUE);
      for(int j = 0; j < 100; j++)
         FileWriteDouble(handle, SymbolData[i].BoxHigh[j]);

      FileWriteInteger(handle, SymbolData[i].BoxLowCount, INT_VALUE);
      for(int j = 0; j < 100; j++)
         FileWriteDouble(handle, SymbolData[i].BoxLow[j]);
     }

   FileClose(handle);
   return true;
  }

bool LoadBoxHistoryCacheForSymbol(const string symbol, const int symbolIndex)
  {
   string fileName = GetBoxHistoryCacheFileName();
   if(!FileIsExist(fileName))
      return false;

   int handle = FileOpen(fileName, FILE_READ|FILE_BIN);
   if(handle == INVALID_HANDLE)
      return false;

   bool found = false;
   int recordCount = FileReadInteger(handle, INT_VALUE);
   for(int i = 0; i < recordCount && !FileIsEnding(handle); i++)
     {
      int nameLen = FileReadInteger(handle, INT_VALUE);
      string cachedSymbol = "";
      if(nameLen > 0)
         cachedSymbol = FileReadString(handle, nameLen);

      int highCount = FileReadInteger(handle, INT_VALUE);
      double cachedHigh[100];
      ArrayInitialize(cachedHigh, 0.0);
      for(int j = 0; j < 100 && !FileIsEnding(handle); j++)
         cachedHigh[j] = FileReadDouble(handle);

      int lowCount = FileReadInteger(handle, INT_VALUE);
      double cachedLow[100];
      ArrayInitialize(cachedLow, 0.0);
      for(int j = 0; j < 100 && !FileIsEnding(handle); j++)
         cachedLow[j] = FileReadDouble(handle);

      if(cachedSymbol == symbol)
        {
         SymbolData[symbolIndex].BoxHighCount = MathMax(0, MathMin(highCount, 100));
         SymbolData[symbolIndex].BoxLowCount = MathMax(0, MathMin(lowCount, 100));
         for(int j = 0; j < 100; j++)
           {
            SymbolData[symbolIndex].BoxHigh[j] = cachedHigh[j];
            SymbolData[symbolIndex].BoxLow[j] = cachedLow[j];
           }
         found = true;
         break;
        }
     }

   FileClose(handle);
   return found;
  }

void BackfillBoxHistory(int symbolIndex);

void QueueBoxHistoryWarmup(const int symbolIndex, const ulong delayMs = 0)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;

   if(!SymbolData[symbolIndex].BoxHistoryWarmupQueued || SymbolData[symbolIndex].BoxHistoryWarmupDone)
     {
      SymbolData[symbolIndex].BoxHistoryWarmupInProgress = false;
      SymbolData[symbolIndex].BoxHistoryWarmupCursor = 0;
      SymbolData[symbolIndex].BoxHistoryWarmupBarsToCheck = 0;
      SymbolData[symbolIndex].BoxHistoryWarmupPrevHigh = 0.0;
      SymbolData[symbolIndex].BoxHistoryWarmupPrevLow = 0.0;
      SymbolData[symbolIndex].BoxHistoryWarmupLastTotalBars = 0;
     }

   SymbolData[symbolIndex].BoxHistoryWarmupQueued = true;
   SymbolData[symbolIndex].BoxHistoryWarmupDone = false;
   SymbolData[symbolIndex].BoxHistoryWarmupNextAttemptMs = GetTickCount() + delayMs;
  }

void ProcessDeferredBoxHistoryWarmup()
  {
   static int nextSymbolIndex = 0;
   int totalSymbols = ArraySize(SymbolData);
   if(totalSymbols <= 0)
      return;

   ulong nowMs = GetTickCount();
   for(int offset = 0; offset < totalSymbols; offset++)
     {
      int symbolIndex = (nextSymbolIndex + offset) % totalSymbols;
      if(symbolIndex < 0 || symbolIndex >= totalSymbols)
         continue;
      if(!SymbolData[symbolIndex].active)
         continue;
      if(SymbolData[symbolIndex].BoxHistoryWarmupDone || !SymbolData[symbolIndex].BoxHistoryWarmupQueued)
         continue;
      if(nowMs < SymbolData[symbolIndex].BoxHistoryWarmupNextAttemptMs)
         continue;

      BackfillBoxHistory(symbolIndex);
      nextSymbolIndex = (symbolIndex + 1) % totalSymbols;
      break;
     }
  }

bool MBP_IsCustomAnalysisSlot(const int symbolIndex)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return false;

   string analysisSym = (SymbolData[symbolIndex].AnalysisSymbol != "")
                        ? SymbolData[symbolIndex].AnalysisSymbol
                        : SymbolData[symbolIndex].symbol;
   string baseSym = (SymbolData[symbolIndex].BaseSymbol != "")
                    ? SymbolData[symbolIndex].BaseSymbol
                    : GetBaseSymbol(analysisSym);
   if(analysisSym == "")
      return false;
   if(baseSym != "" && StringCompare(analysisSym, baseSym, false) != 0)
      return true;
   if(MBP_IsExternalCustomAnalysisSymbol(analysisSym))
      return true;
   if(SymbolData[symbolIndex].DataMode != MBP_DATA_LIVE)
      return true;
   return (SymbolInfoInteger(analysisSym, SYMBOL_CUSTOM) != 0);
  }

bool MBP_IsSignalTimeframeActiveForSlot(const int symbolIndex, const int tfIndex)
  {
   if(tfIndex < 0 || tfIndex >= 7)
      return false;
   if(!MBP_IsCustomAnalysisSlot(symbolIndex))
      return TimeframeEnabled[tfIndex];
   if(!InpCustomChartUseBaseMTF)
      return (tfIndex == 0);
   return (tfIndex == 0 || TimeframeEnabled[tfIndex]);
  }

string MBP_GetSignalSymbolForTF(const int symbolIndex, const int tfIndex)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return "";
   if(MBP_IsCustomAnalysisSlot(symbolIndex) && InpCustomChartUseBaseMTF && tfIndex > 0)
     {
      string baseSym = GetManagedBaseSymbol(symbolIndex);
      if(baseSym == "")
         baseSym = GetBaseSymbol(SymbolData[symbolIndex].symbol);
      if(baseSym != "")
         return baseSym;
     }
   return SymbolData[symbolIndex].symbol;
  }

int MBP_GetSignalShiftForTF(const int symbolIndex, const int tfIndex)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData) || tfIndex < 0 || tfIndex >= 7)
      return -1;
   if(tfIndex == 0 && SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3)
      return MBP_RenkoV3CompletedShift(SymbolData[symbolIndex].symbol, PERIOD_M1);
   if(!MBP_IsCustomAnalysisSlot(symbolIndex) && SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3)
      return MBP_RenkoV3CompletedShift(SymbolData[symbolIndex].symbol, Timeframes[tfIndex]);
   return 0;
  }

//+------------------------------------------------------------------+
//| Initialize symbol data (FIXED: Force Data Load & Valid Handles)  |
//+------------------------------------------------------------------+
bool InitializeSymbolData(string symbol, int index, ENUM_MBP_DATA_MODE globalMode)
  {
   string baseSymbol = GetBaseSymbol(symbol);

// 1. Force Symbol Selection to trigger data download
   if(!SymbolSelect(baseSymbol, true))
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Error: Failed to select symbol ", baseSymbol, ". Removed from list.");
      return false;
     }

   SymbolData[index].active = true;
   SymbolData[index].BasketId = 1;
   SymbolData[index].IsPrimaryBasket = true;
   SymbolData[index].BasketActive = false;
   SymbolData[index].BasketInitialEntry = 0.0;
   SymbolData[index].BasketDirection = POSITION_TYPE_BUY;
   SymbolData[index].BaseSymbol = baseSymbol;
   SymbolData[index].AnalysisSymbol = baseSymbol;
   for(int i = 0; i < 5; i++)
      for(int tf = 0; tf < 7; tf++)
         SymbolData[index].MA_Handles[i][tf] = INVALID_HANDLE;
   SymbolData[index].ATR_Handle = INVALID_HANDLE;
   SymbolData[index].ATR_ClosedValue = 0.0;
   SymbolData[index].ATR_ClosedBarTime = 0;
   SymbolData[index].ATR_LastAttemptMs = 0;
   SymbolData[index].ATR_LastWarnMs = 0;
   SymbolData[index].ATR_ClosedReady = false;
   SymbolData[index].BaseATR_Handle = INVALID_HANDLE;
   SymbolData[index].BaseATR_ClosedValue = 0.0;
   SymbolData[index].BaseATR_ClosedBarTime = 0;
   SymbolData[index].BaseATR_LastAttemptMs = 0;
   SymbolData[index].BaseATR_LastWarnMs = 0;
   SymbolData[index].BaseATR_ClosedReady = false;
   SymbolData[index].DailyATR_Handle = INVALID_HANDLE;
   SymbolData[index].DailyATR_ClosedValue = 0.0;
   SymbolData[index].DailyATR_ClosedBarTime = 0;
   SymbolData[index].DailyATR_LastAttemptMs = 0;
   SymbolData[index].DailyATR_LastWarnMs = 0;
   SymbolData[index].DailyATR_ClosedReady = false;
   SymbolData[index].GridProtectionPending = false;
   SymbolData[index].GridProtectionBasketId = -1;
   SymbolData[index].GridStopUpdateAttemptMs = 0;
   SymbolData[index].GridStopUpdateLogMs = 0;
   SymbolData[index].ADX_Handle = INVALID_HANDLE;
   SymbolData[index].MA_SL_Handle = INVALID_HANDLE;
   
   // ==========================================================
   // --- PRE-LOAD SHADOW MASTER CONFIG ---
   // Pull AI variables immediately so indicators don't fail with 4002
   // ==========================================================
   SymbolData[index].symbol = baseSymbol; // Temp assignment for ShadowConfig lookup (uses base symbol)
   LoadShadowConfig(index, false);
   
   // --- LOGIC: SET DATA MODE ---
   SymbolData[index].DataMode = globalMode;

    string analysisSymbol = baseSymbol;
    bool lightweightCoordinator = (IsParallelCoordinatorMode() || IsParallelWorkerMode());
    if(IsParallelWorkerMode())
    {
       analysisSymbol = G_RuntimeAssignedChartSymbol;
       if(analysisSymbol == "")
          analysisSymbol = ChartSymbol(0);
       if(!MBP_IsExternalCustomAnalysisSymbol(analysisSymbol) &&
          SymbolData[index].DataMode == MBP_DATA_RENKO_V3)
       {
          string workerCustom = ResolveSyntheticChartSymbolName(baseSymbol, MBP_DATA_RENKO_V3);
          if(workerCustom != "" && StringCompare(analysisSymbol, workerCustom, false) != 0 &&
             !MBP_IsExternalCustomAnalysisSymbol(workerCustom))
          {
             analysisSymbol = workerCustom;
             Worker_EnsureRenkoV3CustomSymbolOnly(baseSymbol, analysisSymbol);
          }
       }
    }
    else if(MBP_IsExternalCustomAnalysisSymbol(symbol))
       analysisSymbol = symbol;

    // External custom charts are already-built analysis feeds, whatever the
    // selected native/synthetic mode is. Keep the feed as the indicator source
    // and disable our synthetic producer for this symbol only.
    bool externalAnalysis = MBP_IsExternalCustomAnalysisSymbol(analysisSymbol);
    if(externalAnalysis)
    {
       SymbolData[index].DataMode = MBP_DATA_LIVE;
       if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
          Print("[Symbols] External analysis feed active: analysis=", analysisSymbol,
                " execution=", baseSymbol, "; selected chart mode is bypassed for this symbol.");
    }
    bool usesSyntheticChart = MBP_IsSyntheticDataMode(SymbolData[index].DataMode);
    if(usesSyntheticChart && !lightweightCoordinator)
    {
       if(!PrepareSymbolStartupChart(index, SymbolData[index].DataMode, analysisSymbol))
       {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Warning: Synthetic chart startup failed for ", baseSymbol,
               " in mode ", MBP_DataModeToText(SymbolData[index].DataMode),
               ". Skipping symbol.");
         SymbolData[index].active = false;
         SymbolData[index].AnalysisSymbol = baseSymbol;
         SymbolData[index].symbol = baseSymbol;
         return false;
      }
    }
    SymbolData[index].AnalysisSymbol = analysisSymbol;
    SymbolData[index].symbol = analysisSymbol; // Final assignment for Analysis tracking

// 2. Initialize MA handles for each timeframe
    for(int tf = 0; tf < 7; tf++)
      {
       // Coordinators remain indicator-light. Workers must prepare their
       // enabled signal handles against AnalysisSymbol during startup so the
       // first Renko brick is evaluated from the selected chart feed instead
       // of building five handles per timeframe inside the first signal tick.
       if((!lightweightCoordinator || IsParallelWorkerMode()) && MBP_IsSignalTimeframeActiveForSlot(index, tf))
         {
         // Safely resolve the active periods (Use AI if valid, else use Inputs, else hard-fallback to 14/21)
         int activeMA1 = GetActiveMAPeriod(index, 0);
         int activeMA2 = GetActiveMAPeriod(index, 1);
         int activeMA3 = GetActiveMAPeriod(index, 2);
         int activeMA4 = GetActiveMAPeriod(index, 3);
         int activeMA5 = GetActiveMAPeriod(index, 4);
         string tfSym = MBP_GetSignalSymbolForTF(index, tf);
         if(tfSym == "") tfSym = analysisSymbol;

         // Create Handles using custom chart for M1 (tf=0) and base/analysis symbol per MTF mode
         SymbolData[index].MA_Handles[0][tf] = iMA(tfSym, Timeframes[tf], activeMA1, 0, GetMAMethod(MA1_Method), GetMASource(MA1_Source));
         SymbolData[index].MA_Handles[1][tf] = iMA(tfSym, Timeframes[tf], activeMA2, 0, GetMAMethod(MA2_Method), GetMASource(MA2_Source));
         SymbolData[index].MA_Handles[2][tf] = iMA(tfSym, Timeframes[tf], activeMA3, 0, GetMAMethod(MA3_Method), GetMASource(MA3_Source));
         SymbolData[index].MA_Handles[3][tf] = iMA(tfSym, Timeframes[tf], activeMA4, 0, GetMAMethod(MA4_Method), GetMASource(MA4_Source));
         SymbolData[index].MA_Handles[4][tf] = iMA(tfSym, Timeframes[tf], activeMA5, 0, GetMAMethod(MA5_Method), GetMASource(MA5_Source));
         
         // Check for INVALID_HANDLE (Critical Fix)
         for(int k=0; k<5; k++)
           {
            if(SymbolData[index].MA_Handles[k][tf] == INVALID_HANDLE)
              {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Warning: Failed to create MA handle for ", tfSym, " TF index ", tf);
              }
           }
        }
      else
        {
         for(int i = 0; i < 5; i++)
            SymbolData[index].MA_Handles[i][tf] = INVALID_HANDLE;
        }
     }

   // ATR is required by worker-side entry, sizing, grid, and trailing logic.
   // Coordinators only route work and must not duplicate worker indicators.
    if(!IsParallelCoordinatorMode())
    {
       // Use the guarded selection/history retry path while Renko worker
       // charts are still being created and synchronized.
       if(EnsureStableATRHandle(index))
          RefreshStableATRCache(index,true);

       if(MaxGridDistanceDailyATR>0.0 && MaxGridDistanceATRPeriod>0)
       {
          // This D1 ATR belongs to the maximum grid-spacing cap, not the
          // analysis/trailing ATR. External custom feeds commonly publish M1
          // rates only, so obtain this daily value from the broker symbol.
          if(EnsureDailyATRHandle(index))
             RefreshDailyATRCache(index,true);
       }

       // --- NEW ADX INITIALIZATION ---
       if(UseADX)
       {
          // Safe Fallback for ADX
          int activeADX = (InpEnableShadowMaster && SymbolData[index].Dyn_ADX_Period > 0) ? SymbolData[index].Dyn_ADX_Period : ((G_ADX_Period > 0) ? G_ADX_Period : 14);
          SymbolData[index].ADX_Handle = iADX(analysisSymbol, PERIOD_CURRENT, activeADX);
          if(SymbolData[index].ADX_Handle == INVALID_HANDLE)
             if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Warning: Failed to create ADX handle for ", analysisSymbol);
       }
       else
       {
          SymbolData[index].ADX_Handle = INVALID_HANDLE;
       }

       // Initialize MA stop loss handle
       if(StopLossType == SL_MA)
       {
          SymbolData[index].MA_SL_Handle = iMA(analysisSymbol, PERIOD_CURRENT, MA_SL_Period, 0, GetMAMethod(MA_SL_Method), GetMASource(MA_SL_Source));
       }
       else
       {
          SymbolData[index].MA_SL_Handle = INVALID_HANDLE;
       }
    }
    else
    {
       SymbolData[index].ATR_Handle = INVALID_HANDLE;
       SymbolData[index].ADX_Handle = INVALID_HANDLE;
       SymbolData[index].MA_SL_Handle = INVALID_HANDLE;
    }

// Initialize VWAP data
   SymbolData[index].VWAP1.Value = 0;
   SymbolData[index].VWAP1.CumulativeVolume = 0;
   SymbolData[index].VWAP1.CumulativePV = 0;
   SymbolData[index].VWAP1.LastResetTime = 0;
   SymbolData[index].VWAP1.StartTime = 0;
   SymbolData[index].VWAP1.SessionHigh = 0;
   SymbolData[index].VWAP1.SessionLow = 0;
   SymbolData[index].VWAP1.Initialized = false;

   SymbolData[index].VWAP2_High = SymbolData[index].VWAP1;
   SymbolData[index].VWAP2_Low = SymbolData[index].VWAP1;
   SymbolData[index].VWAP3 = SymbolData[index].VWAP1;
   
   // --- FIX: Force State Backfill Immediately ---
    if(!lightweightCoordinator)
       BackfillVWAPState(index); 
   // --------------------------------------------

// Initialize arrays and variables
   SymbolData[index].BoxHighCount = 0;
   SymbolData[index].BoxLowCount = 0;
   SymbolData[index].OriginalBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   SymbolData[index].CurrentStakeMultiplier = 1.0;
   SymbolData[index].GridLevels = 0;
   SymbolData[index].StackMultiplier = 1.0;
   SymbolData[index].StackUpdates = 0;
   SymbolData[index].TrailUpdateCount = 0;
   SymbolData[index].LastSLPrice = 0;
   SymbolData[index].PositionCount = 0;
   SymbolData[index].LastTradeTime = 0;
   SymbolData[index].DailyProfitLoss = 0;
   SymbolData[index].LastDailyReset = TimeCurrent();
   SymbolData[index].AccountLossBaselineFloating = 0.0;
   SymbolData[index].AccountLossRealizedSinceBaseline = 0.0;
   SymbolData[index].AccountLossBaselineReady = false;
   SymbolData[index].AccountLossBlocked = false;
   SymbolData[index].AccountLossClosePending = false;
   SymbolData[index].AccountLossResumeTime = 0;
   SymbolData[index].GridTargetReached = false;
   SymbolData[index].GridInTrailing = false;
   SymbolData[index].GridInStacking = false;
   SymbolData[index].GridBasketStopLoss = 0;
   SymbolData[index].GridBasketTakeProfit = 0;
   SymbolData[index].GridBasketEntry = 0;
   SymbolData[index].GridBasketVolume = 0;
   SymbolData[index].GridBasketBaseLot = 0.0;
   SymbolData[index].LastStackEntryPrice = 0.0;
   SymbolData[index].LastStackSpacingLogMs = 0;
   SymbolData[index].GridTargetProfit = 0;
   SymbolData[index].GridStackLevels = 0;
   SymbolData[index].GridTrailUpdates = 0;
   SymbolData[index].GridStackMultiplier = 1.0;
   SymbolData[index].LastStackLot = 0.0;
   SymbolData[index].LastStackMult = 1.0;
   SymbolData[index].StackLastTrailUpdate = false;
   SymbolData[index].LastStackTime = 0;
   SymbolData[index].LastStackSL = 0;
   SymbolData[index].TrailLocked = (LockTrail != LOCK_TRAIL_NONE);
   SymbolData[index].LockBreakEvenPrice = 0;
   SymbolData[index].LockTPReached = false;
   SymbolData[index].LastCandleTime = 0;
   SymbolData[index].ProcessedThisCandle = false;
   SymbolData[index].LastAlertTime = 0;
   SymbolData[index].LastSignal = "";
   SymbolData[index].PreviousMasterSL = 0;
   SymbolData[index].PreviousBasketSL = 0;
   SymbolData[index].MasterSLMoved = false;
   SymbolData[index].BasketSLMoved = false;
   SymbolData[index].TPActivated = false;
   SymbolData[index].InitialTP = 0;
   SymbolData[index].LastGridCheckTime = 0;
   SymbolData[index].StackAlreadyAddedThisUpdate = false;
   SymbolData[index].GridStackAlreadyAddedThisUpdate = false;
   SymbolData[index].MasterTicket = 0;
   SymbolData[index].MasterSL = 0;
   SymbolData[index].MasterEntry = 0;
   SymbolData[index].MasterType = POSITION_TYPE_BUY;
   SymbolData[index].MasterHasValidSL = false;
   SymbolData[index].GridPhase1Active = false;
   SymbolData[index].GridPhase2Active = false;
   SymbolData[index].PendingTrailSL = 0;
   SymbolData[index].HasPendingTrail = false;
   SymbolData[index].PendingTrailMasterMoved = false;
   SymbolData[index].CurrentGridSequence = 0;
   SymbolData[index].LastGridReset = TimeCurrent();
   SymbolData[index].GridStakeMultiplier = 1.0;

// Initialize stack trackers
   SymbolData[index].NonGridStack.Counter = 0;
   SymbolData[index].NonGridStack.LastProcessedCounter = 0;
   SymbolData[index].NonGridStack.SLMovedThisTick = false;
   SymbolData[index].NonGridStack.LastSLMoveTime = 0;
   SymbolData[index].NonGridStack.LastSLPrice = 0;

   SymbolData[index].GridStack.Counter = 0;
   SymbolData[index].GridStack.LastProcessedCounter = 0;
   SymbolData[index].GridStack.SLMovedThisTick = false;
   SymbolData[index].GridStack.LastSLMoveTime = 0;
   SymbolData[index].GridStack.LastSLPrice = 0;

// Initialize other variables
   SymbolData[index].LastTickTime = 0;
   SymbolData[index].LastVWAPUpdate = 0;
   SymbolData[index].NewVWAPHighLowSet = false;
   SymbolData[index].NonGridSLMovedThisTick = false;
   SymbolData[index].GridSLMovedThisTick = false;
   SymbolData[index].BoxHistoryWarmupQueued = false;
   SymbolData[index].BoxHistoryWarmupDone = false;
   SymbolData[index].BoxHistoryWarmupNextAttemptMs = 0;
   SymbolData[index].BoxHistoryWarmupInProgress = false;
   SymbolData[index].BoxHistoryWarmupCursor = 0;
   SymbolData[index].BoxHistoryWarmupBarsToCheck = 0;
   SymbolData[index].BoxHistoryWarmupPrevHigh = 0.0;
   SymbolData[index].BoxHistoryWarmupPrevLow = 0.0;
   SymbolData[index].BoxHistoryWarmupLastTotalBars = 0;

// Initialize Raw Lot Trackers
   SymbolData[index].RawNextGridLot      = 0.0;
   SymbolData[index].LastUsedGridRawLot  = 0.0;
   SymbolData[index].RawNextStackLot     = 0.0;
   SymbolData[index].LastUsedStackRawLot = 0.0;

// Initialize OR Reversal
   SymbolData[index].OR_Active = false;
   SymbolData[index].OR_ExpiryTime = 0;
   SymbolData[index].OR_High = 0;
   SymbolData[index].OR_Low = 0;
   SymbolData[index].OR_WasBullish = false;
   SymbolData[index].OR_BreakoutOccurred = false;
   SymbolData[index].OR_LastCheckedBar = 0;
   SymbolData[index].OR_LastDay = -1;

// Initialize Grid TP Tracking
   SymbolData[index].GridTPHit = false;
   SymbolData[index].GridTPHitPrice = 0;
   SymbolData[index].GridSequenceDepth = 0;

// --- FIX: POPULATE BOX DATA IMMEDIATELY ---
    bool restoredBoxHistory = false;
    if(!lightweightCoordinator)
    {
       if(G_FastChartSwitchMode)
          restoredBoxHistory = LoadBoxHistoryCacheForSymbol(analysisSymbol, index);

       if(restoredBoxHistory)
       {
          SymbolData[index].BoxHistoryWarmupQueued = false;
          SymbolData[index].BoxHistoryWarmupDone = true;
          SymbolData[index].BoxHistoryWarmupNextAttemptMs = 0;
       }
       else
       {
          QueueBoxHistoryWarmup(index, 0);
       }
    }
    else
    {
       SymbolData[index].BoxHistoryWarmupQueued = false;
       SymbolData[index].BoxHistoryWarmupDone = true;
       SymbolData[index].BoxHistoryWarmupNextAttemptMs = 0;
    }
// ------------------------------------------

// Initialize Grid TP Tracking
   SymbolData[index].GridTPHit = false;
   SymbolData[index].GridTPHitPrice = 0;
   SymbolData[index].GridSequenceDepth = 0;
   SymbolData[index].ZoneActive = false;
   SymbolData[index].ZoneTopPrice = 0.0;
   SymbolData[index].ZoneBottomPrice = 0.0;
   SymbolData[index].ZoneSeqCount = 0;
   SymbolData[index].ZoneNextLot = 0.0;
   SymbolData[index].ZoneResolved = false;
   SymbolData[index].BasketStateCount = 0;
   for(int basketStateIndex = 0; basketStateIndex < 100; basketStateIndex++)
      SymbolData[index].BasketStates[basketStateIndex] = NULL;

// --- NEW: INIT RECOVERY ---
   SymbolData[index].AccumulatedPruningLoss = 0.0;
   SymbolData[index].AccumulatedCriticalLoss = 0.0; // <--- Initialize New Bank
   SymbolData[index].CurrentRecoveryPortion = 0.0;
   SymbolData[index].RecoveryIteration = 1;
   SymbolData[index].LastBankReconcileDeal = 0;

    if(!lightweightCoordinator)
       InitFilterTracker(index);
   
   return true;
  }

//+------------------------------------------------------------------+
//| Helper: Brute Force Delete by Prefix                             |
//+------------------------------------------------------------------+
void DeleteObjectsByPrefix(string prefix)
{
   // Loop backwards to safely delete
   int total = ObjectsTotal(0, -1, -1);
   for(int i = total - 1; i >= 0; i--)
   {
      string name = ObjectName(0, i, -1, -1);
      if(StringFind(name, prefix) == 0) // If name STARTS with prefix
      {
         ObjectDelete(0, name);
      }
   }
}

//+------------------------------------------------------------------+
//| Check whether an indicator handle is still shared by another     |
//| active SymbolData slot so releasing it does not break clones.    |
//+------------------------------------------------------------------+
bool MBP_IsIndicatorHandleShared(const int handle, const int skipIndex)
{
   if(handle == INVALID_HANDLE)
      return false;

   int count = ArraySize(SymbolData);
   for(int k = 0; k < count; k++)
   {
      if(k == skipIndex || !SymbolData[k].active)
         continue;
      if(SymbolData[k].ATR_Handle == handle ||
         SymbolData[k].BaseATR_Handle == handle ||
         SymbolData[k].DailyATR_Handle == handle ||
         SymbolData[k].ADX_Handle == handle ||
         SymbolData[k].MA_SL_Handle == handle)
         return true;
      for(int i = 0; i < 5; i++)
      {
         for(int tf = 0; tf < 7; tf++)
         {
            if(SymbolData[k].MA_Handles[i][tf] == handle)
               return true;
         }
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Deinitialize symbol data (Fixed: Native Prefix Deletion)         |
//+------------------------------------------------------------------+
void DeinitializeSymbolData(int index)
{
   // 1. Release Indicators (skip handles still shared with sibling baskets/clones)
   for(int i = 0; i < 5; i++) {
      for(int tf = 0; tf < 7; tf++) {
         int maHandle = SymbolData[index].MA_Handles[i][tf];
         if(maHandle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(maHandle, index))
            IndicatorRelease(maHandle);
         SymbolData[index].MA_Handles[i][tf] = INVALID_HANDLE;
      }
   }
   if(SymbolData[index].ATR_Handle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(SymbolData[index].ATR_Handle, index))
      IndicatorRelease(SymbolData[index].ATR_Handle);
   SymbolData[index].ATR_Handle = INVALID_HANDLE;
   if(SymbolData[index].BaseATR_Handle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(SymbolData[index].BaseATR_Handle, index))
      IndicatorRelease(SymbolData[index].BaseATR_Handle);
   SymbolData[index].BaseATR_Handle = INVALID_HANDLE;
   if(SymbolData[index].DailyATR_Handle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(SymbolData[index].DailyATR_Handle, index))
      IndicatorRelease(SymbolData[index].DailyATR_Handle);
   SymbolData[index].DailyATR_Handle = INVALID_HANDLE;
   if(SymbolData[index].ADX_Handle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(SymbolData[index].ADX_Handle, index))
      IndicatorRelease(SymbolData[index].ADX_Handle);
   SymbolData[index].ADX_Handle = INVALID_HANDLE;
   if(SymbolData[index].MA_SL_Handle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(SymbolData[index].MA_SL_Handle, index))
      IndicatorRelease(SymbolData[index].MA_SL_Handle);
   SymbolData[index].MA_SL_Handle = INVALID_HANDLE;

   // 2. --- CHART CLEANUP ---
   // We only perform visual cleanup if this index corresponds to the chart symbol
   // or if we want to ensure a global wipe of bot objects.
   
   string symbol = SymbolData[index].symbol;
   string execSymbol = GetBaseSymbol(symbol);

   // A. Remove Box Segments (Global objects on the chart)
   // Parameters: ChartID(0), Prefix, SubWindow(-1=All), Type(-1=All)
   ObjectsDeleteAll(0, "BoxSeg_", -1, -1);
   ObjectsDeleteAll(0, "BoxVert_", -1, -1);

   // B. Remove Zone & Grid Lines (Symbol Specific)
   ObjectsDeleteAll(0, "ZoneTop_" + symbol, -1, -1);
   ObjectsDeleteAll(0, "ZoneBot_" + symbol, -1, -1);
   ObjectsDeleteAll(0, "ZoneTop_" + execSymbol, -1, -1);
   ObjectsDeleteAll(0, "ZoneBot_" + execSymbol, -1, -1);
   
   ObjectsDeleteAll(0, "Grid_NextLevel_", -1, -1); 

   // C. Remove OR Reversal Lines
   ObjectsDeleteAll(0, "OR_High_", -1, -1);
   ObjectsDeleteAll(0, "OR_Low_", -1, -1);

   // D. Remove News & GUI
   ObjectsDeleteAll(0, "NewsLine_", -1, -1);
   ObjectsDeleteAll(0, "NewsPaint_", -1, -1);
   ObjectsDeleteAll(0, "MAN_", -1, -1);
   ObjectsDeleteAll(0, BTN_PREFIX_LIST, -1, -1);

   // E. BUG-B3 FIX: Free heap-allocated basket states to prevent memory leaks
   for(int bs = 0; bs < SymbolData[index].BasketStateCount; bs++)
   {
      if(SymbolData[index].BasketStates[bs] != NULL)
      {
         delete SymbolData[index].BasketStates[bs];
         SymbolData[index].BasketStates[bs] = NULL;
      }
   }
   SymbolData[index].BasketStateCount = 0;

   // 3. Force Redraw
   ChartRedraw(0);
}

//+------------------------------------------------------------------+
//| Update VWAP for symbol (Optimized: Incremental State Machine)    |
//| Matches "Assistant.mq5" Logic exactly                            |
//+------------------------------------------------------------------+
void UpdateVWAP(int symbolIndex)
{
   // Use 'idx' to access the specific symbol's DataMode
   // Get Bar 0 (Live) through the managed-series getters.
   double close0 = GetClose(symbolIndex, 0);
   double high0  = GetHigh(symbolIndex, 0);
   double low0   = GetLow(symbolIndex, 0);
   
   // Volume is trickier; use the resolved index for custom series.
   long   vol0   = GetManagedVolume(symbolIndex, 0);
   
   string symbol = SymbolData[symbolIndex].symbol;
   datetime current_time = TimeCurrent();
   
   // Prepare Prices
   double price1 = 0, price3 = 0;
   switch(VWAP1_PriceSource) { 
      case PRICE_TYPICAL: price1 = (high0+low0+close0)/3.0; break; 
      default: price1 = close0;
   }
   switch(VWAP3_PriceSource) { 
      case PRICE_TYPICAL: price3 = (high0+low0+close0)/3.0; break;
      default: price3 = close0; 
   }

   // ---------------------------------------------------
   // VWAP 1 (Daily) & VWAP 3 (Session) - Standard Logic
   // ---------------------------------------------------
   if(NeedVWAP1Runtime()) {
      if(CheckVWAPReset(current_time, SymbolData[symbolIndex].VWAP1, 1))
         ResetVWAPData(SymbolData[symbolIndex].VWAP1, current_time, 1);
      CalculateVWAPValue(price1, vol0, SymbolData[symbolIndex].VWAP1);
   }
   if(NeedVWAP3Runtime()) {
       if(CheckVWAPReset(current_time, SymbolData[symbolIndex].VWAP3, 3))
         ResetVWAPData(SymbolData[symbolIndex].VWAP3, current_time, 3);
      CalculateVWAPValue(price3, vol0, SymbolData[symbolIndex].VWAP3);
   }

   // -----------------------------------------------------------------
   // VWAP 2: OPTIMIZED DYNAMIC LOGIC (Matches Assistant.mq5)
   // -----------------------------------------------------------------
   if(NeedVWAP2Runtime())
   {
      double c1 = GetClose(symbolIndex, 1);
      double h1 = GetHigh(symbolIndex, 1);
      double l1 = GetLow(symbolIndex, 1);
      long   v1 = GetManagedVolume(symbolIndex, 1);
         
       // A. Check for New Bar or Uninitialized State
      datetime barTime = GetTime(symbolIndex, 0);
      bool isNewBar = (barTime != SymbolData[symbolIndex].LastVWAPUpdate);
      
      if(!SymbolData[symbolIndex].VWAP2_High.Initialized || !SymbolData[symbolIndex].VWAP2_Low.Initialized) {
         // Force full recalculation from history if not ready
         BackfillVWAPState(symbolIndex);
         SymbolData[symbolIndex].LastVWAPUpdate = barTime;
         SyncSharedSymbolRuntimeToBasketClones(symbolIndex);
         return; // Backfill handles the current state
      }

      // B. Handle New Bar Event (Commit Bar 1 to History)
      if(isNewBar)
      {
         double p1 = 0; 
         
         // --- HIGH VWAP COMMIT (Bar 1) ---
         // 1. Check Breakout on Bar 1
         bool resetH = false;
         if(SymbolData[symbolIndex].VWAP2_High.CumulativeVolume > 0) {
            double prevVWAP = SymbolData[symbolIndex].VWAP2_High.CumulativePV / SymbolData[symbolIndex].VWAP2_High.CumulativeVolume;
            if(c1 > prevVWAP) resetH = true;
         }
         
         if(resetH) {
            SymbolData[symbolIndex].VWAP2_High.CumulativePV = 0;
            SymbolData[symbolIndex].VWAP2_High.CumulativeVolume = 0;
            SymbolData[symbolIndex].VWAP2_High.SessionHigh = -DBL_MAX; // Reset Extreme
         }
         
         // 2. Update Extreme
         if(h1 > SymbolData[symbolIndex].VWAP2_High.SessionHigh) 
            SymbolData[symbolIndex].VWAP2_High.SessionHigh = h1;
            
         // 3. Accumulate Bar 1
         switch(VH_Source) {
            case PRICE_HIGH: p1 = h1; break;
            case PRICE_LOW:  p1 = l1; break;
            case PRICE_CLOSE:p1 = c1; break;
            default:         p1 = (h1+l1+c1)/3.0;
         }
         SymbolData[symbolIndex].VWAP2_High.CumulativePV += p1 * (double)v1;
         SymbolData[symbolIndex].VWAP2_High.CumulativeVolume += (double)v1;


         // --- LOW VWAP COMMIT (Bar 1) ---
         // 1. Check Breakout on Bar 1
         bool resetL = false;
         if(SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume > 0) {
            double prevVWAP = SymbolData[symbolIndex].VWAP2_Low.CumulativePV / SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume;
            if(c1 < prevVWAP) resetL = true;
         }
         
         if(resetL) {
            SymbolData[symbolIndex].VWAP2_Low.CumulativePV = 0;
            SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume = 0;
            SymbolData[symbolIndex].VWAP2_Low.SessionLow = DBL_MAX; // Reset Extreme
         }
         
         // 2. Update Extreme
         if(l1 < SymbolData[symbolIndex].VWAP2_Low.SessionLow) 
            SymbolData[symbolIndex].VWAP2_Low.SessionLow = l1;
            
         // 3. Accumulate Bar 1
         switch(VL_Source) {
            case PRICE_HIGH: p1 = h1; break;
            case PRICE_LOW:  p1 = l1; break;
            case PRICE_CLOSE:p1 = c1; break;
            default:         p1 = (h1+l1+c1)/3.0;
         }
         SymbolData[symbolIndex].VWAP2_Low.CumulativePV += p1 * (double)v1;
         SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume += (double)v1;
         
         // Update Timestamp
         SymbolData[symbolIndex].LastVWAPUpdate = barTime;
      }

      // C. Calculate LIVE Value (Bar 0) - Without Committing State
      // We take the committed state and add Bar 0 temporarily
      
      // -- High Live --
      double liveH_Ext = MathMax(high0, SymbolData[symbolIndex].VWAP2_High.SessionHigh);
      double liveH_P   = 0;
      switch(VH_Source) {
         case PRICE_HIGH: liveH_P = high0; break;
         case PRICE_LOW:  liveH_P = low0; break;
         case PRICE_CLOSE:liveH_P = close0; break;
         default:         liveH_P = (high0+low0+close0)/3.0;
      }
      double liveH_PV  = SymbolData[symbolIndex].VWAP2_High.CumulativePV + (liveH_P * (double)vol0);
      double liveH_Vol = SymbolData[symbolIndex].VWAP2_High.CumulativeVolume + (double)vol0;
      
      if(liveH_Vol > 0) SymbolData[symbolIndex].VWAP2_High.Value = liveH_PV / liveH_Vol;
      else              SymbolData[symbolIndex].VWAP2_High.Value = liveH_P;

      // -- Low Live --
      double liveL_Ext = MathMin(low0, SymbolData[symbolIndex].VWAP2_Low.SessionLow);
      double liveL_P   = 0;
      switch(VL_Source) {
         case PRICE_HIGH: liveL_P = high0; break;
         case PRICE_LOW:  liveL_P = low0; break;
         case PRICE_CLOSE:liveL_P = close0; break;
         default:         liveL_P = (high0+low0+close0)/3.0;
      }
      double liveL_PV  = SymbolData[symbolIndex].VWAP2_Low.CumulativePV + (liveL_P * (double)vol0);
      double liveL_Vol = SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume + (double)vol0;
      
      if(liveL_Vol > 0) SymbolData[symbolIndex].VWAP2_Low.Value = liveL_PV / liveL_Vol;
      else              SymbolData[symbolIndex].VWAP2_Low.Value = liveL_P;
   }

   SyncSharedSymbolRuntimeToBasketClones(symbolIndex);
}

//+------------------------------------------------------------------+
//| Backfill VWAP State (Runs once on Init)                          |
//+------------------------------------------------------------------+
void BackfillVWAPState(int symbolIndex)
{
   string symbol = SymbolData[symbolIndex].symbol;
   
   // 1. Reset State
   SymbolData[symbolIndex].VWAP2_High.CumulativePV = 0;
   SymbolData[symbolIndex].VWAP2_High.CumulativeVolume = 0;
   SymbolData[symbolIndex].VWAP2_High.SessionHigh = -DBL_MAX;
   SymbolData[symbolIndex].VWAP2_High.Initialized = true;

   SymbolData[symbolIndex].VWAP2_Low.CumulativePV = 0;
   SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume = 0;
   SymbolData[symbolIndex].VWAP2_Low.SessionLow = DBL_MAX;
   SymbolData[symbolIndex].VWAP2_Low.Initialized = true;

   // 2. Determine Lookback (Start of today or Max 1000 bars)
   ENUM_TIMEFRAMES seriesTF = GetManagedSeriesTimeframe(symbolIndex);
   int totalBars = iBars(symbol, seriesTF);
   if(totalBars < 2)
      return;

   int startIdx = MathMin(1000, totalBars - 1);
   
   // Optional: Align to start of day if preferred; keep a broad history window.
   
   // 3. Forward Loop to build state up to Bar 1
   for(int k = startIdx; k >= 1; k--)
   {
      double c = GetClose(symbolIndex, k); // Uses Smart Getter
      double h = GetHigh(symbolIndex, k);
      double l = GetLow(symbolIndex, k);
      long   v = GetManagedVolume(symbolIndex, k);
      
      // --- HIGH LOGIC ---
      bool resetH = false;
      if(SymbolData[symbolIndex].VWAP2_High.CumulativeVolume > 0) {
         double prevVWAP = SymbolData[symbolIndex].VWAP2_High.CumulativePV / SymbolData[symbolIndex].VWAP2_High.CumulativeVolume;
         if(c > prevVWAP) resetH = true;
      }
      
      if(resetH) {
         SymbolData[symbolIndex].VWAP2_High.CumulativePV = 0;
         SymbolData[symbolIndex].VWAP2_High.CumulativeVolume = 0;
         SymbolData[symbolIndex].VWAP2_High.SessionHigh = -DBL_MAX;
      }
      
      if(h > SymbolData[symbolIndex].VWAP2_High.SessionHigh) 
         SymbolData[symbolIndex].VWAP2_High.SessionHigh = h;
         
      double pH = 0;
      switch(VH_Source) {
         case PRICE_HIGH: pH = h; break;
         case PRICE_LOW:  pH = l; break;
         case PRICE_CLOSE:pH = c; break;
         default:         pH = (h+l+c)/3.0;
      }
      SymbolData[symbolIndex].VWAP2_High.CumulativePV += pH * (double)v;
      SymbolData[symbolIndex].VWAP2_High.CumulativeVolume += (double)v;

      // --- LOW LOGIC ---
      bool resetL = false;
      if(SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume > 0) {
         double prevVWAP = SymbolData[symbolIndex].VWAP2_Low.CumulativePV / SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume;
         if(c < prevVWAP) resetL = true;
      }
      
      if(resetL) {
         SymbolData[symbolIndex].VWAP2_Low.CumulativePV = 0;
         SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume = 0;
         SymbolData[symbolIndex].VWAP2_Low.SessionLow = DBL_MAX;
      }
      
      if(l < SymbolData[symbolIndex].VWAP2_Low.SessionLow) 
         SymbolData[symbolIndex].VWAP2_Low.SessionLow = l;
         
      double pL = 0;
      switch(VL_Source) {
         case PRICE_HIGH: pL = h; break;
         case PRICE_LOW:  pL = l; break;
         case PRICE_CLOSE:pL = c; break;
         default:         pL = (h+l+c)/3.0;
      }
      SymbolData[symbolIndex].VWAP2_Low.CumulativePV += pL * (double)v;
      SymbolData[symbolIndex].VWAP2_Low.CumulativeVolume += (double)v;
   }
}

//+------------------------------------------------------------------+
//| Calculate VWAP value                                             |
//+------------------------------------------------------------------+
double CalculateVWAPValue(double price, long volume, SVWAPData &vwap_data)
  {
   if(volume <= 0)
      return vwap_data.Value;

   vwap_data.CumulativePV += price * (double)volume;
   vwap_data.CumulativeVolume += (double)volume;

   if(vwap_data.CumulativeVolume > 0)
      vwap_data.Value = vwap_data.CumulativePV / vwap_data.CumulativeVolume;

   return vwap_data.Value;
  }

//+------------------------------------------------------------------+
//| Check VWAP reset conditions                                      |
//+------------------------------------------------------------------+
bool CheckVWAPReset(datetime current_time, SVWAPData &vwap_data, int vwap_type, double current_high = 0, double current_low = 0)
  {
   MqlDateTime current_ny, last_ny;
   ConvertToNYTime(current_time, current_ny);

   if(vwap_data.LastResetTime > 0)
      ConvertToNYTime(vwap_data.LastResetTime, last_ny);
   else
      return true; // First time initialization

   switch(vwap_type)
     {
      case 1: // VWAP1 - Continuous, resets at specified NY time
        {
         // Check if reset hour passed
         bool reset_condition = false;

         // If current time is at or after reset time, and last reset was before reset time
         if(current_ny.hour == VWAP1_ResetHour && current_ny.min >= VWAP1_ResetMinute)
           {
            if(last_ny.hour < VWAP1_ResetHour ||
               (last_ny.hour == VWAP1_ResetHour && last_ny.min < VWAP1_ResetMinute))
              {
               reset_condition = true;
              }
           }
         // If current time is after reset hour (next hour)
         else
            if(current_ny.hour > VWAP1_ResetHour)
              {
               if(last_ny.hour <= VWAP1_ResetHour)
                 {
                  reset_condition = true;
                 }
              }

         return reset_condition;
        }

      case 2: // VWAP2 - Anchored to daily high/low
        {
         // Reset at start of NY trading day (assume 00:00 NY time)
         return (current_ny.day != last_ny.day);
        }

      case 3: // VWAP3 - Session VWAP starting at specified time
        {
         // Check if we're in a new session (start time has passed since last reset)
         if(current_ny.hour == VWAP3_StartHour && current_ny.min >= VWAP3_StartMinute)
           {
            if(last_ny.hour < VWAP3_StartHour ||
               (last_ny.hour == VWAP3_StartHour && last_ny.min < VWAP3_StartMinute))
              {
               return true;
              }
           }
         return false;
        }
     }

   return false;
  }

//+------------------------------------------------------------------+
//| Reset VWAP data                                                  |
//+------------------------------------------------------------------+
void ResetVWAPData(SVWAPData &vwap_data, datetime current_time, int vwap_type, double current_high = 0, double current_low = 0)
  {
   vwap_data.CumulativePV = 0;
   vwap_data.CumulativeVolume = 0;
   vwap_data.Value = 0;
   vwap_data.LastResetTime = current_time;
   vwap_data.StartTime = current_time;
   vwap_data.Initialized = true;

   if(vwap_type == 2) // VWAP2 - anchored
     {
      vwap_data.SessionHigh = current_high;
      vwap_data.SessionLow = current_low;
     }
  }

//+------------------------------------------------------------------+
//| Helper: Check for Fractal High (Bar i is higher than neighbors)  |
//+------------------------------------------------------------------+
bool IsFractalHigh(string symbol, int i)
{
   // Needs valid neighbors (i+1 and i-1)
   // Since we scan pBar > currentIdx (where currentIdx=0), i is at least 1.
   double h = iHigh(symbol, PERIOD_CURRENT, i);
   double hL = iHigh(symbol, PERIOD_CURRENT, i+1);
   double hR = iHigh(symbol, PERIOD_CURRENT, i-1);
   return (h > hL && h > hR);
}

//+------------------------------------------------------------------+
//| Helper: Check for Fractal Low (Bar i is lower than neighbors)    |
//+------------------------------------------------------------------+
bool IsFractalLow(string symbol, int i)
{
   double l = iLow(symbol, PERIOD_CURRENT, i);
   double lL = iLow(symbol, PERIOD_CURRENT, i+1);
   double lR = iLow(symbol, PERIOD_CURRENT, i-1);
   return (l < lL && l < lR);
}

//+------------------------------------------------------------------+
//| Helper: Check if a specific bar is a valid Pivot (High/Low)      |
//| Includes a right-side check to prevent unstable trend steps      |
//+------------------------------------------------------------------+
bool IsPivotRateBar(const MqlRates &rates[], const int totalBars,
                    const int barIndex, const bool isHigh, const int lookback)
{
   // Only accept a pivot after all of its newer comparison bars are closed.
   // Shift zero is still forming and must never make a confirmed level move.
   if(barIndex <= lookback || barIndex + lookback >= totalBars || barIndex < 1)
      return false;

   // 1. Pivot Value Candidate
   double pivotVal = isHigh ? rates[barIndex].high : rates[barIndex].low;

   // 2. Left Side Check (Older bars)
   for(int i = 1; i <= lookback; i++)
   {
      double neighbor = isHigh ? rates[barIndex + i].high : rates[barIndex + i].low;
      
      if(isHigh && neighbor >= pivotVal) return false; // Not a high
      if(!isHigh && neighbor <= pivotVal) return false; // Not a low
   }

   // 3. Right Side Check (Newer bars)
   for(int i = 1; i <= lookback; i++)
   {
      int checkIndex = barIndex - i;
      if(checkIndex <= 0) return false;

      double neighbor = isHigh ? rates[checkIndex].high : rates[checkIndex].low;
      
      if(isHigh && neighbor > pivotVal) return false; // Newer bar is higher
      if(!isHigh && neighbor < pivotVal) return false; // Newer bar is lower
   }

   return true;
}

//+------------------------------------------------------------------+
//| Update box levels (Seamless Visuals + User Selectable Breakout)  |
//+------------------------------------------------------------------+
bool BoxExpectedTimeContains(const datetime &times[], const int count, const datetime value)
{
   int lo = 0, hi = count - 1;
   while(lo <= hi)
   {
      int mid = lo + (hi - lo) / 2;
      if(times[mid] == value) return true;
      if(times[mid] < value) lo = mid + 1;
      else hi = mid - 1;
   }
   return false;
}

void PruneStaleBoxObjects(const long chartID,
                          const datetime &highTimes[], const int highCount,
                          const datetime &lowTimes[], const int lowCount,
                          const datetime &verticalTimes[], const int verticalCount)
{
   int total = ObjectsTotal(chartID, 0, -1);
   for(int i = total - 1; i >= 0; --i)
   {
      string name = ObjectName(chartID, i, 0, -1);
      if(StringFind(name, "BoxSeg_H_") == 0 && name != "BoxSeg_H_Live")
      {
         datetime key = (datetime)StringToInteger(StringSubstr(name, StringLen("BoxSeg_H_")));
         if(!BoxExpectedTimeContains(highTimes, highCount, key)) ObjectDelete(chartID, name);
      }
      else if(StringFind(name, "BoxSeg_L_") == 0 && name != "BoxSeg_L_Live")
      {
         datetime key = (datetime)StringToInteger(StringSubstr(name, StringLen("BoxSeg_L_")));
         if(!BoxExpectedTimeContains(lowTimes, lowCount, key)) ObjectDelete(chartID, name);
      }
      else if(StringFind(name, "BoxVert_H_") == 0)
      {
         datetime key = (datetime)StringToInteger(StringSubstr(name, StringLen("BoxVert_H_")));
         if(!BoxExpectedTimeContains(verticalTimes, verticalCount, key)) ObjectDelete(chartID, name);
      }
      else if(StringFind(name, "BoxVert_L_") == 0)
      {
         datetime key = (datetime)StringToInteger(StringSubstr(name, StringLen("BoxVert_L_")));
         if(!BoxExpectedTimeContains(verticalTimes, verticalCount, key)) ObjectDelete(chartID, name);
      }
   }
}

void UpdateBoxLevelsForChart(int symbolIndex,
                             const long chartID,
                             string sourceSymbol = "",
                             ENUM_TIMEFRAMES sourcePeriod = PERIOD_CURRENT,
                             const bool forceRefresh = false)
{
   string symbol = (sourceSymbol == "") ? SymbolData[symbolIndex].symbol : sourceSymbol;
   if(sourcePeriod == PERIOD_CURRENT)
      sourcePeriod = (chartID != 0) ? PERIOD_M1 : (ENUM_TIMEFRAMES)ChartPeriod(0);

   int historyDepth = BoxLines_History;
   int lookback = (InpEnableShadowMaster && SymbolData[symbolIndex].Dyn_Box_Lookback > 0) ? SymbolData[symbolIndex].Dyn_Box_Lookback : G_Box_Lookback;
   bool drawOnChart = ShowBoxLines &&
                      ((chartID > 0) || (chartID == 0 &&
                       (symbol == _Symbol || GetBaseSymbol(symbol) == _Symbol)));
   static string lastRenderedSymbol[256];
   static datetime lastRenderedBar[256];
   static long lastRenderedChart[256];
   static int lastRenderedPeriod[256];
   static int lastRenderedDepth[256];
   static int lastRenderedLookback[256];
   static int lastRenderedBreakout[256];
   static int lastRenderedFirstVisible[256];
   static int lastRenderedVisibleBars[256];
   int curFirstVisible = 0;
   int curVisibleBars = 0;
   if(drawOnChart)
   {
      curFirstVisible = (int)ChartGetInteger(chartID, CHART_FIRST_VISIBLE_BAR);
      curVisibleBars = (int)ChartGetInteger(chartID, CHART_VISIBLE_BARS);
   }
   bool viewportChanged = (drawOnChart && symbolIndex < ArraySize(lastRenderedFirstVisible) &&
                           (MathAbs(curFirstVisible - lastRenderedFirstVisible[symbolIndex]) > 15 ||
                            MathAbs(curVisibleBars - lastRenderedVisibleBars[symbolIndex]) > 15));
   datetime currentBarTime = iTime(symbol, sourcePeriod, 0);
   if(!drawOnChart && symbolIndex < ArraySize(lastRenderedBar))
      lastRenderedBar[symbolIndex] = 0;
   if(!forceRefresh && !viewportChanged && drawOnChart && symbolIndex < ArraySize(lastRenderedBar) &&
      currentBarTime > 0 && lastRenderedSymbol[symbolIndex] == symbol &&
      lastRenderedBar[symbolIndex] == currentBarTime &&
      lastRenderedChart[symbolIndex] == chartID &&
      lastRenderedPeriod[symbolIndex] == (int)sourcePeriod &&
      lastRenderedDepth[symbolIndex] == historyDepth &&
      lastRenderedLookback[symbolIndex] == lookback &&
      lastRenderedBreakout[symbolIndex] == (int)BoxBreakoutMethod)
      return;

   int totalBars = iBars(symbol, sourcePeriod);

   // Safety check for data availability, but clamp to whatever the chart has loaded.
   if(totalBars <= lookback + 2)
      return;

   int maxDrawableHistory = totalBars - lookback - 2;
   if(maxDrawableHistory < 1)
      return;

   if(historyDepth > maxDrawableHistory)
      historyDepth = maxDrawableHistory;

   // Include older bars needed by the pivot search, but fetch the history in
   // one operation. Repeated iHigh/iLow/iClose calls inside a 2,000-bar loop
   // caused avoidable series synchronization and made the visual refresh
   // both expensive and sensitive to a still-forming bar.
   int ratesRequested = (int)MathMin(totalBars, historyDepth + 200 + lookback + 2);
   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   int ratesCopied = CopyRates(symbol, sourcePeriod, 0, ratesRequested, rates);
   if(ratesCopied < historyDepth + 1)
      return;
   totalBars = ratesCopied;
   if(historyDepth > totalBars - lookback - 2)
      historyDepth = totalBars - lookback - 2;
   if(historyDepth < 1)
      return;

   int drawOldestBar = historyDepth;
   int drawNewestBar = 1;
   if(drawOnChart)
   {
      int visBars = (curVisibleBars > 0) ? curVisibleBars : 200;
      int firstVis = (curFirstVisible > 0) ? curFirstVisible : visBars;
      const int visMargin = 40;
      drawOldestBar = (int)MathMin(historyDepth, firstVis + visMargin);
      drawNewestBar = (int)MathMax(1, firstVis - visBars - visMargin);
      if(drawOldestBar - drawNewestBar > 400)
         drawOldestBar = MathMin(historyDepth, drawNewestBar + 400);
      if(drawOldestBar < drawNewestBar)
         drawOldestBar = drawNewestBar;
   }

   // --- TEMPORARY STORAGE ---
   double tempHighs[];
   double tempLows[];
   ArrayResize(tempHighs, historyDepth + 1);
   ArrayResize(tempLows, historyDepth + 1);
   int tempHighCount = 0;
   int tempLowCount = 0;

   // --- INITIAL STATE ---
   double activeHighLine = rates[historyDepth].high;
   double activeLowLine  = rates[historyDepth].low;
   int periodSeconds = PeriodSeconds(sourcePeriod);
   if(periodSeconds <= 0)
      periodSeconds = 60;
   
   // Visual Trackers
   double drawHighVal = activeHighLine;
   double drawLowVal  = activeLowLine;
   datetime drawStartH = rates[historyDepth].time;
   datetime drawStartL = rates[historyDepth].time;
   int drawStartHBar = historyDepth;
   int drawStartLBar = historyDepth;
   datetime expectedHighTimes[], expectedLowTimes[], expectedVerticalTimes[];
   int expectedHighCount = 0, expectedLowCount = 0, expectedVerticalCount = 0;
   ArrayResize(expectedHighTimes, historyDepth + 2);
   ArrayResize(expectedLowTimes, historyDepth + 2);
   ArrayResize(expectedVerticalTimes, historyDepth * 2 + 4);
   int segCountH = 0;
   int segCountL = 0;
   // =================================================================
   // 1. MAIN LOGIC LOOP (PAST -> PRESENT -> LIVE)
   // =================================================================
   for(int i = historyDepth; i >= 1; i--)
   {
      // A. GET DATA FOR THIS BAR
      double currClose = rates[i].close;
      double currHigh  = rates[i].high;
      double currLow   = rates[i].low;
      datetime currTime = rates[i].time;

      // ----------------------------------------------------------------
      // B. DETERMINE BREAKOUT PRICES (NEW FEATURE)
      // ----------------------------------------------------------------
      double priceToCheckHigh;
      double priceToCheckLow;

      if(BoxBreakoutMethod == BOX_BREAK_CLOSE)
      {
         // Standard: Candle body must close outside
         priceToCheckHigh = currClose;
         priceToCheckLow  = currClose;
      }
      else
      {
         // Wick: Just the High/Low touching the level triggers expansion
         priceToCheckHigh = currHigh;
         priceToCheckLow  = currLow;
      }

      // ----------------------------------------------------------------
      // C. APPLY "EXPAND & SNAP" LOGIC
      // ----------------------------------------------------------------
      
      // --- CHECK HIGH LINE ---
      if(priceToCheckHigh > activeHighLine)
      {
         activeHighLine = currHigh; // Always expand to the absolute High
         
         // Snap the Low Line to the last valid Pivot Low
         for(int k=1; k<200; k++) {
            if(IsPivotRateBar(rates, totalBars, i+k, false, lookback)) {
               activeLowLine = rates[i+k].low;
               break;
            }
         }
      }

      // --- CHECK LOW LINE ---
      if(priceToCheckLow < activeLowLine)
      {
         activeLowLine = currLow; // Always expand to the absolute Low
         
         // Snap the High Line to the last valid Pivot High
         for(int k=1; k<200; k++) {
             if(IsPivotRateBar(rates, totalBars, i+k, true, lookback)) {
               activeHighLine = rates[i+k].high;
               break;
            }
         }
      }

      // =================================================================
      // D. DRAWING LOGIC (Seamless Visuals)
      // =================================================================
      if(drawOnChart)
      {
         // --- DRAW HIGH SEGMENTS ---
         if(activeHighLine != drawHighVal)
         {
            if(drawStartHBar >= drawNewestBar && i <= drawOldestBar)
            {
               datetime endTime = currTime;
               string segNameH = "BoxSeg_H_" + IntegerToString((long)drawStartH);
               DrawSteplineSegmentOnChart(chartID, segNameH, drawStartH, endTime, drawHighVal, BoxLines_ColorHigh);
               expectedHighTimes[expectedHighCount++] = drawStartH;
            }

            if(i <= drawOldestBar && i >= drawNewestBar)
            {
               string vertNameH = "BoxVert_H_" + IntegerToString((long)currTime);
               DrawVerticalSegmentOnChart(chartID, vertNameH, currTime, drawHighVal, activeHighLine, BoxLines_ColorHigh);
               expectedVerticalTimes[expectedVerticalCount++] = currTime;
            }
            drawHighVal = activeHighLine;
            drawStartH  = currTime;
            drawStartHBar = i;
            segCountH++;
         }

         // --- DRAW LOW SEGMENTS ---
         if(activeLowLine != drawLowVal)
         {
            if(drawLowVal < 999999 && drawStartLBar >= drawNewestBar && i <= drawOldestBar)
            {
               datetime endTime = currTime;
               string segNameL = "BoxSeg_L_" + IntegerToString((long)drawStartL);
               DrawSteplineSegmentOnChart(chartID, segNameL, drawStartL, endTime, drawLowVal, BoxLines_ColorLow);
               expectedLowTimes[expectedLowCount++] = drawStartL;
            }

            if(drawLowVal < 999999 && activeLowLine < 999999 && i <= drawOldestBar && i >= drawNewestBar)
            {
               string vertNameL = "BoxVert_L_" + IntegerToString((long)currTime);
               DrawVerticalSegmentOnChart(chartID, vertNameL, currTime, drawLowVal, activeLowLine, BoxLines_ColorLow);
               expectedVerticalTimes[expectedVerticalCount++] = currTime;
            }

            drawLowVal = activeLowLine;
            drawStartL = currTime;
            drawStartLBar = i;
            segCountL++;
         }
      }

      // =================================================================
      // E. STORE DATA (CONDENSED SEGMENTS ONLY)
      // =================================================================
      
      // Highs
      if(tempHighCount == 0 || activeHighLine != tempHighs[tempHighCount - 1])
      {
         tempHighs[tempHighCount++] = activeHighLine;
      }

      // Lows
      if(tempLowCount == 0 || activeLowLine != tempLows[tempLowCount - 1])
      {
         tempLows[tempLowCount++] = activeLowLine;
      }
   }

   if(drawOnChart)
   {
      datetime liveStart = rates[1].time;
      datetime liveEnd = rates[0].time + periodSeconds;
      if(liveEnd <= liveStart)
         liveEnd = liveStart + periodSeconds;
      DrawSteplineSegmentOnChart(chartID, "BoxSeg_H_Live", drawStartH, liveEnd,
                                 drawHighVal, BoxLines_ColorHigh);
      if(drawLowVal < 999999)
         DrawSteplineSegmentOnChart(chartID, "BoxSeg_L_Live", drawStartL, liveEnd,
                                    drawLowVal, BoxLines_ColorLow);
   }

   // =================================================================
   // 2. POPULATE MAIN ARRAYS FOR EA (Newest -> [0])
   // =================================================================
   
   SymbolData[symbolIndex].BoxHighCount = MathMin(tempHighCount, 100);
   for(int k = 0; k < SymbolData[symbolIndex].BoxHighCount; k++)
   {
      int reverseIdx = tempHighCount - 1 - k;
      SymbolData[symbolIndex].BoxHigh[k] = tempHighs[reverseIdx];
   }

   SymbolData[symbolIndex].BoxLowCount = MathMin(tempLowCount, 100);
   for(int k = 0; k < SymbolData[symbolIndex].BoxLowCount; k++)
   {
      int reverseIdx = tempLowCount - 1 - k;
      SymbolData[symbolIndex].BoxLow[k] = tempLows[reverseIdx];
   }
   
   if(drawOnChart)
   {
      // Recalculation can change historical pivot boundaries. Keep valid
      // segments and remove orphaned objects so each refresh represents one
      // current S/R ladder rather than accumulating old boundaries.
      ArrayResize(expectedHighTimes, expectedHighCount);
      ArrayResize(expectedLowTimes, expectedLowCount);
      ArrayResize(expectedVerticalTimes, expectedVerticalCount);
      ArraySort(expectedHighTimes);
      ArraySort(expectedLowTimes);
      ArraySort(expectedVerticalTimes);
      PruneStaleBoxObjects(chartID, expectedHighTimes, expectedHighCount,
                           expectedLowTimes, expectedLowCount,
                           expectedVerticalTimes, expectedVerticalCount);
      ObjectDelete(chartID, "BoxLine_H_Live");
      ObjectDelete(chartID, "BoxLine_L_Live");
      RequestChartRedraw(chartID);
      if(symbolIndex < ArraySize(lastRenderedBar))
      {
         lastRenderedSymbol[symbolIndex] = symbol;
         lastRenderedBar[symbolIndex] = currentBarTime;
         lastRenderedChart[symbolIndex] = chartID;
         lastRenderedPeriod[symbolIndex] = (int)sourcePeriod;
         lastRenderedDepth[symbolIndex] = historyDepth;
         lastRenderedLookback[symbolIndex] = lookback;
         lastRenderedBreakout[symbolIndex] = (int)BoxBreakoutMethod;
         lastRenderedFirstVisible[symbolIndex] = curFirstVisible;
         lastRenderedVisibleBars[symbolIndex] = curVisibleBars;
      }
   }

   SyncSharedSymbolRuntimeToBasketClones(symbolIndex);

   bool hasBoxHistory = (SymbolData[symbolIndex].BoxHighCount > 0 || SymbolData[symbolIndex].BoxLowCount > 0);
   if(hasBoxHistory)
     {
      SymbolData[symbolIndex].BoxHistoryWarmupQueued = false;
      SymbolData[symbolIndex].BoxHistoryWarmupDone = true;
      SymbolData[symbolIndex].BoxHistoryWarmupNextAttemptMs = 0;
     }
}

void UpdateBoxLevels(int symbolIndex)
{
   string visSym = SymbolData[symbolIndex].symbol;
   ENUM_TIMEFRAMES visPeriod = GetManagedSeriesTimeframe(symbolIndex);
   long visChartId = MBP_ResolveWorkerVisualChartId(symbolIndex, visSym, visPeriod);
   UpdateBoxLevelsForChart(symbolIndex, visChartId, visSym, visPeriod);
}

void RefreshCurrentChartBoxLines(const bool force = false)
{
   if(IsParallelCoordinatorMode())
      return;

   int symbolIndex = ResolveDashboardHostFocusSymbolIndex(_Symbol);
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;

   if(!SymbolData[symbolIndex].active)
      return;

   static string lastChartSymbol = "";
   static string lastFocusSymbol = "";
   static uint lastRefreshMs = 0;
   string focusSymbol = SymbolData[symbolIndex].symbol;
   bool symbolChanged = (lastChartSymbol != _Symbol || lastFocusSymbol != focusSymbol);
   uint now = GetTickCount();

   if(!force && !symbolChanged && (now - lastRefreshMs) < 500)
      return;

   lastChartSymbol = _Symbol;
   lastFocusSymbol = focusSymbol;
   lastRefreshMs = now;
   static bool guideReady=false;
   if(RiskMode==RISK_MODE_GRID && (force || symbolChanged || !guideReady || G_GridGuideDirty))
   {
      guideReady=RefreshGridGuide(symbolIndex);
      G_GridGuideDirty=false;
   }
   string visSym = focusSymbol;
   ENUM_TIMEFRAMES visPeriod = GetManagedSeriesTimeframe(symbolIndex);
   long visChartId = MBP_ResolveWorkerVisualChartId(symbolIndex, visSym, visPeriod);
   if(visChartId < 0)
      return;
   if(G_IS_DEINIT || !ShowBoxLines)
   {
      if(force || symbolChanged || G_IS_DEINIT) DeleteBoxObjectsForChart(visChartId);
      return;
   }
   UpdateBoxLevelsForChart(symbolIndex, visChartId, visSym, visPeriod, force || symbolChanged);
}
   
//+------------------------------------------------------------------+
//| Backfill Box History (Safe Version)                              |
//+------------------------------------------------------------------+
void BackfillBoxHistory(int symbolIndex)
  {
   string symbol = SymbolData[symbolIndex].symbol;

   ENUM_TIMEFRAMES boxTF = GetManagedSeriesTimeframe(symbolIndex);
   int totalBars = iBars(symbol, boxTF);
   if(totalBars < G_Box_Lookback + 5)
     {
      SymbolData[symbolIndex].BoxHistoryWarmupInProgress = false;
      QueueBoxHistoryWarmup(symbolIndex, 1000);
      return;
      }

   int barsToCheck = 500;
   if(barsToCheck > totalBars - 2)
      barsToCheck = totalBars - 2;
   if(barsToCheck <= 1)
     {
      SymbolData[symbolIndex].BoxHistoryWarmupQueued = false;
      SymbolData[symbolIndex].BoxHistoryWarmupDone = true;
      SymbolData[symbolIndex].BoxHistoryWarmupNextAttemptMs = 0;
      SymbolData[symbolIndex].BoxHistoryWarmupInProgress = false;
      return;
     }

   bool restartWarmup = (!SymbolData[symbolIndex].BoxHistoryWarmupInProgress ||
                         SymbolData[symbolIndex].BoxHistoryWarmupBarsToCheck != barsToCheck ||
                         SymbolData[symbolIndex].BoxHistoryWarmupLastTotalBars != totalBars);
   if(restartWarmup)
     {
      SymbolData[symbolIndex].BoxHighCount = 0;
      SymbolData[symbolIndex].BoxLowCount = 0;
      SymbolData[symbolIndex].BoxHistoryWarmupInProgress = true;
      SymbolData[symbolIndex].BoxHistoryWarmupCursor = barsToCheck;
      SymbolData[symbolIndex].BoxHistoryWarmupBarsToCheck = barsToCheck;
      SymbolData[symbolIndex].BoxHistoryWarmupPrevHigh = GetBoxLevelAtBar(symbolIndex, boxTF, barsToCheck + 1, true);
      SymbolData[symbolIndex].BoxHistoryWarmupPrevLow = GetBoxLevelAtBar(symbolIndex, boxTF, barsToCheck + 1, false);
      SymbolData[symbolIndex].BoxHistoryWarmupLastTotalBars = totalBars;
     }

   double prevHighVal = SymbolData[symbolIndex].BoxHistoryWarmupPrevHigh;
   double prevLowVal  = SymbolData[symbolIndex].BoxHistoryWarmupPrevLow;
   int cursor = MathMax(1, SymbolData[symbolIndex].BoxHistoryWarmupCursor);
   int endCursor = MathMax(1, cursor - 39);

   for(int k = cursor; k >= endCursor; k--)
     {

      // 1. Calculate the "Visual Box Level" for this specific historical bar
      double currHighVal = GetBoxLevelAtBar(symbolIndex, boxTF, k, true);
      double currLowVal  = GetBoxLevelAtBar(symbolIndex, boxTF, k, false);

      // 2. DETECT HIGH CHANGE (New Segment Formed)
      if(currHighVal > 0 && currHighVal != prevHighVal)
        {
         // Shift Array Down (Newest goes to [0])
         for(int m = 99; m > 0; m--)
            SymbolData[symbolIndex].BoxHigh[m] = SymbolData[symbolIndex].BoxHigh[m-1];

         // Insert New Segment Value
         SymbolData[symbolIndex].BoxHigh[0] = currHighVal;

         if(SymbolData[symbolIndex].BoxHighCount < 100)
            SymbolData[symbolIndex].BoxHighCount++;

         // Update Previous tracker
         prevHighVal = currHighVal;
        }

      // 3. DETECT LOW CHANGE (New Segment Formed)
      if(currLowVal > 0 && currLowVal < 999999 && currLowVal != prevLowVal)
        {
         // Shift Array Down
         for(int m = 99; m > 0; m--)
            SymbolData[symbolIndex].BoxLow[m] = SymbolData[symbolIndex].BoxLow[m-1];

         // Insert New Segment Value
         SymbolData[symbolIndex].BoxLow[0] = currLowVal;

         if(SymbolData[symbolIndex].BoxLowCount < 100)
            SymbolData[symbolIndex].BoxLowCount++;

         // Update Previous tracker
         prevLowVal = currLowVal;
        }
     }

   SymbolData[symbolIndex].BoxHistoryWarmupPrevHigh = prevHighVal;
   SymbolData[symbolIndex].BoxHistoryWarmupPrevLow = prevLowVal;
   SymbolData[symbolIndex].BoxHistoryWarmupCursor = endCursor - 1;

   if(SymbolData[symbolIndex].BoxHistoryWarmupCursor >= 1)
     {
      SymbolData[symbolIndex].BoxHistoryWarmupQueued = true;
      SymbolData[symbolIndex].BoxHistoryWarmupDone = false;
      SymbolData[symbolIndex].BoxHistoryWarmupNextAttemptMs = GetTickCount() + 25;
      return;
     }

   SyncSharedSymbolRuntimeToBasketClones(symbolIndex);

   SymbolData[symbolIndex].BoxHistoryWarmupQueued = false;
   SymbolData[symbolIndex].BoxHistoryWarmupDone = true;
   SymbolData[symbolIndex].BoxHistoryWarmupNextAttemptMs = 0;
   SymbolData[symbolIndex].BoxHistoryWarmupInProgress = false;

   if(!G_FastChartSwitchMode)
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("📦 ", symbol, " Box History Backfilled. Segments Found -> Highs: ", SymbolData[symbolIndex].BoxHighCount, " Lows: ", SymbolData[symbolIndex].BoxLowCount);
  }
   
//+------------------------------------------------------------------+
//| Helper: Calculate Safe Box Level for a specific past bar         |
//+------------------------------------------------------------------+
double GetBoxLevelAtBar(int symbolIndex, ENUM_TIMEFRAMES tf, int barIndex, bool isHigh, const string overrideSymbol = "")
{
   string symbol = (overrideSymbol != "" ? overrideSymbol : SymbolData[symbolIndex].symbol);
   if(tf == PERIOD_CURRENT)
      tf = GetManagedSeriesTimeframe(symbolIndex);
   
   int lookback = (InpEnableShadowMaster && SymbolData[symbolIndex].Dyn_Box_Lookback > 0) ? SymbolData[symbolIndex].Dyn_Box_Lookback : G_Box_Lookback;
   
   int foundCount = 0;
   double extremeVal = isHigh ? 0 : 999999; 

   int totalBars = iBars(symbol, tf);
   if(totalBars == 0) return 0;

   int limit = 200;
   if(barIndex + limit >= totalBars) limit = totalBars - barIndex - 1;
   if(limit <= 0) return 0;

   // Check if we can use Smart Getters (Only works on Current Timeframe of the primary analysis symbol)
   bool useSmart = ((overrideSymbol == "" || overrideSymbol == SymbolData[symbolIndex].symbol) &&
                    tf == GetManagedSeriesTimeframe(symbolIndex));

   for(int k = barIndex; k < barIndex + limit; k++)
   {
      bool isPivot = true;
      double val = 0;

      if(k + lookback >= totalBars) break;
      
      if(isHigh)
      {
         // USE SMART GETTER IF ON CURRENT TF
         val = useSmart ? GetHigh(symbolIndex, k) : iHigh(symbol, tf, k);
         
         if(k == barIndex) {
            isPivot = false;
         } else {
            for(int j = 1; j <= lookback; j++) {
               int checkIndex = k - j;
               if(checkIndex < barIndex) break;
               
               double rightVal = useSmart ? GetHigh(symbolIndex, checkIndex) : iHigh(symbol, tf, checkIndex);
               if(val <= rightVal) { isPivot = false; break; }
            }
         }
         
         if(isPivot) {
            for(int j = 1; j <= lookback; j++) {
               double leftVal = useSmart ? GetHigh(symbolIndex, k + j) : iHigh(symbol, tf, k + j);
               if(val <= leftVal) { isPivot = false; break; }
            }
         }
      }
      else // Low Logic
      {
         val = useSmart ? GetLow(symbolIndex, k) : iLow(symbol, tf, k);

         if(k == barIndex) {
            isPivot = false;
         } else {
            for(int j = 1; j <= lookback; j++) {
               int checkIndex = k - j;
               if(checkIndex < barIndex) break;

               double rightVal = useSmart ? GetLow(symbolIndex, checkIndex) : iLow(symbol, tf, checkIndex);
               if(val >= rightVal) { isPivot = false; break; }
            }
         }

         if(isPivot) {
            for(int j = 1; j <= lookback; j++) {
               double leftVal = useSmart ? GetLow(symbolIndex, k + j) : iLow(symbol, tf, k + j);
               if(val >= leftVal) { isPivot = false; break; }
            }
         }
      }

      if(isPivot) {
         if(isHigh) { if(val > extremeVal) extremeVal = val; }
         else       { if(val < extremeVal) extremeVal = val; }
         foundCount++;
         if(foundCount >= Box_SL_Levels) break;
      }
   }

   if(foundCount == 0) return 0;
   return extremeVal;
}

//+------------------------------------------------------------------+
//| Check Box Trend Direction & Breakout (Multi-Timeframe)           |
//+------------------------------------------------------------------+
bool CheckBoxTrend(int symbolIndex, ENUM_ORDER_TYPE type)
  {
   if(!UseBoxTrendFilter)
      return true;

   string symbol = SymbolData[symbolIndex].symbol;
   int tfsChecked = 0;

   for(int i = 0; i < 7; i++)
     {
      if(!MBP_IsSignalTimeframeActiveForSlot(symbolIndex, i))
         continue;

      // Stop if we have checked the required number of lowest timeframes
      if(tfsChecked >= BoxTrend_TFs_Count)
         break;

      ENUM_TIMEFRAMES tf = Timeframes[i];
      string tfSym = MBP_GetSignalSymbolForTF(symbolIndex, i);
      if(tfSym == "") tfSym = symbol;

      // We need 3 distinct COMPLETED levels:
      // levels[0] = The most recent completed segment
      // levels[1] = The one before that
      // levels[2] = The one before that
      double levels[3] = {0, 0, 0};
      int found = 0;

      // 1. Scan back to find distinct COMPLETED levels
      // We start scanning at k=1 (closed bar) to find the first stable level
      double lastVal = 0;

      for(int k = 1; k < 500; k++)
        {
         double val = GetBoxLevelAtBar(symbolIndex, tf, k, (type == ORDER_TYPE_BUY), tfSym);

         // Logic: We are looking for distinct steps.
         // If this is the first one found, store it.
         // If it's different from the last stored one, store it.
         if(val != 0)
           {
            if(found == 0)
              {
               levels[found] = val;
               found++;
              }
            else
               if(val != levels[found-1])
                 {
                  levels[found] = val;
                  found++;
                 }
           }

         if(found >= 3)
            break;
        }

      if(found < 3)
         return false; // Not enough history

      // 2. Evaluate Trend Direction (Stepping logic)
      bool trendCorrect = false;
      if(type == ORDER_TYPE_BUY)
        {
         // BUY Trend: Recent High > Older High > Oldest High
         if(levels[0] > levels[1] && levels[1] > levels[2])
            trendCorrect = true;
        }
      else
        {
         // SELL Trend: Recent Low < Older Low < Oldest Low
         if(levels[0] < levels[1] && levels[1] < levels[2])
            trendCorrect = true;
        }

      if(!trendCorrect)
         return false; // Trend failed on this TF

      // 3. --- BREAKOUT CHECK (Lowest TF Only) ---
      // Use the current analysis-series bar. In Renko mode the execution
      // quote can move without completing a Renko brick, so it must not
      // advance a custom-chart breakout gate by itself.
      if(BoxTrend_ReqBreakout && tfsChecked == 0) // tfsChecked=0 is the lowest selected TF
        {
         double currentPrice = iClose(tfSym, tf, 0);
         if(currentPrice <= 0.0)
            return false;

         if(type == ORDER_TYPE_BUY)
           {
            // Must have broken ABOVE the most recent completed Box High
            if(currentPrice <= levels[0])
               return false;
           }
         else
           {
            // Must have broken BELOW the most recent completed Box Low
            if(currentPrice >= levels[0])
               return false;
           }
        }
      // -----------------------------------------------------------

      tfsChecked++;
     }

   return true;
  }

//+------------------------------------------------------------------+
//| Check ADX Filter (Shadow Master Compatible)                      |
//+------------------------------------------------------------------+
bool CheckADXFilter(int symbolIndex)
{
   if(!UseADX) return true;
   if(SymbolData[symbolIndex].ADX_Handle == INVALID_HANDLE) return true;

   double adxBuff[1];
   if(CopyBuffer(SymbolData[symbolIndex].ADX_Handle, 0, 0, 1, adxBuff) < 1)
      return false; // Data not ready

   double adxValue = adxBuff[0];

   // --- FALLBACK CHECK FOR ADX ---
   bool aiActive = false;
   if(InpEnableShadowMaster && SymbolData[symbolIndex].LastShadowUpdate > 0 && 
     (TimeCurrent() - SymbolData[symbolIndex].LastShadowUpdate < 172800))
   {
       if(SymbolData[symbolIndex].Dyn_ADX_MinLevel > 0) aiActive = true;
   }
   
   double activeADXMin = aiActive ? SymbolData[symbolIndex].Dyn_ADX_MinLevel : ADX_MinLevel;

   // Evaluate Logic
   if(ADX_TradeAbove)
   {
      // TREND MODE: Pass if ADX is Strong (Above Level)
      if(adxValue >= activeADXMin) return true;
   }
   else
   {
      // RANGE MODE: Pass if ADX is Weak (Below Level)
      if(adxValue <= activeADXMin) return true;
   }

   return false;
}
   
//+------------------------------------------------------------------+
//| Check for Hammer Candle (Reversal Buy)                           |
//+------------------------------------------------------------------+
bool IsHammer(int symbolIndex, ENUM_TIMEFRAMES tf, int index)
{
   // Use managed-series getters on the current timeframe.
   bool useSmart = (tf == PERIOD_CURRENT);
   string symbol = SymbolData[symbolIndex].symbol;

   double open  = useSmart ? GetOpen(symbolIndex, index)  : iOpen(symbol, tf, index);
   double close = useSmart ? GetClose(symbolIndex, index) : iClose(symbol, tf, index);
   double high  = useSmart ? GetHigh(symbolIndex, index)  : iHigh(symbol, tf, index);
   double low   = useSmart ? GetLow(symbolIndex, index)   : iLow(symbol, tf, index);

   double body      = MathAbs(close - open);
   double upperWick = high - MathMax(open, close);
   double lowerWick = MathMin(open, close) - low;
   
   if(body == 0) return false;
   return (lowerWick >= 2.0 * body) && (upperWick <= 0.5 * body);
}

//+------------------------------------------------------------------+
//| Check for Shooting Star (Reversal Sell)                          |
//+------------------------------------------------------------------+
bool IsShootingStar(int symbolIndex, ENUM_TIMEFRAMES tf, int index)
{
   bool useSmart = (tf == PERIOD_CURRENT);
   string symbol = SymbolData[symbolIndex].symbol;

   double open  = useSmart ? GetOpen(symbolIndex, index)  : iOpen(symbol, tf, index);
   double close = useSmart ? GetClose(symbolIndex, index) : iClose(symbol, tf, index);
   double high  = useSmart ? GetHigh(symbolIndex, index)  : iHigh(symbol, tf, index);
   double low   = useSmart ? GetLow(symbolIndex, index)   : iLow(symbol, tf, index);

   double body      = MathAbs(close - open);
   double upperWick = high - MathMax(open, close);
   double lowerWick = MathMin(open, close) - low;
   
   if(body == 0) return false;
   return (upperWick >= 2.0 * body) && (lowerWick <= 0.5 * body);
}

//+------------------------------------------------------------------+
//| Check for Bullish Engulfing                                      |
//+------------------------------------------------------------------+
bool IsBullishEngulfing(int symbolIndex, ENUM_TIMEFRAMES tf, int index)
{
   bool useSmart = (tf == PERIOD_CURRENT);
   string symbol = SymbolData[symbolIndex].symbol;

   double currOpen  = useSmart ? GetOpen(symbolIndex, index)   : iOpen(symbol, tf, index);
   double currClose = useSmart ? GetClose(symbolIndex, index)  : iClose(symbol, tf, index);
   double prevOpen  = useSmart ? GetOpen(symbolIndex, index+1) : iOpen(symbol, tf, index+1);
   double prevClose = useSmart ? GetClose(symbolIndex, index+1): iClose(symbol, tf, index+1);
   
   if(prevClose >= prevOpen) return false;
   if(currClose <= currOpen) return false;
   return (currClose > prevOpen && currOpen < prevClose);
}

//+------------------------------------------------------------------+
//| Check for Bearish Engulfing                                      |
//+------------------------------------------------------------------+
bool IsBearishEngulfing(int symbolIndex, ENUM_TIMEFRAMES tf, int index)
{
   bool useSmart = (tf == PERIOD_CURRENT);
   string symbol = SymbolData[symbolIndex].symbol;

   double currOpen  = useSmart ? GetOpen(symbolIndex, index)   : iOpen(symbol, tf, index);
   double currClose = useSmart ? GetClose(symbolIndex, index)  : iClose(symbol, tf, index);
   double prevOpen  = useSmart ? GetOpen(symbolIndex, index+1) : iOpen(symbol, tf, index+1);
   double prevClose = useSmart ? GetClose(symbolIndex, index+1): iClose(symbol, tf, index+1);
   
   if(prevClose <= prevOpen) return false;
   if(currClose >= currOpen) return false;
   return (currClose < prevOpen && currOpen > prevClose);
}

//+------------------------------------------------------------------+
//| DEBUG: Print Indicator Values                                    |
//+------------------------------------------------------------------+
void PrintDebugValues(int symbolIndex)
  {
   string symbol = SymbolData[symbolIndex].symbol;
   string debugOutput = symbol + " | ";

// 1. Check MAs for the enabled timeframes
// We loop through timeframes to see which ones are working
   for(int tf = 0; tf < 7; tf++)
     {
      if(!MBP_IsSignalTimeframeActiveForSlot(symbolIndex, tf))
         continue;

      string tfName = EnumToString(Timeframes[tf]);
      debugOutput += tfName + ": [";

      // Loop through the 5 MAs
      for(int i = 0; i < 5; i++)
        {
         double buffer[];
         int handle = SymbolData[symbolIndex].MA_Handles[i][tf];

         if(handle == INVALID_HANDLE)
           {
            debugOutput += "InvH, "; // Invalid Handle
            continue;
           }

         // Try to copy the latest value (index 0)
         if(CopyBuffer(handle, 0, 0, 1, buffer) > 0)
           {
            debugOutput += "MA" + IntegerToString(i+1) + "=" + DoubleToString(buffer[0], _Digits) + ", ";
           }
         else
           {
            // This implies the indicator cannot calculate (likely no history for this TF)
            debugOutput += "EMPTY, ";
           }
        }
      debugOutput += "] ";
     }

// 2. Check ATR
   double atrValue=0.0;
   if(GetStableATR(symbolIndex,atrValue))
     {
      debugOutput += "| ATR(closed): " + DoubleToString(atrValue, _Digits);
     }
   else
     {
      debugOutput += "| ATR(closed): unavailable";
     }

   if(InpLogEntrySignalDiagnostics) Print(debugOutput);
  }

//+------------------------------------------------------------------+
//| Currency Strength Co-Integration Matrix                          |
//+------------------------------------------------------------------+
string g_CacheStrengthPairs[];
int    g_CacheStrengthHandles[];

int GetCurrencyStrengthHandle(string activePair)
{
   for(int i = 0; i < ArraySize(g_CacheStrengthPairs); i++)
   {
      if(g_CacheStrengthPairs[i] == activePair)
         return g_CacheStrengthHandles[i];
   }

   int handle = iRSI(activePair, PERIOD_CURRENT, 14, PRICE_CLOSE);
   if(handle == INVALID_HANDLE)
      return INVALID_HANDLE;

   int s = ArraySize(g_CacheStrengthPairs);
   ArrayResize(g_CacheStrengthPairs, s + 1);
   ArrayResize(g_CacheStrengthHandles, s + 1);
   g_CacheStrengthPairs[s] = activePair;
   g_CacheStrengthHandles[s] = handle;
   return handle;
}

void ReleaseCurrencyStrengthHandles()
{
   for(int i = 0; i < ArraySize(g_CacheStrengthHandles); i++)
   {
      if(g_CacheStrengthHandles[i] != INVALID_HANDLE)
         IndicatorRelease(g_CacheStrengthHandles[i]);
   }
   ArrayResize(g_CacheStrengthPairs, 0);
   ArrayResize(g_CacheStrengthHandles, 0);
}

//+------------------------------------------------------------------+
//| Currency Strength Co-Integration Matrix (OPTIMIZED)              |
//+------------------------------------------------------------------+
double GetCurrencyStrength(string currency)
{
   // --- ADD THIS LINE TO ABORT ON METALS/CRYPTO ---
    if(!IsStandardFiat(currency)) return 50.0;
    
   string majors[8] = {"USD", "EUR", "GBP", "JPY", "AUD", "NZD", "CAD", "CHF"};
   
   // FOREX HIERARCHY: Mathematically prevents fake pairs like "USDEUR"
   string order[8]  = {"EUR", "GBP", "AUD", "NZD", "USD", "CAD", "CHF", "JPY"};
   
   double totalStrength = 0.0;
   int validPairs = 0;

   // Auto-Detect Broker Suffixes (e.g., "EURUSD.pro" -> ".pro")
   string suffix = "";
   if(StringLen(_Symbol) > 6)
   {
       suffix = StringSubstr(_Symbol, 6);
       // Ignore common external custom-chart suffixes during extraction.
       if(StringFind(suffix, "_ATR") >= 0 || StringFind(suffix, "Renko") >= 0) suffix = "";
   }

   for(int i = 0; i < 8; i++)
   {
      if(currency == majors[i]) continue;

      // Determine the correct standard pair order
      int rank1 = -1, rank2 = -1;
      for(int j=0; j<8; j++) {
         if(currency == order[j]) rank1 = j;
         if(majors[i] == order[j]) rank2 = j;
      }
      
      string activePair = "";
      bool inverted = false;
      
      // Build the string based on interbank hierarchy
      if(rank1 < rank2) { 
         activePair = currency + majors[i]; 
         inverted = false; 
      } else { 
         activePair = majors[i] + currency; 
         inverted = true; 
      }
      
      // Attach the broker's suffix
      string finalPair = activePair + suffix;

      // Select the symbol in the MarketWatch
      if(!SymbolSelect(finalPair, true)) 
      {
          // Fallback: If suffix fails, try the raw pair just in case
          if(SymbolSelect(activePair, true)) {
              finalPair = activePair;
          } else {
              continue; // Symbol truly doesn't exist on this broker
          }
      }

      int handle = GetCurrencyStrengthHandle(finalPair);
      if(handle == INVALID_HANDLE) continue;

      double rsi[1];
      if(CopyBuffer(handle, 0, 0, 1, rsi) > 0)
      {
         // If we are looking at the quote currency, invert the momentum
         double strength = inverted ? (100.0 - rsi[0]) : rsi[0];
         totalStrength += strength;
         validPairs++;
      }
   }

   // Return the average strength (Scale of 0 to 100)
   return (validPairs > 0) ? (totalStrength / validPairs) : 50.0;
}

void RefreshIndicator_MA1(int index)
{
   if(IsParallelCoordinatorMode())
      return;
   int activePeriod = GetActiveMAPeriod(index, 0);
   for(int tf = 0; tf < 7; tf++)
   {
       if(!MBP_IsSignalTimeframeActiveForSlot(index, tf)) continue;
       int prevHandle = SymbolData[index].MA_Handles[0][tf];
       if(prevHandle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(prevHandle, index))
          IndicatorRelease(prevHandle);
          
       string tfSym = MBP_GetSignalSymbolForTF(index, tf);
       if(tfSym == "") tfSym = SymbolData[index].symbol;
       // FIXED: Replaced MODE_SMA with GetMAMethod(MA1_Method)
       SymbolData[index].MA_Handles[0][tf] = iMA(tfSym, Timeframes[tf], activePeriod, 0, GetMAMethod(MA1_Method), GetMASource(MA1_Source));
   }
}

void RefreshIndicator_MA2(int index)
{
   if(IsParallelCoordinatorMode())
      return;
   int activePeriod = GetActiveMAPeriod(index, 1);
   for(int tf = 0; tf < 7; tf++)
   {
       if(!MBP_IsSignalTimeframeActiveForSlot(index, tf)) continue;
       int prevHandle = SymbolData[index].MA_Handles[1][tf];
       if(prevHandle != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(prevHandle, index))
          IndicatorRelease(prevHandle);
          
       string tfSym = MBP_GetSignalSymbolForTF(index, tf);
       if(tfSym == "") tfSym = SymbolData[index].symbol;
       // FIXED: Replaced MODE_SMA with GetMAMethod(MA2_Method)
       SymbolData[index].MA_Handles[1][tf] = iMA(tfSym, Timeframes[tf], activePeriod, 0, GetMAMethod(MA2_Method), GetMASource(MA2_Source));
   }
}

int MBP_EnsureValidMAHandle(const int symbolIndex, const int maSlot, const int tfIndex, const bool forceRecreate = false)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData) ||
      maSlot < 0 || maSlot >= 5 || tfIndex < 0 || tfIndex >= 7)
      return INVALID_HANDLE;

   int currentHandle = SymbolData[symbolIndex].MA_Handles[maSlot][tfIndex];
   if(!forceRecreate && currentHandle != INVALID_HANDLE)
      return currentHandle;

   static ulong s_lastRepairMs[100][5][7];
   ulong nowMs = GetTickCount64();
   if(forceRecreate && symbolIndex < 100 &&
      s_lastRepairMs[symbolIndex][maSlot][tfIndex] > 0 &&
      nowMs >= s_lastRepairMs[symbolIndex][maSlot][tfIndex] &&
      (nowMs - s_lastRepairMs[symbolIndex][maSlot][tfIndex]) < 2000)
      return currentHandle;

   if(symbolIndex < 100)
      s_lastRepairMs[symbolIndex][maSlot][tfIndex] = nowMs;

   ENUM_MY_MA_METHOD myMethod = (maSlot == 0 ? MA1_Method :
                                 (maSlot == 1 ? MA2_Method :
                                  (maSlot == 2 ? MA3_Method :
                                   (maSlot == 3 ? MA4_Method : MA5_Method))));
   ENUM_MY_MA_SOURCE mySource = (maSlot == 0 ? MA1_Source :
                                 (maSlot == 1 ? MA2_Source :
                                  (maSlot == 2 ? MA3_Source :
                                   (maSlot == 3 ? MA4_Source : MA5_Source))));
   string tfSym = MBP_GetSignalSymbolForTF(symbolIndex, tfIndex);
   if(tfSym == "")
      tfSym = SymbolData[symbolIndex].symbol;
   int newHandle = iMA(tfSym,
                       Timeframes[tfIndex],
                       GetActiveMAPeriod(symbolIndex, maSlot),
                       0,
                       GetMAMethod(myMethod),
                       GetMASource(mySource));
   if(newHandle != INVALID_HANDLE || forceRecreate)
      SymbolData[symbolIndex].MA_Handles[maSlot][tfIndex] = newHandle;
   return SymbolData[symbolIndex].MA_Handles[maSlot][tfIndex];
}

int MBP_CopyMAValuesWithRepair(const int symbolIndex, const int maSlot, const int tfIndex,
                               const int shift, const int count, double &outBuffer[])
{
   if(shift < 0 || count <= 0)
      return -1;

   int handle = MBP_EnsureValidMAHandle(symbolIndex, maSlot, tfIndex, false);
   if(handle == INVALID_HANDLE)
      return -1;

   ResetLastError();
   int copied = CopyBuffer(handle, 0, shift, count, outBuffer);
   if(copied < count && GetLastError() == ERR_INDICATOR_WRONG_HANDLE)
   {
      handle = MBP_EnsureValidMAHandle(symbolIndex, maSlot, tfIndex, true);
      if(handle != INVALID_HANDLE)
         copied = CopyBuffer(handle, 0, shift, count, outBuffer);
   }
   return copied;
}

void RefreshIndicator_ADX(int index)
{
   if(IsParallelCoordinatorMode())
      return;
   int prevAdx = SymbolData[index].ADX_Handle;
   if(prevAdx != INVALID_HANDLE && !MBP_IsIndicatorHandleShared(prevAdx, index))
      IndicatorRelease(prevAdx);
      
   int activePeriod = (InpEnableShadowMaster && SymbolData[index].Dyn_ADX_Period > 0) ? SymbolData[index].Dyn_ADX_Period : ((G_ADX_Period > 0) ? G_ADX_Period : 14);
      
   SymbolData[index].ADX_Handle = iADX(SymbolData[index].symbol, PERIOD_CURRENT, activePeriod);
}

//+------------------------------------------------------------------+
//| Check if currency is standard fiat                               |
//+------------------------------------------------------------------+
bool IsStandardFiat(string curr)
{
    if(curr == "USD" || curr == "EUR" || curr == "GBP" || curr == "JPY" || 
       curr == "AUD" || curr == "NZD" || curr == "CAD" || curr == "CHF") return true;
    return false;
}

//+------------------------------------------------------------------+

#endif // __MULTIBOTPRO_INDICATORS_MQH__

