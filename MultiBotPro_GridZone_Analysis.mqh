#ifndef __MULTIBOTPRO_GRIDZONE_ANALYSIS_MQH__
#define __MULTIBOTPRO_GRIDZONE_ANALYSIS_MQH__
//+------------------------------------------------------------------+
//|                              MultiBotPro_GridZone_Analysis.mqh   |
//|                Grid analysis, trailing, stacking, reconciliation  |
//|                                  Copyright 2025, MetaQuotes Ltd. |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, MetaQuotes Ltd."
#property link      "https://discord.com/channels/929723953415589918/929723953415589920"

//+------------------------------------------------------------------+
//| Check grid on tick (throttled entry point)                       |
//+------------------------------------------------------------------+
void CheckGridOnTick(int symbolIndex)
  {
   if(RiskMode != RISK_MODE_GRID) return;
   if(IsParallelWorkerMode() && G_WorkerConfigSignatureMismatch) return;
   if(IsBotPaused()) return;
   if(SymbolData[symbolIndex].GridProtectionPending) return;
// Limit grid checks to avoid too frequent operations
   if(TimeCurrent() - SymbolData[symbolIndex].LastGridCheckTime < 1) // Check at most once per second
      return;

   SymbolData[symbolIndex].LastGridCheckTime = TimeCurrent();

   // Phase 2 / target-reached gate is enforced inside CheckNewGridLevel
   // via basketState.GridPhase2Active — no symbol-level flag needed here.
   CheckNewGridLevel(symbolIndex);
  }

//+------------------------------------------------------------------+
//| Check for new grid level (Fixed: Transparency in Debt deferral)  |
//+------------------------------------------------------------------+
bool ReadGridAnchor(const int symbolIndex,const string execSymbol,double &lastGridPrice,
                    int &currentGridCount,ENUM_POSITION_TYPE &gridType,int &lastBasketId)
{
// 0. SCAN FOR LAST GRID PRICE (The "Worst" Entry) & extract basketId
   lastGridPrice = 0;
   currentGridCount = 0;
   gridType = POSITION_TYPE_BUY;
   bool foundAny = false;
   lastBasketId = BasketRuntimeIdForIndex(symbolIndex);
   datetime lastGridTime = 0;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == execSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;
            // Filter: Grid trades only (ignore Stack)
            bool isStack = (StringFind(comment, "Stack") >= 0);

            if(!isStack)
              {
               double price = PositionGetDouble(POSITION_PRICE_OPEN);
               ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
               datetime posTime = (datetime)PositionGetInteger(POSITION_TIME);

               if(!foundAny)
                 {
                  lastGridPrice = price;
                  gridType = type;
                  foundAny = true;
                 }
               else
                 {
                  // Find "Worst" Price (Lowest for Buy, Highest for Sell)
                  if(type == POSITION_TYPE_BUY)
                    {
                     if(price < lastGridPrice)
                        lastGridPrice = price;
                    }
                  else
                    {
                     if(price > lastGridPrice)
                        lastGridPrice = price;
                    }
                 }

               // Track most recent for basketId extraction
               if(posTime > lastGridTime)
                 {
                  lastGridTime = posTime;
                  lastBasketId = BasketIdFromCommentOrDefault(comment, lastBasketId);
                 }

               currentGridCount++;
              }
           }
        }
     }

   return foundAny && lastBasketId>=0;
}

bool RefreshGridGuide(const int index)
{
   string symbol=SymbolData[index].symbol;
   string exec=GetBaseSymbol(symbol);
   if(_Symbol!=symbol && _Symbol!=exec) return true;
   double anchor;
   int depth,basket;
   ENUM_POSITION_TYPE side;
   string name=BasketScopedObjectName(index,"Grid_NextLevel_",symbol);
   if(!ReadGridAnchor(index,exec,anchor,depth,side,basket))
   {
      ObjectDelete(0,name);
      return true;
   }
   SBasketState *state=FindBasketState(SymbolData[index],basket);
   if(state!=NULL && state.GridPhase2Active)
   {
      ObjectDelete(0,name);
      return true;
   }
   double price=NextGridPrice(index,exec,depth,anchor,side==POSITION_TYPE_BUY);
   if(price<=0) return false;
   DrawGridLine(name,price,clrOrange);
   return true;
}

void CheckNewGridLevel(int symbolIndex)
  {
   if(RiskMode != RISK_MODE_GRID) return;
   if(IsParallelWorkerMode() && G_WorkerConfigSignatureMismatch) return;
   // 1. BRIDGE SAFETY CHECK (Highest Priority)
   if(IsBridgeRuntimeEnabled())
   {
      string stopVar = MBP_GetPrimaryBridgeChannel() + "_STOP_FLAG";
      if(GlobalVariableCheck(stopVar)) {
         if(GlobalVariableGet(stopVar) > 0.1) return; // EXIT IMMEDIATELY
      }
   }

   // GLOBAL COOLDOWN BLOCK
   if(IsGlobalCooldownActive()) return;

   // ---------------------------------------------------------
   // 2. BRIDGE SAFETY CHECK (BLOCK NEW LEVELS/SEQUENCES)
   // ---------------------------------------------------------
   if(IsBridgeRuntimeEnabled())
   {
      string stopVar = MBP_GetPrimaryBridgeChannel() + "_STOP_FLAG";
      // We check if the variable exists AND if it is set to "1" (Blocked)
      if(GlobalVariableCheck(stopVar))
      {
         if(GlobalVariableGet(stopVar) > 0.1)
         {
             // Optional: Print once per minute to avoid log spam
             static uint lastLog = 0;
             if(GetTickCount() - lastLog > 60000) {
                 if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("🛡️ Grid sequencing blocked by the hedge master. Skipping the next grid-level check.");
                 lastLog = GetTickCount();
             }
             return; // EXIT: Do not calculate levels, do not trade.
         }
      }
   }
   // ---------------------------------------------------------

  // Only block if we are at Level 0 (starting a new sequence)
   if(SymbolData[symbolIndex].GridLevels == 0)
  {
   UpdateFilterStats(symbolIndex);
   if(!CheckFilters(symbolIndex)) return;
   if(!CheckMaxOpenTrades(symbolIndex)) return;
  }
   else if(Filter_MaxOpenTrades > 0 && !InpGridZoneRecycleSmallestAtMaxTrades)
  {
   if(!CheckMaxOpenTrades(symbolIndex)) return;
  }
   if(IsBotPaused())
      return;

// Execution Cooldown: Prevent double-checking while broker processes order
   if(TimeCurrent() - SymbolData[symbolIndex].LastTradeTime < 5)
      return;

   string symbol = SymbolData[symbolIndex].symbol;    // Analysis symbol
   string execSymbol = GetBaseSymbol(symbol);         // Real Market (Execution)
   string lineName = BasketScopedObjectName(symbolIndex, "Grid_NextLevel_", symbol);

   double lastGridPrice;
   int currentGridCount,lastBasketId;
   ENUM_POSITION_TYPE gridType;
   bool foundAny=ReadGridAnchor(symbolIndex,execSymbol,lastGridPrice,currentGridCount,gridType,lastBasketId);
// If no trades found on the ACTUAL execution symbol, reset and exit
   if(!foundAny || lastBasketId < 0)
     {
      ObjectDelete(0, lineName);
      SymbolData[symbolIndex].GridLevels = 0;
      return;
     }

   // Resolve basket state
   SBasketState* basketState = GetOrCreateBasketState(symbolIndex, lastBasketId);
   if(basketState == NULL) return;

// CLEANUP CHECK - already in Phase 2
   if(basketState.GridPhase2Active)
     {
      ObjectDelete(0, lineName);
      return;
     }

// Sync Memory
   SymbolData[symbolIndex].GridLevels = currentGridCount;

   double targetPrice = NextGridPrice(symbolIndex, execSymbol, currentGridCount, lastGridPrice, gridType == POSITION_TYPE_BUY);
   if(targetPrice <= 0.0) return;

// --- VISUAL UPDATE ---
   if(_Symbol == symbol || _Symbol == execSymbol)
      DrawGridLine(lineName, targetPrice, clrOrange);

// 4. CHECK TRIGGER
   double currentPrice = (gridType == POSITION_TYPE_BUY) ?
                         SymbolInfoDouble(execSymbol, SYMBOL_BID) :
                         SymbolInfoDouble(execSymbol, SYMBOL_ASK);

   bool createNewLevel = false;

   if(gridType == POSITION_TYPE_BUY)
     {
      if(currentPrice <= targetPrice)
         createNewLevel = true;
     }
   else
     {
      if(currentPrice >= targetPrice)
         createNewLevel = true;
     }

// 5. EXECUTE NEW LEVEL
   if(createNewLevel)
     {
      // --- SPREAD CHECK ---
      if(!CheckSpread(symbolIndex))
         return;

      string blockReason = "";
      if(IsHedgeBlocked())
         blockReason = "hedge master block";
      else
        {
         string symBlockReason = "";
         if(IsSymbolHedgeBlocked(symbolIndex, symBlockReason))
            blockReason = (symBlockReason != "") ? symBlockReason : "symbol hedge cooldown";
         else if(G_Cache_IsHardBlock)
            blockReason = "hard close block";
         else if(IsBridgeRuntimeEnabled())
           {
            long activeReqId = 0;
            datetime activeUntil = 0;
            if(G_BridgePending.active || G_BridgePending.approved)
               blockReason = "bridge approval pending";
            else if(IsBridgeChannelLockActive(MBP_GetPrimaryBridgeChannel(), activeReqId, activeUntil))
               blockReason = "bridge channel lock active";
            else if(IsMasterRiskStopActive())
               blockReason = "hedge master stop flag";
           }
        }

      if(blockReason != "")
        {
         static ulong s_lastGridBlockLogMs[];
         static string s_lastGridBlockReason[];
         int symCount = ArraySize(SymbolData);
         if(ArraySize(s_lastGridBlockLogMs) < symCount)
           {
            int prevSize = ArraySize(s_lastGridBlockLogMs);
            ArrayResize(s_lastGridBlockLogMs, symCount);
            ArrayResize(s_lastGridBlockReason, symCount);
            for(int k = prevSize; k < symCount; k++)
              {
               s_lastGridBlockLogMs[k] = 0;
               s_lastGridBlockReason[k] = "";
              }
           }
         ulong nowMs = GetTickCount64();
         if(symbolIndex >= 0 && symbolIndex < symCount &&
            (s_lastGridBlockReason[symbolIndex] != blockReason ||
             nowMs < s_lastGridBlockLogMs[symbolIndex] ||
             (nowMs - s_lastGridBlockLogMs[symbolIndex]) >= 30000))
           {
            s_lastGridBlockLogMs[symbolIndex] = nowMs;
            s_lastGridBlockReason[symbolIndex] = blockReason;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               PrintFormat("[Grid] %s Level %d held: %s", execSymbol, currentGridCount + 1, blockReason);
           }
         return;
        }

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("📈 Grid entry triggered: ", execSymbol);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(" - Level: ", currentGridCount + 1);

      // =================================================================
      // STRATEGY BRANCHING (DEBT & LOT SIZING WITH REALITY CHECK)
      // =================================================================
      double tradeLot = 0.0;
      double pendingPortion = 0.0;
      bool recoveryActive = false;

      // --- NEW: Calculate Dynamic Target ---
      double currentBaseTarget = GetDynamicProfitTarget(symbolIndex) ;

      // --- STEP A: OPTIMISTIC DEBT ALLOCATION ---
      // We calculate what we WANT to recover based on the Bank and Percentage
      int bankOwnerIdx = MBP_BankOwnerIndex(symbolIndex);
      double ownerPruneDebt = (bankOwnerIdx >= 0) ? SymbolData[bankOwnerIdx].AccumulatedPruningLoss : 0.0;
      int ownerRecovIter = (bankOwnerIdx >= 0) ? MathMax(1, SymbolData[bankOwnerIdx].RecoveryIteration) : 1;

      if(UsePruningRecovery && ownerPruneDebt > 0 && basketState.CurrentRecoveryPortion == 0)
        {
         double mult = ownerRecovIter;
         double pct = PruningRecovPercent * mult;
         if(pct > 100.0)
            pct = 100.0;

         pendingPortion = ownerPruneDebt * (pct / 100.0);
         if(pendingPortion < 0.01)
            pendingPortion = ownerPruneDebt;

         // Set Target = Dynamic Base + Debt
         basketState.GridTargetProfit = currentBaseTarget + pendingPortion;
         SymbolData[symbolIndex].GridTargetProfit = basketState.GridTargetProfit;
         recoveryActive = true;
        }
      else if(UsePruningRecovery && basketState.CurrentRecoveryPortion > 0)
        {
         // Preserve allocated debt recovery portion across Grid Level 3+
         basketState.GridTargetProfit = currentBaseTarget + basketState.CurrentRecoveryPortion;
         SymbolData[symbolIndex].GridTargetProfit = basketState.GridTargetProfit;
        }
      else
        {
         // No debt? Just set the Dynamic Base
         basketState.GridTargetProfit = currentBaseTarget;
         SymbolData[symbolIndex].GridTargetProfit = basketState.GridTargetProfit;
        }

      // --- STEP B: LOT CALCULATION & CAPPING ---
      ENUM_ORDER_TYPE calcOrderType = (gridType == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;

      if(GridStrategy == GRID_STRAT_AGGRESSIVE)
        {
         // AGGRESSIVE MODE: Use Math to calculate lot.
         // NOTE: This function returns a CAPPED lot if the math demands too much.
         tradeLot = CalculateAggressiveGridLot(symbolIndex, calcOrderType, currentPrice);
         if(tradeLot<=0) return;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("   [AGGRESSIVE] Calculated Lot: ", tradeLot);
        }
      else
        {
         // CONSERVATIVE MODE: Standard Multiplier
         tradeLot = 0.0; // OpenTrade will handle the default multiplier logic
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("   [CONSERVATIVE] Using Standard Multiplier");
        }

      // --- STEP C: REALITY CHECK (Adjust Debt if Lot was Capped) ---
      // If we are in Aggressive Mode AND Recovery is active, we check if the capped lot
      // is actually enough to recover the full 'pendingPortion'.
      if(recoveryActive && GridStrategy == GRID_STRAT_AGGRESSIVE)
        {
         double tickVal = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_VALUE);
         double tickSize = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_SIZE);

         // Get the Target Price used in calculation (set inside CalculateAggressiveGridLot)
         double aggrTarget = SymbolData[symbolIndex].GridAggressiveTargetPrice;

         // Calculate PROJECTED total profit at that target
         double projectedTotalProfit = 0.0;

         // 1. Existing Trades Equity
         for(int i = 0; i < PositionsTotal(); i++)
           {
            if(PositionSelectByTicket(PositionGetTicket(i)))
              {
               if(PositionGetString(POSITION_SYMBOL) == execSymbol && IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
                 {
                  string c = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, c))
               continue;
            if(StringFind(c, "Grid") >= 0 || StringFind(c, "Stack") >= 0)
                    {
                     double vol = PositionGetDouble(POSITION_VOLUME);
                     double open = PositionGetDouble(POSITION_PRICE_OPEN);
                     ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
                     double diff = (pType == POSITION_TYPE_BUY) ? (aggrTarget - open) : (open - aggrTarget);
                     projectedTotalProfit += (diff / tickSize) * tickVal * vol;
                     projectedTotalProfit += PositionGetDouble(POSITION_SWAP) + GetPositionCommission(PositionGetInteger(POSITION_IDENTIFIER));
                    }
                 }
              }
           }

         // 2. New Trade Profit
         double dist = MathAbs(aggrTarget - currentPrice);
         double newTradeProfit = (dist / tickSize) * tickVal * tradeLot;
         projectedTotalProfit += newTradeProfit;

         // 3. Compare Projected vs Target
         // If Projected is less than the required (Base + Debt), we must reduce the debt portion
         if(projectedTotalProfit < (currentBaseTarget + pendingPortion))
           {
            double maxPossibleRecovery = projectedTotalProfit - currentBaseTarget;
            if(maxPossibleRecovery < 0)
               maxPossibleRecovery = 0;

            // --- FIX: EXPLICIT LOGGING OF DEFERRAL ---
            double deferredAmount = pendingPortion - maxPossibleRecovery;

            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("   [REALITY CHECK] Lot Capped (", tradeLot, ").");
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("   > Reduced Target from $", DoubleToString(pendingPortion, 2), " to $", DoubleToString(maxPossibleRecovery, 2));
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("   > Deferred $", DoubleToString(deferredAmount, 2), " back to Bank.");

            pendingPortion = maxPossibleRecovery;
            basketState.GridTargetProfit = currentBaseTarget + pendingPortion;
            SymbolData[symbolIndex].GridTargetProfit = basketState.GridTargetProfit;
           }
        }

      // --- STEP D: FINALIZE DEBT TRACKING ---
      if(recoveryActive)
        {
         basketState.CurrentRecoveryPortion = pendingPortion;
         SymbolData[symbolIndex].CurrentRecoveryPortion = pendingPortion;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol, " Grid Recovery Active. Final Portion: $", DoubleToString(pendingPortion, 2));
        }

      // Execute Trade (Grid pruning runs post-execution once GridLevels actually increments)
      if(gridType == POSITION_TYPE_BUY)
         OpenTrade(symbolIndex, ORDER_TYPE_BUY, tradeLot);
      else
         OpenTrade(symbolIndex, ORDER_TYPE_SELL, tradeLot);

      ObjectDelete(0, lineName);
     }
  }

//+------------------------------------------------------------------+
//| Execute Grid Soft/Hard Pruning After Level Opens                 |
//+------------------------------------------------------------------+
void MBP_ExecuteGridPruningIfNeeded(int symbolIndex)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(!UseGridPruning || SymbolData[symbolIndex].GridLevels < PruningLevel)
      return;

   string execSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   int ownerIdx = MBP_BankOwnerIndex(symbolIndex);
   if(ownerIdx < 0) ownerIdx = symbolIndex;

   if(PruningStyle == PRUNING_SOFT)
     {
      ulong oldestTicket = 0;
      ulong oldestPosId = 0;
      datetime oldestTime = 0;
      bool foundOldest = false;

      for(int k = 0; k < PositionsTotal(); k++)
        {
         ulong t = PositionGetTicket(k);
         if(PositionSelectByTicket(t))
           {
            if(PositionGetString(POSITION_SYMBOL) == execSymbol && IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
              {
               string c = PositionGetString(POSITION_COMMENT);
               if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, c))
                  continue;
               if(StringFind(c, "Grid") >= 0 && StringFind(c, "Stack") < 0)
                 {
                  datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
                  if(!foundOldest || openTime < oldestTime)
                    {
                     foundOldest = true;
                     oldestTime = openTime;
                     oldestTicket = t;
                     oldestPosId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
                    }
                 }
              }
           }
        }

      if(oldestTicket > 0)
        {
         double pruneLoss = 0.0;
         if(PositionSelectByTicket(oldestTicket))
           {
            double netPL = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + GetPositionCommission(oldestPosId);
            if(netPL < 0.0) pruneLoss = MathAbs(netPL);
           }

         bool protectedTicket = SmartHedge_IsProtectedTicket(oldestTicket);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print(execSymbol, " Soft Pruning: Closing oldest grid trade: ", oldestTicket);
         if(Trade.PositionClose(oldestTicket))
           {
            MBP_MarkPositionBankAccounted(oldestPosId);
            if(!protectedTicket && IsBridgeRuntimeEnabled())
               SmartHedge_QueueSlaveClose(oldestTicket, execSymbol);
            if(SymbolData[symbolIndex].GridLevels > 0)
               SymbolData[symbolIndex].GridLevels--;
            if(UsePruningRecovery && pruneLoss > 0.0)
              {
               SymbolData[ownerIdx].AccumulatedPruningLoss = MBP_NormalizeBankAmount(SymbolData[ownerIdx].AccumulatedPruningLoss + pruneLoss);
               SymbolData[ownerIdx].RecoveryIteration = 1;
               SymbolData[symbolIndex].PruningOccurredThisSequence = true;
               MBP_SyncBanksToSameBaseClones(ownerIdx);
               AppendDebtLedgerEvent(execSymbol, "PRUNING_ADD", pruneLoss,
                                     SymbolData[ownerIdx].AccumulatedPruningLoss,
                                     SymbolData[ownerIdx].AccumulatedCriticalLoss);
               SaveBankState(ownerIdx);
              }
           }
        }
     }
   else // PRUNING_HARD
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(execSymbol, " ⚠️ Hard pruning triggered at level count ", SymbolData[symbolIndex].GridLevels, ".");
      CloseAllGridPositions(symbolIndex, "Hard Pruning (Limit Reached)");
     }
  }

//+------------------------------------------------------------------+
//| Check grid target on tick (Impulse Mark/Wait + Dollar Target)    |
//+------------------------------------------------------------------+
double MBP_ComputeNetBreakevenAnchor(const string trackingSymbol,
                                     const ENUM_POSITION_TYPE dir,
                                     const double currentPrice,
                                     const double fallbackEntry,
                                     const double netProfitMoney,
                                     const double netVolume)
{
   double tickValue = SymbolInfoDouble(trackingSymbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(trackingSymbol, SYMBOL_TRADE_TICK_SIZE);
   double moneyPerPrice = (tickSize > 0.0 && tickValue > 0.0 && netVolume > 0.0)
                          ? (netVolume * tickValue / tickSize) : 0.0;
   if(moneyPerPrice <= 0.0 || currentPrice <= 0.0)
      return fallbackEntry;

   double netBreakeven = (dir == POSITION_TYPE_BUY)
                         ? (currentPrice - (netProfitMoney / moneyPerPrice))
                         : (currentPrice + (netProfitMoney / moneyPerPrice));
   return (dir == POSITION_TYPE_BUY)
          ? MathMax(fallbackEntry, netBreakeven)
          : MathMin(fallbackEntry, netBreakeven);
}

void CheckGridTargetOnTick(int symbolIndex)
  {
   if(!CheckSpread(symbolIndex))
      return;
   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   bool filterByBasket = InpEnableMultiBaskets;

   if(TimeCurrent() - SymbolData[symbolIndex].LastTradeTime < 1)
      return;

// 1. GATHER DATA & extract basketId
   double totalGridProfit = 0;
   int gridCount = 0;
   double initialEntry = 0;
   ENUM_POSITION_TYPE direction = POSITION_TYPE_BUY;
   double totalBuyVol = 0.0;
   double totalSellVol = 0.0;
   double totalBuyEntryValue = 0.0;
   double totalSellEntryValue = 0.0;
   int lastBasketId = BasketRuntimeIdForIndex(symbolIndex);
   datetime lastGridTime = 0;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(filterByBasket && !IsPositionInBasket(symbolIndex, comment))
               continue;
            if(StringFind(comment, "Grid") >= 0 && StringFind(comment, "GridStack") < 0)
              {
               ulong posID = PositionGetInteger(POSITION_IDENTIFIER);
               double p = PositionGetDouble(POSITION_PROFIT);
               double s = PositionGetDouble(POSITION_SWAP);
               double c = GetPositionCommission(posID);
               totalGridProfit += (p + s + c);
               gridCount++;

               double vol = PositionGetDouble(POSITION_VOLUME);
               ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
               if(posType == POSITION_TYPE_BUY)
               {
                  totalBuyVol += vol;
                  totalBuyEntryValue += vol * PositionGetDouble(POSITION_PRICE_OPEN);
               }
               else
               {
                  totalSellVol += vol;
                  totalSellEntryValue += vol * PositionGetDouble(POSITION_PRICE_OPEN);
               }

               if(gridCount == 1)
                 {
                  direction = posType;
                  initialEntry = PositionGetDouble(POSITION_PRICE_OPEN);
                 }

               // Track most recent for basketId
               datetime posTime = (datetime)PositionGetInteger(POSITION_TIME);
               if(posTime > lastGridTime)
                 {
                  lastGridTime = posTime;
                  lastBasketId = BasketIdFromCommentOrDefault(comment, lastBasketId);
                 }
              }
           }
        }
     }

   if(gridCount == 0 || lastBasketId < 0)
      return;

   // Resolve basket state
   SBasketState* basketState = GetOrCreateBasketState(symbolIndex, lastBasketId);
   if(basketState == NULL) return;

   // Already in Phase 2 — nothing to do here
   if(basketState.GridPhase2Active)
      return;

   // Report phase-1 progress so a configured target waiting to be reached is
   // distinguishable from a manager that has stopped processing the basket.
   static datetime lastTargetStatusLog = 0;
   datetime statusNow = TimeCurrent();
   if(statusNow - lastTargetStatusLog >= 30 && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
   {
      PrintFormat("%s Grid phase-1 manager: basket=%d trades=%d net=$%.2f target_type=%s target=$%.2f target_ATR=%.2f tp_hit=%s phase1=%s",
                  trackingSymbol, lastBasketId, gridCount, totalGridProfit,
                  EnumToString(GridTargetType),
                  basketState.GridTargetProfit,
                  GridTargetATR,
                  (basketState.GridTPHit ? "true" : "false"),
                  (basketState.GridPhase1Active ? "true" : "false"));
      lastTargetStatusLog = statusNow;
   }

   double currentPrice = (direction == POSITION_TYPE_BUY) ?
                         SymbolInfoDouble(trackingSymbol, SYMBOL_BID) :
                         SymbolInfoDouble(trackingSymbol, SYMBOL_ASK);

   bool readyToTransition = false;

// =================================================================
// LOGIC A: IMPULSE TRANSITION (Single Trade Phase 1)
// =================================================================
   if(gridCount == 1)
     {
      double atrVal = 0.0;
      bool isAtrTarget = (GridTargetType == TARGET_PROFIT_ATR);
      if(isAtrTarget)
      {
         if(!GetTargetProfitATR(symbolIndex, atrVal))
            return;
         if(GridTargetATR <= 0.0 || !MathIsValidNumber(GridTargetATR))
            return;
      }
      else
      {
         if(!GetStableATR(symbolIndex, atrVal))
            return;
      }

      double impulseMultiplier = isAtrTarget ? GridTargetATR : GridImpulseATR;
      double impulseDist = atrVal * impulseMultiplier;
      double bufferDist  = 0.0;

      if(GridTransitionType == GRID_DIST_POINTS)
         bufferDist = GridTransitionDist * SymbolInfoDouble(trackingSymbol, SYMBOL_POINT);
      else
         bufferDist = atrVal * GridTransitionDist;

      double anchorEntry = initialEntry;
      if(isAtrTarget)
      {
         double singleVol = (direction == POSITION_TYPE_BUY) ? totalBuyVol : totalSellVol;
         anchorEntry = MBP_ComputeNetBreakevenAnchor(trackingSymbol, direction, currentPrice,
                                                     initialEntry, totalGridProfit, singleVol);
      }
      double priceX = (direction == POSITION_TYPE_BUY) ? (anchorEntry + impulseDist) : (anchorEntry - impulseDist);

      // STEP 1: MARK PRICE X
      if(!basketState.GridTPHit)
        {
         bool hitX = (direction == POSITION_TYPE_BUY && currentPrice >= priceX) ||
                     (direction == POSITION_TYPE_SELL && currentPrice <= priceX);
         if(isAtrTarget && totalGridProfit <= 0.0)
            hitX = false;

         if(hitX)
           {
            basketState.GridTPHit = true;
            basketState.GridTPHitPrice = priceX;
            SymbolData[symbolIndex].GridTPHit = true;
            SymbolData[symbolIndex].GridTPHitPrice = priceX;
           }
        }

      // STEP 2: CHECK BUFFER
      if(basketState.GridTPHit)
        {
         bool bufferCleared = false;
         double triggerPrice = 0.0;

         if(direction == POSITION_TYPE_BUY)
           {
            triggerPrice = basketState.GridTPHitPrice + bufferDist;
            if(currentPrice >= triggerPrice)
               bufferCleared = true;
           }
         else
           {
            triggerPrice = basketState.GridTPHitPrice - bufferDist;
            if(currentPrice <= triggerPrice)
               bufferCleared = true;
           }
         if(isAtrTarget && totalGridProfit <= 0.0)
            bufferCleared = false;

         if(bufferCleared)
           {
            readyToTransition = true;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(trackingSymbol, " Grid Buffer Cleared! Locking SL at Price X.");
           }
        }
     }

// =================================================================
// LOGIC B: DOLLAR TARGET (Recovery / Multiple Trades)
// =================================================================
   bool recoveryTargetReached = false;
   double recoveryTargetMarkPrice = 0.0;
   double recoveryTargetDistance = 0.0;
   ENUM_POSITION_TYPE netDirection = (totalBuyVol >= totalSellVol) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   double netCurrentPrice = (netDirection == POSITION_TYPE_BUY) ?
                            SymbolInfoDouble(trackingSymbol, SYMBOL_BID) :
                            SymbolInfoDouble(trackingSymbol, SYMBOL_ASK);

   if(gridCount > 1)
   {
      if(GridTargetType == TARGET_PROFIT_DOLLARS)
      {
         recoveryTargetReached = (totalGridProfit >= basketState.GridTargetProfit);
         recoveryTargetMarkPrice = netCurrentPrice;
      }
      else if(GridTargetType == TARGET_PROFIT_ATR)
      {
         if(GridTargetATR <= 0.0 || !MathIsValidNumber(GridTargetATR))
            return;
         double atr=0.0;
         if(!GetTargetProfitATR(symbolIndex, atr))
            return;
         recoveryTargetDistance = atr * GridTargetATR;
         double directionalEntry = (netDirection == POSITION_TYPE_BUY)
                                   ? ((totalBuyVol > 0.0) ? totalBuyEntryValue / totalBuyVol : initialEntry)
                                   : ((totalSellVol > 0.0) ? totalSellEntryValue / totalSellVol : initialEntry);
         double netVol = MathAbs(totalBuyVol - totalSellVol);
         double netAnchor = MBP_ComputeNetBreakevenAnchor(trackingSymbol, netDirection, netCurrentPrice,
                                                         directionalEntry, totalGridProfit, netVol);
         recoveryTargetMarkPrice = (netDirection == POSITION_TYPE_BUY)
                                   ? netAnchor + recoveryTargetDistance
                                   : netAnchor - recoveryTargetDistance;
         recoveryTargetReached = (totalGridProfit > 0.0) &&
                                 ((netDirection == POSITION_TYPE_BUY)
                                  ? (netCurrentPrice >= recoveryTargetMarkPrice)
                                  : (netCurrentPrice <= recoveryTargetMarkPrice));
      }
   }

   if(!readyToTransition && recoveryTargetReached)
     {
      if(!basketState.GridTPHit)
        {
         basketState.GridTPHit = true;
         basketState.GridTPHitPrice = recoveryTargetMarkPrice;
         SymbolData[symbolIndex].GridTPHit = true;
         SymbolData[symbolIndex].GridTPHitPrice = recoveryTargetMarkPrice;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("%s Grid target reached: basket=%d type=%s net=$%.2f target=$%.2f mark=%s ATR_distance=%g",
                        trackingSymbol, lastBasketId, EnumToString(GridTargetType), totalGridProfit,
                        basketState.GridTargetProfit,
                        DoubleToString(recoveryTargetMarkPrice, (int)SymbolInfoInteger(trackingSymbol, SYMBOL_DIGITS)),
                        recoveryTargetDistance);
        }

      double buffer = 0;
      double point = SymbolInfoDouble(trackingSymbol, SYMBOL_POINT);
      if(point <= 0.0) point = _Point;

      if(GridTransitionType == GRID_DIST_POINTS)
         buffer = GridTransitionDist * point;
      else
        {
         double atr=0.0;
         bool gotAtr = (GridTargetType == TARGET_PROFIT_ATR)
                       ? GetTargetProfitATR(symbolIndex, atr)
                       : GetStableATR(symbolIndex, atr);
         if(!gotAtr)
            return;
         buffer = atr * GridTransitionDist;
        }

      double hitPrice = basketState.GridTPHitPrice;

      bool atrNetProfitOk = (GridTargetType != TARGET_PROFIT_ATR || totalGridProfit > 0.0);
      if(netDirection == POSITION_TYPE_BUY)
        {
         if(atrNetProfitOk && netCurrentPrice >= (hitPrice + buffer))
            readyToTransition = true;
        }
      else
        {
         if(atrNetProfitOk && netCurrentPrice <= (hitPrice - buffer))
            readyToTransition = true;
        }
     }
   else
     {
      bool resetTargetHit = false;
      if(!readyToTransition && basketState.GridTPHit && gridCount > 1)
      {
         if(GridTargetType == TARGET_PROFIT_DOLLARS)
            resetTargetHit = (totalGridProfit < (basketState.GridTargetProfit * 0.8));
         else if(GridTargetType == TARGET_PROFIT_ATR && recoveryTargetDistance > 0.0)
            resetTargetHit = (netDirection == POSITION_TYPE_BUY)
                             ? (netCurrentPrice < basketState.GridTPHitPrice - recoveryTargetDistance * 0.2)
                             : (netCurrentPrice > basketState.GridTPHitPrice + recoveryTargetDistance * 0.2);
      }
      if(resetTargetHit)
        {
         basketState.GridTPHit = false;
         basketState.GridTPHitPrice = 0;
         SymbolData[symbolIndex].GridTPHit = false;
         SymbolData[symbolIndex].GridTPHitPrice = 0;
        }
     }

// EXECUTE TRANSITION
   if(readyToTransition)
     {
      if(HideSLTPDuringCloseBlock && G_Cache_IsDailyCloseBlock && GridCloseOnTP) return;
      TransitionToGridPhase2(symbolIndex, lastBasketId);
     }
  }

//+------------------------------------------------------------------+
//| Check and calculate trailing stop conditions (Fixed Full Version)|
//+------------------------------------------------------------------+
void CheckGridTrailingConditions(int symbolIndex)
{
   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   if(trackingSymbol == "")
      trackingSymbol = SymbolData[symbolIndex].symbol;
   bool filterByBasket = InpEnableMultiBaskets;

   // --- FIX 1: SYMBOL SPECIFIC PRECISION ---
   // We must use the specific symbol's Point/Digits, not the Chart's.
   // This is critical for Cross-Pairs (e.g. trading CHFJPY on a USTEC chart).
   int symDigits = (int)SymbolInfoInteger(trackingSymbol, SYMBOL_DIGITS);
   double symPoint = SymbolInfoDouble(trackingSymbol, SYMBOL_POINT);
   if(symPoint <= 0.0) symPoint = _Point;
   // ----------------------------------------

// 1. Determine Net Direction
   double buyVolume = 0;
   double sellVolume = 0;
   bool foundAny = false;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
         string comment = PositionGetString(POSITION_COMMENT);
         if(filterByBasket && !IsPositionInBasket(symbolIndex, comment))
            continue;
            if(StringFind(comment, "Grid") >= 0 || StringFind(comment, "Zone") >= 0 || StringFind(comment, "Stack") >= 0)
              {
               if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
                  buyVolume += PositionGetDouble(POSITION_VOLUME);
               else
                  sellVolume += PositionGetDouble(POSITION_VOLUME);

               foundAny = true;
              }
           }
        }
     }

   if(!foundAny)
      return;

// The winning side is the one with more volume (or defaults to Buy if equal)
   ENUM_POSITION_TYPE trailDirection = (buyVolume >= sellVolume) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;

// 2. Setup Prices
   double currentPrice = (trailDirection == POSITION_TYPE_BUY) ?
                         SymbolInfoDouble(trackingSymbol, SYMBOL_BID) :
                         SymbolInfoDouble(trackingSymbol, SYMBOL_ASK);

   double currentSL = SymbolData[symbolIndex].GridBasketStopLoss;
   double newSL = currentSL;
   long stopsLevelPts = SymbolInfoInteger(trackingSymbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevelPts = SymbolInfoInteger(trackingSymbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minStopDist = (double)(MathMax(stopsLevelPts, freezeLevelPts) + 2) * symPoint;

// 3. Trailing Logic (ATR or BOX)
   if(TrailType == TRAIL_BOX)
     {
      int trailLookback=EffectiveTrailBoxLookback(symbolIndex);
      int updateLevels=EffectiveTrailBoxUpdateLevels();
      double stepOrigin=(currentSL>0.0 ? currentSL : SymbolData[symbolIndex].GridBasketEntry);
      int crossedLevels=CountFavorableBoxLevels(symbolIndex,trailDirection,stepOrigin,currentPrice);
      bool boxStepReady=(currentSL<=0.0 || crossedLevels>=updateLevels);
      if(trailDirection == POSITION_TYPE_BUY)
        {
         // BUY: Scan the effective ATR-derived number of box segments. Pick LOWEST.
         int count = MathMin(SymbolData[symbolIndex].BoxLowCount, trailLookback);
         if(count > 0 && boxStepReady)
           {
            double safestLow = SymbolData[symbolIndex].BoxLow[0];
            for(int i = 1; i < count; i++)
              {
               if(SymbolData[symbolIndex].BoxLow[i] < safestLow)
                  safestLow = SymbolData[symbolIndex].BoxLow[i];
              }

            // Normalize Box Level before comparing
            safestLow = NormalizeDouble(safestLow, symDigits);

            // Trail Logic: Move UP
            // Logic: If current SL is 0 (First Run) OR SafestLow is better than Current SL
            if((currentSL == 0 || safestLow > currentSL) && safestLow < currentPrice)
               newSL = safestLow;
           }
        }
      else
        {
         // SELL: Scan the effective ATR-derived number of box segments. Pick HIGHEST.
         int count = MathMin(SymbolData[symbolIndex].BoxHighCount, trailLookback);
         if(count > 0 && boxStepReady)
           {
            double safestHigh = SymbolData[symbolIndex].BoxHigh[0];
            for(int i = 1; i < count; i++)
              {
               if(SymbolData[symbolIndex].BoxHigh[i] > safestHigh)
                  safestHigh = SymbolData[symbolIndex].BoxHigh[i];
              }

            // Normalize Box Level before comparing
            safestHigh = NormalizeDouble(safestHigh, symDigits);

            // Trail Logic: Move DOWN
            // Logic: If current SL is 0 (First Run) OR SafestHigh is lower than Current SL
            if((currentSL == 0 || safestHigh < currentSL) && safestHigh > currentPrice)
               newSL = safestHigh;
           }
        }
     }
   else if(TrailType == TRAIL_ATR)
     {
         double atrValue=0.0;
         if(!GetStableATR(symbolIndex,atrValue))
            return;
         {

            // Proceed only if ATR is valid
            if(atrValue > 0)
            {
               double stepDist = atrValue * TrailATR_Update;
               double trailDistanceATR=MathMax(0.0,TrailATR_Multiplier);
               if(UseProgressiveStackTrail)
               {
                  // In progressive mode, ATR_Update is the starting trail gap;
                  // ATR_Multiplier is the hard lower bound. Each upcoming
                  // stack level applies another 25% reduction, independently
                  // for this basket only.
                  double floorATR=MathMax(0.0,TrailATR_Multiplier);
                  double baseATR=MathMax(floorATR,MathMax(0.0,TrailATR_Update));
                  int upcomingStackLevel=SymbolData[symbolIndex].GridStackLevels+1;
                  int tightenStart=MathMax(1,StackTrailTightenStartLevel);
                  trailDistanceATR=baseATR;
                  if(upcomingStackLevel>=tightenStart)
                  {
                     int tightenSteps=upcomingStackLevel-tightenStart+1;
                     trailDistanceATR=MathMax(floorATR,baseATR*MathPow(0.75,tightenSteps));
                  }
               }
               double requiredDist=atrValue*trailDistanceATR;
               if(requiredDist < minStopDist) requiredDist = minStopDist;

               if(trailDirection == POSITION_TYPE_BUY)
                 {
                  // Calculate raw candidate
                  double candidateSL = currentPrice - requiredDist;

                  // FIX: Normalize candidate to symbol digits immediately
                  candidateSL = NormalizeDouble(candidateSL, symDigits);

                  // --- FIX 2: HANDLE INITIALIZATION (CurrentSL == 0) ---
                  // If SL is 0, we accept the first valid calculation immediately.
                  // Otherwise, we require the move to be larger than 'stepDist'.
                  if(currentSL == 0 || candidateSL > (currentSL + stepDist))
                    {
                     newSL = candidateSL;
                    }
                 }
               else // SELL
                 {
                  // Calculate raw candidate
                  double candidateSL = currentPrice + requiredDist;

                  // FIX: Normalize candidate to symbol digits immediately
                  candidateSL = NormalizeDouble(candidateSL, symDigits);

                  // --- FIX 2: HANDLE INITIALIZATION (CurrentSL == 0) ---
                  // If SL is 0, we accept the first valid calculation immediately.
                  // Otherwise, we require the move to be lower than 'currentSL - stepDist'.
                  if(currentSL == 0 || candidateSL < (currentSL - stepDist))
                    {
                     newSL = candidateSL;
                    }
                 }
            }
           }
     }
   else if(TrailType == TRAIL_POINTS)
     {
      double requiredDist = MathMax(1.0, TrailPoints) * symPoint;
      if(requiredDist < minStopDist) requiredDist = minStopDist;
      double stepDist = MathMax(1.0, TrailPointsStep) * symPoint;
      if(trailDirection == POSITION_TYPE_BUY)
        {
         double candidateSL = NormalizeDouble(currentPrice - requiredDist, symDigits);
         if(currentSL == 0 || candidateSL > (currentSL + stepDist))
            newSL = candidateSL;
        }
      else
        {
         double candidateSL = NormalizeDouble(currentPrice + requiredDist, symDigits);
         if(currentSL == 0 || candidateSL < (currentSL - stepDist))
            newSL = candidateSL;
        }
     }

   if(SymbolData[symbolIndex].GridTPHitPrice > 0.0)
     {
      if(trailDirection == POSITION_TYPE_BUY && newSL < SymbolData[symbolIndex].GridTPHitPrice)
         newSL = currentSL;
      if(trailDirection == POSITION_TYPE_SELL && newSL > SymbolData[symbolIndex].GridTPHitPrice)
         newSL = currentSL;
     }

// 4. Submit Update
   // Ensure final value is normalized
   newSL = NormalizeDouble(newSL, symDigits);

   // Only update if value changed and is non-zero
   if(newSL != 0 && MathAbs(newSL - currentSL) > symPoint)
     {
      // Verify Logic Safety (Don't set SL on wrong side of price or inside broker stops/freeze level)
      bool safe = false;
      if(trailDirection == POSITION_TYPE_BUY && newSL <= currentPrice - minStopDist) safe = true;
      if(trailDirection == POSITION_TYPE_SELL && newSL >= currentPrice + minStopDist) safe = true;

      if(safe)
      {
         SymbolData[symbolIndex].PendingTrailSL = newSL;
         SymbolData[symbolIndex].HasPendingTrail = true;
         SymbolData[symbolIndex].PendingTrailMasterMoved = false;
      }
     }
}

//+------------------------------------------------------------------+
//| Update all grid/zone stop losses (FIXED: StopsLevel Safety Check)|
//+------------------------------------------------------------------+
bool UpdateAllGridStopLosses(int symbolIndex,const bool forcePhase2=false)
{
   if(HideSLTPDuringCloseBlock && G_Cache_IsDailyCloseBlock) return false;
   ulong nowMs=GetTickCount64();
   if(forcePhase2 && SymbolData[symbolIndex].GridStopUpdateAttemptMs>0 &&
      nowMs-SymbolData[symbolIndex].GridStopUpdateAttemptMs<500)
      return false;
   if(forcePhase2)
      SymbolData[symbolIndex].GridStopUpdateAttemptMs=nowMs;
   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   bool filterByBasket = InpEnableMultiBaskets;
   double gridBasketSL   = SymbolData[symbolIndex].GridBasketStopLoss;

   // If no Basket SL is defined yet, we cannot update anything.
   if(gridBasketSL == 0)
      return false;

   double validLevel = NormalizePrice(trackingSymbol, gridBasketSL);
   double bid = SymbolInfoDouble(trackingSymbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(trackingSymbol, SYMBOL_ASK);
   double point = SymbolInfoDouble(trackingSymbol, SYMBOL_POINT);

   // --- FIX: GET BROKER STOPS LEVEL ---
   // Get the minimum distance required by broker (in points)
   long stopsLevelPoints = SymbolInfoInteger(trackingSymbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevelPoints = SymbolInfoInteger(trackingSymbol, SYMBOL_TRADE_FREEZE_LEVEL);
   // Add a small safety buffer (e.g., 2 points) to prevent borderline rejections
   double minDistance = (MathMax(stopsLevelPoints,freezeLevelPoints) + 2) * point;
   double tickSize=SymbolInfoDouble(trackingSymbol,SYMBOL_TRADE_TICK_SIZE);
   double tolerance=MathMax(point*0.5,(tickSize>0.0 ? tickSize*0.5 : 0.0));
   int matchingPositions=0;
   bool allConfirmed=true;
   // -----------------------------------

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
         {
         string comment = PositionGetString(POSITION_COMMENT);
         if(filterByBasket && !IsPositionInBasket(symbolIndex, comment))
            continue;
            // Check if trade belongs to our basket system
            if(StringFind(comment, "Grid") >= 0 || StringFind(comment, "Stack") >= 0 || StringFind(comment, "Zone") >= 0)
            {
               matchingPositions++;
               double currentSL = PositionGetDouble(POSITION_SL);
               double currentTP = PositionGetDouble(POSITION_TP);
               ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);

               double newSL = currentSL;
               double newTP = currentTP;
               bool modify = false;

               // =================================================================
               // LOGIC FOR GRID MODE (Same Direction Basket)
               // =================================================================
               if(RiskMode == RISK_MODE_GRID)
               {
                  // In standard Grid Mode, all trades are usually in the same direction.
                  // The Basket SL serves as the HARD EXIT for everything.

                  // --- SAFETY CHECK ---
                  // Only modify if price is far enough away
                  double dist = (type == POSITION_TYPE_BUY) ? (bid - validLevel) : (validLevel - ask);

                  // We only update if the SL is "below" price for Buy or "above" price for Sell
                  // AND the distance is valid.
                  bool targetOnCorrectSide=(type==POSITION_TYPE_BUY) ?
                     (validLevel<bid-minDistance) : (validLevel>ask+minDistance);
                  bool existingStopAtLeastAsSafe=(currentSL>0.0) &&
                     ((type==POSITION_TYPE_BUY && currentSL>=validLevel-tolerance) ||
                      (type==POSITION_TYPE_SELL && currentSL<=validLevel+tolerance));
                  if(existingStopAtLeastAsSafe)
                  {
                     // A broker stop that is already tighter is confirmation;
                     // never replace it with a worse basket target.
                     modify=false;
                  }
                  else if(targetOnCorrectSide && dist > minDistance)
                  {
                     newSL = validLevel;
                     modify = true;
                  }
                  else allConfirmed=false;
               }
               // =================================================================
               // LOGIC FOR ZONE RECOVERY (Phase 2 - Hedged Basket)
               // =================================================================
               else if(RiskMode == RISK_MODE_ZONE_RECOVERY && (forcePhase2 || SymbolData[symbolIndex].GridPhase2Active))
               {
                  // In Zone Phase 2, we have Buys AND Sells.
                  // The Basket SL is a specific price level (Price X).

                  bool targetIsSL=false;
                  if(type == POSITION_TYPE_BUY)
                  {
                     // BUY: If Level < Bid, it's an SL.
                     if(validLevel < bid)
                     {
                        targetIsSL=true;
                        // Check distance: Bid must be higher than SL by minDistance
                        if((bid - validLevel) > minDistance)
                        {
                           if(MathAbs(currentSL - validLevel) > tolerance)
                           {
                              newSL = validLevel;
                              modify = true;
                           }
                        }
                     }
                     // BUY: If Level > Bid, it's a TP.
                     else
                     {
                        // Check distance: Level must be higher than Bid by minDistance
                        if((validLevel - bid) > minDistance)
                        {
                           if(MathAbs(currentTP - validLevel) > tolerance)
                           {
                              newTP = validLevel;
                              modify = true;
                           }
                        }
                     }
                  }
                  else // SELL
                  {
                     // SELL: If Level > Ask, it's an SL.
                     if(validLevel > ask)
                     {
                        targetIsSL=true;
                        // Check distance: SL must be higher than Ask by minDistance
                        if((validLevel - ask) > minDistance)
                        {
                           if(MathAbs(currentSL - validLevel) > tolerance)
                           {
                              newSL = validLevel;
                              modify = true;
                           }
                        }
                     }
                     // SELL: If Level < Ask, it's a TP.
                     else
                     {
                        // Check distance: Ask must be higher than Level by minDistance
                        if((ask - validLevel) > minDistance)
                        {
                           if(MathAbs(currentTP - validLevel) > tolerance)
                           {
                              newTP = validLevel;
                              modify = true;
                           }
                        }
                     }
                  }
                  if(!modify)
                  {
                     double confirmedLevel=targetIsSL ? currentSL : currentTP;
                     if(MathAbs(confirmedLevel-validLevel)>tolerance)
                        allConfirmed=false;
                  }
               }

               // =================================================================
               // EXECUTE MODIFICATION
               // =================================================================
               if(modify)
               {
                  bool requestOk=Trade.PositionModify(ticket,newSL,newTP);
                  uint retcode=Trade.ResultRetcode();
                  bool accepted=(retcode==TRADE_RETCODE_DONE || retcode==TRADE_RETCODE_NO_CHANGES);
                  bool verified=false;
                  if(requestOk && accepted && PositionSelectByTicket(ticket))
                  {
                     double actualSL=PositionGetDouble(POSITION_SL);
                     double actualTP=PositionGetDouble(POSITION_TP);
                     verified=(MathAbs(actualSL-newSL)<=tolerance && MathAbs(actualTP-newTP)<=tolerance);
                  }
                  if(!verified)
                  {
                     allConfirmed=false;
                     if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) &&
                        nowMs-SymbolData[symbolIndex].GridStopUpdateLogMs>=5000)
                       {
                        SymbolData[symbolIndex].GridStopUpdateLogMs=nowMs;
                        PrintFormat("%s phase 2 stop pending: ticket=%I64u request_ok=%s retcode=%u (%s) targetSL=%.*f targetTP=%.*f",
                           trackingSymbol,ticket,(requestOk?"true":"false"),retcode,Trade.ResultRetcodeDescription(),
                           (int)SymbolInfoInteger(trackingSymbol,SYMBOL_DIGITS),newSL,
                           (int)SymbolInfoInteger(trackingSymbol,SYMBOL_DIGITS),newTP);
                       }
                  }
               }
            }
         }
      }
   }
   return (matchingPositions>0 && allConfirmed);
}

//+------------------------------------------------------------------+
//| Close all grid/zone/stack positions for symbol                   |
//+------------------------------------------------------------------+
bool CloseAllGridPositions(int symbolIndex, string reason)
  {
   string symbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   int ownerIdx = MBP_BankOwnerIndex(symbolIndex);
   if(ownerIdx < 0) ownerIdx = symbolIndex;

   double basketNetProfit = 0.0;
   bool hasTrades = false;
   bool allowBlockingWait = MBP_ShouldAllowBlockingTradeWait(reason);
   ulong closedPosIds[];
   int closedPosCount = 0;

// 1. Calculate Profit Snapshot (For Manual/Bot Closes) & Collect Position IDs
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(PositionSelectByTicket(PositionGetTicket(i)))
        {
         if(PositionGetString(POSITION_SYMBOL) == symbol && IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string c = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, c))
               continue;
            if(StringFind(c, "Grid") >= 0 || StringFind(c, "Stack") >= 0 || StringFind(c, "Zone") >= 0)
              {
               ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
               basketNetProfit += (PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + GetPositionCommission(posId));
               hasTrades = true;
               bool seenPosId = false;
               for(int u = 0; u < closedPosCount; u++)
                 {
                  if(closedPosIds[u] == posId) { seenPosId = true; break; }
                 }
               if(!seenPosId && posId > 0)
                 {
                  ArrayResize(closedPosIds, closedPosCount + 1);
                  closedPosIds[closedPosCount++] = posId;
                 }
              }
           }
        }
     }

// 2. APPLY DEBT LOGIC (Flag hard pruning)
   if(UsePruningRecovery && hasTrades)
     {
      if(StringFind(reason, "Hard Pruning") >= 0)
        {
         SymbolData[symbolIndex].PruningOccurredThisSequence = true;
         SymbolData[ownerIdx].RecoveryIteration = 1;
         MBP_SyncBanksToSameBaseClones(ownerIdx);
        }
     }

// 3. Close Trades
   for(int i = PositionsTotal()-1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == symbol && IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;
            if(StringFind(comment, "Grid") >= 0 || StringFind(comment, "Stack") >= 0 || StringFind(comment, "Zone") >= 0)
              {
               bool protectedTicket = SmartHedge_IsProtectedTicket(ticket);
               if(Trade.PositionClose(ticket))
                 {
                  if(!protectedTicket && IsBridgeRuntimeEnabled())
                     SmartHedge_QueueSlaveClose(ticket, symbol);
                 }
              }

           }
        }
     }
   bool closePending=false;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL)!=symbol || !IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC))) continue;
      string comment=PositionGetString(POSITION_COMMENT);
      if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex,comment)) continue;
      if(StringFind(comment,"Grid")>=0 || StringFind(comment,"Stack")>=0 || StringFind(comment,"Zone")>=0)
      {
         closePending=true;
         break;
      }
   }
   if(closePending)
   {
      ulong now=GetTickCount64();
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) &&
         (SymbolData[symbolIndex].GridStopUpdateLogMs==0 || now-SymbolData[symbolIndex].GridStopUpdateLogMs>=5000))
      {
         SymbolData[symbolIndex].GridStopUpdateLogMs=now;
         Print(symbol," grid close pending: positions remain open; basket state retained for retry.");
      }
      return false;
   }

   // 4. Bridge Limit / Master Reset / Global Close wipe branch
   if(IsBridgeRuntimeEnabled() && (StringFind(reason, "Limit Hit") >= 0 || StringFind(reason, "Master Reset") >= 0 || StringFind(reason, "Global Close") >= 0))
     {
      for(int u = 0; u < closedPosCount; u++)
         MBP_MarkPositionBankAccounted(closedPosIds[u]);
      WipeBankState(symbolIndex);
      SymbolData[symbolIndex].LastGridReset = TimeCurrent() + 10;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         Print(symbol, " [SYSTEM CLEARED] Master Limit Hit (Bridge ON). Debt Banks wiped to prevent revenge trading.");
      ResetGridTracking(symbolIndex, true, BasketRuntimeIdForIndex(symbolIndex));
      return true;
     }

   // 5. Normal / Prune / TP / Basket SL / Margin Fail close reconciliation (never skipped)
   if(hasTrades && SymbolData[symbolIndex].LastGridReset <= TimeCurrent())
     {
      double historyNet = 0.0;
      bool allHistoryFound = (closedPosCount > 0);
      ulong maxCloseDealTicket = SymbolData[symbolIndex].LastBankReconcileDeal;

      if(closedPosCount > 0)
        {
         int maxWaitIters = allowBlockingWait ? 20 : 1; // up to 1000ms in 50ms slices only when blocking allowed
         for(int waitIter = 0; waitIter < maxWaitIters; waitIter++)
           {
            historyNet = 0.0;
            allHistoryFound = true;
            for(int u = 0; u < closedPosCount; u++)
              {
               ulong pid = closedPosIds[u];
               if(MBP_IsPositionBankAccounted(pid))
                  continue;
               bool hasOutDeal = false;
               double posNet = 0.0;
               if(HistorySelectByPosition(pid))
                 {
                  int dtot = HistoryDealsTotal();
                  for(int d = 0; d < dtot; d++)
                    {
                     ulong dt = HistoryDealGetTicket(d);
                     if(dt == 0) continue;
                     ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY);
                     if(de == DEAL_ENTRY_OUT || de == DEAL_ENTRY_OUT_BY)
                       {
                        hasOutDeal = true;
                        if(dt > maxCloseDealTicket) maxCloseDealTicket = dt;
                       }
                     posNet += HistoryDealGetDouble(dt, DEAL_PROFIT) +
                               HistoryDealGetDouble(dt, DEAL_SWAP) +
                               HistoryDealGetDouble(dt, DEAL_COMMISSION);
                    }
                 }
               if(!hasOutDeal)
                 {
                  allHistoryFound = false;
                  break;
                 }
               historyNet += posNet;
              }
            if(allHistoryFound || !allowBlockingWait)
               break;
            Sleep(50);
           }
        }

      for(int u = 0; u < closedPosCount; u++)
         MBP_MarkPositionBankAccounted(closedPosIds[u]);

      double resolvedNet = allHistoryFound ? historyNet : basketNetProfit;
      if(maxCloseDealTicket > SymbolData[symbolIndex].LastBankReconcileDeal)
         SymbolData[symbolIndex].LastBankReconcileDeal = maxCloseDealTicket;

      MBP_ApplyClosedSequenceToBanks(symbolIndex, resolvedNet, SymbolData[symbolIndex].PruningOccurredThisSequence, reason);
      if(SymbolData[symbolIndex].LastGridReset <= TimeCurrent())
         SymbolData[symbolIndex].LastGridReset = TimeCurrent();
     }

   // Reset tracking (already reconciled cleanly above)
   ResetGridTracking(symbolIndex, true, BasketRuntimeIdForIndex(symbolIndex));
   return true;
   }

//+------------------------------------------------------------------+
//| ResetGridTracking - UPDATED with Timestamp Protection            |
//+------------------------------------------------------------------+
void ResetGridTracking(int symbolIndex, bool skipReconciliation = false, int basketId = -1)
  {
   // 1. Reconcile (Only if not skipped AND not poisoned)
   if(!skipReconciliation)
     {
      // If Poisoned, Reconcile will auto-abort anyway, but skipping check saves a function call.
      if(SymbolData[symbolIndex].LastGridReset <= TimeCurrent())
      {
         if(SymbolData[symbolIndex].GridLevels > 0 ||
            SymbolData[symbolIndex].GridPhase2Active ||
            SymbolData[symbolIndex].ZoneActive ||
            SymbolData[symbolIndex].ZoneSeqCount > 0)
         {
            ReconcileSequenceFromHistory(symbolIndex);
         }
      }
     }

   // 2. Standard symbol-level resets
   SymbolData[symbolIndex].GridLevels = 0;
   SymbolData[symbolIndex].GridBasketVolume = 0.0;
   SymbolData[symbolIndex].GridBasketBaseLot = 0.0;
   SymbolData[symbolIndex].LastStackEntryPrice = 0.0;
   SymbolData[symbolIndex].LastStackSpacingLogMs = 0;
   SymbolData[symbolIndex].GridBasketEntry = 0.0;
   SymbolData[symbolIndex].GridBasketStopLoss = 0.0;
   SymbolData[symbolIndex].GridBasketTakeProfit = 0.0;
   SymbolData[symbolIndex].GridTargetReached = false;
   SymbolData[symbolIndex].GridProtectionPending = false;
   SymbolData[symbolIndex].GridProtectionBasketId = -1;
   SymbolData[symbolIndex].GridInTrailing = false;
   SymbolData[symbolIndex].GridInStacking = false;
   SymbolData[symbolIndex].GridPhase1Active = false;
   SymbolData[symbolIndex].GridPhase2Active = false;
   SymbolData[symbolIndex].CurrentGridSequence = 0;

   SymbolData[symbolIndex].GridEntries[0] = 0.0;
   for(int i = 0; i < 100; i++)
      SymbolData[symbolIndex].GridEntries[i] = 0.0;

   SymbolData[symbolIndex].GridStackLevels = 0;
   SymbolData[symbolIndex].LastStackLot = 0.0;
   SymbolData[symbolIndex].LastStackMult = 1.0;
   SymbolData[symbolIndex].LastStackTime = 0;
   SymbolData[symbolIndex].GridTrailUpdates = 0;
   SymbolData[symbolIndex].RawNextGridLot = 0.0;
   SymbolData[symbolIndex].LastUsedGridRawLot = 0.0;
   SymbolData[symbolIndex].RawNextStackLot = 0.0;
   SymbolData[symbolIndex].LastUsedStackRawLot = 0.0;

   SymbolData[symbolIndex].GridTPHit = false;
   SymbolData[symbolIndex].GridTPHitPrice = 0;
   SymbolData[symbolIndex].GridSequenceDepth = 0;

   SymbolData[symbolIndex].ZoneTopPrice = 0.0;
   SymbolData[symbolIndex].ZoneBottomPrice = 0.0;
   SymbolData[symbolIndex].ZoneActive = false;
   SymbolData[symbolIndex].ZoneSeqCount = 0;
   SymbolData[symbolIndex].ZoneResolved = false;

   SymbolData[symbolIndex].CurrentRecoveryPortion = 0.0;
   SymbolData[symbolIndex].PruningOccurredThisSequence = false;
   SmartHedge_ResetSymbol(symbolIndex);
   if(InpEnableMultiBaskets && SymbolData[symbolIndex].PositionCount == 0 && CountGridPositions(symbolIndex, true) == 0)
     {
      SymbolData[symbolIndex].BasketActive = false;
      SymbolData[symbolIndex].BasketInitialEntry = 0.0;
     }

   // 3. Reset basket-level state
   if(basketId >= 0)
     {
      // Reset specific basket — keep object, just zero its fields
      SBasketState* bs = GetOrCreateBasketState(symbolIndex, basketId);
      if(bs != NULL)
        {
         bs.GridPhase1Active       = false;
         bs.GridPhase2Active       = false;
         bs.GridTargetReached      = false;
         bs.GridProtectionPending  = false;
         bs.GridTPHit              = false;
         bs.GridTPHitPrice         = 0.0;
         bs.GridTargetProfit       = 0.0;
         bs.GridInTrailing         = false;
         bs.GridInStacking         = false;
         bs.GridBasketStopLoss     = 0.0;
         bs.GridBasketBaseLot      = 0.0;
         bs.LastStackEntryPrice    = 0.0;
         bs.LastStackSpacingLogMs  = 0;
         bs.PendingTrailSL         = 0.0;
         bs.HasPendingTrail        = false;
         bs.GridStackLevels        = 0;
         bs.GridTrailUpdates       = 0;
         bs.LastStackLot           = 0.0;
         bs.LastStackMult          = 1.0;
         bs.RawNextStackLot        = 0.0;
         bs.GridStack.Counter = 0;
         bs.GridStack.LastProcessedCounter = 0;
         bs.GridStack.SLMovedThisTick = false;
         bs.GridStack.LastSLMoveTime = 0;
         bs.GridStack.LastSLPrice = 0.0;
         bs.CurrentRecoveryPortion = 0.0;
         bs.ZoneActive             = false;
         bs.ZoneResolved           = false;
         bs.ZoneTopPrice           = 0.0;
         bs.ZoneBottomPrice        = 0.0;
         bs.ZoneNextLot            = 0.0;
         bs.ZoneSeqCount           = 0;
        }
     }
   else
     {
      // Global reset (basketId = -1): free ALL basket states for this symbol
      for(int i = 0; i < SymbolData[symbolIndex].BasketStateCount; i++)
        {
         if(CheckPointer(SymbolData[symbolIndex].BasketStates[i]) != POINTER_INVALID)
           {
            delete SymbolData[symbolIndex].BasketStates[i];
            SymbolData[symbolIndex].BasketStates[i] = NULL;
           }
        }
      SymbolData[symbolIndex].BasketStateCount = 0;
     }

   // 4. CRITICAL: UPDATE TIMESTAMP SAFELY
   if(SymbolData[symbolIndex].LastGridReset <= TimeCurrent())
   {
      SymbolData[symbolIndex].LastGridReset = TimeCurrent();
   }
  }

int EffectiveTrailBoxMultiplierLevels()
{
   return MathMax(1,(int)MathRound(MathMax(0.0,TrailATR_Multiplier)*0.5));
}

int EffectiveTrailBoxUpdateLevels()
{
   return MathMax(1,(int)MathRound(MathMax(0.0,TrailATR_Update)*0.5));
}

int CountLiveNormalStacks(const int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return 0;
   string execSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   if(execSymbol == "")
      return 0;
   int count = 0;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t))
         continue;
      if(PositionGetString(POSITION_SYMBOL) != execSymbol ||
         !IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;
      string c = PositionGetString(POSITION_COMMENT);
      if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, c))
         continue;
      if(StringFind(c, "Stack") >= 0 && StringFind(c, "Grid") < 0 && StringFind(c, "Zone") < 0)
         count++;
   }
   return count;
}

int EffectiveTrailBoxLookback(const int symbolIndex)
{
   int floorLevels=EffectiveTrailBoxMultiplierLevels();
   if(!UseProgressiveStackTrail || symbolIndex<0 || symbolIndex>=ArraySize(SymbolData))
      return floorLevels;
   int startLevel=MathMax(1,StackTrailTightenStartLevel);
   int activeStacks=(RiskMode == RISK_MODE_NONE) ? CountLiveNormalStacks(symbolIndex) : SymbolData[symbolIndex].GridStackLevels;
   int upcomingLevel=activeStacks+1;
   int baseLevels=MathMax(floorLevels,EffectiveTrailBoxUpdateLevels());
   if(upcomingLevel<startLevel)
      return baseLevels;
   int reductions=upcomingLevel-startLevel+1;
   int rounded=(int)MathRound(baseLevels*MathPow(0.75,reductions));
   return MathMax(floorLevels,rounded);
}

int CountFavorableBoxLevels(const int symbolIndex,const ENUM_POSITION_TYPE side,
                            const double fromPrice,const double toPrice)
{
   if(symbolIndex<0 || symbolIndex>=ArraySize(SymbolData) || fromPrice<=0.0 || toPrice<=0.0)
      return 0;
   int crossed=0;
   double epsilon=SymbolInfoDouble(GetBaseSymbol(SymbolData[symbolIndex].symbol),SYMBOL_POINT)*0.5;
   if(side==POSITION_TYPE_BUY)
   {
      if(toPrice<=fromPrice) return 0;
      int count=MathMin(SymbolData[symbolIndex].BoxHighCount,100);
      for(int i=0;i<count;i++)
      {
         double level=SymbolData[symbolIndex].BoxHigh[i];
         if(level>fromPrice+epsilon && level<=toPrice+epsilon) crossed++;
      }
   }
   else
   {
      if(toPrice>=fromPrice) return 0;
      int count=MathMin(SymbolData[symbolIndex].BoxLowCount,100);
      for(int i=0;i<count;i++)
      {
         double level=SymbolData[symbolIndex].BoxLow[i];
         if(level<fromPrice-epsilon && level>=toPrice-epsilon) crossed++;
      }
   }
   return crossed;
}

// Check the favorable travel from the last fill in this trade chain.
// A failed spacing check leaves the SL movement unconsumed, so the next
// confirmed trail update can retry when price has travelled far enough.
bool StackSpacingReady(const int symbolIndex,const ENUM_POSITION_TYPE side,const bool gridBasket)
{
   if(!UseStackMinSpacing || StackMinSpacingATR<=0.0)
      return true;
   if(symbolIndex<0 || symbolIndex>=ArraySize(SymbolData))
      return false;
   string execSymbol=GetBaseSymbol(SymbolData[symbolIndex].symbol);
   double lastEntry=SymbolData[symbolIndex].LastStackEntryPrice;
   if(lastEntry<=0.0)
   {
      if(!gridBasket && SymbolData[symbolIndex].MasterTicket>0 &&
         PositionSelectByTicket(SymbolData[symbolIndex].MasterTicket))
         lastEntry=PositionGetDouble(POSITION_PRICE_OPEN);
      else
      {
         long latestMsc=0;
         for(int i=PositionsTotal()-1;i>=0;i--)
         {
            ulong ticket=PositionGetTicket(i);
            if(ticket==0 || !PositionSelectByTicket(ticket)) continue;
            if(PositionGetString(POSITION_SYMBOL)!=execSymbol ||
               !IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC))) continue;
            string comment=PositionGetString(POSITION_COMMENT);
            if(gridBasket)
            {
               if(!IsPositionInBasket(symbolIndex,comment)) continue;
               if(StringFind(comment,"Grid")<0 && StringFind(comment,"Zone")<0 && StringFind(comment,"Stack")<0) continue;
            }
            else if(StringFind(comment,"Stack")<0 &&
                    PositionGetInteger(POSITION_TICKET)!=SymbolData[symbolIndex].MasterTicket)
               continue;
            long opened=(long)PositionGetInteger(POSITION_TIME_MSC);
            if(opened>=latestMsc)
            {
               latestMsc=opened;
               lastEntry=PositionGetDouble(POSITION_PRICE_OPEN);
            }
         }
      }
   }
   if(lastEntry<=0.0)
      return false;

   double market=(side==POSITION_TYPE_BUY) ? SymbolInfoDouble(execSymbol,SYMBOL_BID)
                                           : SymbolInfoDouble(execSymbol,SYMBOL_ASK);
   double favorable=(side==POSITION_TYPE_BUY) ? market-lastEntry : lastEntry-market;
   double required=0.0;
   int crossedBoxLevels=0;
   bool spacingMet=false;
   if(TrailType==TRAIL_BOX)
   {
      int requiredLevels=MathMax(1,(int)MathRound(MathMax(0.0,StackMinSpacingATR)*0.5));
      crossedBoxLevels=CountFavorableBoxLevels(symbolIndex,side,lastEntry,market);
      spacingMet=(crossedBoxLevels>=requiredLevels);
      required=(double)requiredLevels;
   }
   else
   {
      double atr=0.0;
      if(!GetStableATR(symbolIndex,atr) || atr<=0.0)
      {
         ulong now=GetTickCount64();
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) &&
            (SymbolData[symbolIndex].LastStackSpacingLogMs==0 || now-SymbolData[symbolIndex].LastStackSpacingLogMs>=5000))
         {
            SymbolData[symbolIndex].LastStackSpacingLogMs=now;
            Print(SymbolData[symbolIndex].symbol," stack spacing check waiting: stable ATR unavailable.");
         }
         return false;
      }
      required=atr*StackMinSpacingATR;
      spacingMet=(favorable+SymbolInfoDouble(execSymbol,SYMBOL_POINT)*0.5>=required);
   }
   if(!spacingMet)
   {
      ulong now=GetTickCount64();
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) &&
         (SymbolData[symbolIndex].LastStackSpacingLogMs==0 || now-SymbolData[symbolIndex].LastStackSpacingLogMs>=5000))
      {
         SymbolData[symbolIndex].LastStackSpacingLogMs=now;
         if(TrailType==TRAIL_BOX)
            PrintFormat("%s Basket B#%d box stack spacing wait: side=%s last_entry=%.*f crossed_levels=%d required_levels=%d (StackMinSpacingATR=%.2f -> %d box levels)",
               execSymbol,SymbolData[symbolIndex].BasketId,(side==POSITION_TYPE_BUY?"BUY":"SELL"),
               (int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS),lastEntry,crossedBoxLevels,(int)required,
               StackMinSpacingATR,(int)required);
         else
            PrintFormat("%s Basket B#%d stack spacing wait: side=%s last_entry=%.*f favorable=%.*f required=%.*f (ATR x %.2f)",
               execSymbol,SymbolData[symbolIndex].BasketId,(side==POSITION_TYPE_BUY?"BUY":"SELL"),
               (int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS),lastEntry,
               (int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS),favorable,
               (int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS),required,StackMinSpacingATR);
      }
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Check stack trades on tick (Tightened Stacking Logic)             |
//+------------------------------------------------------------------+
void CheckStackTradesOnTick(int symbolIndex)
  {
   if(IsBotPaused())
      return;
   if(SymbolData[symbolIndex].GridProtectionPending)
      return;
   if(!StackMode)
      return;
   string symbol = SymbolData[symbolIndex].symbol;
   bool useSpacingCadence = (UseStackMinSpacing && StackMinSpacingATR > 0.0);

// 1. NORMAL MODE STACKING
   if(RiskMode == RISK_MODE_NONE)
     {
      // With spacing enabled, once StackStart has been reached, test spacing
      // every tick. This decouples stack cadence from further SL updates.
      bool normalStackAttempt=useSpacingCadence ?
         (SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter>=StackStart) :
         SymbolData[symbolIndex].NonGridSLMovedThisTick;
      if(normalStackAttempt)
        {
         int profitMoves = SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter;
         int lastOpened = SymbolData[symbolIndex].NonGridStack.LastOpenedProfitMove;

         // Stacking tightened:
         // 1. Basket/trade SL has moved in profit (profitMoves > 0)
         // 2. Number of profit moves is strictly greater than StackStart
         // 3. Exactly one stack trade allowed per profit jump level
         if(profitMoves >= StackStart && (useSpacingCadence || profitMoves > lastOpened))
           {
            if(!CheckLastTradeLockedInProfit(symbolIndex, false))
              {
               SymbolData[symbolIndex].NonGridSLMovedThisTick = false;
               return;
              }

            datetime priorStackTime=SymbolData[symbolIndex].LastStackTime;
            OpenStackTrade(symbolIndex);
            if(SymbolData[symbolIndex].LastStackTime>priorStackTime)
            {
               SymbolData[symbolIndex].NonGridStack.LastOpenedProfitMove = profitMoves;
               SymbolData[symbolIndex].NonGridStack.LastProcessedCounter = SymbolData[symbolIndex].NonGridStack.Counter;
            }
           }

         // Consume only the one-tick signal; spaced retries continue through
         // the independent per-tick path above.
         SymbolData[symbolIndex].NonGridSLMovedThisTick = false;
        }
     }
// 2. GRID/ZONE PHASE 2 STACKING
   else
      if((RiskMode == RISK_MODE_GRID || RiskMode == RISK_MODE_ZONE_RECOVERY) && SymbolData[symbolIndex].GridPhase2Active)
        {
         bool gridStackAttempt=useSpacingCadence ?
            (SymbolData[symbolIndex].GridStack.ProfitMoveCounter>=StackStart) :
            SymbolData[symbolIndex].GridSLMovedThisTick;
         if(gridStackAttempt)
           {
            int profitMoves = SymbolData[symbolIndex].GridStack.ProfitMoveCounter;
            int lastOpened = SymbolData[symbolIndex].GridStack.LastOpenedProfitMove;

            // Stacking tightened:
            // 1. Basket SL has moved in profit
            // 2. Number of profit moves is strictly greater than StackStart
            // 3. Exactly one stack trade allowed per profit jump level
            if(profitMoves >= StackStart && (useSpacingCadence || profitMoves > lastOpened))
              {
               if(!CheckLastTradeLockedInProfit(symbolIndex, true))
                 {
                  SymbolData[symbolIndex].GridSLMovedThisTick = false;
                  return;
                 }

               int priorStackCount=SymbolData[symbolIndex].GridStackLevels;
               OpenGridStackTrade(symbolIndex);
               if(SymbolData[symbolIndex].GridStackLevels>priorStackCount)
               {
                  SymbolData[symbolIndex].GridStack.LastOpenedProfitMove = profitMoves;
                  SymbolData[symbolIndex].GridStack.LastProcessedCounter = SymbolData[symbolIndex].GridStack.Counter;
               }
              }
            SymbolData[symbolIndex].GridSLMovedThisTick = false;
           }
        }
  }

bool ConfirmBridgeForDirectTrade(int symbolIndex,
                                 ENUM_ORDER_TYPE orderType,
                                 string execSymbol,
                                 double execPrice,
                                 double sl,
                                 double tp,
                                 double totalLotSize,
                                 string comment)
  {
   if(!IsBridgeRuntimeEnabled())
      return true;

   if(IsMasterRiskStopActive())
      return false;

   if(G_BridgePending.active || G_BridgePending.approved)
      return false;

   BridgeProposal prop;
   ZeroMemory(prop);
   prop.time_msc = BuildUniqueBridgeRequestId(symbolIndex);
   prop.action   = 99;
   prop.type     = (orderType == ORDER_TYPE_BUY) ? 0 : 1;
   prop.lots     = totalLotSize;
   prop.ticket   = 0;

   double effectiveStop = 0.0;
   double slDistPoints = 0.0;
   double riskMoney = 0.0;
   string riskSource = "";
   string failureReason = "";
   if(!ResolveEffectiveBridgeRisk(symbolIndex, execSymbol, orderType, execPrice, sl, totalLotSize, false,
                                  effectiveStop, slDistPoints, riskMoney, riskSource, failureReason))
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat(EmojiWarning() + " Bridge proposal aborted: symbol=%s type=%s reason=%s",
                  execSymbol,
                  (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"),
                  failureReason);
      return false;
     }
   prop.risk_money = riskMoney;
   prop.master_dollar_per_unit = MBP_ComputeDollarPerPriceUnit(execSymbol);
   prop.master_sl_price = (sl > 0.0 ? sl : 0.0);
   prop.master_tp_price = (tp > 0.0 ? tp : 0.0);

   ArrayInitialize(prop.symbol, 0);
   StringToCharArray(execSymbol, prop.symbol, 0, ArraySize(prop.symbol));
   ArrayInitialize(prop.comment, 0);
   StringToCharArray(comment, prop.comment, 0, ArraySize(prop.comment));

   double pt = SymbolInfoDouble(execSymbol, SYMBOL_POINT);
   if(pt <= 0.0) pt = 1.0;
   prop.sl_dist_points = slDistPoints;
   prop.tp_dist_points = (tp > 0.0) ? (MathAbs(execPrice - tp) / pt) : 0.0;

   bool sqliteEnabled = V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath);
   string reqIdStr = StringFormat("%I64d", prop.time_msc);
   string bChannels[];
   int bChCount = MBP_ParseMasterBridgeChannels(bChannels);
   bool chUsesSqlite[];
   string propFiles[];
   string repFiles[];
   int chStates[];
   ArrayResize(chUsesSqlite, bChCount);
   ArrayResize(propFiles, bChCount);
   ArrayResize(repFiles, bChCount);
   ArrayResize(chStates, bChCount);
   ArrayInitialize(chStates, 0);

   for(int bc = 0; bc < bChCount; bc++)
   {
      string ch = bChannels[bc];
      propFiles[bc] = GetProposalFile(ch);
      repFiles[bc]  = GetReplyFile(ch);
      chUsesSqlite[bc] = sqliteEnabled;
      if(sqliteEnabled)
      {
         if(!V3_InsertProposalRow(InpV3_SQLitePath, ch, reqIdStr, prop))
            chUsesSqlite[bc] = false;
      }
      if(!chUsesSqlite[bc])
      {
         if(FileIsExist(repFiles[bc], FILE_COMMON))
            FileDelete(repFiles[bc], FILE_COMMON);
         int h = FileOpenRobust(propFiles[bc], FILE_WRITE|FILE_BIN|FILE_COMMON);
         if(h == INVALID_HANDLE)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(EmojiWarning(), " Failed to write bridge proposal [", ch, "] for direct stack trade.");
            for(int rc = 0; rc < bc; rc++)
               if(!chUsesSqlite[rc] && FileIsExist(propFiles[rc], FILE_COMMON)) FileDelete(propFiles[rc], FILE_COMMON);
            return false;
         }
         FileWriteStruct(h, prop);
         FileClose(h);
      }
   }

   int timeoutMs = (InpV3_HandshakeTimeoutMs > 0) ? InpV3_HandshakeTimeoutMs : 3000;
   ulong deadlineMs = GetTickCount64() + (ulong)timeoutMs;
   bool denied = false;
   while(GetTickCount64() < deadlineMs && !denied)
   {
      if(IsMasterRiskStopActive())
      {
         denied = true;
         break;
      }
      int approvedCnt = 0;
      for(int bc = 0; bc < bChCount; bc++)
      {
         if(chStates[bc] == 1)
         {
            approvedCnt++;
            continue;
         }
         string ch = bChannels[bc];
         if(chUsesSqlite[bc])
         {
            long replyRowId = -1;
            int replyAction = -1;
            string payloadJson = "";
            if(V3_SelectReplyRow(InpV3_SQLitePath, ch, reqIdStr, replyRowId, replyAction, payloadJson))
            {
               V3_DeleteReplyRow(InpV3_SQLitePath, replyRowId, ch);
               if(replyAction == 1) { chStates[bc] = 1; approvedCnt++; }
               else
               {
                  string note = (payloadJson != "") ? V3_ExtractJSONValue(payloadJson, "note") : "";
                  if(note == "slave_target_stop")
                  {
                     for(int sc = 0; sc < bChCount; sc++)
                        GlobalVariableSet(bChannels[sc] + "_STOP_FLAG", 1.0);
                     GlobalVariablesFlush();
                     if(!IsParallelWorkerMode())
                     {
                        m_total_stop_hit = true;
                        m_stop_reason = "Slave Target Gain Hit";
                        Master_SavePersistedStopState();
                        Master_SyncStopFlagGVs();
                        G_SystemState.SetTotalStopHit(true);
                        MasterPublishBridgeState(true);
                        G_ForceDashboardRefresh = true;
                     }
                  }
                  chStates[bc] = -1;
                  denied = true;
                  break;
               }
            }
         }
         else if(FileIsExist(repFiles[bc], FILE_COMMON))
         {
            int hr = FileOpen(repFiles[bc], FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
            if(hr != INVALID_HANDLE)
            {
               BridgeReply reply;
               ZeroMemory(reply);
               FileReadStruct(hr, reply);
               FileClose(hr);
               FileDelete(repFiles[bc], FILE_COMMON);
               FileDelete(propFiles[bc], FILE_COMMON);
               if(reply.action == 1) { chStates[bc] = 1; approvedCnt++; }
               else { chStates[bc] = -1; denied = true; break; }
            }
         }
      }

      if(approvedCnt >= bChCount)
      {
         if(IsMasterRiskStopActive())
            return false;
         return true;
      }
      if(denied)
         break;

      if(MBP_ShouldAllowBlockingTradeWait("direct_stack_bridge"))
         Sleep(5);
      else
         break;
   }

   for(int bc = 0; bc < bChCount; bc++)
   {
      if(!chUsesSqlite[bc])
      {
         if(FileIsExist(propFiles[bc], FILE_COMMON)) FileDelete(propFiles[bc], FILE_COMMON);
         if(FileIsExist(repFiles[bc], FILE_COMMON)) FileDelete(repFiles[bc], FILE_COMMON);
      }
   }
   if(!denied && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " Bridge handshake timed out for direct stack trade.");
   return false;
  }

//+------------------------------------------------------------------+
//| OpenStackTrade - FIXED (Reads Live Direction)                    |
//+------------------------------------------------------------------+
void OpenStackTrade(int symbolIndex)
  {
   if(IsBotPaused())
      return;
   if(RiskMode != RISK_MODE_NONE)
      return;
   if(IsParallelWorkerMode() && G_WorkerConfigSignatureMismatch)
      return;

   // 1. BRIDGE SAFETY CHECK
   if(IsMasterRiskStopActive())
      return;

   string analysisSymbol = SymbolData[symbolIndex].symbol;
   string execSymbol     = GetBaseSymbol(analysisSymbol);

// 1. Validate Master Position
   if(!PositionSelectByTicket(SymbolData[symbolIndex].MasterTicket))
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(analysisSymbol, " Error: Master ticket invalid/closed. Cannot stack.");
      return;
     }

// --- FIX START: READ LIVE DATA ---
// We get the type directly from the position to avoid cache errors
   ENUM_POSITION_TYPE masterType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   double masterVolume = PositionGetDouble(POSITION_VOLUME);
   double masterSL     = PositionGetDouble(POSITION_SL); // Use live SL as well
   if(!StackSpacingReady(symbolIndex,masterType,false))
      return;
// --- FIX END ---

// 2. Calculate Stack Multiplier
   int stackLevel = SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter - StackStart + 1;
   if(stackLevel < 1) stackLevel = 1;
   double newMultiplier=0.0;

// 3. LOT SIZE CALCULATION
   double baseRawStack = SymbolData[symbolIndex].LastUsedStackRawLot;
   if(baseRawStack<=0.000001)
   {
      long newestLiveStackMsc=0;
      double newestLiveStackVol=0.0;
      for(int i=0;i<PositionsTotal();i++)
      {
         ulong t=PositionGetTicket(i);
         if(!PositionSelectByTicket(t)) continue;
         if(PositionGetString(POSITION_SYMBOL)!=execSymbol ||
            !IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC))) continue;
         string c=PositionGetString(POSITION_COMMENT);
         if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex,c)) continue;
         if(StringFind(c,"Stack")<0) continue;
         long posMsc=PositionGetInteger(POSITION_TIME_MSC);
         double posVol=PositionGetDouble(POSITION_VOLUME);
         if(posVol>0.0 && posMsc>=newestLiveStackMsc)
         {
            newestLiveStackMsc=posMsc;
            newestLiveStackVol=posVol;
         }
      }
      if(newestLiveStackVol>0.000001)
         baseRawStack=newestLiveStackVol;
   }
   double minMultiplier=MathMax(0.0,MathMin(MinStackMultiplier,MaxStackMultiplier));
   double maxMultiplier=MathMax(minMultiplier,MathMax(MinStackMultiplier,MaxStackMultiplier));
   double growthFactor=MathMax(0.0,1.0+StackBoost);
   double rawStackLot=0.0;
   if(baseRawStack>0.000001)
      rawStackLot=baseRawStack*growthFactor;
   else
      rawStackLot=masterVolume*MathMax(minMultiplier,MathMin(maxMultiplier,StackInitial));

   double effectiveMultiplier=(masterVolume>0.0 ? rawStackLot/masterVolume : 0.0);
   effectiveMultiplier=MathMax(minMultiplier,MathMin(maxMultiplier,effectiveMultiplier));
   rawStackLot=masterVolume*effectiveMultiplier;

   if(GridMaxStake > 0.0 && rawStackLot > GridMaxStake)
      rawStackLot = GridMaxStake;

// 4. Broker Normalization
   double minLot = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_STEP);

   double maxAllowed=maxLot;
   if(MaxLotSizePerTrade>0.0) maxAllowed=MathMin(maxAllowed,MaxLotSizePerTrade);
   if(GridMaxStake>0.0) maxAllowed=MathMin(maxAllowed,GridMaxStake);
   if(lotStep<=0.0 || maxAllowed<minLot)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(execSymbol," stack skipped: invalid volume constraints min=",minLot," maxAllowed=",maxAllowed," step=",lotStep);
      return;
   }
   double lotSize=MathMin(rawStackLot,maxAllowed);
   lotSize=MathFloor(lotSize/lotStep+1e-9)*lotStep;
   if(lotSize<minLot)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(execSymbol," stack skipped: requested lot ",DoubleToString(rawStackLot,8)," is below broker minimum ",DoubleToString(minLot,8),"; it will not be rounded up.");
      return;
   }
   lotSize=NormalizeDouble(lotSize,8);
   newMultiplier=(masterVolume>0.0 ? lotSize/masterVolume : effectiveMultiplier);

// 5. Execution Setup
   double price = (masterType == POSITION_TYPE_BUY) ?
                  SymbolInfoDouble(execSymbol, SYMBOL_ASK) :
                  SymbolInfoDouble(execSymbol, SYMBOL_BID);

   string comment = TradeComment + " Stack";
   if(InpEnableMultiBaskets && SymbolData[symbolIndex].BasketId > 0)
      comment += StringFormat(" B#%d", SymbolData[symbolIndex].BasketId);

   price    = NormalizePrice(execSymbol, price);
   masterSL = NormalizePrice(execSymbol, masterSL);

   double stackAsk = SymbolInfoDouble(execSymbol, SYMBOL_ASK);
   double stackBid = SymbolInfoDouble(execSymbol, SYMBOL_BID);
   double liveSpreadPrice = MathMax(SymbolInfoDouble(execSymbol, SYMBOL_POINT), stackAsk - stackBid);
   double stackSlDist = MathAbs(price - masterSL);
   double minSafeSlDist = 2.5 * liveSpreadPrice;
   if(IsBridgeRuntimeEnabled())
   {
      double dpu = MBP_ComputeDollarPerPriceUnit(execSymbol);
      double estCommDist = (dpu > 0.0) ? (8.0 / dpu) : 0.0;
      minSafeSlDist = MathMax(4.0 * liveSpreadPrice, 2.5 * (liveSpreadPrice + estCommDist));
   }
   if(masterSL > 0.0 && stackSlDist < minSafeSlDist)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("%s stack skipped: SL distance (%.5f) < min safe friction distance (%.5f, spread=%.5f); avoids whipsaw sync burn.",
                     execSymbol, stackSlDist, minSafeSlDist, liveSpreadPrice);
      return;
   }

// 6. Send Trade
   ENUM_ORDER_TYPE stackOrderType = (masterType == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(!ConfirmBridgeForDirectTrade(symbolIndex, stackOrderType, execSymbol, price, masterSL, 0.0, lotSize, comment))
      return;
   if(IsMasterRiskStopActive())
      return;

   bool tradeResult = false;
   if(masterType == POSITION_TYPE_BUY)
      tradeResult = Trade.Buy(lotSize, execSymbol, price, masterSL, 0, comment);
   else
      tradeResult = Trade.Sell(lotSize, execSymbol, price, masterSL, 0, comment);

   if(tradeResult)
     {
      if(IsBridgeRuntimeEnabled())
         SendBridgeSignal((masterType == POSITION_TYPE_BUY), lotSize);
      SymbolData[symbolIndex].LastStackSL = masterSL;
      double stackFillPrice=Trade.ResultPrice();
      SymbolData[symbolIndex].LastStackEntryPrice=(stackFillPrice>0.0 ? stackFillPrice : price);
      SymbolData[symbolIndex].LastStackTime=TimeCurrent();
      // Preserve fractional growth across volume-step rounding, so small
      // increments eventually produce the next broker-valid lot size.
      SymbolData[symbolIndex].LastUsedStackRawLot = rawStackLot;
      SymbolData[symbolIndex].RawNextStackLot = rawStackLot;
      if(newMultiplier != SymbolData[symbolIndex].StackMultiplier)
         SymbolData[symbolIndex].StackUpdates++;
      SymbolData[symbolIndex].StackMultiplier=newMultiplier;

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol, " Stack Trade Opened Successfully!");
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("  - Level: ", stackLevel, " | Type: ", EnumToString(masterType));
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat("  - Base lot: %.8f | Previous stack lot: %.8f | Growth factor: %.4f | Multiplier: %.4f",
         masterVolume,baseRawStack,growthFactor,SymbolData[symbolIndex].StackMultiplier);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("  - Exec Lot: ", lotSize);
     }
   else
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(analysisSymbol, " FAILED to open stack trade. Error: ", GetLastError());
      SymbolData[symbolIndex].LastUsedStackRawLot = baseRawStack;
     }
  }

//+------------------------------------------------------------------+
//| OpenGridStackTrade - FIXED DIRECTION LOGIC FOR ZONE              |
//+------------------------------------------------------------------+
void OpenGridStackTrade(int symbolIndex)
  {
   if(IsBotPaused())
      return;
   if(RiskMode != RISK_MODE_GRID && RiskMode != RISK_MODE_ZONE_RECOVERY)
      return;
   if(IsParallelWorkerMode() && G_WorkerConfigSignatureMismatch)
      return;

   // 1. BRIDGE SAFETY CHECK
   if(IsMasterRiskStopActive())
      return;

   string analysisSymbol = SymbolData[symbolIndex].symbol;
   string execSymbol     = GetBaseSymbol(analysisSymbol);

// ---------------------------------------------------------
// 1. DETERMINE DIRECTION (Fix: Based on Net Volume, not Master)
// ---------------------------------------------------------
   ENUM_POSITION_TYPE gridType = POSITION_TYPE_BUY;
   double totalBuyVol = 0;
   double totalSellVol = 0;
   double taggedBaseVolume = 0.0;
   double oldestCoreVolume = 0.0;
   datetime oldestCoreTime = 0;
   int liveStackCount = 0;
   double newestLiveStackVol = 0.0;
   long newestLiveStackMsc = 0;
   bool foundAny = false;

// Scan ALL open positions for this symbol/magic to determine the winning side
   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == execSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string c = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, c))
               continue;
            if(StringFind(c,"Stack")<0)
            {
               double coreVolume=PositionGetDouble(POSITION_VOLUME);
               datetime coreTime=(datetime)PositionGetInteger(POSITION_TIME);
               if(StringFind(c,"Grid0")>=0 || StringFind(c,"Zone0")>=0)
                  taggedBaseVolume+=coreVolume;
               if(oldestCoreTime==0 || coreTime<oldestCoreTime)
               {
                  oldestCoreTime=coreTime;
                  oldestCoreVolume=coreVolume;
               }
               else if(coreTime==oldestCoreTime)
                  oldestCoreVolume+=coreVolume;
            }
            else
            {
               liveStackCount++;
               long posMsc = PositionGetInteger(POSITION_TIME_MSC);
               double posVol = PositionGetDouble(POSITION_VOLUME);
               if(posVol > 0.0 && posMsc >= newestLiveStackMsc)
                 {
                  newestLiveStackMsc = posMsc;
                  newestLiveStackVol = posVol;
                 }
            }
            // Check if trade belongs to the basket (Grid, Zone, or previous Stacks)
            if(StringFind(c, "Grid") >= 0 || StringFind(c, "Zone") >= 0 || StringFind(c, "Stack") >= 0)
              {
               if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
                  totalBuyVol += PositionGetDouble(POSITION_VOLUME);
               else
                  totalSellVol += PositionGetDouble(POSITION_VOLUME);

               foundAny = true;
              }
           }
        }
     }

   if(!foundAny)
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(execSymbol, " Error: Cannot open Grid Stack - No active basket found.");
      return;
     }

//
// Logic: If Sell Volume > Buy Volume, we are recovering DOWN. Stack SELL.
// If Buy Volume >= Sell Volume, we are recovering UP. Stack BUY.
   if(totalSellVol > totalBuyVol)
      gridType = POSITION_TYPE_SELL;
   else
      gridType = POSITION_TYPE_BUY;
   if(!StackSpacingReady(symbolIndex,gridType,true))
      return;

// ---------------------------------------------------------
// 2. CALCULATE LOT SIZE FROM THIS BASKET'S INITIAL LOT
// First stack = initial basket lot * StackInitial.
// Later stacks = last successful stack lot * (1 + StackBoost).
// ---------------------------------------------------------
   double baseVol=SymbolData[symbolIndex].GridBasketBaseLot;
   if(baseVol<=0.000001)
      baseVol=(taggedBaseVolume>0.000001 ? taggedBaseVolume : oldestCoreVolume);
   if(baseVol<=0.000001)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         Print(execSymbol," Basket B#",SymbolData[symbolIndex].BasketId," stack skipped: initial basket lot could not be recovered; refusing to size from aggregate exposure.");
      return;
   }
   SymbolData[symbolIndex].GridBasketBaseLot=baseVol;
   int existingStackCount=MathMax(SymbolData[symbolIndex].GridStackLevels,liveStackCount);
   int stackLevel=existingStackCount+1;
   double minMultiplier=MathMax(0.0,MathMin(MinStackMultiplier,MaxStackMultiplier));
   double maxMultiplier=MathMax(minMultiplier,MathMax(MinStackMultiplier,MaxStackMultiplier));
   double previousStackLot=(SymbolData[symbolIndex].LastStackLot>0.000001 ?
                              SymbolData[symbolIndex].LastStackLot : newestLiveStackVol);
   double previousSizingLot=(SymbolData[symbolIndex].RawNextStackLot>0.000001 ?
                              SymbolData[symbolIndex].RawNextStackLot : previousStackLot);
   if(liveStackCount>SymbolData[symbolIndex].GridStackLevels && newestLiveStackVol>0.000001)
      previousSizingLot=MathMax(previousSizingLot,newestLiveStackVol);
   double growthFactor=MathMax(0.0,1.0+StackBoost);
   double currentMult=0.0;
   double calculatedLot=0.0;
   if(previousSizingLot>0.000001 && existingStackCount>0)
   {
      calculatedLot=previousSizingLot*growthFactor;
      currentMult=calculatedLot/baseVol;
   }
   else
   {
      currentMult=MathMax(minMultiplier,MathMin(maxMultiplier,StackInitial));
      calculatedLot=baseVol*currentMult;
   }
   currentMult=MathMax(minMultiplier,MathMin(maxMultiplier,currentMult));
   calculatedLot=baseVol*currentMult;
   if(GridMaxStake>0.0 && calculatedLot>GridMaxStake)
      calculatedLot=GridMaxStake;
   currentMult=calculatedLot/baseVol;

// ---------------------------------------------------------
// 3. BROKER NORMALIZATION & SAFETY CAPS
// ---------------------------------------------------------
   double minLot = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_STEP);
   double maxAllowed=maxLot;
   if(MaxLotSizePerTrade>0.0) maxAllowed=MathMin(maxAllowed,MaxLotSizePerTrade);
   if(GridMaxStake>0.0) maxAllowed=MathMin(maxAllowed,GridMaxStake);
   if(lotStep<=0.0 || maxAllowed<minLot)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         Print(execSymbol," Basket B#",SymbolData[symbolIndex].BasketId," stack skipped: invalid volume constraints min=",minLot," maxAllowed=",maxAllowed," step=",lotStep);
      return;
   }
   double lotSize=MathMin(calculatedLot,maxAllowed);
   // Round down: volume-step normalization must not raise the intended stack size.
   lotSize=MathFloor(lotSize/lotStep+1e-9)*lotStep;
   if(lotSize<minLot)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(execSymbol," Basket B#",SymbolData[symbolIndex].BasketId," stack skipped: requested lot ",DoubleToString(calculatedLot,8)," is below broker minimum ",DoubleToString(minLot,8),"; it will not be rounded up.");
      return;
   }
   lotSize=NormalizeDouble(lotSize,8);
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("%s Basket B#%d stack sizing: level=%d base_lot=%.8f previous_stack_lot=%.8f previous_sizing_lot=%.8f factor=%.4f raw_lot=%.8f normalized_lot=%.8f",
         execSymbol,SymbolData[symbolIndex].BasketId,stackLevel,baseVol,previousStackLot,previousSizingLot,growthFactor,calculatedLot,lotSize);

// ---------------------------------------------------------
// 4. EXECUTION SETUP
// ---------------------------------------------------------
   double price = (gridType == POSITION_TYPE_BUY) ?
                  SymbolInfoDouble(execSymbol, SYMBOL_ASK) :
                  SymbolInfoDouble(execSymbol, SYMBOL_BID);

   string comment = TradeComment + " GridStack";
   if(InpEnableMultiBaskets && SymbolData[symbolIndex].BasketId > 0)
      comment += StringFormat(" B#%d", SymbolData[symbolIndex].BasketId);

// Basket SL is the "Safety Line" (Break Even or Profit Lock price)
   double basketSL = SymbolData[symbolIndex].GridBasketStopLoss;

   price    = NormalizePrice(execSymbol, price);
   basketSL = NormalizePrice(execSymbol, basketSL);

// CRITICAL SAFETY: Do not open stack if price has already crossed the Safety Line
   if(basketSL > 0)
     {
      if(gridType == POSITION_TYPE_BUY && basketSL >= price)
        {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(execSymbol," Basket B#",SymbolData[symbolIndex].BasketId," Stack Aborted: Price is through the basket SL.");
         return;
        }
      if(gridType == POSITION_TYPE_SELL && basketSL <= price)
        {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(execSymbol," Basket B#",SymbolData[symbolIndex].BasketId," Stack Aborted: Price is through the basket SL.");
         return;
        }
      if(IsBridgeRuntimeEnabled())
        {
         double stackAsk = SymbolInfoDouble(execSymbol, SYMBOL_ASK);
         double stackBid = SymbolInfoDouble(execSymbol, SYMBOL_BID);
         double liveSpreadPrice = MathMax(SymbolInfoDouble(execSymbol, SYMBOL_POINT), stackAsk - stackBid);
         double stackSlDist = MathAbs(price - basketSL);
         double dpu = MBP_ComputeDollarPerPriceUnit(execSymbol);
         double estCommDist = (dpu > 0.0) ? (8.0 / dpu) : 0.0;
         double minSafeSlDist = MathMax(4.0 * liveSpreadPrice, 2.5 * (liveSpreadPrice + estCommDist));
         if(stackSlDist < minSafeSlDist)
           {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               PrintFormat("%s grid stack skipped: SL distance (%.5f) < min safe friction distance (%.5f, spread=%.5f); avoids whipsaw sync burn.",
                           execSymbol, stackSlDist, minSafeSlDist, liveSpreadPrice);
            return;
           }
        }
     }

// ---------------------------------------------------------
// 5. SEND TRADE
// ---------------------------------------------------------
   ENUM_ORDER_TYPE stackOrderType = (gridType == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(!ConfirmBridgeForDirectTrade(symbolIndex, stackOrderType, execSymbol, price, basketSL, 0.0, lotSize, comment))
      return;
   if(IsMasterRiskStopActive())
      return;

   bool tradeResult = false;
   if(gridType == POSITION_TYPE_BUY)
      tradeResult = Trade.Buy(lotSize, execSymbol, price, basketSL, 0, comment);
   else
      tradeResult = Trade.Sell(lotSize, execSymbol, price, basketSL, 0, comment);

   if(tradeResult)
     {
      if(IsBridgeRuntimeEnabled())
         SendBridgeSignal((gridType == POSITION_TYPE_BUY), lotSize);
      SymbolData[symbolIndex].GridStackLevels=existingStackCount+1;
      SymbolData[symbolIndex].LastStackLot=lotSize;
      double stackFillPrice=Trade.ResultPrice();
      SymbolData[symbolIndex].LastStackEntryPrice=(stackFillPrice>0.0 ? stackFillPrice : price);
      SymbolData[symbolIndex].LastStackTime=TimeCurrent();
      SymbolData[symbolIndex].RawNextStackLot=calculatedLot;
      SymbolData[symbolIndex].LastUsedStackRawLot=calculatedLot;
      SymbolData[symbolIndex].LastStackMult=(baseVol>0.0 ? lotSize/baseVol : currentMult);
      SBasketState* stackBasketState=GetOrCreateBasketState(symbolIndex,BasketRuntimeIdForIndex(symbolIndex));
      if(stackBasketState!=NULL)
      {
         stackBasketState.GridStackLevels=SymbolData[symbolIndex].GridStackLevels;
         stackBasketState.LastStackLot=SymbolData[symbolIndex].LastStackLot;
         stackBasketState.LastStackMult=SymbolData[symbolIndex].LastStackMult;
         stackBasketState.RawNextStackLot=SymbolData[symbolIndex].RawNextStackLot;
         stackBasketState.GridBasketBaseLot=SymbolData[symbolIndex].GridBasketBaseLot;
         stackBasketState.LastStackEntryPrice=SymbolData[symbolIndex].LastStackEntryPrice;
      }
      // Note: We do NOT add this to GridBasketVolume to avoid messing up the original Zone calculations

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol, " ✅ Basket B#",SymbolData[symbolIndex].BasketId," stack trade opened. Level: ", SymbolData[symbolIndex].GridStackLevels,
            " | Lot: ", lotSize, " | Base: ",baseVol," | Mult: ", SymbolData[symbolIndex].LastStackMult);
     }
   else
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(execSymbol, " FAILED to open stack trade. Error: ", GetLastError());
     }
  }

//+------------------------------------------------------------------+
//| Apply pending trail updates - UPDATED FOR STACKING TRIGGER       |
//+------------------------------------------------------------------+
void ApplyPendingTrail(int symbolIndex)
  {
   if(HideSLTPDuringCloseBlock && G_Cache_IsDailyCloseBlock) return;
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData)) return;
   if(!SymbolData[symbolIndex].HasPendingTrail || SymbolData[symbolIndex].PendingTrailSL == 0.0)
      return;
   string symbol = SymbolData[symbolIndex].symbol;
   string execSymbol = GetBaseSymbol(symbol);
   double requestedSL = NormalizePrice(execSymbol,SymbolData[symbolIndex].PendingTrailSL);
   SBasketState* basketState = NULL;
   if(RiskMode == RISK_MODE_GRID || RiskMode == RISK_MODE_ZONE_RECOVERY)
     {
      basketState = GetOrCreateBasketState(symbolIndex, BasketRuntimeIdForIndex(symbolIndex));
      if(basketState != NULL && !SymbolData[symbolIndex].HasPendingTrail)
         MirrorBasketStateToSymbol(symbolIndex, basketState);
     }

   if(RiskMode == RISK_MODE_NONE)
     {
      ulong ticket=SymbolData[symbolIndex].MasterTicket;
      if(ticket==0 || !PositionSelectByTicket(ticket))
        {
         SymbolData[symbolIndex].HasPendingTrail=false;
         SymbolData[symbolIndex].PendingTrailSL=0.0;
         SymbolData[symbolIndex].PendingTrailMasterMoved=false;
         return;
        }

      double currentSL=PositionGetDouble(POSITION_SL);
      double openPrice=PositionGetDouble(POSITION_PRICE_OPEN);
      ENUM_POSITION_TYPE positionType=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double point=SymbolInfoDouble(execSymbol,SYMBOL_POINT);
      double tickSize=SymbolInfoDouble(execSymbol,SYMBOL_TRADE_TICK_SIZE);
      double tolerance=MathMax(point*0.5,(tickSize>0.0 ? tickSize*0.5 : 0.0));
      bool confirmed=(MathAbs(currentSL-requestedSL)<=tolerance);
      if(!confirmed)
        {
         bool requestOk=Trade.PositionModify(ticket,requestedSL,0.0);
         uint retcode=Trade.ResultRetcode();
         bool accepted=(retcode==TRADE_RETCODE_DONE || retcode==TRADE_RETCODE_NO_CHANGES);
         if(requestOk && accepted && PositionSelectByTicket(ticket))
         {
            double actualSL=PositionGetDouble(POSITION_SL);
            confirmed=(MathAbs(actualSL-requestedSL)<=tolerance);
            if(confirmed)
            {
               SymbolData[symbolIndex].PendingTrailMasterMoved=true;
               SymbolData[symbolIndex].MasterSL=actualSL;
               SymbolData[symbolIndex].MasterHasValidSL=true;
               SymbolData[symbolIndex].MasterSLMoved=true;
            }
         }
         if(!confirmed)
         {
            ulong now=GetTickCount64();
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) &&
               (SymbolData[symbolIndex].GridStopUpdateLogMs==0 || now-SymbolData[symbolIndex].GridStopUpdateLogMs>=5000))
            {
               SymbolData[symbolIndex].GridStopUpdateLogMs=now;
               PrintFormat("%s trailing stop pending: ticket=%I64u request_ok=%s retcode=%u (%s) requested=%.*f; will retry.",
                  execSymbol,ticket,(requestOk?"true":"false"),retcode,Trade.ResultRetcodeDescription(),
                  (int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS),requestedSL);
            }
            return;
         }
        }

      SymbolData[symbolIndex].MasterSL=requestedSL;
      SymbolData[symbolIndex].MasterHasValidSL=true;
      if(!ApplyMasterSLToStacks(symbolIndex,ticket,requestedSL))
         return;

      if(SymbolData[symbolIndex].PendingTrailMasterMoved)
      {
         SymbolData[symbolIndex].TrailUpdateCount++;
         double profitPoint=(point>0.0 ? point : _Point);
         bool inProfit=(positionType==POSITION_TYPE_BUY) ?
                       (requestedSL>openPrice+profitPoint) : (requestedSL<openPrice-profitPoint);
         SymbolData[symbolIndex].NonGridStack.Counter++;
         if(inProfit) SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter++;
         SymbolData[symbolIndex].NonGridSLMovedThisTick=true;
         SmartHedge_OnProtectedStopMove(symbolIndex,false);
      }
      SymbolData[symbolIndex].PendingTrailMasterMoved=false;
     }
   else if(RiskMode == RISK_MODE_GRID || RiskMode == RISK_MODE_ZONE_RECOVERY)
     {
      bool phase2Active=SymbolData[symbolIndex].GridPhase2Active ||
                        (basketState!=NULL && basketState.GridPhase2Active);
      if(!phase2Active)
      {
         if(SymbolData[symbolIndex].GridProtectionPending)
            return;
         SymbolData[symbolIndex].HasPendingTrail=false;
         SymbolData[symbolIndex].PendingTrailSL=0.0;
         SymbolData[symbolIndex].PendingTrailMasterMoved=false;
         return;
      }

      double buyVol=0.0,sellVol=0.0,totalProd=0.0,totalVol=0.0;
      for(int p=0;p<PositionsTotal();p++)
      {
         ulong t=PositionGetTicket(p);
         if(!PositionSelectByTicket(t) || PositionGetString(POSITION_SYMBOL)!=execSymbol ||
            !IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
            continue;
         string comment=PositionGetString(POSITION_COMMENT);
         if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex,comment)) continue;
         if(StringFind(comment,"Grid")<0 && StringFind(comment,"Zone")<0 && StringFind(comment,"Stack")<0) continue;
         double volume=PositionGetDouble(POSITION_VOLUME);
         double price=PositionGetDouble(POSITION_PRICE_OPEN);
         if(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY) buyVol+=volume;
         else sellVol+=volume;
         totalProd+=volume*price;
         totalVol+=volume;
      }

      // Grid & Zone Phase 2 basket stops are monotonic: once secured, a stale or misrouted
      // pending target may never move the basket's stop back toward loss.
      if((RiskMode==RISK_MODE_GRID || RiskMode==RISK_MODE_ZONE_RECOVERY) && SymbolData[symbolIndex].GridBasketStopLoss>0.0)
      {
         double point=SymbolInfoDouble(execSymbol,SYMBOL_POINT);
         double tick=SymbolInfoDouble(execSymbol,SYMBOL_TRADE_TICK_SIZE);
         double tolerance=MathMax(point*0.5,(tick>0.0 ? tick*0.5 : 0.0));
         bool buyBasket=(totalVol>0.0) ? (buyVol>=sellVol) : (SymbolData[symbolIndex].BasketDirection==POSITION_TYPE_BUY);
         if(totalVol>0.0)
            SymbolData[symbolIndex].BasketDirection=(buyBasket ? POSITION_TYPE_BUY : POSITION_TYPE_SELL);
         bool regresses=buyBasket ?
            (requestedSL<SymbolData[symbolIndex].GridBasketStopLoss-tolerance) :
            (requestedSL>SymbolData[symbolIndex].GridBasketStopLoss+tolerance);
         if(regresses)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
               PrintFormat("%s basket B#%d rejected regressing trail target: current=%.*f requested=%.*f side=%s",
                  execSymbol,SymbolData[symbolIndex].BasketId,
                  (int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS),SymbolData[symbolIndex].GridBasketStopLoss,
                  (int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS),requestedSL,buyBasket?"BUY":"SELL");
            SymbolData[symbolIndex].HasPendingTrail=false;
            SymbolData[symbolIndex].PendingTrailSL=0.0;
            SymbolData[symbolIndex].PendingTrailMasterMoved=false;
            return;
         }
      }

      // A basket trail is only committed after every relevant broker position
      // confirms the requested stop. On partial failure the pending target is
      // retained and retried on a later tick; stacking is not signalled yet.
      SymbolData[symbolIndex].GridPhase2Active=true;
      SymbolData[symbolIndex].GridBasketStopLoss=requestedSL;
      if(basketState!=NULL) basketState.GridBasketStopLoss=requestedSL;
      if(!UpdateAllGridStopLosses(symbolIndex,true))
      {
         ulong now=GetTickCount64();
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) &&
            (SymbolData[symbolIndex].GridStopUpdateLogMs==0 || now-SymbolData[symbolIndex].GridStopUpdateLogMs>=5000))
         {
            SymbolData[symbolIndex].GridStopUpdateLogMs=now;
            Print(execSymbol," trailing stop pending: broker confirmation incomplete; target retained for retry.");
         }
         if(basketState!=NULL) MirrorSymbolToBasketState(symbolIndex,basketState);
         return;
      }

      SymbolData[symbolIndex].GridTrailUpdates++;
      SymbolData[symbolIndex].BasketSLMoved=true;
      SmartHedge_OnProtectedStopMove(symbolIndex,true);

      double avgEntry=(totalVol>0.0 ? totalProd/totalVol : 0.0);
      bool isBuyBasket=(totalVol>0.0) ? (buyVol>=sellVol) : (SymbolData[symbolIndex].BasketDirection==POSITION_TYPE_BUY);
      double point=SymbolInfoDouble(execSymbol,SYMBOL_POINT);
      double profitAnchor=avgEntry;
      if(RiskMode==RISK_MODE_ZONE_RECOVERY && SymbolData[symbolIndex].GridTPHitPrice>0.0)
         profitAnchor=SymbolData[symbolIndex].GridTPHitPrice;
      bool inProfit=(profitAnchor>0.0) && (isBuyBasket ? requestedSL>profitAnchor+point : requestedSL<profitAnchor-point);
      SymbolData[symbolIndex].GridStack.Counter++;
      if(inProfit) SymbolData[symbolIndex].GridStack.ProfitMoveCounter++;
      SymbolData[symbolIndex].GridSLMovedThisTick=true;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(execSymbol," BASKET B#",SymbolData[symbolIndex].BasketId," SL confirmed at ",DoubleToString(requestedSL,(int)SymbolInfoInteger(execSymbol,SYMBOL_DIGITS)),"; stack evaluation enabled.");
     }

   SymbolData[symbolIndex].HasPendingTrail = false;
   SymbolData[symbolIndex].PendingTrailSL = 0.0;
   SymbolData[symbolIndex].PendingTrailMasterMoved = false;
   if(basketState != NULL)
      MirrorSymbolToBasketState(symbolIndex, basketState);
  }

//+------------------------------------------------------------------+
//| Apply master SL to all stack trades                              |
//+------------------------------------------------------------------+
bool ApplyMasterSLToStacks(int symbolIndex, ulong masterTicket, double masterSL)
  {
// --- FIX: USE DYNAMIC SYMBOL ---
   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   bool filterByBasket = InpEnableMultiBaskets;
   double point=SymbolInfoDouble(trackingSymbol,SYMBOL_POINT);
   double tickSize=SymbolInfoDouble(trackingSymbol,SYMBOL_TRADE_TICK_SIZE);
   double tolerance=MathMax(point*0.5,(tickSize>0.0 ? tickSize*0.5 : 0.0));
   bool allConfirmed=true;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(ticket == masterTicket)
            continue;

         if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
         string comment = PositionGetString(POSITION_COMMENT);
         if(filterByBasket && !IsPositionInBasket(symbolIndex, comment))
            continue;
            bool isStackTrade = (StringFind(comment, "Stack") >= 0);

            if(isStackTrade)
              {
               double currentSL=PositionGetDouble(POSITION_SL);
               if(MathAbs(currentSL-masterSL)<=tolerance)
                  continue;
               bool requestOk=Trade.PositionModify(ticket,masterSL,0.0);
               uint retcode=Trade.ResultRetcode();
               bool accepted=(retcode==TRADE_RETCODE_DONE || retcode==TRADE_RETCODE_NO_CHANGES);
               bool verified=false;
               if(requestOk && accepted && PositionSelectByTicket(ticket))
                  verified=(MathAbs(PositionGetDouble(POSITION_SL)-masterSL)<=tolerance);
               if(!verified)
               {
                  allConfirmed=false;
                  ulong now=GetTickCount64();
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT) &&
                     (SymbolData[symbolIndex].GridStopUpdateLogMs==0 || now-SymbolData[symbolIndex].GridStopUpdateLogMs>=5000))
                  {
                     SymbolData[symbolIndex].GridStopUpdateLogMs=now;
                     PrintFormat("%s stack stop pending: ticket=%I64u request_ok=%s retcode=%u (%s); will retry.",
                        trackingSymbol,ticket,(requestOk?"true":"false"),retcode,Trade.ResultRetcodeDescription());
                  }
               }
              }
           }
        }
     }
   return allConfirmed;
  }

//+------------------------------------------------------------------+
//| Helper: Scan History to Reconcile Profit (Broker Close Fix)      |
//+------------------------------------------------------------------+
void ReconcileSequenceFromHistory(int symbolIndex)
  {
   // --- FIX: POISON GUARD ---
   // If LastGridReset is in the future, abort.
   if(SymbolData[symbolIndex].LastGridReset > TimeCurrent())
      return;
   // -------------------------

   string symbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   // 1. Define Range
   datetime start = SymbolData[symbolIndex].LastGridReset;
   if(start == 0) start = TimeCurrent() - 3600;
   if(TimeCurrent() - start > 259200)
      start = TimeCurrent() - 259200;

   datetime end = TimeCurrent() + 60;

   // 2. Select History & Collect candidate closed position IDs first (avoid resetting HistorySelect inside the loop)
   if(!HistorySelect(start, end))
      return;

   ulong candidatePosIds[];
   int candidateCount = 0;
   ulong maxSeenOutDeal = SymbolData[symbolIndex].LastBankReconcileDeal;
   int total = HistoryDealsTotal();

   for(int i = 0; i < total; i++)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0) continue;
      if(ticket <= SymbolData[symbolIndex].LastBankReconcileDeal) continue;

      string dealSymbol = HistoryDealGetString(ticket, DEAL_SYMBOL);
      long magic = HistoryDealGetInteger(ticket, DEAL_MAGIC);
      if(dealSymbol != symbol || !IsAppTrade(magic)) continue;

      datetime dealTime = (datetime)HistoryDealGetInteger(ticket, DEAL_TIME);
      if(dealTime < start) continue;

      ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY);
      if(de != DEAL_ENTRY_OUT && de != DEAL_ENTRY_OUT_BY) continue;

      ulong posId = (ulong)HistoryDealGetInteger(ticket, DEAL_POSITION_ID);
      if(posId == 0 || MBP_IsPositionBankAccounted(posId)) continue;
      if(SelectOpenPositionByIdentifier(posId)) continue;

      if(ticket > maxSeenOutDeal)
         maxSeenOutDeal = ticket;

      bool dup = false;
      for(int u = 0; u < candidateCount; u++)
        {
         if(candidatePosIds[u] == posId) { dup = true; break; }
        }
      if(!dup)
        {
         ArrayResize(candidatePosIds, candidateCount + 1);
         candidatePosIds[candidateCount++] = posId;
        }
     }

   if(candidateCount == 0)
      return;

   // 3. Inspect each closed position cleanly (separate pass with HistorySelectByPosition)
   double sequenceNetProfit = 0.0;
   bool foundTrades = false;

   for(int u = 0; u < candidateCount; u++)
     {
      ulong posId = candidatePosIds[u];
      if(!HistorySelectByPosition(posId))
         continue;

      int pdTotal = HistoryDealsTotal();
      string entryComment = "";
      double posNet = 0.0;
      bool isGridZoneOrStack = false;

      for(int d = 0; d < pdTotal; d++)
        {
         ulong dt = HistoryDealGetTicket(d);
         if(dt == 0) continue;
         string dc = HistoryDealGetString(dt, DEAL_COMMENT);
         ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY);
         if(de == DEAL_ENTRY_IN && entryComment == "")
            entryComment = dc;
         if(StringFind(dc, "Grid") >= 0 || StringFind(dc, "Zone") >= 0 || StringFind(dc, "Stack") >= 0)
            isGridZoneOrStack = true;

         posNet += HistoryDealGetDouble(dt, DEAL_PROFIT) +
                   HistoryDealGetDouble(dt, DEAL_SWAP) +
                   HistoryDealGetDouble(dt, DEAL_COMMISSION);
        }

      if(!isGridZoneOrStack)
         continue;

      if(InpEnableMultiBaskets && entryComment != "" && !IsPositionInBasket(symbolIndex, entryComment))
         continue;

      sequenceNetProfit += posNet;
      MBP_MarkPositionBankAccounted(posId);
      foundTrades = true;
     }

   if(!foundTrades)
      return;

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print(symbol, " [Reconcile] Broker-Closed Sequence Found. Net Result: $", DoubleToString(sequenceNetProfit, 2));

   // 4. APPLY TO BANKS (Single source of truth)
   MBP_ApplyClosedSequenceToBanks(symbolIndex, sequenceNetProfit, SymbolData[symbolIndex].PruningOccurredThisSequence, "HistoryReconcile");

   SymbolData[symbolIndex].CurrentRecoveryPortion = 0.0;
   int activeBid = BasketRuntimeIdForIndex(symbolIndex);
   if(activeBid >= 0)
     {
      SBasketState* bs = GetOrCreateBasketState(symbolIndex, activeBid);
      if(bs != NULL) bs.CurrentRecoveryPortion = 0.0;
     }

   if(maxSeenOutDeal > SymbolData[symbolIndex].LastBankReconcileDeal)
      SymbolData[symbolIndex].LastBankReconcileDeal = maxSeenOutDeal;

   if(SymbolData[symbolIndex].LastGridReset <= TimeCurrent())
      SymbolData[symbolIndex].LastGridReset = TimeCurrent();
  }

//+------------------------------------------------------------------+
//| Reconcile Normal Mode Trade (Capture Loss & Manage Prune Bank)   |
//+------------------------------------------------------------------+
void ReconcileNormalTrade(int symbolIndex)
{
   if(RiskMode != RISK_MODE_NONE || !UsePruningRecovery) return;
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData)) return;

   if(SymbolData[symbolIndex].MasterTicket > 0 && !PositionSelectByTicket(SymbolData[symbolIndex].MasterTicket))
   {
      ulong ticket = SymbolData[symbolIndex].MasterTicket;

      if(!MBP_IsPositionBankAccounted(ticket) && HistorySelectByPosition(ticket))
      {
         double netPL = 0.0;
         bool hasOutDeal = false;
         ulong maxDeal = SymbolData[symbolIndex].LastBankReconcileDeal;

         int total = HistoryDealsTotal();
         for(int i = 0; i < total; i++)
         {
            ulong dealTicket = HistoryDealGetTicket(i);
            if(dealTicket == 0) continue;
            ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
            if(de == DEAL_ENTRY_OUT || de == DEAL_ENTRY_OUT_BY)
            {
               hasOutDeal = true;
               if(dealTicket > maxDeal) maxDeal = dealTicket;
            }
            netPL += HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                     HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                     HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
         }

         if(hasOutDeal)
         {
            MBP_MarkPositionBankAccounted(ticket);
            if(maxDeal > SymbolData[symbolIndex].LastBankReconcileDeal)
               SymbolData[symbolIndex].LastBankReconcileDeal = maxDeal;

            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               Print(SymbolData[symbolIndex].symbol, " [Reconcile] Trade Closed. Net PL: $", DoubleToString(netPL, 2));

            // Normal mode losses bank to Prune Bank (isPruneTriggered=true when losing);
            // Normal mode profits repay Prune Bank + increment RecoveryIteration if debt remains + promote Critical Bank.
            MBP_ApplyClosedSequenceToBanks(symbolIndex, netPL, (netPL < 0.0), "NormalTrade");
         }
      }

      // Final Cleanup
      SymbolData[symbolIndex].MasterTicket = 0;
      SymbolData[symbolIndex].CurrentRecoveryPortion = 0.0;
      SymbolData[symbolIndex].MasterSL = 0;
      SymbolData[symbolIndex].MasterEntry = 0;
      SymbolData[symbolIndex].MasterHasValidSL = false;
      SymbolData[symbolIndex].StackMultiplier = 1.0;
      SymbolData[symbolIndex].LastUsedStackRawLot = 0.0;
      SymbolData[symbolIndex].RawNextStackLot = 0.0;
   }
}

//+------------------------------------------------------------------+
//| ProcessClosedSequence (Unified via ReconcileSequenceFromHistory) |
//+------------------------------------------------------------------+
void ProcessClosedSequence(int symbolIndex)
  {
   ReconcileSequenceFromHistory(symbolIndex);
  }

//+------------------------------------------------------------------+
//| Helper: Close Largest Opposite Trade (Fixed to Return Loss)      |
//+------------------------------------------------------------------+
double CloseLargestOppositePosition(int symbolIndex, ENUM_POSITION_TYPE targetType)
  {
   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   bool filterByBasket = InpEnableMultiBaskets;
   ulong maxTicket = 0;
   ulong maxPosId = 0;
   double maxVol = -1.0;
   double realizedLoss = 0.0;

// Scan for the largest volume trade of the 'targetType' (Opposite side)
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
         string comment = PositionGetString(POSITION_COMMENT);
         if(filterByBasket && !IsPositionInBasket(symbolIndex, comment))
            continue;
            if(StringFind(comment, "Grid") >= 0 || StringFind(comment, "Zone") >= 0)
              {
               if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == targetType)
                 {
                  double v = PositionGetDouble(POSITION_VOLUME);
                  if(v > maxVol)
                    {
                     maxVol = v;
                     maxTicket = ticket;
                    }
                 }
              }
           }
        }
     }

// If found, close it
   if(maxTicket > 0)
     {
      // --- CALC LOSS BEFORE CLOSE ---
      if(PositionSelectByTicket(maxTicket))
        {
         maxPosId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
         double p = PositionGetDouble(POSITION_PROFIT);
         double s = PositionGetDouble(POSITION_SWAP);
         double c = GetPositionCommission(maxPosId);
         double net = p + s + c;
         if(net < 0)
            realizedLoss = MathAbs(net);
        }
      // -----------------------------

      bool protectedTicket = SmartHedge_IsProtectedTicket(maxTicket);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(trackingSymbol, " Margin Rescue: Closing Largest Opposite Trade (", maxVol, " lots) | Ticket: ", maxTicket);

      if(Trade.PositionClose(maxTicket))
        {
         MBP_MarkPositionBankAccounted(maxPosId);
         if(!protectedTicket && IsBridgeRuntimeEnabled())
            SmartHedge_QueueSlaveClose(maxTicket, trackingSymbol);
         if(MBP_ShouldAllowBlockingTradeWait("rescue_close"))
            Sleep(15); // Fast delay for broker sync
         return realizedLoss; // Return the amount lost
        }
      else
        {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Failed to close rescue trade: ", GetLastError());
         return 0.0;
        }
     }

   return 0.0; // No trade found
  }

//+------------------------------------------------------------------+
//| Manage Trailing Stop (Normal Mode Only)                          |
//| FIX: Uses TrailType (ATR/BOX) instead of undeclared TrailPoints. |
//| Logic: 1. Waits for Price > TP + Buffer (ATR based).             |
//|        2. Snaps SL to TP (TPActivated = true).                   |
//|        3. Trails using Box or ATR logic thereafter.              |
//+------------------------------------------------------------------+
void ManageTrailingStop(int symbolIndex)
{
   if(!UseTrailing || IsPaused) return;
   if(RiskMode != RISK_MODE_NONE) return;

   ulong ticket = SymbolData[symbolIndex].MasterTicket;
   if(ticket == 0 || !PositionSelectByTicket(ticket)) return;

   string symbol = SymbolData[symbolIndex].symbol;
   string execSymbol = GetBaseSymbol(symbol);
   long type = PositionGetInteger(POSITION_TYPE);
   bool isBuy = (type == POSITION_TYPE_BUY);

   double currentPrice = isBuy ? SymbolInfoDouble(execSymbol, SYMBOL_BID) : SymbolInfoDouble(execSymbol, SYMBOL_ASK);
   double openPrice    = PositionGetDouble(POSITION_PRICE_OPEN);
   double currentSL    = PositionGetDouble(POSITION_SL);
   double hardTP       = SymbolData[symbolIndex].InitialTP;
   double point        = SymbolInfoDouble(execSymbol, SYMBOL_POINT);
   int digits          = (int)SymbolInfoInteger(execSymbol, SYMBOL_DIGITS);
   if(point <= 0.0) point = _Point;

   if(hardTP <= 0.0)
   {
      ENUM_ORDER_TYPE orderType = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      hardTP = CalculateTakeProfit(symbolIndex, orderType, openPrice, currentSL);
      if(hardTP > 0.0)
         SymbolData[symbolIndex].InitialTP = hardTP;
   }
   if(LockTrail == LOCK_TRAIL_TP_HIT && hardTP <= 0.0)
      return;

   double trailDist = 0.0;
   double stepDist = 0.0;
   double atrValue = 0.0;
   if(TrailType==TRAIL_ATR)
   {
      if(!GetStableATR(symbolIndex,atrValue))
         return;
   }
   else if(TrailType==TRAIL_BOX && LockTrail!=LOCK_TRAIL_NONE)
   {
      GetStableATR(symbolIndex,atrValue);
   }

   if(TrailType == TRAIL_POINTS)
   {
      trailDist = MathMax(1.0, TrailPoints) * point;
      stepDist = MathMax(1.0, TrailPointsStep) * point;
   }
   else
   {
      double trailDistanceATR = MathMax(0.0, TrailATR_Multiplier);
      if(TrailType == TRAIL_ATR && UseProgressiveStackTrail)
      {
         double floorATR = MathMax(0.0, TrailATR_Multiplier);
         double baseATR = MathMax(floorATR, MathMax(0.0, TrailATR_Update));
         int upcomingStackLevel = CountLiveNormalStacks(symbolIndex) + 1;
         int tightenStart = MathMax(1, StackTrailTightenStartLevel);
         trailDistanceATR = baseATR;
         if(upcomingStackLevel >= tightenStart)
         {
            int tightenSteps = upcomingStackLevel - tightenStart + 1;
            trailDistanceATR = MathMax(floorATR, baseATR * MathPow(0.75, tightenSteps));
         }
      }
      trailDist = atrValue * trailDistanceATR;
      stepDist = atrValue * MathMax(0.0, TrailATR_Update);
   }

   long stopLevel = SymbolInfoInteger(execSymbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevel = SymbolInfoInteger(execSymbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minStopDist = (double)(MathMax(stopLevel, freezeLevel) + 2) * point;
   if(trailDist < minStopDist) trailDist = minStopDist;
   if(stepDist < point) stepDist = point;

   double newSL = currentSL;
   bool unlocked = (LockTrail == LOCK_TRAIL_NONE);

   if(LockTrail == LOCK_TRAIL_BREAK_EVEN)
   {
      bool alreadyLocked = (currentSL > 0.0 &&
                            ((isBuy && currentSL >= NormalizeDouble(openPrice, digits)) ||
                             (!isBuy && currentSL <= NormalizeDouble(openPrice, digits))));
      if(alreadyLocked)
         unlocked = true;
      else if((isBuy && currentPrice >= openPrice + trailDist) ||
              (!isBuy && currentPrice <= openPrice - trailDist))
      {
         newSL = openPrice;
         unlocked = true;
      }
   }
   else if(LockTrail == LOCK_TRAIL_TP_HIT)
   {
      double tpLevel = NormalizeDouble(hardTP, digits);
      bool alreadyLocked = (currentSL > 0.0 &&
                            ((isBuy && currentSL >= tpLevel) ||
                             (!isBuy && currentSL <= tpLevel)));
      if(alreadyLocked)
      {
         SymbolData[symbolIndex].TPActivated = true;
         unlocked = true;
      }
      else if((isBuy && currentPrice >= hardTP + trailDist) ||
              (!isBuy && currentPrice <= hardTP - trailDist))
      {
         newSL = hardTP;
         SymbolData[symbolIndex].TPActivated = true;
         unlocked = true;
      }
   }

   if(unlocked && newSL == currentSL)
   {
      if(TrailType == TRAIL_BOX)
      {
         int updateLevels = EffectiveTrailBoxUpdateLevels();
         double stepOrigin = (currentSL > 0.0) ? currentSL : openPrice;
         int crossedLevels = CountFavorableBoxLevels(symbolIndex,
            (isBuy ? POSITION_TYPE_BUY : POSITION_TYPE_SELL),stepOrigin,currentPrice);
         bool boxStepReady = (currentSL <= 0.0 || crossedLevels >= updateLevels);
         if(isBuy)
         {
            int count = MathMin(SymbolData[symbolIndex].BoxLowCount, EffectiveTrailBoxLookback(symbolIndex));
            if(count > 0 && boxStepReady)
            {
               double safestLow = SymbolData[symbolIndex].BoxLow[0];
               for(int i = 1; i < count; i++)
                  if(SymbolData[symbolIndex].BoxLow[i] < safestLow) safestLow = SymbolData[symbolIndex].BoxLow[i];
               if(safestLow > currentSL + point && safestLow < currentPrice)
                  newSL = safestLow;
            }
         }
         else
         {
            int count = MathMin(SymbolData[symbolIndex].BoxHighCount, EffectiveTrailBoxLookback(symbolIndex));
            if(count > 0 && boxStepReady)
            {
               double safestHigh = SymbolData[symbolIndex].BoxHigh[0];
               for(int i = 1; i < count; i++)
                  if(SymbolData[symbolIndex].BoxHigh[i] > safestHigh) safestHigh = SymbolData[symbolIndex].BoxHigh[i];
               if((currentSL == 0.0 || safestHigh < currentSL - point) && safestHigh > currentPrice)
                  newSL = safestHigh;
            }
         }
      }
      else
      {
         double candidate = isBuy ? (currentPrice - trailDist) : (currentPrice + trailDist);
         if(isBuy)
         {
            double referenceSL = (currentSL > 0.0) ? currentSL : openPrice - trailDist;
            if(candidate > referenceSL + stepDist)
               newSL = candidate;
         }
         else
         {
            double referenceSL = (currentSL > 0.0) ? currentSL : openPrice + trailDist;
            if(candidate < referenceSL - stepDist)
               newSL = candidate;
         }
      }
   }

   if(LockTrail == LOCK_TRAIL_BREAK_EVEN)
   {
      if(isBuy && newSL < openPrice) newSL = currentSL;
      if(!isBuy && newSL > openPrice) newSL = currentSL;
   }
   else if(LockTrail == LOCK_TRAIL_TP_HIT && hardTP > 0.0)
   {
      if(isBuy && newSL < hardTP) newSL = currentSL;
      if(!isBuy && newSL > hardTP) newSL = currentSL;
   }

   newSL = NormalizeDouble(newSL, digits);
   if(newSL == 0.0 || MathAbs(newSL - currentSL) <= point)
      return;
   if(isBuy && newSL >= currentPrice - minStopDist)
      return;
   if(!isBuy && newSL <= currentPrice + minStopDist)
      return;
   if(HideSLTPDuringCloseBlock && G_Cache_IsDailyCloseBlock)
      return;

   if(Trade.PositionModify(ticket, newSL, 0))
   {
      uint retcode = Trade.ResultRetcode();
      if(retcode != TRADE_RETCODE_DONE && retcode != TRADE_RETCODE_NO_CHANGES)
         return;
      SymbolData[symbolIndex].LastSLPrice = newSL;
      SymbolData[symbolIndex].MasterSL = newSL;
      SymbolData[symbolIndex].MasterHasValidSL = true;
      SymbolData[symbolIndex].TrailUpdateCount++;
      SymbolData[symbolIndex].MasterSLMoved = true;
      SymbolData[symbolIndex].NonGridStack.Counter++;
      bool inProfit = isBuy ? (newSL > openPrice + point) : (newSL < openPrice - point);
      if(inProfit) SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter++;
      SymbolData[symbolIndex].NonGridSLMovedThisTick = true;

      if(LockTrail == LOCK_TRAIL_BREAK_EVEN && MathAbs(newSL - NormalizeDouble(openPrice, digits)) <= point)
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(symbol, " break-even lock triggered. SL: ", newSL);
      else if(LockTrail == LOCK_TRAIL_TP_HIT && hardTP > 0.0 && MathAbs(newSL - NormalizeDouble(hardTP, digits)) <= point)
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(symbol, " TP lock triggered. SL: ", newSL);

      SmartHedge_OnProtectedStopMove(symbolIndex, false);
      if(StackMode && !ApplyMasterSLToStacks(symbolIndex, SymbolData[symbolIndex].MasterTicket, newSL))
      {
         SymbolData[symbolIndex].PendingTrailSL = newSL;
         SymbolData[symbolIndex].HasPendingTrail = true;
         SymbolData[symbolIndex].PendingTrailMasterMoved = false;
      }
   }
}

//+------------------------------------------------------------------+
//| Check trailing conditions - FIXED (Added Lock Trail Logic)       |
//+------------------------------------------------------------------+
void CheckTrailingConditions(int symbolIndex, ulong ticketToTrail = 0)
  {
   string symbol = SymbolData[symbolIndex].symbol;
   string execSymbol = GetBaseSymbol(symbol);

// --- VARIABLES SETUP ---
   double currentPrice = 0;
   double currentSL = 0;
   double newSL = 0;
   double entryPrice = 0; // Needed for Lock Logic
   bool isBuy = false;

// A. NORMAL MODE SETUP
   if(RiskMode == RISK_MODE_NONE)
     {
      if(ticketToTrail == 0)
         return;
      if(!PositionSelectByTicket(ticketToTrail))
         return;

      isBuy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      currentPrice = PositionGetDouble(POSITION_PRICE_CURRENT);
      currentSL = PositionGetDouble(POSITION_SL);
      entryPrice = PositionGetDouble(POSITION_PRICE_OPEN); // Get Entry Price
      newSL = currentSL;
     }
// B. GRID/ZONE PHASE 2 SETUP
   else
     {
      // Net Direction Logic for Basket
      double buyVol = 0, sellVol = 0;
      bool found = false;
      double totalProd = 0;
      double totalVol = 0;

      for(int i=0; i<PositionsTotal(); i++)
        {
         if(PositionSelectByTicket(PositionGetTicket(i)))
           {
            if(PositionGetString(POSITION_SYMBOL) == execSymbol && IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
              {
               string c = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, c))
               continue;
            if(StringFind(c, "Grid") >= 0 || StringFind(c, "Zone") >= 0)
                 {
                  double v = PositionGetDouble(POSITION_VOLUME);
                  double p = PositionGetDouble(POSITION_PRICE_OPEN);

                  if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
                     buyVol += v;
                  else
                     sellVol += v;

                  totalProd += (v * p);
                  totalVol += v;
                  found = true;
                 }
              }
           }
        }
      if(!found)
         return;

      isBuy = (buyVol >= sellVol);
      currentPrice = isBuy ? SymbolInfoDouble(execSymbol, SYMBOL_BID) : SymbolInfoDouble(execSymbol, SYMBOL_ASK);
      currentSL = SymbolData[symbolIndex].GridBasketStopLoss;
      newSL = currentSL;

      // Calculate Weighted Average Entry for Lock Logic
      if(totalVol > 0)
         entryPrice = totalProd / totalVol;
     }

// --- TRAILING CALCULATION (SHARED) ---
   if(TrailType == TRAIL_BOX)
     {
      int updateLevels=EffectiveTrailBoxUpdateLevels();
      double stepOrigin=(currentSL>0.0 ? currentSL : entryPrice);
      int crossedLevels=CountFavorableBoxLevels(symbolIndex,
         (isBuy ? POSITION_TYPE_BUY : POSITION_TYPE_SELL),stepOrigin,currentPrice);
      bool boxStepReady=(currentSL<=0.0 || crossedLevels>=updateLevels);
      if(isBuy)
        {
         // Look back by the trail distance translated to box levels.
         int count = MathMin(SymbolData[symbolIndex].BoxLowCount, EffectiveTrailBoxLookback(symbolIndex));
         if(count > 0 && boxStepReady)
           {
            double safest = SymbolData[symbolIndex].BoxLow[0];
            for(int i=1; i<count; i++)
              {
               if(SymbolData[symbolIndex].BoxLow[i] < safest)
                  safest = SymbolData[symbolIndex].BoxLow[i];
              }
            // Move UP only
            if(safest > currentSL && safest < currentPrice)
               newSL = safest;
           }
        }
      else
        {
         // Look back by the trail distance translated to box levels.
         int count = MathMin(SymbolData[symbolIndex].BoxHighCount, EffectiveTrailBoxLookback(symbolIndex));
         if(count > 0 && boxStepReady)
           {
            double safest = SymbolData[symbolIndex].BoxHigh[0];
            for(int i=1; i<count; i++)
              {
               if(SymbolData[symbolIndex].BoxHigh[i] > safest)
                  safest = SymbolData[symbolIndex].BoxHigh[i];
              }
            // Move DOWN only
            if(safest < currentSL && safest > currentPrice)
               newSL = safest;
           }
        }
     }
   else
      if(TrailType == TRAIL_ATR)
        {
         double val=0.0;
         if(!GetStableATR(symbolIndex,val))
            return;
         {
            if(isBuy)
              {
               double dist = currentPrice - currentSL;
               if(dist >= val * (TrailATR_Multiplier + TrailATR_Update))
                 {
                  double calc = currentPrice - (val * TrailATR_Multiplier);
                  if(calc > currentSL)
                     newSL = calc;
                 }
              }
            else
              {
               double dist = currentSL - currentPrice;
               if(currentSL == 0 || dist >= val * (TrailATR_Multiplier + TrailATR_Update))
                 {
                  double calc = currentPrice + (val * TrailATR_Multiplier);
                  if(currentSL == 0 || calc < currentSL)
                     newSL = calc;
                 }
              }
           }
        }

// --- LOCK TRAIL LOGIC (CRITICAL FIX) ---
// If Lock is enabled, we prevent the "newSL" from being applied if it isn't "better" than Entry
   if(LockTrail == LOCK_TRAIL_BREAK_EVEN)
     {
      if(isBuy)
        {
         // For Buy: New SL must be >= Entry to be allowed
         if(newSL < entryPrice)
            newSL = currentSL;
        }
      else
        {
         // For Sell: New SL must be <= Entry to be allowed
         if(newSL > entryPrice)
            newSL = currentSL;
        }
     }
   else
      if(LockTrail == LOCK_TRAIL_TP_HIT)
        {
         // Only trail if TP has been hit/activated
         if(RiskMode == RISK_MODE_NONE && SymbolData[symbolIndex].InitialTP > 0.0 && !SymbolData[symbolIndex].TPActivated)
            newSL = currentSL;
        }

// --- UPDATE ---
   if(newSL != currentSL && newSL != 0)
     {
      SymbolData[symbolIndex].PendingTrailSL = NormalizePrice(execSymbol, newSL);
      SymbolData[symbolIndex].HasPendingTrail = true;
      SymbolData[symbolIndex].PendingTrailMasterMoved = false;
     }
  }

#endif // __MULTIBOTPRO_GRIDZONE_ANALYSIS_MQH__

