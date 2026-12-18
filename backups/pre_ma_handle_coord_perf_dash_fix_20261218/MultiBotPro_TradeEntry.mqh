#ifndef __MULTIBOTPRO_TRADEENTRY_MQH__
#define __MULTIBOTPRO_TRADEENTRY_MQH__
//+------------------------------------------------------------------+
//|                                            MultiBotPro_Entry.mqh |
//|                                  Copyright 2025, MetaQuotes Ltd. |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, MetaQuotes Ltd."
#property link      "https://discord.com/channels/929723953415589918/929723953415589920"

#define MBP_AI_PARAM_MAX_AGE_SEC 172800

bool MBP_ShouldLogEntrySignalDiagnostic(const int symbolIndex, const string direction)
  {
   if(symbolIndex < 0 || symbolIndex >= 100)
      return false;

   static ulong lastLogMs[100] = {0};
   static string lastDirection[100];

   ulong nowMs = GetTickCount();
   bool directionChanged = (StringCompare(lastDirection[symbolIndex], direction, false) != 0);
   if(!directionChanged && lastLogMs[symbolIndex] > 0 && (nowMs - lastLogMs[symbolIndex]) < 60000)
      return false;

   lastLogMs[symbolIndex] = nowMs;
   lastDirection[symbolIndex] = direction;
   return true;
  }

//+------------------------------------------------------------------+
//| Check entry signals (FIXED: Reverse Logic + MA Sell Fix)         |
//+------------------------------------------------------------------+
void WorkerEntryDiagnostic(int index,string detail)
{
   if(!InpLogEntrySignalDiagnostics || index<0 || index>=ArraySize(SymbolData) || index>=100)
      return;
   static datetime lastGateBar[100];
   string analysisSymbol = SymbolData[index].AnalysisSymbol;
   if(analysisSymbol == "") analysisSymbol = SymbolData[index].symbol;
   string executionSymbol = GetManagedBaseSymbol(index);
   if(executionSymbol == "") executionSymbol = GetBaseSymbol(analysisSymbol);
   datetime barTime = iTime(analysisSymbol, PERIOD_CURRENT, 0);
   if(barTime <= 0) barTime = TimeCurrent();
   if(lastGateBar[index] == barTime) return;
   lastGateBar[index] = barTime;
   PrintFormat("[EntryCheck] analysis=%s execution=%s bar=%s blocked_before_signal=%s | last_shadow_update=%s",
               analysisSymbol,executionSymbol,
               TimeToString(barTime,TIME_DATE|TIME_MINUTES),detail,
               SymbolData[index].LastShadowUpdate > 0 ?
                  TimeToString(SymbolData[index].LastShadowUpdate,TIME_DATE|TIME_SECONDS) : "none");
}

string EntryPassText(const bool pass)
{
   return pass ? "PASS" : "FAIL";
}

void LogEntrySignalSnapshot(const int symbolIndex,
                            const bool maBuy,const bool maSell,
                            const bool vwapBuy,const bool vwapSell,
                            const bool adxPass,const bool boxBuy,const bool boxSell,
                            const bool macroBuy,const bool macroSell,
                            const double baseStrength,const double quoteStrength,
                            const double activeDelta,const bool spreadPass,
                            const bool rawBuy,const bool rawSell)
{
   if(!InpLogEntrySignalDiagnostics || symbolIndex < 0 ||
      symbolIndex >= ArraySize(SymbolData) || symbolIndex >= 100)
      return;
   static datetime lastSnapshotBar[100];
   string symbol = SymbolData[symbolIndex].symbol;
   datetime barTime = iTime(symbol, PERIOD_CURRENT, 0);
   if(barTime <= 0) barTime = TimeCurrent();
   if(lastSnapshotBar[symbolIndex] == barTime) return;
   lastSnapshotBar[symbolIndex] = barTime;

   string execSymbol = GetBaseSymbol(symbol);
   int digits = (int)SymbolInfoInteger(execSymbol, SYMBOL_DIGITS);
   if(digits < 0 || digits > 12) digits = _Digits;
   string maTrace = "";
   bool aiMaMode = (InpEnableShadowMaster && SymbolData[symbolIndex].LastShadowUpdate > 0);
   for(int tf=0; tf<7; tf++)
   {
      if(!TimeframeEnabled[tf]) continue;
      double values[5];
      double previous[5];
      bool ready = true;
      bool maReady[5];
      ArrayInitialize(maReady, false);
      int requiredMAs = aiMaMode ? 2 : 5;
      for(int ma=0; ma<requiredMAs; ma++)
      {
         int handle = SymbolData[symbolIndex].MA_Handles[ma][tf];
         double copied[2];
         const int shift = SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3
                           ? MBP_RenkoV3CompletedShift(symbol, Timeframes[tf]) : 0;
         if(handle == INVALID_HANDLE || shift < 0 || CopyBuffer(handle,0,shift,2,copied) < 2)
         {
            ready = false;
            maReady[ma] = false;
            values[ma] = 0.0;
            previous[ma] = 0.0;
            continue;
         }
         // CopyBuffer places the older (shift 1) sample first in physical memory.
         maReady[ma] = true;
         previous[ma] = copied[0];
         values[ma] = copied[1];
      }

      bool tfBuy = false;
      bool tfSell = false;
      if(ready)
      {
         if(aiMaMode)
         {
            tfBuy = (values[0] > values[1]);
            tfSell = (values[0] < values[1]);
         }
         else
         {
            tfBuy = (values[0] >= values[1] && values[1] >= values[2] &&
                     values[2] >= values[3] && values[3] >= values[4]);
            tfSell = (values[0] <= values[1] && values[1] <= values[2] &&
                      values[2] <= values[3] && values[3] <= values[4]);
         }
      }

      string tfName = EnumToString(Timeframes[tf]);
      StringReplace(tfName,"PERIOD_","");
      string tfValues = "";
      for(int ma=0; ma<requiredMAs; ma++)
      {
         if(ma > 0) tfValues += ",";
         tfValues += StringFormat("MA%d(%d)=%s->%s",ma+1,GetActiveMAPeriod(symbolIndex,ma),
                                  maReady[ma] ? DoubleToString(previous[ma],digits) : "n/a",
                                  maReady[ma] ? DoubleToString(values[ma],digits) : "n/a");
      }
      if(maTrace != "") maTrace += " | ";
      maTrace += StringFormat("%s{%s; B=%s S=%s}",tfName,tfValues,
                              ready ? EntryPassText(tfBuy) : "NO_DATA",
                              ready ? EntryPassText(tfSell) : "NO_DATA");
   }

   string adxTrace = "off/pass";
   if(UseADX)
   {
      if(SymbolData[symbolIndex].ADX_Handle == INVALID_HANDLE)
         adxTrace = "enabled,handle-invalid/pass-by-current-code";
      else
      {
         double adxValues[2];
         const int shift = SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3
                           ? MBP_RenkoV3CompletedShift(symbol, _Period) : 0;
         if(shift < 0 || CopyBuffer(SymbolData[symbolIndex].ADX_Handle,0,shift,2,adxValues) < 2)
            adxTrace = "enabled,no-data/fail";
         else
         {
            bool aiADX = (InpEnableShadowMaster && SymbolData[symbolIndex].LastShadowUpdate > 0 &&
                          TimeCurrent()-SymbolData[symbolIndex].LastShadowUpdate < 172800 &&
                          SymbolData[symbolIndex].Dyn_ADX_MinLevel > 0.0);
            double threshold = aiADX ? SymbolData[symbolIndex].Dyn_ADX_MinLevel : ADX_MinLevel;
            double currentADX = adxValues[1];
            bool pass = ADX_TradeAbove ? (currentADX >= threshold) : (currentADX <= threshold);
            adxTrace = StringFormat("%s->%s %s %.2f %s (%s)",
                                    DoubleToString(adxValues[0],2),DoubleToString(currentADX,2),
                                    ADX_TradeAbove ? ">=" : "<=",threshold,
                                    EntryPassText(pass),aiADX ? "ShadowMaster" : "input");
         }
      }
   }

   double bid = SymbolInfoDouble(execSymbol,SYMBOL_BID);
   double ask = SymbolInfoDouble(execSymbol,SYMBOL_ASK);
   double spread = (ask > 0.0 && bid > 0.0) ? ask-bid : 0.0;
   double atrValue = 0.0;
   string spreadTrace = "off/pass";
   if(MaxSpreadATR > 0.0)
   {
      if(GetStableATR(symbolIndex,atrValue) && atrValue > 0.0)
         spreadTrace = StringFormat("%s/ATR=%.4f limit=%.2f currentGate=%s",
                                    DoubleToString(spread,digits),spread/atrValue,MaxSpreadATR,
                                    EntryPassText(spreadPass));
      else
         spreadTrace = StringFormat("spread=%s ATR=unavailable currentGate=%s",
                                    DoubleToString(spread,digits),EntryPassText(spreadPass));
   }

   string vwapTrace = "off/pass";
   if(UseVWAP && RequireVWAPConfirmation)
   {
      double previousClose = MBP_IsExternalCustomAnalysisSymbol(symbol) ?
                              iClose(symbol,PERIOD_M1,1) : iClose(execSymbol,PERIOD_CURRENT,1);
      vwapTrace = StringFormat("enabled[1=%s 2=%s 3=%s] B=%s S=%s bid=%s prevClose=%s VW1=%s VW2H=%s VW2L=%s VW3=%s",
                  UseVWAP1 ? "yes" : "no",UseVWAP2 ? "yes" : "no",UseVWAP3 ? "yes" : "no",
                  EntryPassText(vwapBuy),EntryPassText(vwapSell),DoubleToString(bid,digits),
                  DoubleToString(previousClose,digits),DoubleToString(SymbolData[symbolIndex].VWAP1.Value,digits),
                  DoubleToString(SymbolData[symbolIndex].VWAP2_High.Value,digits),
                  DoubleToString(SymbolData[symbolIndex].VWAP2_Low.Value,digits),
                  DoubleToString(SymbolData[symbolIndex].VWAP3.Value,digits));
   }

   string macroTrace = UseCurrencyStrength ?
      StringFormat("base=%.2f quote=%.2f delta=%.2f B=%s S=%s",baseStrength,quoteStrength,activeDelta,
                   EntryPassText(macroBuy),EntryPassText(macroSell)) : "off/pass";
   bool finalBuy = ReverseStrategy ? rawSell : rawBuy;
   bool finalSell = ReverseStrategy ? rawBuy : rawSell;
   string sourceTag = MBP_IsExternalCustomAnalysisSymbol(symbol) ? "external-custom" : "configured-feed";
   PrintFormat("[EntryTrace] %s analysis=%s execution=%s source=%s bar=%s price(BID/ASK)=%s/%s | MA mode=%s rule=%s [%s] overall=%s/%s | VWAP %s | ADX %s | Box %s B=%s S=%s | Strength %s | Spread %s | result B=%s S=%s reverse=%s shadow_update=%s",
               GetBaseSymbol(symbol),symbol,execSymbol,sourceTag,TimeToString(barTime,TIME_DATE|TIME_MINUTES),DoubleToString(bid,digits),DoubleToString(ask,digits),
               aiMaMode ? "ShadowMaster" : "manual",aiMaMode ? "MA1 vs MA2" : "5-MA cascade",
               maTrace,EntryPassText(maBuy),EntryPassText(maSell),vwapTrace,adxTrace,
               UseBoxTrendFilter ? "enabled" : "off",EntryPassText(boxBuy),EntryPassText(boxSell),
               macroTrace,spreadTrace,EntryPassText(spreadPass && finalBuy),EntryPassText(spreadPass && finalSell),
               ReverseStrategy ? "yes" : "no",
               SymbolData[symbolIndex].LastShadowUpdate > 0 ?
                  TimeToString(SymbolData[symbolIndex].LastShadowUpdate,TIME_DATE|TIME_SECONDS) : "none");
}

#include "MultiBotPro_RenkoV3Journal.mqh"

bool MBP_AllowRenkoV3EntryEvaluation(const int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return false;
   if(SymbolData[symbolIndex].DataMode != MBP_DATA_RENKO_V3)
      return true;
   const string output = SymbolData[symbolIndex].symbol;
   if(MBP_RenkoV3ExternalSymbol(output))
   {
      const long closed = (long)iTime(output, PERIOD_M1, 1);
      const long previous = SymbolData[symbolIndex].RenkoV3EntrySequence;
      if(closed <= 0 || closed == previous)
         return false;
      SymbolData[symbolIndex].RenkoV3EntrySequence = closed;
      return previous > 0 && closed > previous;
   }
   double published = 0;
   if(!MBP_RenkoV3FeedReady(output) ||
      MBP_RenkoV3CompletedShift(output, PERIOD_M1) < 0 ||
      !GlobalVariableGet(MBP_RenkoV3SequenceKey(output), published) || published <= 0)
      return false;
   const long previous = SymbolData[symbolIndex].RenkoV3EntrySequence;
   const long latest = (long)published;
   if(latest == previous)
      return false;
   SRenkoV3Brick brick;
   const string journal = MBP_RenkoV3CheckpointPath(output, MathMax(1, InpRenkoV3HistoryDays)) + ".bricks";
   if(previous <= 0 || latest < previous)
   {
      if(MBP_ReadRenkoV3Brick(journal, latest, brick))
         SymbolData[symbolIndex].RenkoV3EntrySequence = latest;
      return false;
   }

   const long through = MathMin(latest, previous + 32);
   const long consumed = MBP_ReadRenkoV3Through(journal, previous, through);
   SymbolData[symbolIndex].RenkoV3EntrySequence = consumed;
   // Catch-up records are historical. Evaluate entries only at the live edge.
   return consumed == latest;
}

void CheckEntrySignals(int symbolIndex)
  {   
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;

   // Always reconcile closed Normal Mode trades before filter/pause/cooldown gates can short-circuit
   ReconcileNormalTrade(symbolIndex);

   if(!MBP_AllowRenkoV3EntryEvaluation(symbolIndex))
      return;
   // --- FIX: CHECK HEDGE BLOCK FIRST ---
   string hedgeBlockReason;
   if(IsHedgeBlocked(hedgeBlockReason) || IsSymbolHedgeBlocked(symbolIndex, hedgeBlockReason))
     {
      WorkerEntryDiagnostic(symbolIndex,"hedge block: " + hedgeBlockReason);
      return;
     }
   
   // ==========================================================
   // --- NEW: ASYNC BRIDGE HANDSHAKE LOCK ---
   // Stop processing new signals if we are waiting on the Slave
   // ==========================================================
   if(G_BridgePending.active || G_BridgePending.approved)
     {
      WorkerEntryDiagnostic(symbolIndex,"pending bridge approval");
      return;
     }

   // 1. GLOBAL COOLDOWN BLOCK
   if(IsGlobalCooldownActive())
     {
      WorkerEntryDiagnostic(symbolIndex,"global cooldown");
      return;
     }

   // 2. FORCE THROTTLE (Prevents Machine-Gun Effect)
   // Array ensures every symbol gets its own independent 2-second timer.
   static ulong lastCheckArr[100] = {0};
   if(symbolIndex < 0 || symbolIndex >= 100) return;
   if(!InpProcessSignalsPerBar && GetTickCount() - lastCheckArr[symbolIndex] < 2000) return;
   lastCheckArr[symbolIndex] = GetTickCount();

   // --- NEW: MAX TRADES FILTER ---
   if(!CheckMaxOpenTrades(symbolIndex))
     {
      WorkerEntryDiagnostic(symbolIndex,"open-trade limit");
      return;
     }
   // ------------------------------
   
  UpdateFilterStats(symbolIndex);
  
   if(!CheckFilters(symbolIndex))
     {
      string filterReason = "configured filters";
      if(symbolIndex < ArraySize(FilterTracker) && FilterTracker[symbolIndex].StopReason != "")
         filterReason = FilterTracker[symbolIndex].StopReason;
      WorkerEntryDiagnostic(symbolIndex,filterReason);
      return;
     }
   
   // (ReconcileNormalTrade runs at entry of CheckEntrySignals before filters/pause gates)
   
   if(IsBotPaused())
     {
      WorkerEntryDiagnostic(symbolIndex,"paused");
      return;
     }
   string symbol = SymbolData[symbolIndex].symbol;
   
   // ==========================================================
   // --- SHADOW MASTER FALLBACK MECHANISM ---
   // ==========================================================
   bool aiActive = false;
   bool nlpBlocked = false;
   if(InpEnableShadowMaster)
   {
       if(SymbolData[symbolIndex].LastShadowUpdate > 0 &&
         (TimeCurrent() - SymbolData[symbolIndex].LastShadowUpdate < MBP_AI_PARAM_MAX_AGE_SEC))
       {
           if(SymbolData[symbolIndex].Dyn_CurrencyStrengthDelta > 0) 
               aiActive = true;
               
           nlpBlocked = SymbolData[symbolIndex].Dyn_NLP_Killswitch;
       }
   }

   // --- THE NLP KILLSWITCH ---
   if(aiActive && nlpBlocked)
   {
       Comment("🧠 NLP killswitch: adverse news sentiment detected. Trading halted.");
       WorkerEntryDiagnostic(symbolIndex,"ShadowMaster NLP kill switch");
       return; 
   }

   // Assign Active Variables: Use Dynamic AI values if live, otherwise fallback to standard inputs
   double activeGridMult = aiActive ? SymbolData[symbolIndex].Dyn_GridMultiplier : GridMultiplier;
   double activeADXMin   = aiActive ? SymbolData[symbolIndex].Dyn_ADX_MinLevel : ADX_MinLevel;
   double activeDelta    = aiActive ? SymbolData[symbolIndex].Dyn_CurrencyStrengthDelta : CurrencyStrengthDelta;
   // ==========================================================

   // ==========================================================
   // --- HOTFIX: BULLETPROOF POSITION TALLY ---
   // Forcibly scans MT5 for active trades to prevent double-entries
   // ==========================================================
   string execSym = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   int actualPositions = 0;
   
   for(int i = 0; i < PositionsTotal(); i++)
   {
       ulong ticket = PositionGetTicket(i);
       if(PositionSelectByTicket(ticket))
       {
if(PositionGetString(POSITION_SYMBOL) == execSym)
           {
               string posComment = PositionGetString(POSITION_COMMENT);
               if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, posComment))
                  continue;
               long posMagic = PositionGetInteger(POSITION_MAGIC);
               if(!IsAnyBotTrade(posMagic))
                  continue;

               // In MULTIBASKET mode the magic alone isn't enough — many baskets
               // share the magic. Require the "B#<id>" tag in the comment so we
               // only count positions belonging to THIS basket.
               // In single-basket mode the magic-match is sufficient (per-worker
               // magic offset already isolates workers from each other).
               if(InpEnableMultiBaskets)
               {
                   int expectedBasketId = SymbolData[symbolIndex].BasketId;
                   int actualBasketId = ExtractBasketId(posComment);
                   if(actualBasketId != expectedBasketId)
                       continue;
               }
               actualPositions++;
           }
       }
   }
   SymbolData[symbolIndex].PositionCount = actualPositions;
   
   // 1. Position Check (Now using the guaranteed true count)
   if(!InpEnableMultiBaskets)
     {
      if(SymbolData[symbolIndex].PositionCount > 0)
     {
      WorkerEntryDiagnostic(symbolIndex,"existing basket position");
      return;
     }
     }
   else
     {
      if(!SymbolData[symbolIndex].IsPrimaryBasket)
         return;
     }
   // ==========================================================

   bool spreadPass = true;
   if(!InpLogEntrySignalDiagnostics)
   {
      // Keep the old fast path when detailed logging is disabled.
      spreadPass = CheckSpread(symbolIndex,InpProcessSignalsPerBar);
      if(!spreadPass) return;
   }

// 2. MA Logic
   bool maBuy = CheckMABuySignal(symbolIndex);
   bool maSell = CheckMASellSignal(symbolIndex);

// ... (Rest of the function remains the same) ...

// 3. VWAP Logic
   bool vwapBuy = true;
   bool vwapSell = true;

   if(UseVWAP && RequireVWAPConfirmation)
     {
      // Compare the VWAP with the analysis feed's current bar price. External
      // custom symbols often publish rates without a Market Watch bid/ask tick.
      double price = GetClose(symbolIndex, 0);
      vwapBuy = CheckVWAPBuySignal(symbolIndex, price);
      vwapSell = CheckVWAPSellSignal(symbolIndex, price);
     }

// Inside MultiBotPro_TradeEntry.mqh -> CheckEntrySignals()

// ... Existing Indicator Checks ...
   bool adxPass = CheckADXFilter(symbolIndex);
   bool boxBuy  = CheckBoxTrend(symbolIndex, ORDER_TYPE_BUY);
   bool boxSell = CheckBoxTrend(symbolIndex, ORDER_TYPE_SELL);

// ==========================================================
   // --- CURRENCY STRENGTH MATRIX FILTER (Using activeDelta) ---
   // ==========================================================
   bool macroBuy  = true;
   bool macroSell = true;
   double baseStrength = 50.0;
   double quoteStrength = 50.0;

    if(UseCurrencyStrength)
   {
      string baseCurrency  = StringSubstr(symbol, 0, 3);
      string quoteCurrency = StringSubstr(symbol, 3, 3);

      baseStrength  = GetCurrencyStrength(baseCurrency);
      quoteStrength = GetCurrencyStrength(quoteCurrency);

      // ==========================================================
      // --- NEW FAILSAFE: Bypass for Metals/Crypto or Missing Data ---
      // If the matrix returns exactly 50.0 for both, it means the asset 
      // is not a standard fiat pair. We bypass the macro block!
      // ==========================================================
      if(baseStrength == 50.0 && quoteStrength == 50.0)
      {
          // Do nothing. Leave macroBuy and macroSell as true so the 
          // standard moving averages can take the trade.
      }
      else
      {
          // A valid Buy requires the Base to be stronger than the Quote by the active threshold
          if(baseStrength < quoteStrength + activeDelta) macroBuy = false;

          // A valid Sell requires the Base to be weaker than the Quote
          if(baseStrength > quoteStrength - activeDelta) macroSell = false;
      }
   }
   // ==========================================================

   // 4. Combine Signals (Final Gatekeeper)
   bool finalBuySignal  = (maBuy && vwapBuy && adxPass && boxBuy && macroBuy);
   bool finalSellSignal = (maSell && vwapSell && adxPass && boxSell && macroSell);

   // Evaluate the spread gate after collecting the signal inputs so a blocked
   // spread still leaves a complete, per-bar explanation in the Experts log.
   if(InpLogEntrySignalDiagnostics)
   {
      spreadPass = CheckSpread(symbolIndex,InpProcessSignalsPerBar);
      LogEntrySignalSnapshot(symbolIndex,maBuy,maSell,vwapBuy,vwapSell,adxPass,
                             boxBuy,boxSell,macroBuy,macroSell,baseStrength,
                             quoteStrength,activeDelta,spreadPass,
                             finalBuySignal,finalSellSignal);
   }
   if(!spreadPass)
      return;

// 5. MASTER REVERSE LOGIC
   if(ReverseStrategy)
     {
      bool temp = finalBuySignal;
      finalBuySignal = finalSellSignal;
      finalSellSignal = temp;
     }

// 6. Execution
   if(finalBuySignal)
     {
      string dir = ReverseStrategy ? "REVERSED BUY (Original Sell)" : "BUY";
      if(MBP_ShouldLogEntrySignalDiagnostic(symbolIndex, dir))
        {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🎯 ", symbol, " entry signal: ", dir);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🧮 Execution check: RiskMode=", EnumToString(RiskMode), " | StackMode=", (StackMode ? "true" : "false"));
        }
      
      // RECONCILED: Delegate all lot calculations, recovery math, and bridge 
      // handshakes strictly to the OpenTrade function.
      int targetIndex = ResolveBasketIndexForSignal(symbolIndex, ORDER_TYPE_BUY, SymbolInfoDouble(execSym, SYMBOL_ASK));
      if(targetIndex >= 0) OpenTrade(targetIndex, ORDER_TYPE_BUY);
     }
   else
      if(finalSellSignal)
        {
         string dir = ReverseStrategy ? "REVERSED SELL (Original Buy)" : "SELL";
         if(MBP_ShouldLogEntrySignalDiagnostic(symbolIndex, dir))
           {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🎯 ", symbol, " entry signal: ", dir);
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🧮 Execution check: RiskMode=", EnumToString(RiskMode), " | StackMode=", (StackMode ? "true" : "false"));
           }
         
         // RECONCILED: Delegate all lot calculations, recovery math, and bridge 
         // handshakes strictly to the OpenTrade function.
         int targetIndex = ResolveBasketIndexForSignal(symbolIndex, ORDER_TYPE_SELL, SymbolInfoDouble(execSym, SYMBOL_BID));
         if(targetIndex >= 0) OpenTrade(targetIndex, ORDER_TYPE_SELL);
        }
  }

//+------------------------------------------------------------------+
//| Check MA buy signal (FIXED: AI vs Manual Logic)                  |
//+------------------------------------------------------------------+
bool CheckMABuySignal(int symbolIndex)
  {
   string symbol = SymbolData[symbolIndex].symbol;
   bool aiActive = (InpEnableShadowMaster && SymbolData[symbolIndex].LastShadowUpdate > 0);
   int requiredMAs = aiActive ? 2 : 5;
   for(int tf = 0; tf < 7; tf++)
     {
      if(!TimeframeEnabled[tf])
         continue;

      double maValues[5];
      for(int i = 0; i < requiredMAs; i++)
        {
         // --- SELF-REPAIR LOGIC ---
         if(SymbolData[symbolIndex].MA_Handles[i][tf] == INVALID_HANDLE)
           {
            SymbolData[symbolIndex].MA_Handles[i][tf] = iMA(symbol, Timeframes[tf],
                  GetActiveMAPeriod(symbolIndex, i),
                  0,
                  GetMAMethod(i==0?MA1_Method : i==1?MA2_Method : i==2?MA3_Method : i==3?MA4_Method : MA5_Method),
                  GetMASource(i==0?MA1_Source : i==1?MA2_Source : i==2?MA3_Source : i==3?MA4_Source : MA5_Source));

            if(SymbolData[symbolIndex].MA_Handles[i][tf] == INVALID_HANDLE)
              {
               if(TimeCurrent() % 60 == 0) return false;
              }
           }

         double ma[1];
         const int shift = SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3
                           ? MBP_RenkoV3CompletedShift(symbol, Timeframes[tf]) : 0;
         if(shift < 0 || CopyBuffer(SymbolData[symbolIndex].MA_Handles[i][tf], 0, shift, 1, ma) < 1)
           {
            return false;
           }
         maValues[i] = ma[0];
        }

      // ==========================================================
      // --- AI VS MANUAL CASCADE LOGIC ---
      // ==========================================================
      if(aiActive)
      {
         // PYTHON STRATEGY: Only check if Fast > Slow (Matches AI Backtest exactly)
         if(!(maValues[0] > maValues[1])) 
            return false;
      }
      else
      {
         // STANDARD STRATEGY: Full 5-MA Cascade
         if(!(maValues[0] >= maValues[1] && maValues[1] >= maValues[2] &&
              maValues[2] >= maValues[3] && maValues[3] >= maValues[4]))
           {
            return false;
           }
      }
      // ==========================================================
     }

   return true;
  }
  
//+------------------------------------------------------------------+
//| Check MA sell signal (FIXED: AI vs Manual Logic)                 |
//+------------------------------------------------------------------+
bool CheckMASellSignal(int symbolIndex)
  {
   string symbol = SymbolData[symbolIndex].symbol;
   bool aiActive = (InpEnableShadowMaster && SymbolData[symbolIndex].LastShadowUpdate > 0);
   int requiredMAs = aiActive ? 2 : 5;
   for(int tf = 0; tf < 7; tf++)
     {
      if(!TimeframeEnabled[tf])
         continue;

      double maValues[5];
      for(int i = 0; i < requiredMAs; i++)
        {
         // --- SELF-REPAIR LOGIC ---
         if(SymbolData[symbolIndex].MA_Handles[i][tf] == INVALID_HANDLE)
           {
            SymbolData[symbolIndex].MA_Handles[i][tf] = iMA(symbol, Timeframes[tf],
                  GetActiveMAPeriod(symbolIndex, i),
                  0,
                  GetMAMethod(i==0?MA1_Method : i==1?MA2_Method : i==2?MA3_Method : i==3?MA4_Method : MA5_Method),
                  GetMASource(i==0?MA1_Source : i==1?MA2_Source : i==2?MA3_Source : i==3?MA4_Source : MA5_Source));

            if(SymbolData[symbolIndex].MA_Handles[i][tf] == INVALID_HANDLE)
              {
               if(TimeCurrent() % 60 == 0) return false;
              }
           }

         double ma[1];
         const int shift = SymbolData[symbolIndex].DataMode == MBP_DATA_RENKO_V3
                           ? MBP_RenkoV3CompletedShift(symbol, Timeframes[tf]) : 0;
         if(shift < 0 || CopyBuffer(SymbolData[symbolIndex].MA_Handles[i][tf], 0, shift, 1, ma) < 1)
           {
            return false;
           }
         maValues[i] = ma[0];
        }

      // ==========================================================
      // --- AI VS MANUAL CASCADE LOGIC ---
      // ==========================================================
      if(aiActive)
      {
         // PYTHON STRATEGY: Only check if Fast < Slow (Matches AI Backtest exactly)
         if(!(maValues[0] < maValues[1])) 
            return false;
      }
      else
      {
         // STANDARD STRATEGY: Full 5-MA Cascade
         if(!(maValues[0] <= maValues[1] && maValues[1] <= maValues[2] &&
              maValues[2] <= maValues[3] && maValues[3] <= maValues[4]))
           {
            return false;
           }
      }
      // ==========================================================
     }

   return true;
  }

//+------------------------------------------------------------------+
//| Check VWAP buy signal - UPDATED (CROSSOVER LOGIC)                |
//+------------------------------------------------------------------+
bool CheckVWAPBuySignal(int symbolIndex, double currentPrice)
  {
   string symbol = SymbolData[symbolIndex].symbol;
   bool signal = true;

   if(UseVWAP1)
     {
      signal = signal && (currentPrice > SymbolData[symbolIndex].VWAP1.Value);
     }

   if(UseVWAP2)
     {
      // LOGIC: Buy if price CROSSES ABOVE the High VWAP
      // We compare Current Price vs Current VWAP, and Previous Close vs Current VWAP
      // (Using current VWAP for both simplifies the check and avoids history lag issues)

      double prevPrice = MBP_IsExternalCustomAnalysisSymbol(symbol) ?
                         iClose(symbol, PERIOD_M1, 1) : iClose(symbol, PERIOD_CURRENT, 1);
      double vwapHigh = SymbolData[symbolIndex].VWAP2_High.Value;

      // 1. Currently Above
      bool isAbove = (currentPrice > vwapHigh);

      // 2. Previously Below or Equal
      bool wasBelow = (prevPrice <= vwapHigh);

      if(isAbove && wasBelow)
        {
         // Valid Crossover
         signal = signal && true;
         // Print(symbol, " VWAP2 Buy Crossover Detected");
        }
      else
        {
         // No crossover this tick
         // If you want "State" (just being above), remove '&& wasBelow'.
         // But for "Cross", this is required.
         signal = false;
        }
     }

   if(UseVWAP3)
     {
      signal = signal && (currentPrice > SymbolData[symbolIndex].VWAP3.Value);
     }

   return signal;
  }
  
//+------------------------------------------------------------------+
//| Check VWAP sell signal - UPDATED (CROSSOVER LOGIC)               |
//+------------------------------------------------------------------+
bool CheckVWAPSellSignal(int symbolIndex, double currentPrice)
  {
   string symbol = SymbolData[symbolIndex].symbol;
   bool signal = true;

   if(UseVWAP1)
     {
      signal = signal && (currentPrice < SymbolData[symbolIndex].VWAP1.Value);
     }

   if(UseVWAP2)
     {
      // LOGIC: Sell if price CROSSES BELOW the Low VWAP

      double prevPrice = MBP_IsExternalCustomAnalysisSymbol(symbol) ?
                         iClose(symbol, PERIOD_M1, 1) : iClose(symbol, PERIOD_CURRENT, 1);
      double vwapLow = SymbolData[symbolIndex].VWAP2_Low.Value;

      // 1. Currently Below
      bool isBelow = (currentPrice < vwapLow);

      // 2. Previously Above or Equal
      bool wasAbove = (prevPrice >= vwapLow);

      if(isBelow && wasAbove)
        {
         // Valid Crossover
         signal = signal && true;
         // Print(symbol, " VWAP2 Sell Crossover Detected");
        }
      else
        {
         signal = false;
        }
     }

   if(UseVWAP3)
     {
      signal = signal && (currentPrice < SymbolData[symbolIndex].VWAP3.Value);
     }

   return signal;
  }

//+------------------------------------------------------------------+
//| Check Opening Range Reversal Signals (FIXED)                     |
//+------------------------------------------------------------------+
void CheckORReversalSignals(int symbolIndex)
  {
   if(!MBP_AllowRenkoV3EntryEvaluation(symbolIndex))
      return;
   string symbol = SymbolData[symbolIndex].symbol;
   MqlDateTime ny_time;
   ConvertToNYTime(TimeCurrent(), ny_time);

// -------------------------------------------------------------
// 1. PER-SYMBOL DAY RESET
// -------------------------------------------------------------
   if(ny_time.day != SymbolData[symbolIndex].OR_LastDay)
     {
      SymbolData[symbolIndex].OR_Active = false;
      SymbolData[symbolIndex].OR_BreakoutOccurred = false;
      SymbolData[symbolIndex].OR_LastDay = ny_time.day;

      // Cleanup visual lines specific to this symbol
      ObjectDelete(0, "OR_High_" + symbol);
      ObjectDelete(0, "OR_Low_" + symbol);
     }

// -------------------------------------------------------------
// 2. IDENTIFY AND MEASURE RANGE
// -------------------------------------------------------------
   if(!SymbolData[symbolIndex].OR_Active)
     {
      // We need to find the specific 15m candle that started at OR_StartHour:OR_StartMinute
      int shift = -1;

      // Look back up to 24 hours (96 x 15m bars) to find the start bar
      for(int k=1; k<=96; k++)
        {
         datetime barTime = iTime(symbol, PERIOD_M15, k);
         if(barTime == 0)
            break;

         MqlDateTime barNY;
         ConvertToNYTime(barTime, barNY);

         if(barNY.hour == OR_StartHour && barNY.min == OR_StartMinute)
           {
            shift = k;
            break;
           }
        }

      // If we found the start bar
      if(shift != -1)
        {
         datetime barOpenTime = iTime(symbol, PERIOD_M15, shift);
         datetime barCloseTime = barOpenTime + PeriodSeconds(PERIOD_M15);

         // Ensure the bar has actually closed
         if(TimeCurrent() >= barCloseTime)
           {
            double high  = iHigh(symbol, PERIOD_M15, shift);
            double low   = iLow(symbol, PERIOD_M15, shift);
            double open  = iOpen(symbol, PERIOD_M15, shift);
            double close = iClose(symbol, PERIOD_M15, shift);
            double range = high - low;

            // Check ATR Threshold
            double atrValue=0.0;
            if(GetStableATR(symbolIndex,atrValue))
              {
               if(range >= (atrValue * OR_ATR_Threshold))
                 {
                  // FIX 2: Calculate Expiry based on the BAR CLOSE time, not current time
                  datetime expiry = barCloseTime + (OR_WindowMinutes * 60);

                  // Only activate if we are CURRENTLY within the allowed window
                  if(TimeCurrent() < expiry)
                    {
                     SymbolData[symbolIndex].OR_Active = true;
                     SymbolData[symbolIndex].OR_High = high;
                     SymbolData[symbolIndex].OR_Low = low;
                     SymbolData[symbolIndex].OR_WasBullish = (close > open);
                     SymbolData[symbolIndex].OR_ExpiryTime = expiry;
                     SymbolData[symbolIndex].OR_BreakoutOccurred = false;

                     // Draw unique lines for this symbol
                     DrawBoxLine("OR_High_" + symbol, high, clrGreen);
                     DrawBoxLine("OR_Low_" + symbol, low, clrRed);

                     if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print(symbol, " OR Active. Range: ", DoubleToString(range, _Digits),
                           " | Expires: ", TimeToString(expiry));
                    }
                 }
              }
           }
        }
     }

// -------------------------------------------------------------
// 3. MONITOR FOR TRADES
// -------------------------------------------------------------
   if(SymbolData[symbolIndex].OR_Active)
     {
      // Check Expiry
      if(TimeCurrent() > SymbolData[symbolIndex].OR_ExpiryTime)
        {
         SymbolData[symbolIndex].OR_Active = false;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(symbol, " OR Window Expired.");
         ObjectDelete(0, "OR_High_" + symbol);
         ObjectDelete(0, "OR_Low_" + symbol);
         return;
        }

      double currentPrice = SymbolInfoDouble(symbol, SYMBOL_BID);

      // --- SCENARIO A: 15m Was BULLISH -> Look for REVERSAL SELL ---
      if(SymbolData[symbolIndex].OR_WasBullish)
        {
         // 1. Check for Breakout ABOVE High (Bull Trap)
         if(currentPrice > SymbolData[symbolIndex].OR_High)
            SymbolData[symbolIndex].OR_BreakoutOccurred = true;

         if(SymbolData[symbolIndex].OR_BreakoutOccurred)
           {
            datetime barTime = iTime(symbol, OR_EntryTF, 1);
            if(barTime != SymbolData[symbolIndex].OR_LastCheckedBar)
              {
               bool signal = false;
               if(IsShootingStar(symbolIndex, OR_EntryTF, 1))
                 {
                  signal = true;
                 }
               else
                  if(IsBearishEngulfing(symbolIndex, OR_EntryTF, 1))
                    {
                     signal = true;
                    }

               if(signal && !IsBotPaused())
                 {
                  OpenTrade(symbolIndex, ORDER_TYPE_SELL);

                  SymbolData[symbolIndex].OR_Active = false;
                  ObjectDelete(0, "OR_High_" + symbol);
                  ObjectDelete(0, "OR_Low_" + symbol);
                 }
               SymbolData[symbolIndex].OR_LastCheckedBar = barTime;
              }
           }
        }
      // --- SCENARIO B: 15m Was BEARISH -> Look for REVERSAL BUY ---
      else
        {
         // 1. Check for Breakout BELOW Low (Bear Trap)
         if(currentPrice < SymbolData[symbolIndex].OR_Low)
            SymbolData[symbolIndex].OR_BreakoutOccurred = true;

         if(SymbolData[symbolIndex].OR_BreakoutOccurred)
           {
            datetime barTime = iTime(symbol, OR_EntryTF, 1);
            if(barTime != SymbolData[symbolIndex].OR_LastCheckedBar)
              {
               bool signal = false;
               if(IsHammer(symbolIndex, OR_EntryTF, 1))
                 {
                  signal = true;
                 }
               else
                  if(IsBullishEngulfing(symbolIndex, OR_EntryTF, 1))
                    {
                     signal = true;
                    }

               if(signal && !IsBotPaused())
                 {
                  OpenTrade(symbolIndex, ORDER_TYPE_BUY);

                  SymbolData[symbolIndex].OR_Active = false;
                  ObjectDelete(0, "OR_High_" + symbol);
                  ObjectDelete(0, "OR_Low_" + symbol);
                 }
               SymbolData[symbolIndex].OR_LastCheckedBar = barTime;
              }
           }
        }
     }
  }

//+------------------------------------------------------------------+
//| Check Spread vs ATR Filter                                       |
//+------------------------------------------------------------------+
bool CheckSpread(int symbolIndex, const bool forceRefresh=false)
  {
   if(MaxSpreadATR <= 0.0)
      return true; // Filter disabled

   // V3 throttle: avoid recalculating spread gate every tick per symbol.
   static long s_lastSpreadCheckMs[200];
   static bool s_lastSpreadPass[200];

   long nowMs = (long)GetTickCount();
   if(symbolIndex < 200 && !forceRefresh)
     {
      int intervalMs = (InpV3_SpreadCheckMs > 0) ? InpV3_SpreadCheckMs : 1000;
      if((nowMs - s_lastSpreadCheckMs[symbolIndex]) < intervalMs)
         return s_lastSpreadPass[symbolIndex];
      s_lastSpreadCheckMs[symbolIndex] = nowMs;
     }

   string analysisSymbol = SymbolData[symbolIndex].symbol;
   string execSymbol = GetBaseSymbol(analysisSymbol);

   double ask = SymbolInfoDouble(execSymbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(execSymbol, SYMBOL_BID);
   double spread = ask - bid;

   double atrValue=0.0;
   if(!GetStableATR(symbolIndex,atrValue))
     {
      // Do not cache a transient data-read failure as a real spread rejection.
      if(symbolIndex < 200)
        {
         s_lastSpreadCheckMs[symbolIndex] = 0;
         s_lastSpreadPass[symbolIndex] = false;
        }
      return false;
     }

   double maxAllowed = atrValue * MaxSpreadATR;
   bool pass = (spread <= maxAllowed);

   if(symbolIndex < 200)
     {
      s_lastSpreadPass[symbolIndex] = pass;
      if(forceRefresh) s_lastSpreadCheckMs[symbolIndex] = nowMs;
     }
   return pass;
  }

//+------------------------------------------------------------------+
//| Check Max Open Trades Filter (UPDATED)                           |
//+------------------------------------------------------------------+
bool CheckMaxOpenTrades(int symbolIndex)
{
   // 0 = Disabled
   if(Filter_MaxOpenTrades <= 0) return true;

   int count = 0;
   // Determine which symbol we are checking (base-symbol parsing handles custom suffixes).
   string checkSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   if(checkSymbol == "") checkSymbol = SymbolData[symbolIndex].symbol;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         long magic = PositionGetInteger(POSITION_MAGIC);
         // Check if trade belongs to this bot (standalone, coordinator, or any worker)
         if(IsAppTrade(magic) || IsAnyBotTrade(magic))
         {
            string sym = PositionGetString(POSITION_SYMBOL);

            if(Filter_GlobalTradeCount || sym == checkSymbol)
               count++;
         }
      }
   }

   if(count >= Filter_MaxOpenTrades)
   {
      // Limit reached, block new entries
      return false;
   }

   return true;
}

//+------------------------------------------------------------------+
//| Update Filter Statistics (Run in OnTick)                         |
//+------------------------------------------------------------------+
void UpdateFilterStats(int symbolIndex)
  {
   // 1. Initialize if needed
   if(ArraySize(FilterTracker) <= symbolIndex) InitFilterTracker(symbolIndex);

   // 2. Throttle expensive work in hot path
   static datetime s_lastRun[200];
   static datetime s_lastProcessedDealTime[200];
   datetime now = TimeCurrent();

   if(symbolIndex < 200)
     {
      if((now - s_lastRun[symbolIndex]) < 5)
         return;
      s_lastRun[symbolIndex] = now;
     }

   // 3. CHECK FOR RESET
   bool reset = false;
   if(FilterResetMode == FILTER_RESET_DAILY)
     {
      MqlDateTime curr, last;
      TimeCurrent(curr);
      TimeToStruct(FilterTracker[symbolIndex].LastResetTime, last);
      if(curr.day != last.day) reset = true;
     }

   if(reset)
     {
      FilterTracker[symbolIndex].DailyWins = 0;
      FilterTracker[symbolIndex].DailyLosses = 0;
      FilterTracker[symbolIndex].WinStreak = 0;
      FilterTracker[symbolIndex].LossStreak = 0;
      FilterTracker[symbolIndex].SessionNetProfit = 0;
      FilterTracker[symbolIndex].SessionStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      FilterTracker[symbolIndex].LastResetTime = now;
      FilterTracker[symbolIndex].StopTrading = false;
      FilterTracker[symbolIndex].StopReason = "";
      if(symbolIndex < 200) s_lastProcessedDealTime[symbolIndex] = FilterTracker[symbolIndex].LastResetTime;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG)) Print("Filters Reset (New Cycle)");
     }

   // 4. CHECK HIGHER TIMEFRAME BLOCK
   ENUM_TIMEFRAMES filterTF = GetFilterTimeframe();
   string symbol = SymbolData[symbolIndex].symbol;
   double currentBlockHigh = GetBoxLevelAtBar(symbolIndex, filterTF, 1, true);
   double currentBlockLow  = GetBoxLevelAtBar(symbolIndex, filterTF, 1, false);

   if(currentBlockHigh != FilterTracker[symbolIndex].LastBlockHigh ||
      currentBlockLow != FilterTracker[symbolIndex].LastBlockLow)
     {
      FilterTracker[symbolIndex].BlockWins = 0;
      FilterTracker[symbolIndex].BlockLosses = 0;
      FilterTracker[symbolIndex].LastBlockHigh = currentBlockHigh;
      FilterTracker[symbolIndex].LastBlockLow = currentBlockLow;
     }

   // 5. INCREMENTAL HISTORY SCAN
   datetime scanFrom = FilterTracker[symbolIndex].LastResetTime;
   if(symbolIndex < 200 && s_lastProcessedDealTime[symbolIndex] > scanFrom)
      scanFrom = s_lastProcessedDealTime[symbolIndex];

   if(!HistorySelect(scanFrom, now))
      return;

   int total = HistoryDealsTotal();
   datetime newestSeen = scanFrom;

   for(int i = 0; i < total; i++)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0) continue;

      if(HistoryDealGetInteger(ticket, DEAL_ENTRY) != DEAL_ENTRY_OUT)
         continue;

      datetime dealTime = (datetime)HistoryDealGetInteger(ticket, DEAL_TIME);
      if(symbolIndex < 200 && dealTime <= s_lastProcessedDealTime[symbolIndex])
         continue;

      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != GetBaseSymbol(symbol))
         continue;
      if(!IsAppTrade(HistoryDealGetInteger(ticket, DEAL_MAGIC)))
         continue;

      double profit = HistoryDealGetDouble(ticket, DEAL_PROFIT) +
                      HistoryDealGetDouble(ticket, DEAL_SWAP) +
                      HistoryDealGetDouble(ticket, DEAL_COMMISSION);

      FilterTracker[symbolIndex].SessionNetProfit += profit;

      if(profit > 0)
        {
         FilterTracker[symbolIndex].DailyWins++;
         FilterTracker[symbolIndex].WinStreak++;
         FilterTracker[symbolIndex].LossStreak = 0;
        }
      else if(profit < 0)
        {
         FilterTracker[symbolIndex].DailyLosses++;
         FilterTracker[symbolIndex].LossStreak++;
         FilterTracker[symbolIndex].WinStreak = 0;
        }

      if(dealTime > newestSeen) newestSeen = dealTime;
     }

   if(symbolIndex < 200) s_lastProcessedDealTime[symbolIndex] = newestSeen;

   // 6. CHECK LIMITS
   FilterTracker[symbolIndex].StopTrading = false;

   double startEq = FilterTracker[symbolIndex].SessionStartEquity;
   if(startEq > 0)
     {
      double pctChange = (FilterTracker[symbolIndex].SessionNetProfit / startEq) * 100.0;

      if(Filter_MaxPctLoss > 0 && pctChange <= -Filter_MaxPctLoss)
        {
         FilterTracker[symbolIndex].StopTrading = true;
         FilterTracker[symbolIndex].StopReason = "Max % Loss Hit: " + DoubleToString(pctChange, 2) + "%";
        }
      if(Filter_MaxPctGain > 0 && pctChange >= Filter_MaxPctGain)
        {
         FilterTracker[symbolIndex].StopTrading = true;
         FilterTracker[symbolIndex].StopReason = "Max % Gain Hit: " + DoubleToString(pctChange, 2) + "%";
        }
     }

   if(Filter_MaxWins > 0 && FilterTracker[symbolIndex].DailyWins >= Filter_MaxWins)
      { FilterTracker[symbolIndex].StopTrading = true; FilterTracker[symbolIndex].StopReason = "Max Wins Hit"; }
   if(Filter_MaxLosses > 0 && FilterTracker[symbolIndex].DailyLosses >= Filter_MaxLosses)
      { FilterTracker[symbolIndex].StopTrading = true; FilterTracker[symbolIndex].StopReason = "Max Losses Hit"; }
   if(Filter_MaxWinStreak > 0 && FilterTracker[symbolIndex].WinStreak >= Filter_MaxWinStreak)
      { FilterTracker[symbolIndex].StopTrading = true; FilterTracker[symbolIndex].StopReason = "Max Win Streak Hit"; }
   if(Filter_MaxLossStreak > 0 && FilterTracker[symbolIndex].LossStreak >= Filter_MaxLossStreak)
      { FilterTracker[symbolIndex].StopTrading = true; FilterTracker[symbolIndex].StopReason = "Max Loss Streak Hit"; }
  }

//+------------------------------------------------------------------+
//| Check Filters (Call before OpenTrade)                            |
//+------------------------------------------------------------------+
bool CheckFilters(int symbolIndex)
  {
   if(ArraySize(FilterTracker) <= symbolIndex) return true;

   if(FilterTracker[symbolIndex].StopTrading)
     {
      // Optional: Print once
      // Print("Trading Paused: ", FilterTracker[symbolIndex].StopReason);
      return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Get Next Higher Timeframe (Block Filter)                         |
//+------------------------------------------------------------------+
ENUM_TIMEFRAMES GetFilterTimeframe()
  {
   // 1. If multiple TFs selected, find the one higher than current
   int currentIdx = -1;
   int enabledCount = 0;
   
   for(int i=0; i<7; i++)
     {
      if(TimeframeEnabled[i])
        {
         enabledCount++;
         if(Timeframes[i] == _Period) currentIdx = i;
        }
     }

   // If only 1 selected or current not found, return current
   if(enabledCount <= 1 || currentIdx == -1) return _Period;

   // Find next enabled index
   for(int i = currentIdx + 1; i < 7; i++)
     {
      if(TimeframeEnabled[i]) return Timeframes[i];
     }

   return _Period; // Fallback
  }
//+------------------------------------------------------------------+






#endif // __MULTIBOTPRO_TRADEENTRY_MQH__

