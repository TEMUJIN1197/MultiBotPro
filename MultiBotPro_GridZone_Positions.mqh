#ifndef __MULTIBOTPRO_GRIDZONE_POSITIONS_MQH__
#define __MULTIBOTPRO_GRIDZONE_POSITIONS_MQH__
//+------------------------------------------------------------------+
//|                              MultiBotPro_GridZone_Positions.mqh   |
//|                         Trade execution, bridge helpers, position |
//|                         tracking and management                   |
//|                                  Copyright 2025, MetaQuotes Ltd.  |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, MetaQuotes Ltd."
#property link      "https://discord.com/channels/929723953415589918/929723953415589920"

// 1. Define a global or static variable for safety
static ulong LastTradeAttemptTime = 0;
ulong G_PositionTrackingSnapshotMs[];
bool  G_PositionTrackingSnapshotDirty[];

void InvalidatePositionTrackingSnapshots(const int symbolIndex = -1)
{
   int count = ArraySize(SymbolData);
   if(ArraySize(G_PositionTrackingSnapshotMs) != count)
   {
      ArrayResize(G_PositionTrackingSnapshotMs, count);
      ArrayResize(G_PositionTrackingSnapshotDirty, count);
      ArrayInitialize(G_PositionTrackingSnapshotMs, 0);
      ArrayInitialize(G_PositionTrackingSnapshotDirty, true);
      return;
   }
   if(symbolIndex >= 0 && symbolIndex < count)
      G_PositionTrackingSnapshotDirty[symbolIndex] = true;
   else
      for(int i=0; i<count; i++) G_PositionTrackingSnapshotDirty[i] = true;
}

//+------------------------------------------------------------------+
//| Manage all positions on tick - FIXED (Delayed Trail Integration) |
//+------------------------------------------------------------------+
void ManageAllPositionsOnTick(int symbolIndex)
  {
// 1. Define Context
   string analysisSymbol = SymbolData[symbolIndex].symbol;
   string trackingSymbol = GetBaseSymbol(analysisSymbol);
   bool filterByBasket = InpEnableMultiBaskets;

// 2. Extract basketId from current positions for this symbol
   int basketId = BasketRuntimeIdForIndex(symbolIndex);
   ulong masterTicket = SymbolData[symbolIndex].MasterTicket;
   string comment = "";
   if(masterTicket != 0 && PositionSelectByTicket(masterTicket))
     {
      comment = PositionGetString(POSITION_COMMENT);
      basketId = BasketIdFromCommentOrDefault(comment, basketId);
     }
   SBasketState* basketState = GetOrCreateBasketState(symbolIndex, basketId);
   if(basketState != NULL && basketState.BasketId >= 0)
      MirrorBasketStateToSymbol(symbolIndex, basketState);

// =============================================================================
// BRANCH A: GRID OR ZONE RECOVERY MODE
// =============================================================================
   if(RiskMode == RISK_MODE_GRID || RiskMode == RISK_MODE_ZONE_RECOVERY)
     {
      if(basketState != NULL && (basketState.GridPhase2Active || SymbolData[symbolIndex].GridPhase2Active))
        {
         ManageGridPhase2(symbolIndex, basketId);
         return;
        }
      else
         if(RiskMode == RISK_MODE_GRID && (SymbolData[symbolIndex].GridTargetReached || (basketState != NULL && basketState.GridTargetReached)))
           {
            TransitionToGridPhase2(symbolIndex, basketId);
            return;
           }
     }

// =============================================================================
// BRANCH B: NORMAL MODE (Standard SL/TP & Trailing)
// =============================================================================
   if(RiskMode == RISK_MODE_NONE)
     {
      // BUG-B1 FIX: Reuse outer-scope masterTicket instead of shadowing it
      masterTicket = SymbolData[symbolIndex].MasterTicket;
      bool hasMaster = (masterTicket != 0 && PositionSelectByTicket(masterTicket));

      // 1. Find Master if missing (Recovery check)
      if(!hasMaster)
        {
         for(int i = 0; i < PositionsTotal(); i++)
           {
            ulong ticket = PositionGetTicket(i);
            if(PositionSelectByTicket(ticket))
              {
               if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
                  IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
                 {
         // BUG-B2 FIX: Reuse outer-scope comment instead of shadowing it
         comment = PositionGetString(POSITION_COMMENT);
         if(filterByBasket && !IsPositionInBasket(symbolIndex, comment))
            continue;
                  if(StringFind(comment, "Stack") < 0)
                    {
                     SymbolData[symbolIndex].MasterTicket = ticket;
                     masterTicket = ticket;
                     hasMaster = true;

                     SymbolData[symbolIndex].MasterSL = PositionGetDouble(POSITION_SL);
                     SymbolData[symbolIndex].MasterEntry = PositionGetDouble(POSITION_PRICE_OPEN);
                     SymbolData[symbolIndex].MasterType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
                     SymbolData[symbolIndex].MasterHasValidSL = (SymbolData[symbolIndex].MasterSL != 0);
                     break;
                    }
                 }
              }
           }
        }

      if(hasMaster)
        {
         // 2. CHECK TP / TRAILING ACTIVATION
         // We use the "InitialTP" stored in SymbolData

         double targetPrice = SymbolData[symbolIndex].InitialTP;

         // A. IF TRAILING IS ENABLED: Use Delayed Trail Logic
         if(UseTrailing)
           {
            // The logic for waiting and activating is entirely inside ManageTrailingStop
            ManageTrailingStop(symbolIndex);
           }
         // B. IF TRAILING IS DISABLED: Use TP as Hard Close (Hidden TP)
         else
           {
            double currentPrice = PositionGetDouble(POSITION_PRICE_CURRENT);
            ENUM_POSITION_TYPE type = SymbolData[symbolIndex].MasterType;
            bool tpReached = false;

            if(targetPrice > 0)
              {
               if(type == POSITION_TYPE_BUY && currentPrice >= targetPrice)
                  tpReached = true;
               if(type == POSITION_TYPE_SELL && currentPrice <= targetPrice)
                  tpReached = true;
              }

            if(tpReached)
              {
               if(HideSLTPDuringCloseBlock && G_Cache_IsDailyCloseBlock)
                 { /* Block closure */ }
               else if(CheckSpread(symbolIndex))
                 {
                  ClosePosition(symbolIndex, masterTicket, "Take Profit Hit (Manual Monitor)");
                 }
              }
           }
        }
     }
  }

void ResetBridgePendingRequest()
{
   if(G_BridgePending.requestId != 0)
      ReleaseBridgeChannelLock(MBP_GetPrimaryBridgeChannel(), G_BridgePending.requestId);

   G_BridgePending.active = false;
   G_BridgePending.approved = false;
   G_BridgePending.symbolIndex = -1;
   G_BridgePending.orderType = ORDER_TYPE_BUY;
   G_BridgePending.totalLot = 0.0;
   G_BridgePending.createdAt = 0;
   G_BridgePending.expiresAt = 0;
   G_BridgePending.approvedAt = 0;
   G_BridgePending.lastExecAttemptMs = 0;
   G_BridgePending.executionAttempts = 0;
   G_BridgePending.proposalFile = "";
   G_BridgePending.replyFile = "";
   G_BridgePending.requestId = 0;
   G_BridgePending.channelCount = 0;
   for(int c = 0; c < MBP_MAX_BRIDGE_CHANNELS; c++)
   {
      G_BridgePending.channels[c] = "";
      G_BridgePending.proposalFiles[c] = "";
      G_BridgePending.replyFiles[c] = "";
      G_BridgePending.channelUsesSqlite[c] = false;
      G_BridgePending.channelReplyState[c] = 0;
      G_BridgePending.channelReplyNote[c] = "";
   }
}

string GetBridgeChannelLockFile(const string channel)
{
   return StringFormat("HedgeBridgePending_%s.bin", channel);
}

int GetBridgeChannelLockTimeoutSec()
{
   int handshakeTimeoutMs = (InpV3_HandshakeTimeoutMs > 0) ? InpV3_HandshakeTimeoutMs : 3000;
   int handshakeTimeoutSec = (int)MathMax(1, MathCeil((double)handshakeTimeoutMs / 1000.0));
   int execTimeoutSec = (InpV3_AsyncExecTimeoutSec > 0) ? InpV3_AsyncExecTimeoutSec : 5;
   return (int)MathMax(5, handshakeTimeoutSec + execTimeoutSec + 2);
}

bool ReadBridgeChannelLock(const string channel, SBridgeChannelLock &lockState)
{
   ZeroMemory(lockState);

   string lockFile = GetBridgeChannelLockFile(channel);
   if(!FileIsExist(lockFile, FILE_COMMON))
      return false;

   int h = FileOpen(lockFile, FILE_READ|FILE_BIN|FILE_COMMON);
   if(h == INVALID_HANDLE)
      return false;

   bool ok = FileReadStruct(h, lockState);
   FileClose(h);

   if(!ok)
   {
      FileDelete(lockFile, FILE_COMMON);
      ZeroMemory(lockState);
      return false;
   }

   return true;
}

bool IsBridgeChannelLockActive(const string channel, long &requestId, datetime &expiresAt)
{
   requestId = 0;
   expiresAt = 0;

   SBridgeChannelLock lockState;
   if(!ReadBridgeChannelLock(channel, lockState))
      return false;

   if(lockState.requestId == 0 || lockState.expiresAt <= TimeCurrent())
   {
      FileDelete(GetBridgeChannelLockFile(channel), FILE_COMMON);
      return false;
   }

   requestId = lockState.requestId;
   expiresAt = lockState.expiresAt;
   return true;
}

bool TryAcquireBridgeChannelLock(const string channel, const long requestId)
{
   long activeRequestId = 0;
   datetime activeUntil = 0;
   if(IsBridgeChannelLockActive(channel, activeRequestId, activeUntil) && activeRequestId != requestId)
      return false;

   string lockFile = GetBridgeChannelLockFile(channel);
   int h = FileOpen(lockFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   if(h == INVALID_HANDLE)
      return false;

   SBridgeChannelLock lockState;
   lockState.requestId = requestId;
   lockState.expiresAt = TimeCurrent() + GetBridgeChannelLockTimeoutSec();

   bool ok = FileWriteStruct(h, lockState);
   FileClose(h);

   if(!ok)
   {
      FileDelete(lockFile, FILE_COMMON);
      return false;
   }

   return true;
}

void ReleaseBridgeChannelLock(const string channel, const long requestId)
{
   string lockFile = GetBridgeChannelLockFile(channel);
   if(!FileIsExist(lockFile, FILE_COMMON))
      return;

   if(requestId != 0)
   {
      SBridgeChannelLock lockState;
      if(ReadBridgeChannelLock(channel, lockState) && lockState.requestId != 0 && lockState.requestId != requestId)
         return;
   }

   FileDelete(lockFile, FILE_COMMON);
}

long BuildUniqueBridgeRequestId(const int symbolIndex)
{
   ulong tickPart = GetTickCount64();
   ulong chartPart = ((ulong)ChartID()) % 65536;
   ulong symbolPart = ((ulong)MathMax(0, symbolIndex)) % 256;
   ulong requestId = (tickPart * 100000) + (chartPart * 256) + symbolPart;
   return (long)requestId;
}

double MBP_ComputeDollarPerPriceUnit(const string sym)
{
   if(sym == "") return 0.0;
   SymbolSelect(sym, true);
   double tickSize = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   double tickVal  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
   if(tickVal <= 0.0) tickVal = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickVal <= 0.0) tickVal = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_PROFIT);
   if(tickSize <= 0.0 || tickVal <= 0.0) return 0.0;
   return (tickVal / tickSize);
}

double ComputeBridgeRiskMoneyFromStop(string execSymbol, ENUM_ORDER_TYPE orderType, double entryPrice, double stopPrice, double totalLot)
{
   if(stopPrice <= 0.0 || totalLot <= 0.0)
      return 0.0;

   double dist = MathAbs(entryPrice - stopPrice);
   if(dist <= 0.0)
      return 0.0;

   SymbolSelect(execSymbol, true);

   double orderCalcProfit = 0.0;
   if(OrderCalcProfit(orderType, execSymbol, totalLot, entryPrice, stopPrice, orderCalcProfit))
   {
      double derivedRisk = MathAbs(orderCalcProfit);
      if(derivedRisk > 0.0)
         return derivedRisk;
   }

   double tickVal = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickVal <= 0.0)
      tickVal = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickVal <= 0.0)
      tickVal = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_VALUE_PROFIT);
   double tickSize = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0 || tickVal <= 0.0)
      return 0.0;

   return totalLot * (dist / tickSize) * tickVal;
}

bool IsBridgeAdverseStopLevel(ENUM_ORDER_TYPE orderType, double entryPrice, double stopPrice)
{
   if(entryPrice <= 0.0 || stopPrice <= 0.0)
      return false;

   double tolerance = MathMax(MathAbs(entryPrice) * 1.0e-10, 0.0000001);

   if(orderType == ORDER_TYPE_BUY)
      return (stopPrice + tolerance) < entryPrice;

   return (stopPrice - tolerance) > entryPrice;
}

double ConfiguredGridBase(const int index,const string symbol,double &atr,string &source)
{
   bool aggressive=(GridStrategy==GRID_STRAT_AGGRESSIVE);
   ENUM_GRID_DISTANCE_TYPE unit=aggressive ? GridAggressiveDistType : GridDistanceType;
   double factor=aggressive ? GridAggressiveRecovDist : GridDistance;
   double point=SymbolInfoDouble(symbol,SYMBOL_POINT);
   atr=0;
   source="points";
   if(factor<=0 || point<=0) return 0;
   if(unit==GRID_DIST_POINTS) return factor*point;

   source="closed-bar cache";
   if(!GetStableATR(index,atr))
   {
      source="unavailable";
      return 0;
   }
   if(atr<=0 || !MathIsValidNumber(atr))
   {
      source="unavailable";
      return 0;
   }
   return atr*factor;
}

double ComputeBridgeGridDistance(const int symbolIndex,const string execSymbol,
                                 const int gridCountAfterEntry,const bool audit=false)
{
   if(symbolIndex<0 || symbolIndex>=ArraySize(SymbolData)) return 0;
   double point=SymbolInfoDouble(execSymbol,SYMBOL_POINT);
   double minPriceDist=MinGridDistance*point;
   double maxPriceDist=0.0;
   double dailyAtr=0.0;
   bool maxDistanceReady=GetMaxGridDistancePrice(symbolIndex,maxPriceDist,dailyAtr);
   double atr;
   string source;
   double currentGridDist=ConfiguredGridBase(symbolIndex,execSymbol,atr,source);
   double rawGridDist=currentGridDist;
   if(!maxDistanceReady)
   {
      if(audit && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("Grid spacing %s unavailable: waiting for D1 ATR period=%d required by MaxGridDistanceDailyATR=%g.",
                     execSymbol,MaxGridDistanceATRPeriod,MaxGridDistanceDailyATR);
      return 0;
   }
   if(currentGridDist<=0 || point<=0 || (maxPriceDist>0 && minPriceDist>maxPriceDist)) return 0;

   bool aiActive = false;
   if(InpEnableShadowMaster && SymbolData[symbolIndex].LastShadowUpdate > 0 &&
      (TimeCurrent() - SymbolData[symbolIndex].LastShadowUpdate < 172800))
   {
      if(SymbolData[symbolIndex].Dyn_GridMultiplier > 0)
         aiActive = true;
   }

   double activeGridMult = aiActive ? SymbolData[symbolIndex].Dyn_GridMultiplier : GridMultiplier;
   if(activeGridMult == 0.0)
      return 0.0;

   if(gridCountAfterEntry > 1 && GridDistanceStartLevel >= 0 && gridCountAfterEntry >= GridDistanceStartLevel)
   {
      int exponent = gridCountAfterEntry - GridDistanceStartLevel;
      currentGridDist *= MathPow(activeGridMult, exponent);
   }

   if(maxPriceDist>0) currentGridDist=MathMin(currentGridDist,maxPriceDist);
   if(currentGridDist < minPriceDist)
      currentGridDist = minPriceDist;

   if(audit && MBP_LogTierEnabled(MBP_LOG_TIER_DEBUG))
   {
      bool aggressive=GridStrategy==GRID_STRAT_AGGRESSIVE;
      PrintFormat("Grid spacing %s: strategy=%s %s=%g unit=%s base_ATR_Period=%d base_tf=%s base_ATR=%g source=%s raw_distance=%g point=%g min_points=%g cap_D1_ATR_Period=%d cap_D1_ATR=%g cap_multiple=%g cap_price_distance=%g effective_distance=%g",
         execSymbol,EnumToString(GridStrategy),aggressive?"GridAggressiveRecovDist":"GridDistance",
         aggressive?GridAggressiveRecovDist:GridDistance,EnumToString(aggressive?GridAggressiveDistType:GridDistanceType),
         ATR_Period,EnumToString(GridATRTimeframe(execSymbol)),atr,source,rawGridDist,point,MinGridDistance,
         MaxGridDistanceATRPeriod,dailyAtr,MaxGridDistanceDailyATR,maxPriceDist,currentGridDist);
   }

   return currentGridDist;
}

double NextGridPrice(const int index, const string symbol, const int countAfterEntry,
                     const double anchor, const bool buy,const bool audit=false)
{
   double step = ComputeBridgeGridDistance(index, symbol, countAfterEntry,audit);
   if(anchor <= 0 || step <= 0 || !MathIsValidNumber(step)) return 0;
   double target=buy ? anchor-step : anchor+step;
   return target>0 && MathIsValidNumber(target) ? target : 0.0;
}

int CountLiveBridgeGridTrades(const int symbolIndex, const string execSymbol)
{
   int liveCount = 0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket))
         continue;
      if(PositionGetString(POSITION_SYMBOL) != execSymbol)
         continue;
      if(!IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;

      string comment = PositionGetString(POSITION_COMMENT);
      if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
         continue;
      if(StringFind(comment, "Stack") >= 0)
         continue;

      liveCount++;
   }

   return liveCount;
}

double ComputeBridgeZoneGapSize(const int symbolIndex, const string execSymbol)
{
   double point = SymbolInfoDouble(execSymbol, SYMBOL_POINT);
   if(point <= 0.0)
      return 0.0;

   double gapSize = 0.0;
   if(ZoneGapType == ZONE_GAP_POINTS)
   {
      gapSize = ZoneGapPoints * point;
   }
   else
   {
      double atr=0.0;
      if(!GetStableATR(symbolIndex,atr))
         return 0.0;
      gapSize = atr * ZoneGapATR;
   }

   if(gapSize<=0.0 || !MathIsValidNumber(gapSize))
      return 0.0;

   double tickSize = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize <= 0.0)
      tickSize = point;

   double minTickDist = 10.0 * tickSize;
   if(gapSize < minTickDist)
   {
      if(ZoneGapType==ZONE_GAP_ATR)
         return 0.0;
      gapSize = MathMax(minTickDist,ZoneGapPoints*point);
   }

   return gapSize;
}

//+------------------------------------------------------------------+
//| Adopt live EA positions after restart/property change             |
//+------------------------------------------------------------------+
void AdoptOpenBasketIdForChartSymbol(const int symbolIndex, const bool adoptPositions = true);
void AdoptAllMultiBasketsOnStartup(const int primaryIndex);

void AdoptExistingPositionsOnStartup(const int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(!SymbolData[symbolIndex].active)
      return;
   if(IsParallelCoordinatorMode())
      return;

   string analysisSymbol = SymbolData[symbolIndex].symbol;
   string execSymbol = GetBaseSymbol(analysisSymbol);
   if(execSymbol == "")
      return;

   AdoptOpenBasketIdForChartSymbol(symbolIndex, false);
   int basketId = BasketRuntimeIdForIndex(symbolIndex);
   int nonStackCount = 0;
   int gridCount = 0;
   int zoneCount = 0;
   double totalVolume = 0.0;
   double newestVolume = 0.0;
   double oldestEntry = 0.0;
   double oldestTimeVolume = 0.0;
   double taggedBaseVolume = 0.0;
   double newestEntry = 0.0;
   double worstBuyEntry = 0.0;
   double worstSellEntry = 0.0;
   datetime oldestTime = 0;
   datetime newestTime = 0;
   long newestStackTimeMsc = 0;
   double newestStackVolume = 0.0;
   double newestStackEntry = 0.0;
   int adoptedStackCount = 0;
   ENUM_POSITION_TYPE oldestType = POSITION_TYPE_BUY;
   ENUM_POSITION_TYPE newestType = POSITION_TYPE_BUY;
   bool hasBuy = false;
   bool hasSell = false;
   double adoptedBasketSL = 0.0;
   int positionsWithSL = 0;
   double zoneBuyVol = 0.0;
   double zoneSellVol = 0.0;
   int zonePositionsWithSL = 0;
   double adoptedZoneBuySL = 0.0;
   double adoptedZoneSellSL = 0.0;
   double adoptedZoneBuyTP = 0.0;
   double adoptedZoneSellTP = 0.0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket))
         continue;
      if(PositionGetString(POSITION_SYMBOL) != execSymbol)
         continue;
      if(!IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;

      string comment = PositionGetString(POSITION_COMMENT);
      if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
         continue;

      bool isStack = (StringFind(comment, "Stack") >= 0);
      bool isGridTrade = (StringFind(comment, "Grid") >= 0 && !isStack);
      bool isZoneTrade = (StringFind(comment, "Zone") >= 0 && !isStack);
      double entry = PositionGetDouble(POSITION_PRICE_OPEN);
      double volume = PositionGetDouble(POSITION_VOLUME);
      double positionSL = PositionGetDouble(POSITION_SL);
      double positionTP = PositionGetDouble(POSITION_TP);
      datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);

      if(RiskMode == RISK_MODE_ZONE_RECOVERY && (isZoneTrade || isStack))
      {
         if(type == POSITION_TYPE_BUY) zoneBuyVol += volume;
         else zoneSellVol += volume;
         if(positionSL > 0.0 || positionTP > 0.0)
         {
            zonePositionsWithSL++;
            if(type == POSITION_TYPE_BUY && positionSL > 0.0)
               adoptedZoneBuySL = (adoptedZoneBuySL <= 0.0) ? positionSL : MathMax(adoptedZoneBuySL, positionSL);
            else if(type == POSITION_TYPE_SELL && positionSL > 0.0)
               adoptedZoneSellSL = (adoptedZoneSellSL <= 0.0) ? positionSL : MathMin(adoptedZoneSellSL, positionSL);
            if(type == POSITION_TYPE_BUY && positionTP > 0.0)
               adoptedZoneBuyTP = positionTP;
            else if(type == POSITION_TYPE_SELL && positionTP > 0.0)
               adoptedZoneSellTP = positionTP;
         }
      }

      if(isStack)
      {
         adoptedStackCount++;
         long stackTimeMsc=PositionGetInteger(POSITION_TIME_MSC);
         if(stackTimeMsc>=newestStackTimeMsc)
         {
            newestStackTimeMsc = stackTimeMsc;
            newestStackVolume = volume;
            newestStackEntry = entry;
         }
         continue;
      }

      if(StringFind(comment, "Grid0") >= 0 || StringFind(comment, "Zone0") >= 0)
         taggedBaseVolume += volume;

      if(oldestTime == 0 || openTime < oldestTime)
      {
         oldestTime = openTime;
         oldestEntry = entry;
         oldestType = type;
         oldestTimeVolume = volume;
      }
      else if(openTime == oldestTime)
         oldestTimeVolume += volume;
      if(openTime >= newestTime)
      {
         newestTime = openTime;
         newestEntry = entry;
         newestType = type;
         newestVolume = volume;
         basketId = BasketIdFromCommentOrDefault(comment, basketId);
      }

      if(type == POSITION_TYPE_BUY)
      {
         hasBuy = true;
         if(worstBuyEntry <= 0.0 || entry < worstBuyEntry)
            worstBuyEntry = entry;
      }
      else
      {
         hasSell = true;
         if(worstSellEntry <= 0.0 || entry > worstSellEntry)
            worstSellEntry = entry;
      }

      totalVolume += volume;
      nonStackCount++;
      if(isGridTrade || RiskMode == RISK_MODE_GRID)
         gridCount++;
      // Phase 1 grid legs are intentionally opened without an SL. A live SL on
      // any adopted grid leg means the basket had already secured phase 2.
      if(RiskMode == RISK_MODE_GRID && positionSL > 0.0)
      {
         positionsWithSL++;
         if(adoptedBasketSL <= 0.0)
            adoptedBasketSL = positionSL;
         else if(type == POSITION_TYPE_BUY)
            adoptedBasketSL = MathMax(adoptedBasketSL, positionSL);
         else
            adoptedBasketSL = MathMin(adoptedBasketSL, positionSL);
      }
      if(isZoneTrade || RiskMode == RISK_MODE_ZONE_RECOVERY)
         zoneCount++;
   }

   if(nonStackCount <= 0 || newestTime <= 0)
      return;

   // Restore the prior stack sizing anchor for normal, grid and zone stacks.
   // At restart only the executed lot is known; later runtime steps retain
   // fractional progression between broker volume increments.
   SymbolData[symbolIndex].LastUsedStackRawLot = newestStackVolume;
   SymbolData[symbolIndex].RawNextStackLot = newestStackVolume;
   SymbolData[symbolIndex].LastStackEntryPrice = newestStackEntry;

   if(basketId < 0)
      basketId = 0;

   SBasketState* basketState = GetOrCreateBasketState(symbolIndex, basketId);
   if(basketState == NULL)
      return;

   SymbolData[symbolIndex].BasketActive = true;
   SymbolData[symbolIndex].BasketInitialEntry = oldestEntry;
   SymbolData[symbolIndex].BasketDirection = oldestType;
   SymbolData[symbolIndex].LastTradeTime = TimeCurrent() - 10;

   if(RiskMode == RISK_MODE_GRID)
   {
      SymbolData[symbolIndex].GridLevels = gridCount;
      SymbolData[symbolIndex].GridSequenceDepth = MathMax(gridCount, nonStackCount);
      SymbolData[symbolIndex].GridBasketEntry = oldestEntry;
      SymbolData[symbolIndex].GridBasketVolume = totalVolume;
      SymbolData[symbolIndex].GridBasketBaseLot = (taggedBaseVolume > 0.0 ? taggedBaseVolume : oldestTimeVolume);
      SymbolData[symbolIndex].GridStackLevels = adoptedStackCount;
      SymbolData[symbolIndex].LastStackLot = newestStackVolume;
      SymbolData[symbolIndex].LastStackMult = (SymbolData[symbolIndex].GridBasketBaseLot > 0.0 ? newestStackVolume / SymbolData[symbolIndex].GridBasketBaseLot : 1.0);
      SymbolData[symbolIndex].LastStackEntryPrice = newestStackEntry;
      SymbolData[symbolIndex].GridTargetProfit = GetDynamicProfitTarget(symbolIndex);
      bool adoptedPhase2 = (positionsWithSL > 0 && adoptedBasketSL > 0.0);
      SymbolData[symbolIndex].GridPhase1Active = !adoptedPhase2;
      SymbolData[symbolIndex].GridPhase2Active = adoptedPhase2;
      SymbolData[symbolIndex].GridTargetReached = adoptedPhase2;
      SymbolData[symbolIndex].GridTPHit = adoptedPhase2;
      SymbolData[symbolIndex].GridTPHitPrice = adoptedPhase2 ? adoptedBasketSL : 0.0;
      SymbolData[symbolIndex].GridBasketStopLoss = adoptedPhase2 ? adoptedBasketSL : 0.0;
      SymbolData[symbolIndex].PreviousBasketSL = adoptedPhase2 ? adoptedBasketSL : 0.0;
      SymbolData[symbolIndex].GridInTrailing = adoptedPhase2 && UseTrailing;
      SymbolData[symbolIndex].GridInStacking = adoptedPhase2 && StackMode && UseTrailing;
      if(adoptedPhase2 && adoptedStackCount > 0)
      {
         SymbolData[symbolIndex].GridStack.ProfitMoveCounter = MathMax(StackStart, adoptedStackCount);
         SymbolData[symbolIndex].GridStack.LastOpenedProfitMove = SymbolData[symbolIndex].GridStack.ProfitMoveCounter;
      }

      ArrayInitialize(SymbolData[symbolIndex].GridEntries, 0.0);
      if(newestType == POSITION_TYPE_BUY && worstBuyEntry > 0.0)
         SymbolData[symbolIndex].GridEntries[0] = worstBuyEntry;
      else if(newestType == POSITION_TYPE_SELL && worstSellEntry > 0.0)
         SymbolData[symbolIndex].GridEntries[0] = worstSellEntry;
      else
         SymbolData[symbolIndex].GridEntries[0] = newestEntry;

      double nextRaw = (newestVolume > 0.0) ? newestVolume : FixedLot;
      double mult = (SymbolData[symbolIndex].GridSequenceDepth >= GridStakeStartLevel) ? GridStakeMultiplier : 1.0;
      nextRaw *= mult;
      if(GridMaxStake > 0.0 && nextRaw > GridMaxStake)
         nextRaw = GridMaxStake;
      SymbolData[symbolIndex].LastUsedGridRawLot = (newestVolume > 0.0) ? newestVolume : nextRaw;
      SymbolData[symbolIndex].RawNextGridLot = nextRaw;

      basketState.GridPhase1Active = !adoptedPhase2;
      basketState.GridPhase2Active = adoptedPhase2;
      basketState.GridTargetReached = adoptedPhase2;
      basketState.GridTargetProfit = SymbolData[symbolIndex].GridTargetProfit;
      basketState.GridTPHit = adoptedPhase2;
      basketState.GridTPHitPrice = adoptedPhase2 ? adoptedBasketSL : 0.0;
      basketState.GridBasketStopLoss = adoptedPhase2 ? adoptedBasketSL : 0.0;
      basketState.GridBasketBaseLot = SymbolData[symbolIndex].GridBasketBaseLot;
      basketState.GridStackLevels = adoptedStackCount;
      basketState.LastStackLot = newestStackVolume;
      basketState.LastStackMult = SymbolData[symbolIndex].LastStackMult;
      basketState.RawNextStackLot = SymbolData[symbolIndex].RawNextStackLot;
      basketState.LastStackEntryPrice = newestStackEntry;
      basketState.GridInTrailing = SymbolData[symbolIndex].GridInTrailing;
      basketState.GridInStacking = SymbolData[symbolIndex].GridInStacking;
      basketState.GridStack = SymbolData[symbolIndex].GridStack;

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(execSymbol, " Startup adopted grid basket: trades=", gridCount,
               " basket=", basketId, " nextRawLot=", DoubleToString(SymbolData[symbolIndex].RawNextGridLot, 2),
               " baseLot=",DoubleToString(SymbolData[symbolIndex].GridBasketBaseLot,8),
               " stackCount=",adoptedStackCount," lastStackLot=",DoubleToString(newestStackVolume,8),
               " phase=", (adoptedPhase2 ? "2" : "1"),
               " adoptedSL=", DoubleToString(adoptedBasketSL, (int)SymbolInfoInteger(execSymbol, SYMBOL_DIGITS)),
               " trailing=", (SymbolData[symbolIndex].GridInTrailing ? "on" : "off"),
               " stacking=", (SymbolData[symbolIndex].GridInStacking ? "on" : "off"));
   }
   else if(RiskMode == RISK_MODE_ZONE_RECOVERY)
   {
      double gapSize = ComputeBridgeZoneGapSize(symbolIndex, execSymbol);
      if(gapSize<=0.0)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol," zone adoption deferred: configured gap unavailable; no point fallback used.");
         return;
      }
      double top = SymbolData[symbolIndex].ZoneTopPrice;
      double bottom = SymbolData[symbolIndex].ZoneBottomPrice;
      if(top <= 0.0 || bottom <= 0.0 || top <= bottom)
      {
         if(oldestType == POSITION_TYPE_BUY)
         {
            top = oldestEntry;
            bottom = oldestEntry - gapSize;
         }
         else
         {
            bottom = oldestEntry;
            top = oldestEntry + gapSize;
         }
      }

      bool zoneWinBuy = (zoneBuyVol >= zoneSellVol);
      double adoptedZoneSL = zoneWinBuy
                             ? (adoptedZoneBuySL > 0.0 ? adoptedZoneBuySL : adoptedZoneSellTP)
                             : (adoptedZoneSellSL > 0.0 ? adoptedZoneSellSL : adoptedZoneBuyTP);
      bool adoptedZonePhase2 = (zonePositionsWithSL > 0 && adoptedZoneSL > 0.0);

      SymbolData[symbolIndex].ZoneActive = !adoptedZonePhase2;
      SymbolData[symbolIndex].ZoneResolved = false;
      SymbolData[symbolIndex].ZoneSeqCount = MathMax(zoneCount, nonStackCount);
      SymbolData[symbolIndex].ZoneTopPrice = top;
      SymbolData[symbolIndex].ZoneBottomPrice = bottom;
      SymbolData[symbolIndex].GridBasketEntry = oldestEntry;
      SymbolData[symbolIndex].GridBasketVolume = totalVolume;
      SymbolData[symbolIndex].GridBasketBaseLot = (taggedBaseVolume > 0.0 ? taggedBaseVolume : oldestTimeVolume);
      SymbolData[symbolIndex].GridStackLevels = adoptedStackCount;
      SymbolData[symbolIndex].LastStackLot = newestStackVolume;
      SymbolData[symbolIndex].LastStackMult = (SymbolData[symbolIndex].GridBasketBaseLot > 0.0 ? newestStackVolume / SymbolData[symbolIndex].GridBasketBaseLot : 1.0);
      SymbolData[symbolIndex].LastStackEntryPrice = newestStackEntry;
      SymbolData[symbolIndex].GridTargetProfit = GetDynamicProfitTarget(symbolIndex);
      SymbolData[symbolIndex].GridPhase1Active = !adoptedZonePhase2;
      SymbolData[symbolIndex].GridPhase2Active = adoptedZonePhase2;
      SymbolData[symbolIndex].GridTargetReached = adoptedZonePhase2;
      SymbolData[symbolIndex].GridTPHit = adoptedZonePhase2;
      SymbolData[symbolIndex].GridTPHitPrice = adoptedZonePhase2 ? adoptedZoneSL : 0.0;
      SymbolData[symbolIndex].GridBasketStopLoss = adoptedZonePhase2 ? adoptedZoneSL : 0.0;
      SymbolData[symbolIndex].PreviousBasketSL = adoptedZonePhase2 ? adoptedZoneSL : 0.0;
      SymbolData[symbolIndex].GridInTrailing = adoptedZonePhase2 && UseTrailing;
      SymbolData[symbolIndex].GridInStacking = adoptedZonePhase2 && StackMode && UseTrailing;
      if(adoptedZonePhase2 && adoptedStackCount > 0)
      {
         SymbolData[symbolIndex].GridStack.ProfitMoveCounter = MathMax(StackStart, adoptedStackCount);
         SymbolData[symbolIndex].GridStack.LastOpenedProfitMove = SymbolData[symbolIndex].GridStack.ProfitMoveCounter;
      }

      basketState.ZoneActive = SymbolData[symbolIndex].ZoneActive;
      basketState.ZoneResolved = false;
      basketState.ZoneSeqCount = SymbolData[symbolIndex].ZoneSeqCount;
      basketState.ZoneTopPrice = top;
      basketState.ZoneBottomPrice = bottom;
      basketState.GridPhase1Active = SymbolData[symbolIndex].GridPhase1Active;
      basketState.GridPhase2Active = SymbolData[symbolIndex].GridPhase2Active;
      basketState.GridTargetReached = SymbolData[symbolIndex].GridTargetReached;
      basketState.GridTargetProfit = SymbolData[symbolIndex].GridTargetProfit;
      basketState.GridBasketBaseLot = SymbolData[symbolIndex].GridBasketBaseLot;
      basketState.GridStackLevels = adoptedStackCount;
      basketState.LastStackLot = newestStackVolume;
      basketState.LastStackMult = SymbolData[symbolIndex].LastStackMult;
      basketState.RawNextStackLot = SymbolData[symbolIndex].RawNextStackLot;
      basketState.LastStackEntryPrice = newestStackEntry;
      basketState.GridTPHit = SymbolData[symbolIndex].GridTPHit;
      basketState.GridTPHitPrice = SymbolData[symbolIndex].GridTPHitPrice;
      basketState.GridBasketStopLoss = SymbolData[symbolIndex].GridBasketStopLoss;
      basketState.GridInTrailing = SymbolData[symbolIndex].GridInTrailing;
      basketState.GridInStacking = SymbolData[symbolIndex].GridInStacking;
      basketState.GridStack = SymbolData[symbolIndex].GridStack;

      if(!adoptedZonePhase2)
      {
         DrawGridLine(BasketScopedObjectName(symbolIndex, "ZoneTop_", execSymbol), top, clrGreen);
         DrawGridLine(BasketScopedObjectName(symbolIndex, "ZoneBot_", execSymbol), bottom, clrRed);
      }

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print(execSymbol, " Startup adopted zone basket: trades=", SymbolData[symbolIndex].ZoneSeqCount,
               " basket=", basketId, " top=", DoubleToString(top, _Digits),
               " bottom=", DoubleToString(bottom, _Digits),
               " baseLot=",DoubleToString(SymbolData[symbolIndex].GridBasketBaseLot,8),
               " stackCount=",adoptedStackCount," lastStackLot=",DoubleToString(newestStackVolume,8));
   }
   else
   {
      SymbolData[symbolIndex].MasterTicket = 0;
      for(int j = 0; j < PositionsTotal(); j++)
      {
         ulong ticket = PositionGetTicket(j);
         if(!PositionSelectByTicket(ticket))
            continue;
         if(PositionGetString(POSITION_SYMBOL) != execSymbol)
            continue;
         if(!IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
            continue;
         string comment = PositionGetString(POSITION_COMMENT);
         if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
            continue;
         if(StringFind(comment, "Stack") >= 0)
            continue;

         SymbolData[symbolIndex].MasterTicket = ticket;
         SymbolData[symbolIndex].MasterEntry = PositionGetDouble(POSITION_PRICE_OPEN);
         SymbolData[symbolIndex].MasterSL = PositionGetDouble(POSITION_SL);
         SymbolData[symbolIndex].MasterType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         SymbolData[symbolIndex].MasterHasValidSL = (SymbolData[symbolIndex].MasterSL != 0.0);
         SymbolData[symbolIndex].InitialTP = CalculateTakeProfit(symbolIndex,
            SymbolData[symbolIndex].MasterType == POSITION_TYPE_BUY ? ORDER_TYPE_BUY : ORDER_TYPE_SELL,
            SymbolData[symbolIndex].MasterEntry,
            SymbolData[symbolIndex].MasterSL);
         double adoptPt = SymbolInfoDouble(execSymbol, SYMBOL_POINT);
         if(adoptPt <= 0.0) adoptPt = _Point;
         bool slInProfit = (SymbolData[symbolIndex].MasterSL > 0.0) &&
                           (SymbolData[symbolIndex].MasterType == POSITION_TYPE_BUY
                            ? (SymbolData[symbolIndex].MasterSL > SymbolData[symbolIndex].MasterEntry + adoptPt)
                            : (SymbolData[symbolIndex].MasterSL < SymbolData[symbolIndex].MasterEntry - adoptPt));
         if(LockTrail == LOCK_TRAIL_TP_HIT && SymbolData[symbolIndex].InitialTP > 0.0 &&
            SymbolData[symbolIndex].MasterSL > 0.0 &&
            (SymbolData[symbolIndex].MasterType == POSITION_TYPE_BUY
             ? (SymbolData[symbolIndex].MasterSL >= SymbolData[symbolIndex].InitialTP - adoptPt)
             : (SymbolData[symbolIndex].MasterSL <= SymbolData[symbolIndex].InitialTP + adoptPt)))
         {
            SymbolData[symbolIndex].TPActivated = true;
         }
         if(adoptedStackCount > 0 || slInProfit)
         {
            SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter = MathMax(adoptedStackCount, slInProfit ? 1 : 0);
            SymbolData[symbolIndex].NonGridStack.LastOpenedProfitMove = SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter;
         }
         break;
      }
   }

   MirrorSymbolToBasketState(symbolIndex, basketState);
}

void AdoptAllMultiBasketsOnStartup(const int primaryIndex)
{
   if(primaryIndex < 0 || primaryIndex >= ArraySize(SymbolData))
      return;
   if(!SymbolData[primaryIndex].active || IsParallelCoordinatorMode())
      return;
   if(!InpEnableMultiBaskets || !SymbolData[primaryIndex].IsPrimaryBasket)
   {
      AdoptExistingPositionsOnStartup(primaryIndex);
      return;
   }

   string execSymbol = GetBaseSymbol(SymbolData[primaryIndex].symbol);
   if(execSymbol == "")
      execSymbol = SymbolData[primaryIndex].symbol;
   if(execSymbol == "")
   {
      AdoptExistingPositionsOnStartup(primaryIndex);
      return;
   }

   int liveIds[];
   datetime oldestTimes[];
   ENUM_ORDER_TYPE basketDirs[];
   ArrayResize(liveIds, 0);
   ArrayResize(oldestTimes, 0);
   ArrayResize(basketDirs, 0);

   for(int p = 0; p < PositionsTotal(); p++)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(PositionGetString(POSITION_SYMBOL) != execSymbol)
         continue;
      if(!IsAnyBotTrade((long)PositionGetInteger(POSITION_MAGIC)))
         continue;

      int bid = ExtractBasketId(PositionGetString(POSITION_COMMENT));
      if(bid < 1)
         bid = 1;

      datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
      ENUM_ORDER_TYPE dir = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
                            ? ORDER_TYPE_BUY
                            : ORDER_TYPE_SELL;

      int foundIdx = -1;
      for(int k = 0; k < ArraySize(liveIds); k++)
      {
         if(liveIds[k] == bid)
         {
            foundIdx = k;
            break;
         }
      }

      if(foundIdx < 0)
      {
         int n = ArraySize(liveIds);
         ArrayResize(liveIds, n + 1, 8);
         ArrayResize(oldestTimes, n + 1, 8);
         ArrayResize(basketDirs, n + 1, 8);
         liveIds[n] = bid;
         oldestTimes[n] = openTime;
         basketDirs[n] = dir;
      }
      else if(openTime > 0 && (oldestTimes[foundIdx] == 0 || openTime < oldestTimes[foundIdx]))
      {
         oldestTimes[foundIdx] = openTime;
         basketDirs[foundIdx] = dir;
      }
   }

   int liveCount = ArraySize(liveIds);
   if(liveCount <= 0)
   {
      AdoptExistingPositionsOnStartup(primaryIndex);
      return;
   }

   for(int i = 0; i < liveCount - 1; i++)
   {
      for(int j = i + 1; j < liveCount; j++)
      {
         if(liveIds[j] < liveIds[i])
         {
            int tmpId = liveIds[i];
            liveIds[i] = liveIds[j];
            liveIds[j] = tmpId;

            datetime tmpTime = oldestTimes[i];
            oldestTimes[i] = oldestTimes[j];
            oldestTimes[j] = tmpTime;

            ENUM_ORDER_TYPE tmpDir = basketDirs[i];
            basketDirs[i] = basketDirs[j];
            basketDirs[j] = tmpDir;
         }
      }
   }

   SymbolData[primaryIndex].BasketId = liveIds[0];
   AdoptExistingPositionsOnStartup(primaryIndex);

   for(int b = 1; b < liveCount; b++)
   {
      int targetSlot = -1;
      for(int k = 0; k < ArraySize(SymbolData); k++)
      {
         if(!BasketSymbolMatchesIndex(k, execSymbol))
            continue;
         if(SymbolData[k].BasketId == liveIds[b])
         {
            targetSlot = k;
            break;
         }
      }

      if(targetSlot >= 0)
      {
         AdoptExistingPositionsOnStartup(targetSlot);
         continue;
      }

      int cloneIdx = CreateBasketClone(primaryIndex, basketDirs[b]);
      if(cloneIdx >= 0)
      {
         SymbolData[cloneIdx].BasketId = liveIds[b];
         AdoptExistingPositionsOnStartup(cloneIdx);
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            Print("[Basket] Startup restored secondary basket ", execSymbol,
                  " B#", liveIds[b], " -> slot ", cloneIdx);
      }
   }
}

bool ResolveEffectiveBridgeRisk(const int symbolIndex,
                                const string execSymbol,
                                ENUM_ORDER_TYPE orderType,
                                const double entryPrice,
                                const double brokerSl,
                                const double totalLot,
                                const bool entryAlreadyLive,
                                double &outStopPrice,
                                double &outSlDistPoints,
                                double &outRiskMoney,
                                string &outSource,
                                string &outFailureReason)
{
   outStopPrice = 0.0;
   outSlDistPoints = 0.0;
   outRiskMoney = 0.0;
   outSource = "";
   outFailureReason = "";

   if(execSymbol == "" || entryPrice <= 0.0 || totalLot <= 0.0)
   {
      outFailureReason = "invalid entry price, lots, or symbol";
      return false;
   }

   double point = SymbolInfoDouble(execSymbol, SYMBOL_POINT);
   if(point <= 0.0)
      point = 1.0;

   double stopPrice = 0.0;
   string source = "";

   if(IsBridgeAdverseStopLevel(orderType, entryPrice, brokerSl))
   {
      stopPrice = brokerSl;
      source = "broker_sl";
   }
   else if(symbolIndex >= 0 && symbolIndex < ArraySize(SymbolData))
   {
      if(RiskMode == RISK_MODE_GRID)
      {
         int liveCount = CountLiveBridgeGridTrades(symbolIndex, execSymbol);
         int gridCountAfterEntry = liveCount + (entryAlreadyLive ? 0 : 1);
         if(gridCountAfterEntry < 1)
            gridCountAfterEntry = MathMax(1, SymbolData[symbolIndex].GridLevels + (entryAlreadyLive ? 0 : 1));

         double next = NextGridPrice(symbolIndex, execSymbol, gridCountAfterEntry, entryPrice, orderType == ORDER_TYPE_BUY);
         if(next > 0.0)
         {
            stopPrice = next;
            source = "grid_level";
         }
         else
         {
            outFailureReason = "grid distance unavailable";
         }
      }
      else if(RiskMode == RISK_MODE_ZONE_RECOVERY)
      {
         double top = SymbolData[symbolIndex].ZoneTopPrice;
         double bottom = SymbolData[symbolIndex].ZoneBottomPrice;
         if(top <= 0.0 || bottom <= 0.0 || top <= bottom)
         {
            double gapSize = ComputeBridgeZoneGapSize(symbolIndex, execSymbol);
            if(gapSize<=0.0)
            {
               outFailureReason="configured zone gap unavailable";
               return false;
            }
            if(orderType == ORDER_TYPE_BUY)
            {
               top = entryPrice;
               bottom = entryPrice - gapSize;
            }
            else
            {
               bottom = entryPrice;
               top = entryPrice + gapSize;
            }
         }

         stopPrice = (orderType == ORDER_TYPE_BUY) ? bottom : top;
         source = "zone_level";
      }
      else if(RiskMode == RISK_MODE_NONE && SymbolData[symbolIndex].MasterHasValidSL &&
              IsBridgeAdverseStopLevel(orderType, entryPrice, SymbolData[symbolIndex].MasterSL))
      {
         stopPrice = SymbolData[symbolIndex].MasterSL;
         source = "virtual_stop";
      }
   }

   if(!IsBridgeAdverseStopLevel(orderType, entryPrice, stopPrice))
   {
      if(outFailureReason == "")
         outFailureReason = (source == "" ? "no valid broker or strategy stop" : source + " is not on the adverse side");
      return false;
   }

   double riskMoney = ComputeBridgeRiskMoneyFromStop(execSymbol, orderType, entryPrice, stopPrice, totalLot);
   if(riskMoney <= 0.0)
   {
      outFailureReason = source + " produced non-positive risk";
      return false;
   }

   if(!entryAlreadyLive && source == "broker_sl")
   {
      double liveSpread = MathMax(0.0, SymbolInfoDouble(execSymbol, SYMBOL_ASK) - SymbolInfoDouble(execSymbol, SYMBOL_BID));
      double stopDist = MathAbs(entryPrice - stopPrice);
      if(liveSpread > 0.0 && stopDist > 0.0 && (liveSpread / stopDist) > 0.18)
      {
         outFailureReason = StringFormat("spread too wide vs SL (spread=%.1f pts, sl=%.1f pts, %.1f%% > 18%%)",
                                         liveSpread / point, stopDist / point, (liveSpread / stopDist) * 100.0);
         return false;
      }
      double dpu = MBP_ComputeDollarPerPriceUnit(execSymbol);
      double estCommDist = (dpu > 0.0) ? (8.0 / dpu) : 0.0;
      if(stopDist > 0.0 && ((liveSpread + estCommDist) / stopDist) > 0.35)
      {
         outFailureReason = StringFormat("friction too high vs SL (spread+comm=%.1f pts, sl=%.1f pts, %.1f%% > 35%%)",
                                         (liveSpread + estCommDist) / point, stopDist / point, ((liveSpread + estCommDist) / stopDist) * 100.0);
         return false;
      }
   }

   outStopPrice = stopPrice;
   outSlDistPoints = MathAbs(entryPrice - stopPrice) / point;
   outRiskMoney = riskMoney;
   outSource = source;
   return true;
}

// Keep risk-money math centralized so sync and async paths use the same payload quality.
double ComputeBridgeProposalRisk(string execSymbol, ENUM_ORDER_TYPE orderType, double execPrice, double sl, double totalLot)
{
   if(!IsBridgeAdverseStopLevel(orderType, execPrice, sl))
      return 0.0;

   return ComputeBridgeRiskMoneyFromStop(execSymbol, orderType, execPrice, sl, totalLot);
}

bool QueueBridgeProposalAsync(int symbolIndex,
                              ENUM_ORDER_TYPE orderType,
                              string execSymbol,
                              double execPrice,
                              double sl,
                              double tp,
                              double totalLot,
                              string comment)
{
   BridgeProposal prop;
   ZeroMemory(prop);
   prop.time_msc = BuildUniqueBridgeRequestId(symbolIndex);
   prop.action   = 99;
   prop.type     = (orderType == ORDER_TYPE_BUY) ? 0 : 1;
   prop.lots     = totalLot;
   prop.ticket   = 0;
   double effectiveStop = 0.0;
   double slDistPoints = 0.0;
   double riskMoney = 0.0;
   string riskSource = "";
   string failureReason = "";
   if(!ResolveEffectiveBridgeRisk(symbolIndex, execSymbol, orderType, execPrice, sl, totalLot, false,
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

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Bridge proposal risk: symbol=%s type=%s source=%s stop=%.5f sl_pts=%.1f risk=%.2f",
               execSymbol,
               (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"),
               riskSource,
               effectiveStop,
               prop.sl_dist_points,
               prop.risk_money);

   string primaryCh = MBP_GetPrimaryBridgeChannel();
   string bridgeChannels[];
   int chCount = MBP_ParseMasterBridgeChannels(bridgeChannels);
   string requestId    = StringFormat("%I64d", prop.time_msc);
   bool sqliteCfgEnabled = V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath);

   if(!TryAcquireBridgeChannelLock(primaryCh, prop.time_msc))
   {
      long activeRequestId = 0;
      datetime activeUntil = 0;
      IsBridgeChannelLockActive(primaryCh, activeRequestId, activeUntil);
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Bridge proposal suppressed: channel lock active for %s (req=%I64d until=%s)",
                  execSymbol,
                  activeRequestId,
                  TimeToString(activeUntil, TIME_SECONDS));
      return true;
   }

   for(int c = 0; c < MBP_MAX_BRIDGE_CHANNELS; c++)
   {
      G_BridgePending.channels[c] = "";
      G_BridgePending.proposalFiles[c] = "";
      G_BridgePending.replyFiles[c] = "";
      G_BridgePending.channelUsesSqlite[c] = false;
      G_BridgePending.channelReplyState[c] = 0;
      G_BridgePending.channelReplyNote[c] = "";
   }

   string payloadJson = V3_BuildProposalPayload(prop);
   bool allQueued = true;
   for(int c = 0; c < chCount; c++)
   {
      string ch = bridgeChannels[c];
      string proposalFile = GetProposalFile(ch);
      string replyFile    = GetReplyFile(ch);
      if(FileIsExist(replyFile, FILE_COMMON))
         FileDelete(replyFile, FILE_COMMON);
      if(FileIsExist(proposalFile, FILE_COMMON))
         FileDelete(proposalFile, FILE_COMMON);

      bool useSqlite = sqliteCfgEnabled;
      if(useSqlite)
      {
         if(!V3_InsertProposalRow(InpV3_SQLitePath, ch, requestId, prop))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Could not write async proposal to SQLite [", ch, "]. Falling back to file bridge.");
            useSqlite = false;
         }
         else
         {
            V3_InsertEventRow(InpV3_SQLitePath, ch, "proposal_enqueued", payloadJson);
         }
      }

      if(!useSqlite)
      {
         string tmpProp = proposalFile + ".tmp";
         int h = FileOpen(tmpProp, FILE_WRITE|FILE_BIN|FILE_COMMON);
         bool wrote = false;
         if(h != INVALID_HANDLE)
         {
            uint wr = FileWriteStruct(h, prop);
            FileFlush(h);
            FileClose(h);
            if(wr > 0 && FileMove(tmpProp, FILE_COMMON, proposalFile, FILE_COMMON | FILE_REWRITE))
               wrote = true;
            else if(FileIsExist(tmpProp, FILE_COMMON))
               FileDelete(tmpProp, FILE_COMMON);
         }
         if(!wrote)
         {
            int hf = FileOpenRobust(proposalFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
            if(hf != INVALID_HANDLE)
            {
               wrote = (FileWriteStruct(hf, prop) > 0);
               FileClose(hf);
            }
         }
         if(!wrote)
         {
            allQueued = false;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
               Print("⚠️ Failed to queue async proposal for channel [", ch, "]; rolling back.");
            break;
         }
      }

      G_BridgePending.channels[c] = ch;
      G_BridgePending.proposalFiles[c] = proposalFile;
      G_BridgePending.replyFiles[c] = replyFile;
      G_BridgePending.channelUsesSqlite[c] = useSqlite;
      G_BridgePending.channelReplyState[c] = 0;
      G_BridgePending.channelReplyNote[c] = "";
   }

   if(!allQueued)
   {
      for(int c = 0; c < chCount; c++)
      {
         if(G_BridgePending.proposalFiles[c] != "" && FileIsExist(G_BridgePending.proposalFiles[c], FILE_COMMON))
            FileDelete(G_BridgePending.proposalFiles[c], FILE_COMMON);
         if(G_BridgePending.replyFiles[c] != "" && FileIsExist(G_BridgePending.replyFiles[c], FILE_COMMON))
            FileDelete(G_BridgePending.replyFiles[c], FILE_COMMON);
      }
      ReleaseBridgeChannelLock(primaryCh, prop.time_msc);
      return false;
   }

   G_BridgePending.channelCount = chCount;
   G_BridgePending.active = true;
   G_BridgePending.approved = false;
   G_BridgePending.symbolIndex = symbolIndex;
   G_BridgePending.orderType = orderType;
   G_BridgePending.totalLot = totalLot;
   G_BridgePending.createdAt = TimeCurrent();

   int timeoutMs = (InpV3_HandshakeTimeoutMs > 0) ? InpV3_HandshakeTimeoutMs : 3000;
   int timeoutSec = (int)MathMax(1, MathCeil((double)timeoutMs / 1000.0));
   G_BridgePending.expiresAt = TimeCurrent() + timeoutSec;

   G_BridgePending.approvedAt = 0;
   G_BridgePending.lastExecAttemptMs = 0;
   G_BridgePending.executionAttempts = 0;
   G_BridgePending.proposalFile = G_BridgePending.proposalFiles[0];
   G_BridgePending.replyFile = G_BridgePending.replyFiles[0];
   G_BridgePending.requestId = prop.time_msc;

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat("🛡️ Async handshake queued: req=%I64d symbol=%s lots=%.2f channels=%d", G_BridgePending.requestId, execSymbol, totalLot, chCount);
   return true;
}

void ProcessBridgePendingRequest()
{
   if(!IsBridgeRuntimeEnabled() || !InpV3_AsyncHandshake)
      return;

   bool sqliteEnabled = V3_RuntimeEnabled(InpV3_EnableSQLiteBridge, InpV3_SQLitePath);
   string primaryCh = MBP_GetPrimaryBridgeChannel();
   string requestId = StringFormat("%I64d", G_BridgePending.requestId);
   int chCount = G_BridgePending.channelCount;
   if(chCount <= 0 && (G_BridgePending.active || G_BridgePending.approved))
   {
      chCount = 1;
      G_BridgePending.channelCount = 1;
      G_BridgePending.channels[0] = primaryCh;
      G_BridgePending.proposalFiles[0] = G_BridgePending.proposalFile;
      G_BridgePending.replyFiles[0] = G_BridgePending.replyFile;
      G_BridgePending.channelUsesSqlite[0] = sqliteEnabled;
   }

   if((G_BridgePending.active || G_BridgePending.approved) && IsMasterRiskStopActive())
   {
      for(int c = 0; c < chCount; c++)
      {
         string ch = G_BridgePending.channels[c];
         if(G_BridgePending.channelUsesSqlite[c])
         {
            long proposalRowId = -1;
            string pendingRequestId = "";
            BridgeProposal pendingProp;
            ZeroMemory(pendingProp);
            if(V3_SelectPendingProposalRow(InpV3_SQLitePath, ch, proposalRowId, pendingRequestId, pendingProp) && pendingRequestId == requestId)
               V3_UpdateProposalState(InpV3_SQLitePath, proposalRowId, "CANCELLED", ch);
            V3_InsertEventRow(InpV3_SQLitePath, ch, "proposal_cancelled", V3_BuildReplyPayload("master_stop_active"));
         }
         if(G_BridgePending.proposalFiles[c] != "" && FileIsExist(G_BridgePending.proposalFiles[c], FILE_COMMON))
            FileDelete(G_BridgePending.proposalFiles[c], FILE_COMMON);
         if(G_BridgePending.replyFiles[c] != "" && FileIsExist(G_BridgePending.replyFiles[c], FILE_COMMON))
            FileDelete(G_BridgePending.replyFiles[c], FILE_COMMON);
      }
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("🛡️ Async handshake aborted due to active Master stop: req=%I64d", G_BridgePending.requestId);
      ResetBridgePendingRequest();
      return;
   }

   if(G_BridgePending.active)
   {
      if(TimeCurrent() > G_BridgePending.expiresAt)
      {
         string timedOutChannels = "";
         for(int c = 0; c < chCount; c++)
         {
            string ch = G_BridgePending.channels[c];
            if(G_BridgePending.channelReplyState[c] == 0)
            {
               if(timedOutChannels != "") timedOutChannels += ",";
               timedOutChannels += ch;
            }
            if(G_BridgePending.channelUsesSqlite[c])
            {
               long proposalRowId = -1;
               string pendingRequestId = "";
               BridgeProposal pendingProp;
               ZeroMemory(pendingProp);
               if(V3_SelectPendingProposalRow(InpV3_SQLitePath, ch, proposalRowId, pendingRequestId, pendingProp) && pendingRequestId == requestId)
                  V3_UpdateProposalState(InpV3_SQLitePath, proposalRowId, "TIMEOUT", ch);
               V3_InsertEventRow(InpV3_SQLitePath, ch, "proposal_timeout", V3_BuildReplyPayload("timeout"));
            }
            if(G_BridgePending.proposalFiles[c] != "" && FileIsExist(G_BridgePending.proposalFiles[c], FILE_COMMON))
               FileDelete(G_BridgePending.proposalFiles[c], FILE_COMMON);
            if(G_BridgePending.replyFiles[c] != "" && FileIsExist(G_BridgePending.replyFiles[c], FILE_COMMON))
               FileDelete(G_BridgePending.replyFiles[c], FILE_COMMON);
         }
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("🛡️ Async handshake timed out: req=%I64d waiting=[%s]", G_BridgePending.requestId, timedOutChannels);
         ResetBridgePendingRequest();
         return;
      }

      int approvedCount = 0;
      for(int c = 0; c < chCount; c++)
      {
         if(G_BridgePending.channelReplyState[c] == 1)
         {
            approvedCount++;
            continue;
         }
         string ch = G_BridgePending.channels[c];
         bool gotReply = false;
         int replyAction = -1;
         string payloadJson = "";

         if(G_BridgePending.channelUsesSqlite[c])
         {
            long replyRowId = -1;
            if(V3_SelectReplyRow(InpV3_SQLitePath, ch, requestId, replyRowId, replyAction, payloadJson))
            {
               V3_DeleteReplyRow(InpV3_SQLitePath, replyRowId, ch);
               gotReply = true;
            }
         }
         else if(G_BridgePending.replyFiles[c] != "" && FileIsExist(G_BridgePending.replyFiles[c], FILE_COMMON))
         {
            int hr = FileOpen(G_BridgePending.replyFiles[c], FILE_READ|FILE_BIN|FILE_COMMON|FILE_SHARE_READ|FILE_SHARE_WRITE);
            if(hr != INVALID_HANDLE)
            {
               BridgeReply reply;
               ZeroMemory(reply);
               if(FileSize(hr) >= (ulong)sizeof(BridgeReply) && FileReadStruct(hr, reply) > 0)
               {
                  replyAction = reply.action;
                  gotReply = true;
               }
               FileClose(hr);
               if(gotReply)
               {
                  FileDelete(G_BridgePending.replyFiles[c], FILE_COMMON);
                  if(G_BridgePending.proposalFiles[c] != "" && FileIsExist(G_BridgePending.proposalFiles[c], FILE_COMMON))
                     FileDelete(G_BridgePending.proposalFiles[c], FILE_COMMON);
               }
            }
         }

         if(!gotReply)
            continue;

         if(replyAction == 1)
         {
            G_BridgePending.channelReplyState[c] = 1;
            G_BridgePending.channelReplyNote[c] = "approved";
            approvedCount++;
            if(G_BridgePending.channelUsesSqlite[c])
               V3_InsertEventRow(InpV3_SQLitePath, ch, "proposal_approved", payloadJson);
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
               PrintFormat("🛡️ Async handshake approved [%s]: req=%I64d (%d/%d)", ch, G_BridgePending.requestId, approvedCount, chCount);
         }
         else
         {
            string denialNote = (payloadJson != "") ? V3_ExtractJSONValue(payloadJson, "note") : "denied";
            if(denialNote == "")
               denialNote = "denied";
            G_BridgePending.channelReplyState[c] = -1;
            G_BridgePending.channelReplyNote[c] = denialNote;

            int cooldownMinutes = (InpV3_PauseCooldownMinutes > 0) ? InpV3_PauseCooldownMinutes : 2;
            string deniedSymbol = "";
            if(G_BridgePending.symbolIndex >= 0 && G_BridgePending.symbolIndex < ArraySize(SymbolData))
            {
               deniedSymbol = GetManagedBaseSymbol(G_BridgePending.symbolIndex);
               if(deniedSymbol == "")
                  deniedSymbol = GetBaseSymbol(SymbolData[G_BridgePending.symbolIndex].symbol);
            }
            if(denialNote == "slave_target_stop")
            {
               string stopChannels[];
               int stopChCount = MBP_ParseMasterBridgeChannels(stopChannels);
               for(int sc = 0; sc < stopChCount; sc++)
                  GlobalVariableSet(stopChannels[sc] + "_STOP_FLAG", 1.0);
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
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                  PrintFormat("🛡️ Async handshake denied [%s]: req=%I64d reason=slave_target_stop — Master hard-stop flag latched.",
                              ch, G_BridgePending.requestId);
            }
            else if((denialNote == "lot_calc_failed" || denialNote == "symbol_limit") && deniedSymbol != "")
            {
               SetSymbolHedgeCooldown(deniedSymbol, cooldownMinutes);
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                  PrintFormat("⚠️ Async handshake denied [%s]: req=%I64d symbol=%s reason=%s (cooldown scoped to %s for %dm)",
                              ch, G_BridgePending.requestId, deniedSymbol, denialNote, deniedSymbol, cooldownMinutes);
            }
            else
            {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
                  PrintFormat("⚠️ Async handshake denied [%s]: req=%I64d reason=%s", ch, G_BridgePending.requestId, denialNote);
               double resumeAt = (double)(TimeCurrent() + (cooldownMinutes * 60));
               GlobalVariableSet(primaryCh + "_COOLDOWN_TIMER", resumeAt);
               GlobalVariableSet(primaryCh + "_PAUSE_FLAG", 1.0);
            }
            for(int rc = 0; rc < chCount; rc++)
            {
               if(G_BridgePending.proposalFiles[rc] != "" && FileIsExist(G_BridgePending.proposalFiles[rc], FILE_COMMON))
                  FileDelete(G_BridgePending.proposalFiles[rc], FILE_COMMON);
               if(G_BridgePending.replyFiles[rc] != "" && FileIsExist(G_BridgePending.replyFiles[rc], FILE_COMMON))
                  FileDelete(G_BridgePending.replyFiles[rc], FILE_COMMON);
            }
            if(G_BridgePending.channelUsesSqlite[c])
               V3_InsertEventRow(InpV3_SQLitePath, ch, "proposal_denied", payloadJson);
            ResetBridgePendingRequest();
            return;
         }
      }

      if(approvedCount >= chCount)
      {
         G_BridgePending.active = false;
         G_BridgePending.approved = true;
         G_BridgePending.approvedAt = TimeCurrent();
         G_BridgePending.lastExecAttemptMs = 0;
         G_BridgePending.executionAttempts = 0;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("🛡️ Async handshake fully approved (%d/%d channels): req=%I64d", approvedCount, chCount, G_BridgePending.requestId);
      }
      return;
   }

   if(!G_BridgePending.approved)
      return;

   int symbolIndex = G_BridgePending.symbolIndex;
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData) || !SymbolData[symbolIndex].active)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Async execution dropped: symbol state is invalid.");
      ResetBridgePendingRequest();
      return;
   }

   int execTimeout = (InpV3_AsyncExecTimeoutSec > 0 ? InpV3_AsyncExecTimeoutSec : 5);
   if((TimeCurrent() - G_BridgePending.approvedAt) > execTimeout)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat("⚠️ Async execution expired: req=%I64d", G_BridgePending.requestId);
      if(sqliteEnabled)
         V3_InsertEventRow(InpV3_SQLitePath, primaryCh, "proposal_exec_expired", V3_BuildReplyPayload("execution_timeout"));
      ResetBridgePendingRequest();
      return;
   }

   int pollMs = MBP_Speed_HandshakePollMs();
   ulong nowMs = GetTickCount();
   if((nowMs - G_BridgePending.lastExecAttemptMs) < (ulong)MathMax(50, pollMs))
      return;

   datetime prevTradeTime = SymbolData[symbolIndex].LastTradeTime;
   G_BridgePending.executionAttempts++;
   G_BridgePending.lastExecAttemptMs = nowMs;

   if(IsMasterRiskStopActive())
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("🛡️ Async handshake aborted right before execution due to active Master stop: req=%I64d", G_BridgePending.requestId);
      ResetBridgePendingRequest();
      return;
   }

   OpenTrade(symbolIndex, G_BridgePending.orderType, G_BridgePending.totalLot, true);

   if(SymbolData[symbolIndex].LastTradeTime != prevTradeTime)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat("🛡️ Async handshake executed: req=%I64d", G_BridgePending.requestId);
      if(sqliteEnabled)
         V3_InsertEventRow(InpV3_SQLitePath, primaryCh, "proposal_executed", V3_BuildReplyPayload("executed"));
      ResetBridgePendingRequest();
      return;
   }

   if(G_BridgePending.executionAttempts >= 5)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat("⚠️ Async execution failed after retries: req=%I64d", G_BridgePending.requestId);
      if(sqliteEnabled)
         V3_InsertEventRow(InpV3_SQLitePath, primaryCh, "proposal_exec_failed", V3_BuildReplyPayload("retry_limit"));
      ResetBridgePendingRequest();
   }
}

//+------------------------------------------------------------------+
//| OpenTrade - FULL VERSION (Fixed: Captures Margin Rescue Loss)    |
//| FIX: Properly calculates RawNextGridLot during the initial entry |
//| so the first Grid Trade (Level 1) uses the correct multiplier.   |
//| UPDATE: Added Normal Mode Recovery Logic (Debt Repayment Math)   |
//+------------------------------------------------------------------+
void OpenTrade(int symbolIndex, ENUM_ORDER_TYPE orderType, double overrideLot = 0.0, bool bypassBridge = false, bool isManualTrade = false)
  {
   if(IsMasterRiskStopActive())
   {
      static uint s_lastStopBlockLogMs = 0;
      if(GetTickCount() - s_lastStopBlockLogMs > 60000)
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("⚠️ Trade entry blocked: Master daily/total stop flag is active. Lift via rollover or Master Reset.");
         s_lastStopBlockLogMs = GetTickCount();
      }
      return;
   }
   if(!isManualTrade && IsBotPaused())
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("⚠️ Automated trade entry blocked: Bot is paused.");
      return;
   }
   if(!isManualTrade && IsParallelWorkerMode() && G_WorkerConfigSignatureMismatch)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("⚠️ Automated trade entry blocked: worker config is out of sync with coordinator (awaiting template reload).");
      return;
   }
   if(!isManualTrade && SymbolData[symbolIndex].GridProtectionPending)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(SymbolData[symbolIndex].symbol," automated entry blocked while phase 2 broker stops are pending confirmation.");
      return;
   }

   // --- FIX: RAPID FIRE PREVENTION ---
   if(!bypassBridge)
   {
      static ulong lastAttemptTimeByIndex[500];
      if(symbolIndex >= 0 && symbolIndex < 500)
      {
         if(GetTickCount() - lastAttemptTimeByIndex[symbolIndex] < 2000)
            return;
         lastAttemptTimeByIndex[symbolIndex] = GetTickCount();
      }
   }
  // ----------------------------------
   string analysisSymbol = SymbolData[symbolIndex].symbol;
   string execSymbol     = GetBaseSymbol(analysisSymbol);
   if(RiskMode==RISK_MODE_ZONE_RECOVERY &&
      (SymbolData[symbolIndex].ZoneTopPrice<=0.0 || SymbolData[symbolIndex].ZoneBottomPrice<=0.0 ||
       SymbolData[symbolIndex].ZoneTopPrice<=SymbolData[symbolIndex].ZoneBottomPrice) &&
      ComputeBridgeZoneGapSize(symbolIndex,execSymbol)<=0.0)
   {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol," zone entry blocked: configured gap/closed-bar ATR is unavailable.");
      return;
   }
   bool shadowParamsActive = (InpEnableShadowMaster &&
                              SymbolData[symbolIndex].LastShadowUpdate > 0 &&
                              (TimeCurrent() - SymbolData[symbolIndex].LastShadowUpdate < MBP_AI_PARAM_MAX_AGE_SEC));
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " Trade setup for ", execSymbol,
         " uses ", (shadowParamsActive ? "ShadowMaster optimized parameters" : "manual/default parameters"),
         " | last_shadow_update=",
         (SymbolData[symbolIndex].LastShadowUpdate > 0 ? TimeToString(SymbolData[symbolIndex].LastShadowUpdate, TIME_DATE|TIME_SECONDS) : "none"));

   if(IsBridgeRuntimeEnabled() && InpV3_AsyncHandshake && !bypassBridge)
   {
      long activeRequestId = 0;
      datetime activeUntil = 0;
      string primaryCh = MBP_GetPrimaryBridgeChannel();
      if(IsBridgeChannelLockActive(primaryCh, activeRequestId, activeUntil))
      {
         static ulong lastBridgeLockLog = 0;
         ulong nowMs = GetTickCount();
         if((nowMs - lastBridgeLockLog) >= 1000)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat(EmojiShield() + " Bridge entry suppressed: channel lock is active (req=%I64d until=%s)",
                        activeRequestId,
                        TimeToString(activeUntil, TIME_SECONDS));
            lastBridgeLockLog = nowMs;
         }
         return;
      }
   }

   // LAST RESORT CHECK (FIX: Added Hard Block Check)
   if(IsHedgeBlocked() || IsSymbolHedgeBlocked(symbolIndex) || G_Cache_IsHardBlock) {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Trade entry blocked: hedge master block or hard close block is active.");
      return;
   }

   // --- FIX: EXPLICIT BRIDGE STOP CHECK ---
   // This breaks the "Rogue Trade" loop by checking the flag BEFORE the handshake.
   if(IsMasterRiskStopActive())
   {
       // Print only once per minute to avoid log spam if looped
       static uint lastLog = 0;
       if(GetTickCount() - lastLog > 60000) {
           if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Trading blocked by the hedge master stop flag. Trade entry aborted.");
           lastLog = GetTickCount();
       }
       return; // EXIT IMMEDIATELY - DO NOT TRADE
   }
   // -----------------------------------

// ---------------------------------------------------------
// 1. GET EXECUTION PRICE (Market Price for filling)
// ---------------------------------------------------------
// We use the current Ask/Bid to ensure immediate execution by the broker.
   double execPrice = (orderType == ORDER_TYPE_BUY) ?
                      SymbolInfoDouble(execSymbol, SYMBOL_ASK) :
                      SymbolInfoDouble(execSymbol, SYMBOL_BID);

// ---------------------------------------------------------
// 2. DEFINE REFERENCE PRICE (Static Anchor for Logic)
// ---------------------------------------------------------
// This price is used for Grid Levels and Zone boundaries calculations.
   double refPrice = execPrice;

// STRICT ZONE LOGIC: Ignore market price drift, lock to Zone Lines
// If the Zone is already active, we MUST base calculations on the fixed lines,
// not the current market price, to ensure mathematical precision.
   if(RiskMode == RISK_MODE_ZONE_RECOVERY && SymbolData[symbolIndex].ZoneActive)
     {
      if(SymbolData[symbolIndex].ZoneTopPrice != 0 && SymbolData[symbolIndex].ZoneBottomPrice != 0)
        {
         if(orderType == ORDER_TYPE_BUY)
            refPrice = SymbolData[symbolIndex].ZoneTopPrice;
         else
            refPrice = SymbolData[symbolIndex].ZoneBottomPrice;
        }
     }

   double sl = 0;
   double tp = 0;
   double brokerTP = 0; // New variable for what we actually send
   string comment = TradeComment;
   int basketId = BasketRuntimeIdForIndex(symbolIndex);
   SBasketState* basketState = GetOrCreateBasketState(symbolIndex, basketId);
// ---------------------------------------------------------
// 3. MODE SPECIFIC SETUP (SL/TP)
// ---------------------------------------------------------
   if(RiskMode == RISK_MODE_GRID)
     {
      if(SymbolData[symbolIndex].GridTargetReached)
        {
         sl = 0;
         tp = 0;
         comment += " Grid";
        }
      else
        {
         sl = 0;
         tp = 0;
         comment += (SymbolData[symbolIndex].GridLevels == 0 ? " Grid0" : " Grid");
         SymbolData[symbolIndex].GridPhase1Active = true;
         if(basketState != NULL)
            basketState.GridPhase1Active = true;
        }

      // Initialize Grid Tracking on first trade
      if(SymbolData[symbolIndex].GridLevels == 0)
        {
         SymbolData[symbolIndex].RawNextGridLot = 0.0;
         SymbolData[symbolIndex].LastUsedGridRawLot = 0.0;
        }
     }
   else
      if(RiskMode == RISK_MODE_ZONE_RECOVERY)
        {
         // Zone trades usually have no Broker SL/TP (Managed virtually/Hidden)
         sl = 0;
         tp = 0;
         comment += (!SymbolData[symbolIndex].ZoneActive ? " Zone0" : " Zone");
        }
      else // RISK_MODE_NONE (Normal Strategy)
        {
         // Calculate Standard SL/TP
         sl = CalculateInitialStopLoss(symbolIndex, orderType, refPrice);
         tp = CalculateTakeProfit(symbolIndex, orderType, refPrice, sl);

         if((StopLossType==SL_ATR && sl<=0.0) || (TakeProfitType==TP_ATR && tp<=0.0))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol," entry blocked: configured ATR-based SL/TP could not be calculated from the closed-bar cache.");
            return;
         }

         // *** STORE FOR TRAILING LOGIC ***
         // Crucial for "Delayed Trailing" which references this InitialTP
         SymbolData[symbolIndex].InitialTP = tp;
         SymbolData[symbolIndex].TPActivated = false; // Reset flag

         // Logic: If Trailing is ON, we want trade to run PAST the TP.
         // ... existing ...
         if(UseTrailing)
            brokerTP = 0;
         else
            brokerTP = tp;
        }

   // ADD THIS BLOCK HERE:
   if(HideSLTPDuringCloseBlock && G_Cache_IsDailyCloseBlock)
     {
      sl = 0;
      brokerTP = 0;
     }

   if(InpEnableMultiBaskets && !isManualTrade && basketId > 0 && StringFind(comment, "B#") < 0)
      comment += StringFormat(" B#%d", basketId);

   // Normalize Prices to Tick Size...
   refPrice  = NormalizePrice(execSymbol, refPrice);
   execPrice = NormalizePrice(execSymbol, execPrice);
   sl        = NormalizePrice(execSymbol, sl);
   brokerTP  = NormalizePrice(execSymbol, brokerTP);

// ---------------------------------------------------------
// 4. CALCULATE LOT SIZE
// ---------------------------------------------------------
   double totalLotSize = 0;
// PRIORITY: If overrideLot is provided (e.g., from Zone Math in CheckZoneRecovery), use it.
// Otherwise, calculate based on standard Money Management settings.
   if(overrideLot > 0)
      totalLotSize = overrideLot;
   else
      totalLotSize = CalculateLotSize(symbolIndex, refPrice, sl, orderType);
   if(totalLotSize <= 0.0) return;

   // -----------------------------------------------------------------------
   // NEW: NORMAL MODE RECOVERY LOGIC (UPDATED)
   // -----------------------------------------------------------------------
   // Only applies if: Normal Mode + Recovery Enabled + We have Debt + TP is set
   int ownerIdx = MBP_BankOwnerIndex(symbolIndex);
   double ownerPruneDebt = (ownerIdx >= 0) ? SymbolData[ownerIdx].AccumulatedPruningLoss : 0.0;
   int ownerRecovIter = (ownerIdx >= 0) ? MathMax(1, SymbolData[ownerIdx].RecoveryIteration) : 1;
   if(RiskMode == RISK_MODE_NONE && UsePruningRecovery && ownerPruneDebt > 0 && tp > 0)
   {
      // A. Calculate Debt Portion to Recover
      // Formula: Base Percentage * Iteration Multiplier
      double mult = ownerRecovIter;
      double pct  = PruningRecovPercent * mult;
      if(pct > 100.0) pct = 100.0; // Cap at 100%

      // Target amount ($) to earn back on this specific trade
      double recoveryTarget = ownerPruneDebt * (pct / 100.0);

      // Ignore insignificant amounts
      if(recoveryTarget < 0.01) recoveryTarget = 0;

      if(recoveryTarget > 0)
      {
         // B. Calculate Extra Lot needed to earn 'recoveryTarget' over 'TP Distance'
         // Distance = Abs(Entry - TP)
         double dist = MathAbs(execPrice - tp);
         double tickVal = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_VALUE);
         double tickSize = SymbolInfoDouble(execSymbol, SYMBOL_TRADE_TICK_SIZE);

         if(tickSize > 0 && tickVal > 0)
         {
             // Calculate how much 1.0 Lot earns over this distance
             // Formula: (Distance / TickSize) * TickValue
             double profitPerLot = (dist / tickSize) * tickVal;

             if(profitPerLot > 0.00001)
             {
                // C. Calculate Exact Extra Volume Needed
                double extraLot = recoveryTarget / profitPerLot;

                if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol, " [Recovery Math] Debt: $", DoubleToString(ownerPruneDebt, 2),
                      " | Target: $", DoubleToString(recoveryTarget, 2),
                      " | Profit/Lot: $", DoubleToString(profitPerLot, 2),
                      " | Adding Lot: ", DoubleToString(extraLot, 2));

                // Add to total request
                totalLotSize += extraLot;

                // Store what we are attempting to recover (for logging/debugging)
                SymbolData[symbolIndex].CurrentRecoveryPortion = recoveryTarget;
             }
         }
      }
   }
   // -----------------------------------------------------------------------

// Broker Constraints
   double minLot = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(execSymbol, SYMBOL_VOLUME_STEP);

// Round total request to nearest step
   totalLotSize = NormalizeDouble(totalLotSize / lotStep, 0) * lotStep;
   if(totalLotSize < minLot)
      totalLotSize = minLot;
   // Ensure we don't exceed broker maximum (splitting logic handles effective limits later)
   if(totalLotSize > maxLot)
      totalLotSize = maxLot;

   bool initializingGridBasket = (RiskMode == RISK_MODE_GRID && SymbolData[symbolIndex].GridLevels == 0);
   bool initializingZoneBasket = (RiskMode == RISK_MODE_ZONE_RECOVERY && !SymbolData[symbolIndex].ZoneActive);
   if(initializingGridBasket || initializingZoneBasket)
   {
      SymbolData[symbolIndex].GridBasketBaseLot = totalLotSize;
      if(basketState != NULL)
         basketState.GridBasketBaseLot = totalLotSize;
   }

// ---------------------------------------------------------
// 5. MARGIN SAFETY CHECK & RESCUE LOGIC (FIXED)
// ---------------------------------------------------------
   double marginRequired = 0;
   if(!OrderCalcMargin(orderType, execSymbol, totalLotSize, execPrice, marginRequired))
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("Error calculating margin: ", GetLastError());
      return;
     }

// Check Free Margin. If insufficient, try to close losing trades on the OPPOSITE side.
   int attempts = 0;
   while(AccountInfoDouble(ACCOUNT_MARGIN_FREE) < marginRequired && attempts < 20)
     {
      // Only attempt rescue if we are in a Grid/Zone sequence (protects account from blowing up)
      if((RiskMode == RISK_MODE_ZONE_RECOVERY && SymbolData[symbolIndex].ZoneActive) ||
         (RiskMode == RISK_MODE_GRID && SymbolData[symbolIndex].GridLevels > 0))
        {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("⚠️ Margin alert: free margin (", AccountInfoDouble(ACCOUNT_MARGIN_FREE),
               ") is below required (", marginRequired, "). Attempting rescue.");

         // Determine Opposite Side (The side we sacrifice)
         ENUM_POSITION_TYPE oppType = (orderType == ORDER_TYPE_BUY) ?
                                      POSITION_TYPE_SELL : POSITION_TYPE_BUY;

         // --- FIX: CLOSE AND CAPTURE LOSS ---
         // We use the updated CloseLargestOppositePosition which returns double (loss amount)
         double rescueLoss = CloseLargestOppositePosition(symbolIndex, oppType);

         if(UsePruningRecovery && rescueLoss > 0)
           {
            // Bank this loss immediately into the Critical Bank (primary owner + clones)
            int rescueOwner = MBP_BankOwnerIndex(symbolIndex);
            if(rescueOwner < 0) rescueOwner = symbolIndex;
            SymbolData[rescueOwner].AccumulatedCriticalLoss = MBP_NormalizeBankAmount(SymbolData[rescueOwner].AccumulatedCriticalLoss + rescueLoss);
            SymbolData[rescueOwner].RecoveryIteration = 1;
            MBP_SyncBanksToSameBaseClones(rescueOwner);
            AppendDebtLedgerEvent(execSymbol, "CRITICAL_ADD", rescueLoss,
                                  SymbolData[rescueOwner].AccumulatedPruningLoss,
                                  SymbolData[rescueOwner].AccumulatedCriticalLoss);
            SaveBankState(rescueOwner);
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("💥 Rescue loss captured: $", DoubleToString(rescueLoss, 2), " added to the critical bank.");
           }

         // Loop continues to check Margin again...
         // If we failed to close anything (rescueLoss == 0) and margin is still low,
         // the loop will eventually hit 'attempts' limit and break.
        }
      else
        {
         // Normal mode: No rescue logic, just exit
         break;
        }

      attempts++;
     }

// Final Margin Check after rescue attempts
   if(AccountInfoDouble(ACCOUNT_MARGIN_FREE) < marginRequired)
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Critical margin failure: insufficient margin remained after rescue attempts.");
      // If we stripped the hedge and STILL can't trade, abort sequence to save remainder of account.
      if((RiskMode == RISK_MODE_ZONE_RECOVERY && SymbolData[symbolIndex].ZoneActive) ||
         (RiskMode == RISK_MODE_GRID && SymbolData[symbolIndex].GridLevels > 0))
        {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🧹 Closing remaining trades and resetting sequence logic.");
         CloseAllGridPositions(symbolIndex, "Insufficient Margin - Sequence Failed");
        }
      return;
     }

// ---------------------------------------------------------
// 6. SPLITTING LOGIC (Broker Max Lot Handling)
// ---------------------------------------------------------
// Determine the effective maximum per ticket
   double effectiveMax = maxLot;
   if(MaxLotSizePerTrade > 0 && MaxLotSizePerTrade < maxLot)
      effectiveMax = MaxLotSizePerTrade; // User setting overrides broker if smaller

   int numTrades = 1;
   double lotPerTrade = totalLotSize;

// If requested lot > allowed max, calculate how many trades we need
   if(totalLotSize > effectiveMax)
     {
      numTrades = (int)MathCeil(totalLotSize / effectiveMax);
      int splitCap = MathMax(1, MaxSplitTrades);
      if(numTrades > splitCap)
         numTrades = splitCap;

      // Recalculate lot per trade (evenly distributed)
      lotPerTrade = totalLotSize / numTrades;
      // Re-normalize the chunk size
      lotPerTrade = NormalizeDouble(lotPerTrade / lotStep, 0) * lotStep;
      if(lotPerTrade > effectiveMax)
         lotPerTrade = NormalizeDouble(MathFloor(effectiveMax / lotStep) * lotStep, 8);
      if(lotPerTrade < minLot)
         lotPerTrade = minLot;
      totalLotSize = NormalizeDouble(lotPerTrade * numTrades, 8);
     }

   // =========================================================
   // 6.b HANDSHAKE PROTOCOL (v4: async queue + compatibility fallback)
   // =========================================================
   if(IsBridgeRuntimeEnabled() && !bypassBridge)
   {
      if(InpV3_AsyncHandshake)
      {
         // Single pending request gate avoids overlapping handshakes from parallel symbols.
         if(G_BridgePending.active || G_BridgePending.approved)
         {
            if(isManualTrade)
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("⚠️ Manual trade waiting: another bridge request is already pending.");
            return;
         }

         if(!QueueBridgeProposalAsync(symbolIndex, orderType, execSymbol, execPrice, sl, tp, totalLotSize, comment))
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Failed to queue the async handshake proposal. Trade entry aborted.");
         }
         return; // Non-blocking path: execution is resumed by ProcessBridgePendingRequest().
      }

      // Legacy blocking fallback (kept for compatibility)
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
         return;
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

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🛡️ Bridge proposal risk: symbol=", execSymbol,
            " type=", (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"),
            " source=", riskSource,
            " stop=", DoubleToString(effectiveStop, _Digits),
            " sl_pts=", DoubleToString(prop.sl_dist_points, 1),
            " risk=$", DoubleToString(prop.risk_money, 2));

      string bChannels[];
      int bChCount = MBP_ParseMasterBridgeChannels(bChannels);
      string propFiles[];
      string repFiles[];
      int chStates[];
      ArrayResize(propFiles, bChCount);
      ArrayResize(repFiles, bChCount);
      ArrayResize(chStates, bChCount);
      ArrayInitialize(chStates, 0);

      for(int bc = 0; bc < bChCount; bc++)
      {
         propFiles[bc] = GetProposalFile(bChannels[bc]);
         repFiles[bc]  = GetReplyFile(bChannels[bc]);
         if(FileIsExist(repFiles[bc], FILE_COMMON)) FileDelete(repFiles[bc], FILE_COMMON);
         int h = FileOpenRobust(propFiles[bc], FILE_WRITE|FILE_BIN|FILE_COMMON);
         if(h != INVALID_HANDLE)
         {
            FileWriteStruct(h, prop);
            FileClose(h);
         }
         else
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Failed to write handshake proposal [", bChannels[bc], "]. Trade entry aborted.");
            for(int rc = 0; rc < bc; rc++)
               if(FileIsExist(propFiles[rc], FILE_COMMON)) FileDelete(propFiles[rc], FILE_COMMON);
            return;
         }
      }

      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🛡️ Handshake sent (", bChCount, " channel(s)). Lots: ", DoubleToString(totalLotSize, 2), " | waiting for slave approval.");

      bool confirmed = false;
      bool denied = false;
      int timeoutMs = (InpV3_HandshakeTimeoutMs > 0) ? InpV3_HandshakeTimeoutMs : 3000;
      ulong deadlineMs = GetTickCount64() + (ulong)timeoutMs;

      while(GetTickCount64() < deadlineMs && !denied)
      {
         int approvedCnt = 0;
         for(int bc = 0; bc < bChCount; bc++)
         {
            if(chStates[bc] == 1)
            {
               approvedCnt++;
               continue;
            }
            if(FileIsExist(repFiles[bc], FILE_COMMON))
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

                  if(reply.action == 1)
                  {
                     chStates[bc] = 1;
                     approvedCnt++;
                  }
                  else
                  {
                     chStates[bc] = -1;
                     denied = true;
                     if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Handshake denied by slave [", bChannels[bc], "]. Trade entry aborted.");
                     break;
                  }
               }
            }
         }

         if(approvedCnt >= bChCount)
         {
            confirmed = true;
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🛡️ Handshake confirmed by all ", bChCount, " slave(s). Executing trade.");
            break;
         }
         if(denied)
            break;

         if(MBP_ShouldAllowBlockingTradeWait("bridge_handshake"))
            Sleep(5);
         else
            break;
      }

      for(int bc = 0; bc < bChCount; bc++)
      {
         if(FileIsExist(propFiles[bc], FILE_COMMON)) FileDelete(propFiles[bc], FILE_COMMON);
         if(FileIsExist(repFiles[bc], FILE_COMMON)) FileDelete(repFiles[bc], FILE_COMMON);
      }

      if(!confirmed)
      {
         if(!denied && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("⚠️ Handshake timed out or rejected. Slave(s) did not confirm.");
         return;
      }
   }

   if((RiskMode == RISK_MODE_GRID || RiskMode == RISK_MODE_ZONE_RECOVERY) &&
      (SymbolData[symbolIndex].GridLevels > 0 || SymbolData[symbolIndex].ZoneActive || SymbolData[symbolIndex].BasketActive))
     {
      if(!EnsureGridZoneMaxOpenTradeRoom(symbolIndex, numTrades))
         return;
     }
// ---------------------------------------------------------
// 7. EXECUTION LOOP
// ---------------------------------------------------------

   // --- FIX: DEFINE THE VARIABLE HERE (Before the loop) ---
   int currentLevelBeforeTrade = SymbolData[symbolIndex].GridLevels;
   // -------------------------------------------------------

   for(int i = 0; i < numTrades; i++)
     {
      // Tiny delay between splits to prevent sequence errors/broker rejection
      if(i > 0 && MBP_ShouldAllowBlockingTradeWait("split_trade"))
         Sleep(25);

      string tradeComment = comment;
      if(numTrades > 1)
         tradeComment += StringFormat(" [%d/%d]", i+1, numTrades);

      if(IsMasterRiskStopActive())
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
            Print("⚠️ Trade execution aborted mid-split: Master daily/total stop flag became active.");
         break;
      }

      bool success = false;
      // Execute at MARKET PRICE (execPrice) to ensure fill
      if(orderType == ORDER_TYPE_BUY)
         success = Trade.Buy(lotPerTrade, execSymbol, SymbolInfoDouble(execSymbol, SYMBOL_ASK), sl, brokerTP, tradeComment);
      else
         success = Trade.Sell(lotPerTrade, execSymbol, SymbolInfoDouble(execSymbol, SYMBOL_BID), sl, brokerTP, tradeComment);

      // --- FIX: GHOST FILL CHECK (TIMEOUT HANDLING) ---
      if(!success)
      {
          ulong retCode = Trade.ResultRetcode();
          // Check for Timeout (10005) or Connection Error (10031)
          if(retCode == TRADE_RETCODE_TIMEOUT || retCode == TRADE_RETCODE_CONNECTION)
          {
              if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("⚠️ Order timeout detected. Verifying fill status.");
              if(MBP_ShouldAllowBlockingTradeWait("ghost_fill"))
                 Sleep(250); // Bounded short check instead of full 2-second stall

              // Force a scan of open positions to see if it actually opened
              UpdatePositionTracking(symbolIndex);

              // If the grid level count is HIGHER now than it was BEFORE the loop, the trade worked!
              if(SymbolData[symbolIndex].GridLevels > currentLevelBeforeTrade)
              {
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🛡️ Ghost fill detected. Marking the trade as successful.");
                  success = true;
              }
          }
      }
      // ------------------------------------------------/

      if(success)
        {
         SymbolData[symbolIndex].LastTradeTime = TimeCurrent();
         // --- LOGIC UPDATES (Only on the FIRST split trade) ---
         // We update the tracking logic only once per "logical" trade.
         if(i == 0)
           {
            if((SymbolData[symbolIndex].GridLevels == 0 && SymbolData[symbolIndex].PositionCount == 0) ||
               SymbolData[symbolIndex].BasketInitialEntry <= 0.0)
              {
               SymbolData[symbolIndex].BasketDirection = (orderType == ORDER_TYPE_BUY) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
              }
            if(InpEnableMultiBaskets && SymbolData[symbolIndex].BasketInitialEntry <= 0.0)
              {
               SymbolData[symbolIndex].BasketInitialEntry = refPrice;
               SymbolData[symbolIndex].BasketActive = true;
              }
            // A. GRID MODE UPDATE (Standard)
            if(RiskMode == RISK_MODE_GRID && !SymbolData[symbolIndex].GridTargetReached)
              {
               SymbolData[symbolIndex].GridEntries[SymbolData[symbolIndex].GridLevels] = refPrice;

               if(SymbolData[symbolIndex].GridLevels == 0)
                 {
                  SymbolData[symbolIndex].GridSequenceDepth = 1;
                  SymbolData[symbolIndex].GridBasketEntry = refPrice;
                  SymbolData[symbolIndex].GridBasketVolume = 0;

                  // Store this total lot for next progression base
                  SymbolData[symbolIndex].LastUsedGridRawLot = totalLotSize;

                  // --- FIX: Pre-calculate the NEXT grid lot for Level 1 ---
                  // Logic: If GridStakeStartLevel is 1 (default), we apply multiplier immediately for the next trade.
                  double nextMult = (GridStakeStartLevel <= 1) ? GridStakeMultiplier : 1.0;

                  double nextLot = totalLotSize * nextMult;
                  if(GridMaxStake > 0.0 && nextLot > GridMaxStake)
                     nextLot = GridMaxStake;

                  SymbolData[symbolIndex].RawNextGridLot = nextLot;
                  // ---------------------------------------------------------

                  // *** DO NOT ADD DEBT YET ***
                  // Initial Trade targets only the base profit.
                  // We save the debt logic for when we actually need recovery (Level 2).
                  SymbolData[symbolIndex].GridTargetProfit = GridTP_Amount;
                  SymbolData[symbolIndex].CurrentRecoveryPortion = 0.0;
                  SymbolData[symbolIndex].GridPhase1Active = true;
                  SymbolData[symbolIndex].GridPhase2Active = false;
                  SymbolData[symbolIndex].GridTargetReached = false;
                  SymbolData[symbolIndex].GridTPHit = false;
                  SymbolData[symbolIndex].GridTPHitPrice = 0.0;
                  if(basketState != NULL)
                    {
                     basketState.GridPhase1Active = true;
                     basketState.GridPhase2Active = false;
                     basketState.GridTargetReached = false;
                     basketState.GridTargetProfit = SymbolData[symbolIndex].GridTargetProfit;
                     basketState.CurrentRecoveryPortion = 0.0;
                     basketState.GridTPHit = false;
                     basketState.GridTPHitPrice = 0.0;
                    }

                  SymbolData[symbolIndex].GridLevels++;
                 }
               else
                 {
                  // Next Grid Level
                  SymbolData[symbolIndex].GridSequenceDepth++;
                  double currentRaw = (SymbolData[symbolIndex].RawNextGridLot > 0) ? SymbolData[symbolIndex].RawNextGridLot : totalLotSize;
                  SymbolData[symbolIndex].LastUsedGridRawLot = currentRaw;

                  double mult = (SymbolData[symbolIndex].GridSequenceDepth >= GridStakeStartLevel) ?
                                GridStakeMultiplier : 1.0;

                  double next = currentRaw * mult;
                  if(GridMaxStake > 0.0 && next > GridMaxStake)
                     next = GridMaxStake;

                  SymbolData[symbolIndex].RawNextGridLot = next;
                  SymbolData[symbolIndex].GridLevels++;
                  if(basketState != NULL)
                    {
                     basketState.GridPhase1Active = true;
                     basketState.GridPhase2Active = false;
                    }
                  MBP_ExecuteGridPruningIfNeeded(symbolIndex);
                 }
              }

            // B. ZONE RECOVERY UPDATE
            if(RiskMode == RISK_MODE_ZONE_RECOVERY)
              {
               // --- SCENARIO 1: INITIAL ENTRY (Trade #1) ---
               if(!SymbolData[symbolIndex].ZoneActive)
                 {
                  double point = SymbolInfoDouble(execSymbol, SYMBOL_POINT);
                  double gapSize = 0.0;

                  gapSize=ComputeBridgeZoneGapSize(symbolIndex,execSymbol);
                  if(gapSize<=0.0)
                    {
                     if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print(execSymbol," ERROR: zone gap unavailable after entry; zone setup aborted.");
                     return;
                    }

                  // LOCK STATIC BOUNDARIES
                  if(orderType == ORDER_TYPE_BUY)
                    {
                     SymbolData[symbolIndex].ZoneTopPrice    = refPrice;
                     SymbolData[symbolIndex].ZoneBottomPrice = refPrice - gapSize;
                    }
                  else
                    {
                     SymbolData[symbolIndex].ZoneBottomPrice = refPrice;
                     SymbolData[symbolIndex].ZoneTopPrice    = refPrice + gapSize;
                    }

                  SymbolData[symbolIndex].ZoneActive = true;
                  SymbolData[symbolIndex].ZoneSeqCount = 1;
                  SymbolData[symbolIndex].ZoneResolved = false;
                  SymbolData[symbolIndex].GridPhase1Active = true;
                  SymbolData[symbolIndex].GridPhase2Active = false;
                  SymbolData[symbolIndex].GridTargetReached = false;

                  // CLEAN START: Set Base Target only.
                  SymbolData[symbolIndex].GridTargetProfit = ZoneTP_Amount;
                  SymbolData[symbolIndex].CurrentRecoveryPortion = 0.0;
                  SymbolData[symbolIndex].GridTPHit = false;
                  SymbolData[symbolIndex].GridTPHitPrice = 0.0;
                  if(basketState != NULL)
                    {
                     basketState.ZoneTopPrice = SymbolData[symbolIndex].ZoneTopPrice;
                     basketState.ZoneBottomPrice = SymbolData[symbolIndex].ZoneBottomPrice;
                     basketState.ZoneActive = true;
                     basketState.ZoneSeqCount = SymbolData[symbolIndex].ZoneSeqCount;
                     basketState.ZoneResolved = false;
                     basketState.GridPhase1Active = true;
                     basketState.GridPhase2Active = false;
                     basketState.GridTargetReached = false;
                     basketState.GridTargetProfit = SymbolData[symbolIndex].GridTargetProfit;
                     basketState.CurrentRecoveryPortion = 0.0;
                     basketState.GridTPHit = false;
                     basketState.GridTPHitPrice = 0.0;
                    }

                  DrawGridLine(BasketScopedObjectName(symbolIndex, "ZoneTop_", execSymbol), SymbolData[symbolIndex].ZoneTopPrice, clrGreen);
                  DrawGridLine(BasketScopedObjectName(symbolIndex, "ZoneBot_", execSymbol), SymbolData[symbolIndex].ZoneBottomPrice, clrRed);

                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol, " Zone Started. Top: ", SymbolData[symbolIndex].ZoneTopPrice, " Bot: ", SymbolData[symbolIndex].ZoneBottomPrice, " Target: $", SymbolData[symbolIndex].GridTargetProfit);
                 }
               else
                 {
                  // --- SCENARIO 2: RECOVERY HEDGE (Trade #2+) ---
                  SymbolData[symbolIndex].ZoneSeqCount++;
                  if(basketState != NULL)
                    {
                     basketState.ZoneSeqCount = SymbolData[symbolIndex].ZoneSeqCount;
                     basketState.ZoneActive = true;
                    }
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(execSymbol, " Zone Recovery #", SymbolData[symbolIndex].ZoneSeqCount, " Executed.");
                 }
              }

            // C. NORMAL MODE UPDATE (RECOVERY TRACKING)
            if(RiskMode == RISK_MODE_NONE && SymbolData[symbolIndex].MasterTicket == 0)
              {
               SymbolData[symbolIndex].MasterTicket = Trade.ResultOrder();
               // --- FIX: CACHE THE TYPE & SL IMMEDIATELY ---
               SymbolData[symbolIndex].MasterType = (orderType == ORDER_TYPE_BUY ? POSITION_TYPE_BUY : POSITION_TYPE_SELL);
               SymbolData[symbolIndex].MasterEntry = execPrice;
               SymbolData[symbolIndex].MasterSL = sl;
               SymbolData[symbolIndex].MasterHasValidSL = (sl != 0);
              }
           } // End Logic Update (i==0)

         // Add Volume to Trackers (For EVERY split trade)
         if(RiskMode == RISK_MODE_ZONE_RECOVERY || RiskMode == RISK_MODE_GRID)
            SymbolData[symbolIndex].GridBasketVolume += lotPerTrade;

        } // End Success
     } // End Loop
  }

//+------------------------------------------------------------------+
//| Close position for symbol                                        |
//+------------------------------------------------------------------+
void ClosePosition(int symbolIndex, ulong ticket, string reason)
  {
   string symbol = SymbolData[symbolIndex].symbol;

   if(Trade.PositionClose(ticket))
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(symbol, " Position closed: ", reason);
      SendAlert(symbol + " Position Closed", reason);

      if(ticket == SymbolData[symbolIndex].MasterTicket)
        {
         SymbolData[symbolIndex].MasterTicket = 0;
         SymbolData[symbolIndex].MasterSL = 0;
         SymbolData[symbolIndex].MasterEntry = 0;
         SymbolData[symbolIndex].MasterHasValidSL = false;
        }

      UpdatePositionTracking(symbolIndex);
     }
  }

//+------------------------------------------------------------------+
//| Update position tracking (FIXED: Preserves Ticket for Reconcile) |
//+------------------------------------------------------------------+
void AdoptOpenBasketIdForChartSymbol(const int symbolIndex, const bool adoptPositions = true)
{
   if(!InpEnableMultiBaskets || symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData) ||
      !SymbolData[symbolIndex].IsPrimaryBasket ||
      SymbolData[symbolIndex].BasketActive || SymbolData[symbolIndex].BasketInitialEntry > 0.0)
      return;

   string baseSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   if(baseSymbol == "") baseSymbol = SymbolData[symbolIndex].symbol;
   int seenIds[];
   int ownIds[];
   ArrayResize(seenIds, 0);
   ArrayResize(ownIds, 0);
   bool currentIdFound = false;

   for(int p = PositionsTotal() - 1; p >= 0; p--)
   {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket) ||
         !IsAnyBotTrade((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      string positionSymbol = PositionGetString(POSITION_SYMBOL);
      string positionBase = GetBaseSymbol(positionSymbol);
      if(positionBase == "") positionBase = positionSymbol;
      if(positionBase != baseSymbol) continue;

      int basketId = ExtractBasketId(PositionGetString(POSITION_COMMENT));
      if(basketId < 1) basketId = 1;
      if(basketId == SymbolData[symbolIndex].BasketId)
         currentIdFound = true;

      bool ownedByOtherSlot = false;
      for(int k = 0; k < ArraySize(SymbolData); k++)
      {
         if(k == symbolIndex) continue;
         string slotBase = GetManagedBaseSymbol(k);
         if(slotBase == "") slotBase = GetBaseSymbol(SymbolData[k].symbol);
         if(slotBase != baseSymbol) continue;
         if(SymbolData[k].BasketId == basketId &&
            (SymbolData[k].BasketActive || SymbolData[k].PositionCount > 0 ||
             SymbolData[k].GridLevels > 0 || SymbolData[k].GridPhase1Active ||
             SymbolData[k].GridPhase2Active))
         {
            ownedByOtherSlot = true;
            break;
         }
      }
      if(ownedByOtherSlot) continue;

      bool seen = false;
      for(int i = 0; i < ArraySize(seenIds); i++)
         if(seenIds[i] == basketId) { seen = true; break; }
      if(!seen)
      {
         int n = ArraySize(seenIds);
         ArrayResize(seenIds, n + 1, 4);
         seenIds[n] = basketId;
      }

      if((long)PositionGetInteger(POSITION_MAGIC) == G_EffectiveMagicNumber)
      {
         bool ownSeen = false;
         for(int i = 0; i < ArraySize(ownIds); i++)
            if(ownIds[i] == basketId) { ownSeen = true; break; }
         if(!ownSeen)
         {
            int n = ArraySize(ownIds);
            ArrayResize(ownIds, n + 1, 4);
            ownIds[n] = basketId;
         }
      }
   }

   if(currentIdFound) return;
   int adoptedId = -1;
   if(ArraySize(ownIds) == 1)
      adoptedId = ownIds[0];
   else if(ArraySize(ownIds) == 0 && ArraySize(seenIds) == 1)
      adoptedId = seenIds[0];

   if(adoptedId > 0)
   {
      int previousId = SymbolData[symbolIndex].BasketId;
      SymbolData[symbolIndex].BasketId = adoptedId;
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         Print("[Basket] Reattached ", baseSymbol, " chart to live basket B#", adoptedId,
               " after timeframe/runtime reinitialization (previous local id B#", previousId, ").");
      if(adoptPositions)
         AdoptExistingPositionsOnStartup(symbolIndex);
   }
}

void UpdatePositionTracking(int symbolIndex)
{
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return;
   if(ArraySize(G_PositionTrackingSnapshotMs) != ArraySize(SymbolData))
      InvalidatePositionTrackingSnapshots();
   ulong snapshotNowMs = GetTickCount64();
   if(!G_PositionTrackingSnapshotDirty[symbolIndex] &&
      G_PositionTrackingSnapshotMs[symbolIndex] > 0 &&
      snapshotNowMs >= G_PositionTrackingSnapshotMs[symbolIndex] &&
      snapshotNowMs - G_PositionTrackingSnapshotMs[symbolIndex] < 75)
      return;
   G_PositionTrackingSnapshotDirty[symbolIndex] = false;
   G_PositionTrackingSnapshotMs[symbolIndex] = snapshotNowMs;

   AdoptOpenBasketIdForChartSymbol(symbolIndex);

   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   SymbolData[symbolIndex].PositionCount = 0;
   int liveGridCount = 0;
   int liveZoneCount = 0;
   double currentGridProfit = 0.0;

   datetime oldestTime = 0;
   double oldestEntry = 0.0;

   bool filterByBasket = InpEnableMultiBaskets;
   // 1. Scan Open Positions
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

            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].ticket = ticket;
            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].entry_price = PositionGetDouble(POSITION_PRICE_OPEN);
            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].stop_loss = PositionGetDouble(POSITION_SL);
            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].take_profit = PositionGetDouble(POSITION_TP);
            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].volume = PositionGetDouble(POSITION_VOLUME);
            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].open_time = (datetime)PositionGetInteger(POSITION_TIME);
            SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].current_profit = PositionGetDouble(POSITION_PROFIT);

            datetime ot = (datetime)PositionGetInteger(POSITION_TIME);
            if(oldestTime == 0 || ot < oldestTime)
              {
               oldestTime = ot;
               oldestEntry = SymbolData[symbolIndex].OpenPositions[SymbolData[symbolIndex].PositionCount].entry_price;
              }

            SymbolData[symbolIndex].PositionCount++;

            bool isGridTrade = (StringFind(comment, "Grid") >= 0 && StringFind(comment, "GridStack") < 0);
            bool isZoneTrade = (StringFind(comment, "Zone") >= 0);
            if(isGridTrade)
              {
               liveGridCount++;
               currentGridProfit += (PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP));
              }
            if(isZoneTrade)
               liveZoneCount++;
         }
      }
   }

   if(RiskMode == RISK_MODE_GRID)
      SymbolData[symbolIndex].GridLevels = liveGridCount;
   else if(RiskMode == RISK_MODE_ZONE_RECOVERY)
     {
      SymbolData[symbolIndex].ZoneSeqCount = liveZoneCount;
      if(liveZoneCount > 0 && !SymbolData[symbolIndex].GridPhase2Active)
      {
         SymbolData[symbolIndex].ZoneActive = true;
         if((SymbolData[symbolIndex].ZoneTopPrice <= 0.0 || SymbolData[symbolIndex].ZoneBottomPrice <= 0.0) &&
            ComputeBridgeZoneGapSize(symbolIndex, trackingSymbol) > 0.0)
         {
            AdoptExistingPositionsOnStartup(symbolIndex);
         }
      }
     }

   bool hasLiveSequence = false;
   if(RiskMode == RISK_MODE_GRID)
      hasLiveSequence = (SymbolData[symbolIndex].PositionCount > 0 || liveGridCount > 0 || SymbolData[symbolIndex].GridPhase1Active || SymbolData[symbolIndex].GridPhase2Active || SymbolData[symbolIndex].GridBasketVolume > 0.0 || SymbolData[symbolIndex].GridBasketEntry > 0.0 || SymbolData[symbolIndex].GridTargetReached);
   else if(RiskMode == RISK_MODE_ZONE_RECOVERY)
      hasLiveSequence = (SymbolData[symbolIndex].PositionCount > 0 || liveZoneCount > 0 || SymbolData[symbolIndex].ZoneActive || SymbolData[symbolIndex].ZoneTopPrice != 0.0 || SymbolData[symbolIndex].ZoneBottomPrice != 0.0);
   else
      hasLiveSequence = (SymbolData[symbolIndex].PositionCount > 0 || SymbolData[symbolIndex].MasterTicket > 0 || SymbolData[symbolIndex].InitialTP > 0.0 || SymbolData[symbolIndex].MasterHasValidSL || SymbolData[symbolIndex].NonGridStack.Counter > 0 || SymbolData[symbolIndex].StackLastOpenedCounter > 0);

   if(hasLiveSequence)
      SymbolData[symbolIndex].BasketActive = true;

   if(InpEnableMultiBaskets && SymbolData[symbolIndex].BasketInitialEntry <= 0.0 && oldestEntry > 0.0)
      SymbolData[symbolIndex].BasketInitialEntry = oldestEntry;

   if(SymbolData[symbolIndex].PositionCount == 0)
   {
      bool keepNormalSequenceState = (RiskMode == RISK_MODE_NONE && UsePruningRecovery && SymbolData[symbolIndex].MasterTicket > 0);

      if(InpEnableMultiBaskets)
      {
         SymbolData[symbolIndex].BasketActive = keepNormalSequenceState;
         if(!keepNormalSequenceState)
            SymbolData[symbolIndex].BasketInitialEntry = 0.0;
      }

      ResetGridTracking(symbolIndex);

      if(keepNormalSequenceState)
      {
         // Keep MasterTicket alive until reconciliation consumes the closed trade.
      }
      else
      {
         SymbolData[symbolIndex].MasterTicket = 0;
         SymbolData[symbolIndex].MasterSL = 0;
         SymbolData[symbolIndex].MasterEntry = 0;
         SymbolData[symbolIndex].MasterHasValidSL = false;
      }

      SymbolData[symbolIndex].StackMultiplier = 1.0;
      SymbolData[symbolIndex].LastUsedStackRawLot = 0.0;
      SymbolData[symbolIndex].RawNextStackLot = 0.0;
      SymbolData[symbolIndex].LastStackEntryPrice = 0.0;
      SymbolData[symbolIndex].StackUpdates = 0;
      SymbolData[symbolIndex].TrailUpdateCount = 0;
      SymbolData[symbolIndex].LastSLPrice = 0;
      SymbolData[symbolIndex].PreviousMasterSL = 0;
      SymbolData[symbolIndex].MasterSLMoved = false;
      SymbolData[symbolIndex].StackAlreadyAddedThisUpdate = false;
      SymbolData[symbolIndex].StackLastTrailUpdate = false;
      SymbolData[symbolIndex].TPActivated = false;
      SymbolData[symbolIndex].InitialTP = 0;
      SymbolData[symbolIndex].TrailLocked = (LockTrail != LOCK_TRAIL_NONE);
      SymbolData[symbolIndex].LockBreakEvenPrice = 0;
      SymbolData[symbolIndex].LockTPReached = false;
      SymbolData[symbolIndex].HasPendingTrail = false;
      SymbolData[symbolIndex].PendingTrailSL = 0;
      SymbolData[symbolIndex].PendingTrailMasterMoved = false;

      SymbolData[symbolIndex].NonGridStack.Counter = 0;
      SymbolData[symbolIndex].NonGridStack.LastProcessedCounter = 0;
      SymbolData[symbolIndex].NonGridStack.SLMovedThisTick = false;
      SymbolData[symbolIndex].NonGridStack.LastSLMoveTime = 0;
      SymbolData[symbolIndex].NonGridStack.LastSLPrice = 0;
      SymbolData[symbolIndex].NonGridStack.ProfitMoveCounter = 0;
      SymbolData[symbolIndex].NonGridStack.LastOpenedProfitMove = 0;

      SymbolData[symbolIndex].GridStack.Counter = 0;
      SymbolData[symbolIndex].GridStack.LastProcessedCounter = 0;
      SymbolData[symbolIndex].GridStack.SLMovedThisTick = false;
      SymbolData[symbolIndex].GridStack.LastSLMoveTime = 0;
      SymbolData[symbolIndex].GridStack.LastSLPrice = 0;
      SymbolData[symbolIndex].GridStack.ProfitMoveCounter = 0;
      SymbolData[symbolIndex].GridStack.LastOpenedProfitMove = 0;

      SymbolData[symbolIndex].NonGridSLMovedThisTick = false;
      SymbolData[symbolIndex].GridSLMovedThisTick = false;
      SmartHedge_ResetSymbol(symbolIndex);

      if(!keepNormalSequenceState)
         SymbolData[symbolIndex].ZoneActive = false;
   }
}

#endif // __MULTIBOTPRO_GRIDZONE_POSITIONS_MQH__

