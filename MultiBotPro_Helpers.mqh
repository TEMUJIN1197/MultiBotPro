#ifndef __MULTIBOTPRO_HELPERS_MQH__
#define __MULTIBOTPRO_HELPERS_MQH__
//+------------------------------------------------------------------+
//|                                          MultiBotPro_Helpers.mqh |
//|                                  Copyright 2025, MetaQuotes Ltd. |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, MetaQuotes Ltd."
#property link      "https://discord.com/channels/929723953415589918/929723953415589920"

string GetManagedAnalysisSymbol(const int index)
  {
   if(index < 0 || index >= ArraySize(SymbolData))
      return "";

   if(SymbolData[index].AnalysisSymbol != "")
      return SymbolData[index].AnalysisSymbol;

   return SymbolData[index].symbol;
  }

string GetManagedExecutionSymbol(const int index)
  {
   if(index < 0 || index >= ArraySize(SymbolData))
      return "";

   if(SymbolData[index].BaseSymbol != "")
      return SymbolData[index].BaseSymbol;

   return GetBaseSymbol(GetManagedAnalysisSymbol(index));
  }

string GetManagedBaseSymbol(const int index)
  {
   string base = GetManagedExecutionSymbol(index);
   return (base == "") ? GetManagedAnalysisSymbol(index) : base;
  }

//+------------------------------------------------------------------+
//| Get symbol index from array                                      |
//+------------------------------------------------------------------+
int GetSymbolIndex(string symbol)
  {
   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(GetManagedAnalysisSymbol(i) == symbol || GetManagedExecutionSymbol(i) == symbol)
         return i;
     }
   return -1;
  }

int GetPrimarySymbolIndex(string symbol)
  {
   int fallback = -1;

   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(SymbolData[i].symbol != symbol)
         continue;

      if(fallback < 0)
         fallback = i;

      if(!InpEnableMultiBaskets || SymbolData[i].IsPrimaryBasket)
         return i;
     }

   return fallback;
  }

int GetPrimarySymbolIndexByBase(string baseSymbol, const bool activeOnly = true)
  {
   string targetBase = GetBaseSymbol(baseSymbol);
   if(targetBase == "")
      targetBase = baseSymbol;

   int fallback = -1;

   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      string symbolBase = GetManagedBaseSymbol(i);
      if(symbolBase == "")
         symbolBase = GetManagedAnalysisSymbol(i);

      if(StringCompare(symbolBase, targetBase, false) != 0)
         continue;
      if(activeOnly && !SymbolData[i].active)
         continue;

      if(fallback < 0)
         fallback = i;

      if(!InpEnableMultiBaskets || SymbolData[i].IsPrimaryBasket)
         return i;
     }

   return fallback;
  }

void ClearDashboardFocusSymbol()
  {
   G_DashboardFocusBaseSymbol = "";
  }

bool SetDashboardFocusSymbol(string symbol)
  {
   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "")
      targetBase = symbol;

   if(targetBase == "")
     {
      ClearDashboardFocusSymbol();
      return false;
     }

   int idx = GetPrimarySymbolIndexByBase(targetBase, true);
   if(idx < 0 || idx >= ArraySize(SymbolData) || !SymbolData[idx].active)
      return false;

   string resolvedBase = GetManagedBaseSymbol(idx);
   G_DashboardFocusBaseSymbol = (resolvedBase == "") ? GetManagedAnalysisSymbol(idx) : resolvedBase;
   return true;
  }

int ResolveExplicitDashboardFocusSymbolIndex()
  {
   if(G_DashboardFocusBaseSymbol == "")
      return -1;

   int idx = GetPrimarySymbolIndexByBase(G_DashboardFocusBaseSymbol, true);
   if(idx >= 0 && idx < ArraySize(SymbolData) && SymbolData[idx].active)
      return idx;

   ClearDashboardFocusSymbol();
   return -1;
  }

int ResolveChartSymbolIndex(string chartSymbol = "")
  {
   string targetSymbol = chartSymbol;
   if(targetSymbol == "")
      targetSymbol = _Symbol;

   int idx = GetPrimarySymbolIndex(targetSymbol);
   if(idx >= 0)
      return idx;

   if(RealSymbol != "" && RealSymbol != targetSymbol)
     {
      idx = GetPrimarySymbolIndex(RealSymbol);
      if(idx >= 0)
         return idx;
     }

   string baseSymbol = GetBaseSymbol(targetSymbol);
   if(baseSymbol != "" && baseSymbol != targetSymbol)
     {
      idx = GetPrimarySymbolIndex(baseSymbol);
      if(idx >= 0)
         return idx;
     }

   if(RealSymbol != "")
     {
      string realBase = GetBaseSymbol(RealSymbol);
      if(realBase != "" && realBase != RealSymbol)
        {
         idx = GetPrimarySymbolIndex(realBase);
         if(idx >= 0)
            return idx;
        }
     }

   return GetSymbolIndex(targetSymbol);
  }

int GetFirstActivePrimarySymbolIndex()
  {
   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(!SymbolData[i].active)
         continue;
      if(!InpEnableMultiBaskets || SymbolData[i].IsPrimaryBasket)
         return i;
     }

   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(SymbolData[i].active)
         return i;
     }

   return -1;
  }

int ResolveVisualFocusSymbolIndex(string chartSymbol = "")
  {
   int idx = ResolveChartSymbolIndex(chartSymbol);
   if(idx >= 0 && idx < ArraySize(SymbolData) && SymbolData[idx].active)
      return idx;

   return GetFirstActivePrimarySymbolIndex();
  }

int ResolveDashboardHostFocusSymbolIndex(string chartSymbol = "")
  {
   int idx = ResolveExplicitDashboardFocusSymbolIndex();
   if(idx >= 0)
      return idx;

   idx = ResolveVisualFocusSymbolIndex(chartSymbol);
   if(idx >= 0 && idx < ArraySize(SymbolData) && SymbolData[idx].active)
      return idx;

   return GetFirstActivePrimarySymbolIndex();
  }

string ResolveDashboardHostFocusManagedSymbol(string chartSymbol = "")
  {
   int idx = ResolveDashboardHostFocusSymbolIndex(chartSymbol);
   if(idx >= 0 && idx < ArraySize(SymbolData))
      return GetManagedAnalysisSymbol(idx);

   return (chartSymbol == "") ? _Symbol : chartSymbol;
  }
//+------------------------------------------------------------------+
//| Trim string helper function                                      |
//+------------------------------------------------------------------+
string TrimString(string str)
  {
   string result = str;
   StringTrimLeft(result);
   StringTrimRight(result);
   return result;
  }

bool TradingSymbolExists(string symbol)
  {
   string target = TrimString(symbol);
   if(target == "")
      return false;
   string targetBase = GetBaseSymbol(target);
   if(targetBase == "")
      targetBase = target;

   for(int i = 0; i < TradingSymbolsCount; i++)
     {
      string existing = TrimString(TradingSymbols[i]);
      string existingBase = GetBaseSymbol(existing);
      if(existingBase == "")
         existingBase = existing;

      if(StringCompare(existingBase, targetBase, false) == 0)
         return true;
     }

   return false;
  }

bool AppendTradingSymbolIfMissing(string symbol)
  {
   string target = TrimString(symbol);
   if(target == "")
      return false;

   if(TradingSymbolExists(target))
     {
      // An explicitly listed external custom feed takes precedence over its
      // execution symbol, even if the base symbol appeared earlier in the
      // inputs or Market Watch. Keep one trading row per underlying symbol.
      if(MBP_IsExternalCustomAnalysisSymbol(target))
        {
         string targetBase = GetBaseSymbol(target);
         for(int i = 0; i < TradingSymbolsCount; i++)
           {
            string existing = TrimString(TradingSymbols[i]);
            if(StringCompare(GetBaseSymbol(existing), targetBase, false) == 0 &&
               !MBP_IsExternalCustomAnalysisSymbol(existing))
              {
               TradingSymbols[i] = target;
               return true;
              }
           }
        }
      return false;
     }

   ArrayResize(TradingSymbols, TradingSymbolsCount + 1);
   TradingSymbols[TradingSymbolsCount] = target;
   TradingSymbolsCount++;
   return true;
  }
  
//+------------------------------------------------------------------+
//| Convert Server Time to NY Time (Robust)                          |
//+------------------------------------------------------------------+
int MBP_NormalizeServerGMTOffset(const int configuredOffset)
  {
   return MathMax(-12, MathMin(14, configuredOffset));
  }

void ConvertToNYTime(datetime server_time, MqlDateTime &ny_time)
  {
// 1. Standard NY Time is UTC - 5
   int target_offset = -5;

// 2. Calculate removing the Server Offset to get to UTC 0
// If Server is UTC+2, we subtract 2 hours to get base UTC.
   int to_utc = -MBP_NormalizeServerGMTOffset(InpServerGMTOffset);

// 3. Combine: (To UTC) + (To NY) + (Manual Adjustments)
   int total_shift_hours = to_utc + target_offset + InpNYManualShift;

// 4. Apply shift in seconds (Hours * 3600)
   datetime ny_calc = server_time + (total_shift_hours * 3600);

// 5. Convert result to struct
   TimeToStruct(ny_calc, ny_time);
  }
  
//+------------------------------------------------------------------+
//| Helper: Normalize Price to Symbol Tick Size                      |
//+------------------------------------------------------------------+
double NormalizePrice(string symbol, double price)
  {
   if(price == 0)
      return 0;
   double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE); // Checks the passed symbol
   if(tickSize == 0)
      return NormalizeDouble(price, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS));

   return NormalizeDouble(MathRound(price / tickSize) * tickSize, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS));
  }
  
//+------------------------------------------------------------------+
//| Check Trading Time Permission (SYNCHRONIZED TO NY TIME)          |
//+------------------------------------------------------------------+
bool IsTradingTime()
  {
   MqlDateTime dt_ny;
   ConvertToNYTime(TimeCurrent(), dt_ny); // Converts Server Time to NY Time Struct

// 1. Day of Week Check
   if(dt_ny.day_of_week == 0 && !TradeSunday)
      return false;
   if(dt_ny.day_of_week == 1 && !TradeMonday)
      return false;
   if(dt_ny.day_of_week == 2 && !TradeTuesday)
      return false;
   if(dt_ny.day_of_week == 3 && !TradeWednesday)
      return false;
   if(dt_ny.day_of_week == 4 && !TradeThursday)
      return false;
   if(dt_ny.day_of_week == 5 && !TradeFriday)
      return false;
   if(dt_ny.day_of_week == 6 && !TradeSaturday)
      return false;

// --- FRIDAY HARD STOP WINDOW CHECK ---
   if(UseFridayHardStop && dt_ny.day_of_week == 5)
     {
      if(IsInsideInterval(FridayStop_StartHour, FridayStop_StartMinute, FridayStop_EndHour, FridayStop_EndMinute, dt_ny))
        {
         return false; // STOP ENTRY
        }
     }

// 2. Hard Close Block Check
   if(UseCloseBlock)
     {
      if(IsInsideInterval(CloseBlock_StartHour, CloseBlock_StartMinute, CloseBlock_EndHour, CloseBlock_EndMinute, dt_ny))
         return false;
     }

// 3. Session Windows Check
   if(UseTimeFilter)
     {
      bool inSession1 = UseSession1 && IsInsideInterval(Session1_StartHour, Session1_StartMinute, Session1_EndHour, Session1_EndMinute, dt_ny);
      bool inSession2 = UseSession2 && IsInsideInterval(Session2_StartHour, Session2_StartMinute, Session2_EndHour, Session2_EndMinute, dt_ny);
      bool inSession3 = UseSession3 && IsInsideInterval(Session3_StartHour, Session3_StartMinute, Session3_EndHour, Session3_EndMinute, dt_ny);

      if(!inSession1 && !inSession2 && !inSession3)
         return false;
     }

   return true;
  }
  
//+------------------------------------------------------------------+
//| Check if we are inside a specific time window                    |
//+------------------------------------------------------------------+
bool IsInsideInterval(int startH, int startM, int endH, int endM, MqlDateTime &dt)
  {
   int currTime = dt.hour * 60 + dt.min;
   int startTime = startH * 60 + startM;
   int endTime = endH * 60 + endM;

   if(startTime < endTime)
      return (currTime >= startTime && currTime < endTime);
   else // Spans midnight (e.g. 22:00 to 02:00)
      return (currTime >= startTime || currTime < endTime);
  }
  
//+------------------------------------------------------------------+
//| Check Economic Calendar for News & Holidays (REAL TIME SYNC)     |
//+------------------------------------------------------------------+
bool IsNewsTime()
  {
   if(!UseNewsFilter) return false;

   // --- CPU FIX START: CACHE RESULTS ---
   static bool _cachedResult = false;
   static ulong _lastCheckTick = 0;
   
   // Only query the database once every 60 seconds (60000 ms)
   if(GetTickCount() - _lastCheckTick < 60000) 
      return _cachedResult;
      
   _lastCheckTick = GetTickCount();
   // --- CPU FIX END ---

   // CRITICAL: Use Server Time (Real World)
   datetime checkTime = TimeTradeServer();

// 1. CHECK ALL-DAY HOLIDAYS
   if(NewsIncludeHolidays)
     {
      // Holidays are defined by the day, so we check the full 24h of 'checkTime'
      MqlDateTime dt;
      TimeToStruct(checkTime, dt);
      dt.hour=0;
      dt.min=0;
      dt.sec=0;
      datetime dayStart = StructToTime(dt);
      datetime dayEnd   = dayStart + 86400;

      MqlCalendarValue values[];
      if(CalendarValueHistory(values, dayStart, dayEnd))
        {
         for(int i=0; i<ArraySize(values); i++)
           {
            MqlCalendarEvent event;
            if(CalendarEventById(values[i].event_id, event))
              {
               if(event.type != CALENDAR_TYPE_HOLIDAY)
                  continue;

               // Currency Filter
               MqlCalendarCountry country;
               if(!CalendarCountryById(event.country_id, country))
                  continue;

               if(NewsFilterSymbolCurrency)
                 {
                  if(StringFind(_Symbol, country.currency) < 0 &&
                     country.currency != "USD" &&
                     country.currency != "EUR")
                     continue;
                 }

               return true; // It is a Holiday today
              }
           }
        }
     }

// 2. CHECK IMPACT NEWS (Time Window)
   if(NewsIncludeHigh || NewsIncludeMedium || NewsIncludeLow)
     {
      datetime timeFrom = checkTime - NewsMinutesAfter * 60;
      datetime timeTo   = checkTime + NewsMinutesBefore * 60;

      MqlCalendarValue values[];
      if(CalendarValueHistory(values, timeFrom, timeTo))
        {
         for(int i=0; i<ArraySize(values); i++)
           {
            MqlCalendarEvent event;
            if(CalendarEventById(values[i].event_id, event))
              {
               if(event.type == CALENDAR_TYPE_HOLIDAY)
                  continue;

               // Filter Importance
               bool impactMatch = false;
               if(event.importance == CALENDAR_IMPORTANCE_HIGH && NewsIncludeHigh)
                  impactMatch = true;
               if(event.importance == CALENDAR_IMPORTANCE_MODERATE && NewsIncludeMedium)
                  impactMatch = true;
               if(event.importance == CALENDAR_IMPORTANCE_LOW && NewsIncludeLow)
                  impactMatch = true;

               if(!impactMatch)
                  continue;

               // Currency Filter
               MqlCalendarCountry country;
               if(!CalendarCountryById(event.country_id, country))
                  continue;

               if(NewsFilterSymbolCurrency)
                 {
                  if(StringFind(_Symbol, country.currency) < 0 &&
                     country.currency != "USD" &&
                     country.currency != "EUR")
                     continue;
                 }

               return true; // We are inside a news window
              }
           }
        }
     }

   return false;
  }
  
//+------------------------------------------------------------------+
//| Helper: Calculate Commission from History Deals (Cached)         |
//+------------------------------------------------------------------+
struct SPositionCommissionCacheItem
{
   ulong  posId;
   double commission;
   ulong  cachedAtMs;
};

static SPositionCommissionCacheItem g_PosCommCache[];

double GetPositionCommission(ulong pos_id)
{
   if(pos_id == 0) return 0.0;
   ulong nowMs = GetTickCount64();
   int cacheSize = ArraySize(g_PosCommCache);
   for(int c = 0; c < cacheSize; c++)
   {
      if(g_PosCommCache[c].posId == pos_id)
      {
         if((nowMs - g_PosCommCache[c].cachedAtMs) < MBP_Speed_CommissionCacheMs())
            return g_PosCommCache[c].commission;
         break;
      }
   }

   double comm = 0.0;
   if(HistorySelectByPosition(pos_id))
   {
      int total = HistoryDealsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket > 0)
         {
            comm += HistoryDealGetDouble(ticket, DEAL_COMMISSION);
         }
      }
   }

   bool updated = false;
   for(int c = 0; c < cacheSize; c++)
   {
      if(g_PosCommCache[c].posId == pos_id)
      {
         g_PosCommCache[c].commission = comm;
         g_PosCommCache[c].cachedAtMs = nowMs;
         updated = true;
         break;
      }
   }
   if(!updated)
   {
      if(cacheSize >= 256)
      {
         for(int c = 0; c < 128; c++)
            g_PosCommCache[c] = g_PosCommCache[c + 128];
         ArrayResize(g_PosCommCache, 128, 64);
         cacheSize = 128;
      }
      int next = cacheSize;
      ArrayResize(g_PosCommCache, next + 1, 64);
      g_PosCommCache[next].posId = pos_id;
      g_PosCommCache[next].commission = comm;
      g_PosCommCache[next].cachedAtMs = nowMs;
   }

   return comm;
}
  
//+------------------------------------------------------------------+
//| Helper: Force Chart Appearance (Direct Property Set)             |
//+------------------------------------------------------------------+
void ApplyChartStyles(long chartID)
  {
// 1. Basic Settings
   // Preserve the display mode selected by an external custom-symbol engine.
   string styleSymbol = ChartSymbol(chartID);
   bool isCustomSymbol = (styleSymbol != "" && (bool)SymbolInfoInteger(styleSymbol, SYMBOL_CUSTOM));
   if(!isCustomSymbol)
      ChartSetInteger(chartID, CHART_MODE, CHART_CANDLES);
   ChartSetInteger(chartID, CHART_SHOW_GRID, false);               // No Grid
   ChartSetInteger(chartID, CHART_SHOW_PERIOD_SEP, false);          // Show Period Separators
   ChartSetInteger(chartID, CHART_SHOW_ASK_LINE, true);            // Show Ask
   ChartSetInteger(chartID, CHART_SHOW_BID_LINE, true);            // Show Bid
   ChartSetInteger(chartID, CHART_SHOW_OHLC, true);                // Show OHLC in corner
   ChartSetInteger(chartID, CHART_SHOW_ONE_CLICK, false);          // Hide One-Click trading (clutter)

// 2. Color Scheme (Standard Dark Mode / Tester Look)
   ChartSetInteger(chartID, CHART_COLOR_BACKGROUND, clrBlack);     // Background
   ChartSetInteger(chartID, CHART_COLOR_FOREGROUND, clrWhite);     // Text/Axes
   ChartSetInteger(chartID, CHART_COLOR_GRID, clrDimGray);         // Grid (if enabled)
   ChartSetInteger(chartID, CHART_COLOR_VOLUME, clrLimeGreen);     // Volume bars

// Candle Colors
   ChartSetInteger(chartID, CHART_COLOR_CHART_UP, clrLime);        // Bull Candle Outline
   ChartSetInteger(chartID, CHART_COLOR_CHART_DOWN, clrTomato);       // Bear Candle Outline
   ChartSetInteger(chartID, CHART_COLOR_CHART_LINE, clrLime);      // Line Chart Color

   ChartSetInteger(chartID, CHART_COLOR_CANDLE_BEAR, clrTomato);      // Bear Body (Solid Red)
   ChartSetInteger(chartID, CHART_COLOR_CANDLE_BULL, clrLime);    // Bull Body (Hollow/Black)
// NOTE: If you want solid Green candles, change clrBlack to clrLime above.

// Price Line Colors
   ChartSetInteger(chartID, CHART_COLOR_BID, clrGray);             // Bid Line
   ChartSetInteger(chartID, CHART_COLOR_ASK, clrRed);              // Ask Line
   ChartSetInteger(chartID, CHART_COLOR_LAST, clrOrange);          // Last Price
   ChartSetInteger(chartID, CHART_COLOR_STOP_LEVEL, clrRed);       // SL/TP Levels

// 3. Force Update
   ChartRedraw(chartID);
  }

//+------------------------------------------------------------------+
//| Helper: Switch Chart Colors (News vs Normal)                     |
//+------------------------------------------------------------------+
void UpdateChartNewsColor(long chartID, bool isNewsActive)
  {
   if(isNewsActive)
     {
      // Set to News Color (Alert Mode)
      ChartSetInteger(chartID, CHART_COLOR_CHART_UP, NewsWindowColor);
      ChartSetInteger(chartID, CHART_COLOR_CHART_DOWN, NewsWindowColor);
      ChartSetInteger(chartID, CHART_COLOR_CANDLE_BEAR, NewsWindowColor);
      ChartSetInteger(chartID, CHART_COLOR_CANDLE_BULL, NewsWindowColor);
      ChartSetInteger(chartID, CHART_COLOR_CHART_LINE, NewsWindowColor);
     }
   else
     {
      // Revert to Standard Colors (Calls your existing style function)
      ApplyChartStyles(chartID);
     }
   ChartRedraw(chartID);
  }

//+------------------------------------------------------------------+
//| Helper: Paint the Current Bar (Overlay)                          |
//+------------------------------------------------------------------+
void HighlightActiveNewsBar()
  {
   if(!NewsWindowColorEnable)
      return;

// 1. Check if we are inside a News Window (Real Time Check)
   if(!IsNewsTime())
      return;

// 2. Get current bar data from the active chart series
   datetime time = iTime(_Symbol, PERIOD_CURRENT, 0);
   double high   = iHigh(_Symbol, PERIOD_CURRENT, 0);
   double low    = iLow(_Symbol, PERIOD_CURRENT, 0);

// 3. Create Unique Name for THIS specific bar
   string objName = "NewsPaint_" + IntegerToString(time);

// 4. Draw/Update Overlay
   if(ObjectFind(0, objName) < 0)
     {
      // USE RECTANGLE instead of Trendline for better visibility
      // Draw the marker across one chart period.
      if(ObjectCreate(0, objName, OBJ_RECTANGLE, 0, time, high, time + PeriodSeconds(), low))
        {
         ObjectSetInteger(0, objName, OBJPROP_COLOR, NewsWindowColor);
         ObjectSetInteger(0, objName, OBJPROP_FILL, true);   // Make it a solid block
         ObjectSetInteger(0, objName, OBJPROP_BACK, false);  // Draw ON TOP of the candle
         ObjectSetString(0, objName, OBJPROP_TOOLTIP, "News Window Bar");
         ObjectSetInteger(0, objName, OBJPROP_SELECTABLE, false);

         // Debug print to confirm it triggered
         //Print(">>> NEWS ACTIVE: Painting Bar at ChartTime: ", TimeToString(time));
        }
     }
   else
     {
      // If the bar is still forming (growing), update the rectangle height
      // Point 1: Top-Left
      ObjectMove(0, objName, 0, time, high);
      // Point 2: Bottom-Right
      ObjectMove(0, objName, 1, time + PeriodSeconds(), low);
     }

// 5. FORCE UPDATE
   ChartRedraw(0);
  }
  
//+------------------------------------------------------------------+
//| Send alert                                                       |
//+------------------------------------------------------------------+
void SendAlert(string subject, string message)
  {
   if(EnableAlerts)
      Alert(subject + ": " + message);

   if(EnableEmailAlerts)
      SendMail(subject, message);

   if(EnablePushAlerts)
      SendNotification(subject + ": " + message);
  }
  
//+------------------------------------------------------------------+
//| Helper: Draw trade signal marker                                 |
//+------------------------------------------------------------------+
void SendBridgeSignal(bool isBuy, double volume)
  {
// 1. Generate Unique Name
   string dir    = isBuy ? "Buy" : "Sell";
// Use microsecond precision to prevent name collisions during split trades
   string name   = InpSignalPrefix + "_" + dir + "_" + TimeToString(TimeCurrent(), TIME_SECONDS) + "_" + IntegerToString(GetTickCount());

// 2. Determine Price for Visual Placement
   double price = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);

// 3. Create Arrow
   ENUM_OBJECT type = isBuy ? OBJ_ARROW_UP : OBJ_ARROW_DOWN;

   if(ObjectCreate(0, name, type, 0, TimeCurrent(), price))
     {
      // 4. EMBED LOT SIZE
      ObjectSetString(0, name, OBJPROP_TEXT, DoubleToString(volume, 2));
      ObjectSetInteger(0, name, OBJPROP_COLOR, isBuy ? clrGreen : clrRed);

      //Print("Bridge Signal Sent: ", name, " | Lot: ", volume);
     }
  }
  
//+------------------------------------------------------------------+
//| Helper: Send CLOSE Signal                                        |
//+------------------------------------------------------------------+
void SendBridgeClose(bool isBuy)
  {
// Name format: "Signal_Close_Buy_Time_Tick"
   string dir    = isBuy ? "Buy" : "Sell";
   string name   = InpSignalPrefix + "_Close_" + dir + "_" + TimeToString(TimeCurrent(), TIME_SECONDS) + "_" + IntegerToString(GetTickCount());

// Create Arrow (using different color for visual clarity, e.g., Gray)
   if(ObjectCreate(0, name, isBuy ? OBJ_ARROW_DOWN : OBJ_ARROW_UP, 0, TimeCurrent(), 0)) // Price 0 is fine, it just needs to exist
     {
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrGray);
      //Print("Bridge Exit Signal Sent: ", name);
     }
  }

//+------------------------------------------------------------------+
//| Helper: Send SL UPDATE Signal                                    |
//+------------------------------------------------------------------+
void SendBridgeSL(bool isBuy, double newSL)
  {
// Name format: "Signal_SL_Buy_Time_Tick"
   string dir    = isBuy ? "Buy" : "Sell";
   string name   = InpSignalPrefix + "_SL_" + dir + "_" + TimeToString(TimeCurrent(), TIME_SECONDS) + "_" + IntegerToString(GetTickCount());

   double price = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   if(ObjectCreate(0, name, OBJ_ARROW_RIGHT_PRICE, 0, TimeCurrent(), price))
     {
      // WRITE THE NEW SL PRICE INTO DESCRIPTION
      ObjectSetString(0, name, OBJPROP_TEXT, DoubleToString(newSL, _Digits));
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrBlue); // Blue for modification
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Bridge SL Update Sent: ", newSL);
     }
  }
  

//+------------------------------------------------------------------+
//| VISUAL HELPER: Draw Stepline Box                                 |
//+------------------------------------------------------------------+
string GetBoxObjectTooltip(const string name)
  {
   if(StringFind(name, "BoxSeg_H_") >= 0 || StringFind(name, "BoxVert_H_") >= 0 || StringFind(name, "BoxLine_H_") >= 0)
      return "Rolling Resistance";
   if(StringFind(name, "BoxSeg_L_") >= 0 || StringFind(name, "BoxVert_L_") >= 0 || StringFind(name, "BoxLine_L_") >= 0)
      return "Rolling Support";
   if(StringFind(name, "OR_High_") >= 0)
      return "Opening Range High";
   if(StringFind(name, "OR_Low_") >= 0)
      return "Opening Range Low";
   return "Box Level";
  }

void DrawBoxLine(string name, double price, color clr, string tooltipText = "")
  {
   DrawBoxLineOnChart(0, name, price, clr, tooltipText);
  }

void DrawBoxLineOnChart(long chartID, string name, double price, color clr, string tooltipText = "")
  {
   string tooltip = (tooltipText == "") ? GetBoxObjectTooltip(name) : tooltipText;

   if(ObjectFind(chartID, name) < 0)
     {
      ObjectCreate(chartID, name, OBJ_HLINE, 0, 0, price);
      ObjectSetInteger(chartID, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(chartID, name, OBJPROP_WIDTH, 2);
      ObjectSetInteger(chartID, name, OBJPROP_STYLE, STYLE_SOLID);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTED, false);
      ObjectSetInteger(chartID, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(chartID, name, OBJPROP_BACK, false);
      ObjectSetInteger(chartID, name, OBJPROP_ZORDER, 12);
      ObjectSetString(chartID, name, OBJPROP_TOOLTIP, tooltip);
     }
   else
     {
      ObjectMove(chartID, name, 0, 0, price);
      ObjectSetInteger(chartID, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(chartID, name, OBJPROP_WIDTH, 2);
      ObjectSetInteger(chartID, name, OBJPROP_STYLE, STYLE_SOLID);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTED, false);
      ObjectSetInteger(chartID, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(chartID, name, OBJPROP_BACK, false);
      ObjectSetInteger(chartID, name, OBJPROP_ZORDER, 12);
      ObjectSetString(chartID, name, OBJPROP_TOOLTIP, tooltip);
     }
  }
  
//+------------------------------------------------------------------+
//| VISUAL HELPER: Draw Next Grid Level Line                         |
//+------------------------------------------------------------------+
void DrawGridLine(string name, double price, color clr)
  {
// Check if object exists
   if(ObjectFind(0, name) < 0)
     {
      // Create the line
      ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_DOT); // Dashed/Dot line
      ObjectSetString(0, name, OBJPROP_TOOLTIP, "Next Grid Entry");
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_BACK, true); // Draw behind candles
     }
   else
     {
      // Update price only if changed to avoid unnecessary repaint flicker
      double curPrice = ObjectGetDouble(0, name, OBJPROP_PRICE);
      if(MathAbs(curPrice - price) < _Point * 0.5)
         return;
      ObjectMove(0, name, 0, 0, price);
     }
  }
  
//+------------------------------------------------------------------+
//| Helper: Draw Horizontal Stepline Segment (Long Segment)          |
//+------------------------------------------------------------------+
void DrawSteplineSegment(string name, datetime time1, datetime time2, double price, color clr)
  {
   DrawSteplineSegmentOnChart(0, name, time1, time2, price, clr);
  }

void DrawSteplineSegmentOnChart(long chartID, string name, datetime time1, datetime time2, double price, color clr)
  {
   int finalWidth = (BoxLines_Style == STYLE_SOLID) ? BoxLines_Width : 1;
   string tooltip = GetBoxObjectTooltip(name);

   if(ObjectFind(chartID, name) < 0)
     {
      ObjectCreate(chartID, name, OBJ_TREND, 0, time1, price, time2, price);
      ObjectSetInteger(chartID, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(chartID, name, OBJPROP_WIDTH, finalWidth);
      ObjectSetInteger(chartID, name, OBJPROP_STYLE, BoxLines_Style);
      ObjectSetInteger(chartID, name, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTED, false);
      ObjectSetInteger(chartID, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(chartID, name, OBJPROP_BACK, false);
      ObjectSetInteger(chartID, name, OBJPROP_ZORDER, 12);
      ObjectSetString(chartID, name, OBJPROP_TOOLTIP, tooltip);
     }
   else
     {
      datetime curT1 = (datetime)ObjectGetInteger(chartID, name, OBJPROP_TIME, 0);
      datetime curT2 = (datetime)ObjectGetInteger(chartID, name, OBJPROP_TIME, 1);
      double   curP1 = ObjectGetDouble(chartID, name, OBJPROP_PRICE, 0);
      if(curT1 == time1 && curT2 == time2 && MathAbs(curP1 - price) < _Point * 0.001)
         return;

      ObjectMove(chartID, name, 0, time1, price);
      ObjectMove(chartID, name, 1, time2, price);
      ObjectSetInteger(chartID, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(chartID, name, OBJPROP_WIDTH, finalWidth);
      ObjectSetInteger(chartID, name, OBJPROP_STYLE, BoxLines_Style);
      ObjectSetString(chartID, name, OBJPROP_TOOLTIP, tooltip);
     }
  }

//+------------------------------------------------------------------+
//| Helper: Draw Vertical Connector (Ladder Step)                    |
//+------------------------------------------------------------------+
void DrawVerticalSegment(string name, int barIndex, double price1, double price2, color clr)
  {
   datetime time = iTime(_Symbol, PERIOD_CURRENT, barIndex);
   DrawVerticalSegmentOnChart(0, name, time, price1, price2, clr);
  }

void DrawVerticalSegmentOnChart(long chartID, string name, datetime time, double price1, double price2, color clr)
  {
   int finalWidth = (BoxLines_Style == STYLE_SOLID) ? BoxLines_Width : 1;
   string tooltip = GetBoxObjectTooltip(name);

   if(ObjectFind(chartID, name) < 0)
     {
      ObjectCreate(chartID, name, OBJ_TREND, 0, time, price1, time, price2);
      ObjectSetInteger(chartID, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(chartID, name, OBJPROP_WIDTH, finalWidth);
      ObjectSetInteger(chartID, name, OBJPROP_STYLE, BoxLines_Style);
      ObjectSetInteger(chartID, name, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(chartID, name, OBJPROP_SELECTED, false);
      ObjectSetInteger(chartID, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(chartID, name, OBJPROP_BACK, false);
      ObjectSetInteger(chartID, name, OBJPROP_ZORDER, 12);
      ObjectSetString(chartID, name, OBJPROP_TOOLTIP, tooltip);
     }
   else
     {
      datetime curT1 = (datetime)ObjectGetInteger(chartID, name, OBJPROP_TIME, 0);
      datetime curT2 = (datetime)ObjectGetInteger(chartID, name, OBJPROP_TIME, 1);
      double   curP1 = ObjectGetDouble(chartID, name, OBJPROP_PRICE, 0);
      double   curP2 = ObjectGetDouble(chartID, name, OBJPROP_PRICE, 1);
      if(curT1 == time && curT2 == time && MathAbs(curP1 - price1) < _Point * 0.001 && MathAbs(curP2 - price2) < _Point * 0.001)
         return;

      ObjectMove(chartID, name, 0, time, price1);
      ObjectMove(chartID, name, 1, time, price2);
      ObjectSetInteger(chartID, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(chartID, name, OBJPROP_WIDTH, finalWidth);
      ObjectSetInteger(chartID, name, OBJPROP_STYLE, BoxLines_Style);
      ObjectSetString(chartID, name, OBJPROP_TOOLTIP, tooltip);
     }
  }

//+------------------------------------------------------------------+
//| Draw News Events (Real-Time Stamper)                             |
//+------------------------------------------------------------------+
void DrawNewsLines()
  {
   if(!UseNewsFilter || !ShowNewsLines)
      return;

// 1. TIMING CONTROL
// We only check for news once per minute to save resources
   static datetime lastCheckTime = 0;
   datetime realTimeNow = TimeTradeServer(); // Get REAL WORLD time (e.g., 2025), not Chart time

   if(realTimeNow - lastCheckTime < 60)
      return;
   lastCheckTime = realTimeNow;

// 2. DEFINE SEARCH WINDOW (Look at the last minute of Real Time)
// We look for events that happened since our last check
   datetime start = realTimeNow - 60;
   datetime end   = realTimeNow;

   MqlCalendarValue values[];

// 3. FETCH REAL NEWS
   if(CalendarValueHistory(values, start, end))
     {
      for(int i=0; i<ArraySize(values); i++)
        {
         MqlCalendarEvent event;
         if(CalendarEventById(values[i].event_id, event))
           {
            // --- FILTERING ---
            bool isRelevant = false;
            if(event.importance == CALENDAR_IMPORTANCE_HIGH && NewsIncludeHigh)
               isRelevant = true;
            if(event.importance == CALENDAR_IMPORTANCE_MODERATE && NewsIncludeMedium)
               isRelevant = true;
            if(event.importance == CALENDAR_IMPORTANCE_LOW && NewsIncludeLow)
               isRelevant = true;
            if(event.type == CALENDAR_TYPE_HOLIDAY && NewsIncludeHolidays)
               isRelevant = true;

            if(!isRelevant)
               continue;

            // Currency Filter
            MqlCalendarCountry country;
            if(CalendarCountryById(event.country_id, country))
              {
               if(NewsFilterSymbolCurrency)
                 {
                  if(StringFind(_Symbol, country.currency) < 0 &&
                     country.currency != "USD" &&
                     country.currency != "EUR")
                     continue;
                 }
              }

            // --- COLOR SELECTION ---
            color finalColor = clrGray;
            if(event.type == CALENDAR_TYPE_HOLIDAY)
               finalColor = NewsColorHoliday;
            else
              {
               switch(event.importance)
                 {
                  case CALENDAR_IMPORTANCE_HIGH:
                     finalColor = NewsColorHigh;
                     break;
                  case CALENDAR_IMPORTANCE_MODERATE:
                     finalColor = NewsColorMed;
                     break;
                  case CALENDAR_IMPORTANCE_LOW:
                     finalColor = NewsColorLow;
                     break;
                 }
              }

            // --- DRAWING LOGIC (THE FIX) ---
            // We cannot use 'values[i].time' (2025) because the chart is in 2020.
            // Mark the current chart bar as the spot where news was detected.
            datetime chartTime = TimeCurrent();

            // Unique Name: "NewsLine_" + RealID
            string lineName = "NewsLine_" + IntegerToString(values[i].id);

            if(ObjectFind(0, lineName) < 0)
              {
               ObjectCreate(0, lineName, OBJ_VLINE, 0, chartTime, 0);
               ObjectSetInteger(0, lineName, OBJPROP_COLOR, finalColor);
               ObjectSetInteger(0, lineName, OBJPROP_STYLE, NewsLineStyle);
               ObjectSetInteger(0, lineName, OBJPROP_WIDTH, 1); // Keep it thin
               ObjectSetInteger(0, lineName, OBJPROP_BACK, true);

               // Store Metadata for the Click Popup
               ObjectSetString(0, lineName, OBJPROP_TOOLTIP, event.name);
               ObjectSetInteger(0, lineName, OBJPROP_SELECTABLE, true);

               // OPTIONAL: Store the REAL time in the object so popup shows 2025, not 2020
               // (OBJPROP_CREATETIME is read-only, but we can rely on the ID lookup in ShowNewsDetails)

               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("News Event Stamped: ", event.name, " @ chart time ", chartTime);
              }
           }
        }
      ChartRedraw();
     }
  }


//+------------------------------------------------------------------+
//| Helper: Check if trade belongs to Bot or User (based on Mode)    |
//+------------------------------------------------------------------+
bool IsAppTrade(long tradeMagic)
  {
// 0. Never touch or manage trades owned by the standalone Position Tool.
   if(tradeMagic == MBP_GetPositionToolMagic())
      return false;

// 1. Manual trades pass through in semi-auto/mixed regardless of role
   if(OperationMode != MODE_AUTO && tradeMagic == 0)
      return true;

// 2. Always accept the bot's base magic (back-compat for trades opened before
//    per-worker isolation was introduced, and the natural match for legacy mode).
   if(tradeMagic == (long)MagicNumber)
      return true;

// 3. Coordinator owns ALL its workers' offsets so emergency-close routines
//    (daily limit, equity stop, etc.) reach every worker's positions.
   if(IsParallelCoordinatorMode())
   {
      long offset = tradeMagic - (long)MagicNumber;
      if(offset > 0 && offset < (long)MBP_WORKER_MAGIC_MAX_OFFSETS * MBP_WORKER_MAGIC_STRIDE &&
         (offset % MBP_WORKER_MAGIC_STRIDE) == 0)
         return true;
   }

// 4. Workers only own their own offset slot.
   if(IsParallelWorkerMode() && G_EffectiveMagicNumber > 0 &&
      tradeMagic == (long)G_EffectiveMagicNumber)
      return true;

   return false;
  }

// Check if trade belongs to this bot family regardless of current worker role
bool IsAnyBotTrade(long tradeMagic)
{
   if(tradeMagic == MBP_GetPositionToolMagic())
      return false;

   if(tradeMagic == (long)MagicNumber)
      return true;

   long offset = tradeMagic - (long)MagicNumber;
   if(offset >= 0 && offset < (long)MBP_WORKER_MAGIC_MAX_OFFSETS * MBP_WORKER_MAGIC_STRIDE &&
      (offset % MBP_WORKER_MAGIC_STRIDE) == 0)
      return true;

   return false;
}

//+------------------------------------------------------------------+
//| Helper: Parse Real Symbol from Analysis Symbol (Dynamic)         |
//+------------------------------------------------------------------+
// (GetBaseSymbol moved to MultiBotPro_SymbolContext.mqh)
//+------------------------------------------------------------------+
//| Basket helpers (multi-basket mode)                              |
//+------------------------------------------------------------------+
int ExtractBasketId(string comment)
  {
   int pos = StringFind(comment, "B#");
   if(pos < 0) return -1;
   pos += 2;
   string num = "";
   int len = StringLen(comment);
   while(pos < len)
     {
      int ch = StringGetCharacter(comment, pos);
      if(ch < 48 || ch > 57) break;
      num += StringSubstr(comment, pos, 1);
      pos++;
     }
   if(num == "") return -1;
   return (int)StringToInteger(num);
  }

bool IsPositionInBasket(int symbolIndex, string comment)
  {
   if(!InpEnableMultiBaskets) return true;
   int bid = ExtractBasketId(comment);
   if(bid < 0) return SymbolData[symbolIndex].IsPrimaryBasket;
   return (bid == SymbolData[symbolIndex].BasketId);
  }

/// Convenience overload: GetOrCreateBasketState by symbol index + basketId.
/// This is the primary call form used by GridZone/TradeEntry functions.
/// Defined here (after SymbolData[] global is declared in Globals.mqh).
SBasketState* GetOrCreateBasketState(int symbolIndex, int basketId)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return NULL;
   return GetOrCreateBasketState(SymbolData[symbolIndex], basketId);
  }

string BasketScopedObjectName(int symbolIndex, string prefix, string symbol)
  {
   if(!InpEnableMultiBaskets) return prefix + symbol;
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData)) return prefix + symbol;
   return prefix + symbol + StringFormat("_B%d", SymbolData[symbolIndex].BasketId);
  }

bool HasActiveGridBasketState(int idx)
  {
   if(idx < 0 || idx >= ArraySize(SymbolData)) return false;
   return (SymbolData[idx].PositionCount > 0 ||
           SymbolData[idx].BasketActive ||
           SymbolData[idx].GridLevels > 0 ||
           SymbolData[idx].GridPhase1Active ||
           SymbolData[idx].GridPhase2Active ||
           SymbolData[idx].GridBasketVolume > 0.0 ||
           SymbolData[idx].GridBasketEntry > 0.0 ||
           SymbolData[idx].GridTargetReached);
  }

bool HasActiveZoneBasketState(int idx)
  {
   if(idx < 0 || idx >= ArraySize(SymbolData)) return false;
   return (SymbolData[idx].PositionCount > 0 ||
           SymbolData[idx].BasketActive ||
           SymbolData[idx].ZoneActive ||
           SymbolData[idx].ZoneSeqCount > 0 ||
           SymbolData[idx].ZoneTopPrice != 0.0 ||
           SymbolData[idx].ZoneBottomPrice != 0.0 ||
           SymbolData[idx].ZoneResolved);
  }

bool HasActiveNormalBasketState(int idx)
  {
   if(idx < 0 || idx >= ArraySize(SymbolData)) return false;
   return (SymbolData[idx].PositionCount > 0 ||
           SymbolData[idx].BasketActive ||
           SymbolData[idx].MasterTicket > 0 ||
           SymbolData[idx].MasterEntry > 0.0 ||
           SymbolData[idx].InitialTP > 0.0 ||
           SymbolData[idx].MasterHasValidSL ||
           SymbolData[idx].NonGridStack.Counter > 0 ||
           SymbolData[idx].StackLastOpenedCounter > 0);
  }

bool IsBasketActiveIndex(int idx)
  {
   if(idx < 0 || idx >= ArraySize(SymbolData)) return false;
   if(RiskMode == RISK_MODE_GRID)
      return HasActiveGridBasketState(idx);
   if(RiskMode == RISK_MODE_ZONE_RECOVERY)
      return HasActiveZoneBasketState(idx);
   return HasActiveNormalBasketState(idx);
  }

bool BasketSymbolMatchesIndex(int idx, string symbol)
  {
   if(idx < 0 || idx >= ArraySize(SymbolData))
      return false;

   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "")
      targetBase = symbol;

   string indexSymbol = SymbolData[idx].symbol;
   string indexAnalysis = GetManagedAnalysisSymbol(idx);
   string indexBase = GetManagedExecutionSymbol(idx);
   if(indexBase == "")
      indexBase = GetBaseSymbol(indexAnalysis);

   return (indexSymbol == symbol ||
           indexAnalysis == symbol ||
           indexBase == symbol ||
           indexBase == targetBase ||
           GetBaseSymbol(indexSymbol) == targetBase ||
           GetBaseSymbol(indexAnalysis) == targetBase);
  }

bool BasketIdAlreadyCounted(const int &basketIds[], const int basketId)
  {
   for(int i = 0; i < ArraySize(basketIds); i++)
     {
      if(basketIds[i] == basketId)
         return true;
     }
   return false;
  }

void AddCountedBasketId(int &basketIds[], int basketId)
  {
   if(basketId < 1)
      basketId = 1;
   if(BasketIdAlreadyCounted(basketIds, basketId))
      return;

   int size = ArraySize(basketIds);
   ArrayResize(basketIds, size + 1, 16);
   basketIds[size] = basketId;
  }

int CountActiveBasketsForSymbol(string symbol)
  {
   int countedBasketIds[];
   ArrayResize(countedBasketIds, 0);

   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(!BasketSymbolMatchesIndex(i, symbol)) continue;
      if(IsBasketActiveIndex(i))
         AddCountedBasketId(countedBasketIds, MathMax(1, SymbolData[i].BasketId));
     }

   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "")
      targetBase = symbol;

   for(int p = PositionsTotal() - 1; p >= 0; p--)
     {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      long tradeMagic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsAnyBotTrade(tradeMagic))
         continue;

      string posSymbol = PositionGetString(POSITION_SYMBOL);
      string posBase = GetBaseSymbol(posSymbol);
      if(posBase == "")
         posBase = posSymbol;
      if(posSymbol != symbol && posBase != targetBase)
         continue;

      int positionBasketId = ExtractBasketId(PositionGetString(POSITION_COMMENT));
      if(positionBasketId < 1)
         positionBasketId = 1;

      AddCountedBasketId(countedBasketIds, positionBasketId);
     }

   return ArraySize(countedBasketIds);
  }

bool HasAnyActiveBasketForSymbol(string symbol)
  {
   return (CountActiveBasketsForSymbol(symbol) > 0);
  }

int GetNextBasketIdForSymbol(string symbol)
  {
   int nextId = 1;
   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "")
      targetBase = symbol;

   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(!BasketSymbolMatchesIndex(i, symbol)) continue;
      if(!IsBasketActiveIndex(i))
         continue;

      int currentId = SymbolData[i].BasketId;
      if(currentId < 1)
         currentId = 1;

      if(currentId >= nextId)
         nextId = currentId + 1;
     }

   for(int p = PositionsTotal() - 1; p >= 0; p--)
     {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;

      long tradeMagic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsAnyBotTrade(tradeMagic))
         continue;

      string posSymbol = PositionGetString(POSITION_SYMBOL);
      string posBase = GetBaseSymbol(posSymbol);
      if(posBase == "")
         posBase = posSymbol;
      if(posSymbol != symbol && posBase != targetBase)
         continue;

      int positionBasketId = ExtractBasketId(PositionGetString(POSITION_COMMENT));
      if(positionBasketId < 1)
         positionBasketId = 1;

      if(positionBasketId >= nextId)
         nextId = positionBasketId + 1;
     }

   return nextId;
  }

bool BasketDirectionAllowed(string symbol, ENUM_ORDER_TYPE orderType)
  {
   if(!InpEnableMultiBaskets) return true;
   ENUM_POSITION_TYPE dir = (orderType == ORDER_TYPE_BUY) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;

   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(!BasketSymbolMatchesIndex(i, symbol)) continue;
      if(!IsBasketActiveIndex(i)) continue;

      ENUM_POSITION_TYPE existing = SymbolData[i].BasketDirection;
      if(!InpAllowOppositeDirectionBaskets && existing != dir)
         return false;
     }

   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "") targetBase = symbol;
   for(int p = PositionsTotal() - 1; p >= 0; p--)
     {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket) ||
         !IsAnyBotTrade((long)PositionGetInteger(POSITION_MAGIC)))
         continue;
      string positionSymbol = PositionGetString(POSITION_SYMBOL);
      string positionBase = GetBaseSymbol(positionSymbol);
      if(positionBase == "") positionBase = positionSymbol;
      if(positionBase != targetBase) continue;
      ENUM_POSITION_TYPE existing = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      if(!InpAllowOppositeDirectionBaskets && existing != dir)
         return false;
     }
   return true;
  }

bool BasketDistanceOk(int symbolIndex, double entryPrice)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData)) return false;
   if(InpMinBasketDistanceATR <= 0.0) return true;
   string symbol = SymbolData[symbolIndex].symbol;
   string targetBase = GetBaseSymbol(symbol);
   if(targetBase == "") targetBase = symbol;

   double priorEntries[];
   int priorBasketIds[];
   long priorMagics[];
   ArrayResize(priorEntries, 0);
   ArrayResize(priorBasketIds, 0);
   ArrayResize(priorMagics, 0);

   double atrVal = 0.0;
   // Keep in-memory state as a guard for a just-opened/partially reconciled
   // basket, but do not depend on it: that state is local to one chart/timeframe.
   for(int i = 0; i < ArraySize(SymbolData); i++)
     {
      if(!BasketSymbolMatchesIndex(i, symbol)) continue;
      // A basket may be managed under a different risk mode than the current
      // signal path. Include all live basket state, not only the active mode.
      bool hasBasketState = HasActiveNormalBasketState(i) ||
                            HasActiveGridBasketState(i) ||
                            HasActiveZoneBasketState(i);
      if(!hasBasketState) continue;

      double otherEntry = SymbolData[i].BasketInitialEntry;
      if(otherEntry <= 0.0)
        {
         datetime oldestTime = 0;
         for(int p = 0; p < SymbolData[i].PositionCount; p++)
           {
            datetime opened = SymbolData[i].OpenPositions[p].open_time;
            if(SymbolData[i].OpenPositions[p].entry_price > 0.0 &&
               (oldestTime == 0 || opened < oldestTime))
              {
               oldestTime = opened;
               otherEntry = SymbolData[i].OpenPositions[p].entry_price;
              }
           }
        }
      if(otherEntry <= 0.0)
         continue;
      int at = ArraySize(priorEntries);
      ArrayResize(priorEntries, at + 1, 8);
      ArrayResize(priorBasketIds, at + 1, 8);
      ArrayResize(priorMagics, at + 1, 8);
      priorEntries[at] = otherEntry;
      priorBasketIds[at] = MathMax(1, SymbolData[i].BasketId);
      priorMagics[at] = 0;
     }

   // Each chart/timeframe has its own SymbolData and worker magic. Scan the
   // account's live bot positions by execution symbol so a timeframe switch
   // cannot hide a basket from the spacing gate.
   long groupMagics[];
   int groupBasketIds[];
   datetime groupOldestTimes[];
   double groupOldestEntries[];
   bool groupHasPrimary[];
   ArrayResize(groupMagics, 0);
   ArrayResize(groupBasketIds, 0);
   ArrayResize(groupOldestTimes, 0);
   ArrayResize(groupOldestEntries, 0);
   ArrayResize(groupHasPrimary, 0);

   for(int p = PositionsTotal() - 1; p >= 0; p--)
     {
      ulong ticket = PositionGetTicket(p);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      long magic = (long)PositionGetInteger(POSITION_MAGIC);
      if(!IsAnyBotTrade(magic)) continue;
      string positionSymbol = PositionGetString(POSITION_SYMBOL);
      string positionBase = GetBaseSymbol(positionSymbol);
      if(positionBase == "") positionBase = positionSymbol;
      if(positionBase != targetBase) continue;

      string comment = PositionGetString(POSITION_COMMENT);
      int basketId = ExtractBasketId(comment);
      if(basketId < 1) basketId = 1;
      bool primaryEntry = (StringFind(comment, "Grid0") >= 0 ||
                           StringFind(comment, "Zone0") >= 0 ||
                           (StringFind(comment, "Grid") < 0 &&
                            StringFind(comment, "Zone") < 0 &&
                            StringFind(comment, "Stack") < 0));
      int group = -1;
      for(int g = 0; g < ArraySize(groupMagics); g++)
         if(groupMagics[g] == magic && groupBasketIds[g] == basketId)
           { group = g; break; }
      if(group < 0)
        {
         group = ArraySize(groupMagics);
         ArrayResize(groupMagics, group + 1, 8);
         ArrayResize(groupBasketIds, group + 1, 8);
         ArrayResize(groupOldestTimes, group + 1, 8);
         ArrayResize(groupOldestEntries, group + 1, 8);
         ArrayResize(groupHasPrimary, group + 1, 8);
         groupMagics[group] = magic;
         groupBasketIds[group] = basketId;
         groupOldestTimes[group] = 0;
         groupOldestEntries[group] = 0.0;
         groupHasPrimary[group] = false;
        }

      datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
      double positionEntry = PositionGetDouble(POSITION_PRICE_OPEN);
      if(positionEntry <= 0.0) continue;
      if(groupOldestTimes[group] == 0 || opened < groupOldestTimes[group])
        {
         groupOldestTimes[group] = opened;
         groupOldestEntries[group] = positionEntry;
        }
      if(primaryEntry)
        {
         groupHasPrimary[group] = true;
         int at = ArraySize(priorEntries);
         ArrayResize(priorEntries, at + 1, 8);
         ArrayResize(priorBasketIds, at + 1, 8);
         ArrayResize(priorMagics, at + 1, 8);
         priorEntries[at] = positionEntry;
         priorBasketIds[at] = basketId;
         priorMagics[at] = magic;
        }
     }

   // Legacy comments may lack Grid0/Zone0 tags; use the oldest surviving
   // position in that worker's basket as the recovered initial entry.
   for(int g = 0; g < ArraySize(groupMagics); g++)
      if(!groupHasPrimary[g] && groupOldestEntries[g] > 0.0)
        {
         int at = ArraySize(priorEntries);
         ArrayResize(priorEntries, at + 1, 8);
         ArrayResize(priorBasketIds, at + 1, 8);
         ArrayResize(priorMagics, at + 1, 8);
         priorEntries[at] = groupOldestEntries[g];
         priorBasketIds[at] = groupBasketIds[g];
         priorMagics[at] = groupMagics[g];
        }

   if(ArraySize(priorEntries) == 0)
      return true;
   if(!GetStableATR(symbolIndex, atrVal) || atrVal <= 0.0)
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL))
         PrintFormat("[Basket] %s entry held: cannot check configured %.2f ATR spacing because stable ATR is unavailable.",
                     symbol, InpMinBasketDistanceATR);
      return false;
     }
   double minDist = atrVal * InpMinBasketDistanceATR;
   for(int i = 0; i < ArraySize(priorEntries); i++)
      if(MathAbs(entryPrice - priorEntries[i]) < minDist)
        {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("[Basket] %s entry blocked: candidate=%.8f prior_basket=B#%d magic=%I64d entry=%.8f gap=%.8f required=%.8f (ATR=%.8f x %.2f)",
                        symbol, entryPrice, MathMax(1, priorBasketIds[i]), priorMagics[i], priorEntries[i],
                        MathAbs(entryPrice-priorEntries[i]), minDist, atrVal, InpMinBasketDistanceATR);
         return false;
        }
   return true;
  }

void CopyShadowTuningState(const int sourceIndex, const int targetIndex, const bool refreshHandles = true)
  {
   if(sourceIndex < 0 || sourceIndex >= ArraySize(SymbolData) ||
      targetIndex < 0 || targetIndex >= ArraySize(SymbolData) ||
      sourceIndex == targetIndex)
      return;

   int old_ma1 = SymbolData[targetIndex].Dyn_MA1_Period;
   int old_ma2 = SymbolData[targetIndex].Dyn_MA2_Period;
   int old_adx = SymbolData[targetIndex].Dyn_ADX_Period;
   int old_box = SymbolData[targetIndex].Dyn_Box_Lookback;

   SymbolData[targetIndex].Dyn_MA1_Period = SymbolData[sourceIndex].Dyn_MA1_Period;
   SymbolData[targetIndex].Dyn_MA2_Period = SymbolData[sourceIndex].Dyn_MA2_Period;
   SymbolData[targetIndex].Dyn_Box_Lookback = SymbolData[sourceIndex].Dyn_Box_Lookback;
   SymbolData[targetIndex].Dyn_ADX_Period = SymbolData[sourceIndex].Dyn_ADX_Period;
   SymbolData[targetIndex].Dyn_ADX_MinLevel = SymbolData[sourceIndex].Dyn_ADX_MinLevel;
   SymbolData[targetIndex].Dyn_CurrencyStrengthDelta = SymbolData[sourceIndex].Dyn_CurrencyStrengthDelta;
   SymbolData[targetIndex].Dyn_GridMultiplier = SymbolData[sourceIndex].Dyn_GridMultiplier;
   SymbolData[targetIndex].Dyn_NLP_Killswitch = SymbolData[sourceIndex].Dyn_NLP_Killswitch;
   SymbolData[targetIndex].LastShadowUpdate = SymbolData[sourceIndex].LastShadowUpdate;

   if(refreshHandles)
     {
      if(old_ma1 != SymbolData[targetIndex].Dyn_MA1_Period) RefreshIndicator_MA1(targetIndex);
      if(old_ma2 != SymbolData[targetIndex].Dyn_MA2_Period) RefreshIndicator_MA2(targetIndex);
      if(old_adx != SymbolData[targetIndex].Dyn_ADX_Period) RefreshIndicator_ADX(targetIndex);
      if(old_box != SymbolData[targetIndex].Dyn_Box_Lookback) BackfillBoxHistory(targetIndex);
     }
  }

int CreateBasketClone(int baseIndex, ENUM_ORDER_TYPE orderType)
  {
   string sym = GetManagedBaseSymbol(baseIndex);
   if(sym == "")
      sym = SymbolData[baseIndex].symbol;

   // Check if an existing inactive clone for this symbol can be reused
   for(int k = 0; k < ArraySize(SymbolData); k++)
     {
      if(!SymbolData[k].IsPrimaryBasket &&
         !SymbolData[k].BasketActive &&
         SymbolData[k].PositionCount == 0 &&
         CountGridPositions(k, true) == 0 &&
         StringCompare(SymbolData[k].symbol, sym, false) == 0)
        {
         SymbolData[k].BasketId = GetNextBasketIdForSymbol(sym);
         SymbolData[k].BasketActive = false;
         SymbolData[k].BasketInitialEntry = 0.0;
         SymbolData[k].BasketDirection = (orderType == ORDER_TYPE_BUY) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
         CopyShadowTuningState(baseIndex, k, true);
         return k;
        }
     }

   int newIndex = ArraySize(SymbolData);
   ArrayResize(SymbolData, newIndex + 1);
   MBP_ResetSymbolPointerState(SymbolData[newIndex]);

   ENUM_MBP_DATA_MODE mode = SymbolData[baseIndex].DataMode;
   if(!InitializeSymbolData(sym, newIndex, mode))
      return -1;

   CopyShadowTuningState(baseIndex, newIndex, true);

   SymbolData[newIndex].BasketId = GetNextBasketIdForSymbol(sym);
   SymbolData[newIndex].IsPrimaryBasket = false;
   SymbolData[newIndex].BasketActive = false;
   SymbolData[newIndex].BasketInitialEntry = 0.0;
   SymbolData[newIndex].BasketDirection = (orderType == ORDER_TYPE_BUY) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;

   // BUG-B6 FIX: Resize parallel arrays to match the new SymbolData size
   InitFilterTracker(newIndex);

   return newIndex;
  }

int ResolveBasketIndexForSignal(int symbolIndex, ENUM_ORDER_TYPE orderType, double entryPrice)
  {
   if(symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return -1;

   // Every fresh signal is a prospective basket entry. Add-on/recovery/grid/
   // zone/stack trades do not pass through this router and remain unaffected.
   if(!BasketDistanceOk(symbolIndex, entryPrice))
      return -1;

   if(!InpEnableMultiBaskets)
      return symbolIndex;

   if(!SymbolData[symbolIndex].IsPrimaryBasket)
      return -1;

   string symbol = SymbolData[symbolIndex].symbol;
   string direction = (orderType == ORDER_TYPE_BUY) ? "BUY" : "SELL";

   int maxBaskets = InpMaxBasketsPerSymbol;
   if(maxBaskets < 1) maxBaskets = 1;

   static ulong s_lastBasketRouteLogMs[];
   static string s_lastBasketRouteReason[];
   int symCount = ArraySize(SymbolData);
   if(ArraySize(s_lastBasketRouteLogMs) < symCount)
     {
      int prevSize = ArraySize(s_lastBasketRouteLogMs);
      ArrayResize(s_lastBasketRouteLogMs, symCount);
      ArrayResize(s_lastBasketRouteReason, symCount);
      for(int k = prevSize; k < symCount; k++)
        {
         s_lastBasketRouteLogMs[k] = 0;
         s_lastBasketRouteReason[k] = "";
        }
     }
   ulong nowMs = GetTickCount64();

   int activeCount = CountActiveBasketsForSymbol(symbol);
   if(activeCount >= maxBaskets)
     {
      string reason = StringFormat("max_baskets_%d_%d", activeCount, maxBaskets);
      if(symbolIndex >= 0 && symbolIndex < symCount &&
         (s_lastBasketRouteReason[symbolIndex] != reason ||
          nowMs < s_lastBasketRouteLogMs[symbolIndex] ||
          (nowMs - s_lastBasketRouteLogMs[symbolIndex]) >= 30000))
        {
         s_lastBasketRouteLogMs[symbolIndex] = nowMs;
         s_lastBasketRouteReason[symbolIndex] = reason;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("[Basket] %s %s entry blocked: max active baskets reached (%d/%d).", symbol, direction, activeCount, maxBaskets);
        }
      return -1;
     }

   if(!BasketDirectionAllowed(symbol, orderType))
     {
      string reason = "opposite_direction_" + direction;
      if(symbolIndex >= 0 && symbolIndex < symCount &&
         (s_lastBasketRouteReason[symbolIndex] != reason ||
          nowMs < s_lastBasketRouteLogMs[symbolIndex] ||
          (nowMs - s_lastBasketRouteLogMs[symbolIndex]) >= 30000))
        {
         s_lastBasketRouteLogMs[symbolIndex] = nowMs;
         s_lastBasketRouteReason[symbolIndex] = reason;
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
            PrintFormat("[Basket] %s %s entry blocked: opposite-direction basket not allowed while an active basket is open.", symbol, direction);
        }
      return -1;
     }

   if(!HasAnyActiveBasketForSymbol(symbol))
     {
      if(RiskMode == RISK_MODE_NONE)
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat("[Basket] %s %s routed to primary basket B#%d.", symbol, direction, MathMax(1, SymbolData[symbolIndex].BasketId));
      return symbolIndex;
     }

   int cloneIndex = CreateBasketClone(symbolIndex, orderType);
   if(cloneIndex >= 0)
     {
      if(RiskMode == RISK_MODE_NONE)
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat("[Basket] %s %s routed to clone B#%d.", symbol, direction, SymbolData[cloneIndex].BasketId);
     }
   else
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat("Warning: Failed to create a basket clone for %s %s.", symbol, direction);
     }

   return cloneIndex;
  }

//+------------------------------------------------------------------+
//| Build symbol list                                                |
//+------------------------------------------------------------------+
void BuildSymbolList()
  {
// Clear existing symbols
   TradingSymbolsCount = 0;
   ArrayResize(TradingSymbols, 0);

   if(IsParallelWorkerMode())
     {
      string assignedSymbols[];
      ArrayResize(assignedSymbols, 0);

      if(ArraySize(G_RuntimeAssignedSymbols) > 0)
         ArrayCopy(assignedSymbols, G_RuntimeAssignedSymbols);
      else if(G_RuntimeAssignedSymbolsCsv != "")
         MBP_ParseSymbolCsv(G_RuntimeAssignedSymbolsCsv, assignedSymbols);

      for(int i = 0; i < ArraySize(assignedSymbols); i++)
      {
         string assignedSymbol = TrimString(assignedSymbols[i]);
         if(assignedSymbol == "")
            continue;
         AppendTradingSymbolIfMissing(assignedSymbol);
      }

      if(ArraySize(TradingSymbols) <= 0)
      {
         string workerSymbol = G_RuntimeAssignedWorkerSymbol;
         if(workerSymbol == "")
            workerSymbol = GetBaseSymbol(G_RuntimeAssignedChartSymbol);
         if(workerSymbol == "")
            workerSymbol = GetBaseSymbol(_Symbol);
         if(workerSymbol == "")
            workerSymbol = _Symbol;

         if(workerSymbol != "")
            AppendTradingSymbolIfMissing(workerSymbol);
      }

      TradingSymbolsCount = ArraySize(TradingSymbols);
      return;
     }

   {
      if(ManualSymbols != "")
        {
         string symbols[];
         int count = StringSplit(ManualSymbols, ',', symbols);
         for(int i = 0; i < count; i++)
           {
            string requestedSymbol = TrimString(symbols[i]);
            if(requestedSymbol == "")
               continue;

            long wasSelected = 0;
            bool exactWasSelected = SymbolInfoInteger(requestedSymbol, SYMBOL_SELECT, wasSelected) && (wasSelected != 0);

            string resolvedSymbol = "";
            bool usedVariant = false;
            if(ResolveRequestedTradingSymbol(requestedSymbol, resolvedSymbol, usedVariant))
              {
               AppendTradingSymbolIfMissing(resolvedSymbol);

               if(MBP_IsExternalCustomAnalysisSymbol(resolvedSymbol))
                 {
                  string executionSymbol = GetBaseSymbol(resolvedSymbol);
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
                     Print("[Symbols] External custom analysis feed selected: analysis=", resolvedSymbol,
                           " execution=", executionSymbol,
                           ". Coordinator will reuse this feed and will not generate another chart.");
                 }

               if(usedVariant)
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("[Symbols] Manual symbol ", requestedSymbol, " mapped to broker symbol ", resolvedSymbol, " and added to Market Watch.");
               else if(!exactWasSelected)
                  if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("[Symbols] Manual symbol ", resolvedSymbol, " auto-added to Market Watch.");
              }
            else
              {
               if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("[Symbols] Manual symbol ", requestedSymbol, " was not found in terminal symbols and was skipped.");
              }
           }
        }

      if(TradeAllMarketWatch)
        {
         for(int i = 0; i < SymbolsTotal(true); i++)
           {
            string symbol = SymbolName(i, true);

            bool excluded = false;
            if(ExcludeSymbols != "")
              {
               string excludeList[];
               int excludeCount = StringSplit(ExcludeSymbols, ',', excludeList);
               for(int j = 0; j < excludeCount; j++)
                 {
                  if(TrimString(excludeList[j]) == symbol)
                    {
                     excluded = true;
                     break;
                    }
                 }
              }

            if(!excluded)
               AppendTradingSymbolIfMissing(symbol);
           }
        }

      if(UseChartSymbol)
         AppendTradingSymbolIfMissing(_Symbol);

      return;
   }

// Add manual symbols
   if(ManualSymbols != "")
     {
      string symbols[];
      int count = StringSplit(ManualSymbols, ',', symbols);
      for(int i = 0; i < count; i++)
        {
         string symbol = TrimString(symbols[i]);
         if(SymbolInfoInteger(symbol, SYMBOL_SELECT))
           {
            ArrayResize(TradingSymbols, TradingSymbolsCount + 1);
            TradingSymbols[TradingSymbolsCount] = symbol;
            TradingSymbolsCount++;
           }
         else
           {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Symbol ", symbol, " is not available in Market Watch.");
           }
        }
     }

// Add all MarketWatch symbols
   if(TradeAllMarketWatch)
     {
      for(int i = 0; i < SymbolsTotal(true); i++)
        {
         string symbol = SymbolName(i, true);

         // Check if symbol is excluded
         bool excluded = false;
         if(ExcludeSymbols != "")
           {
            string excludeList[];
            int excludeCount = StringSplit(ExcludeSymbols, ',', excludeList);
            for(int j = 0; j < excludeCount; j++)
              {
               if(TrimString(excludeList[j]) == symbol)
                 {
                  excluded = true;
                  break;
                 }
              }
           }

         if(!excluded)
           {
            ArrayResize(TradingSymbols, TradingSymbolsCount + 1);
            TradingSymbols[TradingSymbolsCount] = symbol;
            TradingSymbolsCount++;
           }
        }
     }

// Add chart symbol if not in list and UseChartSymbol is true
   if(UseChartSymbol)
     {
      string chartSymbol = _Symbol;
      bool found = false;
      for(int i = 0; i < TradingSymbolsCount; i++)
        {
         if(TradingSymbols[i] == chartSymbol)
           {
            found = true;
            break;
           }
        }
      if(!found)
        {
         ArrayResize(TradingSymbols, TradingSymbolsCount + 1);
         TradingSymbols[TradingSymbolsCount] = chartSymbol;
         TradingSymbolsCount++;
        }
     }
  }

//+------------------------------------------------------------------+
//| Check if last trade has locked-in profit - FIXED FOR ZONE        |
//+------------------------------------------------------------------+
bool CheckLastTradeLockedInProfit(int symbolIndex, bool isBasketMode)
  {
// 1. Define Context
   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);

// 2. Find the last opened position on the REAL SYMBOL
   ulong lastTicket = 0;
   long lastOpenTimeMsc = 0;
   ENUM_POSITION_TYPE lastType = POSITION_TYPE_BUY;
   double lastOpenPrice = 0.0;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         // CRITICAL CHECK: Look at Real Symbol
         if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
            IsAnyBotTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;

            bool isGridOrZone = (StringFind(comment, "Grid") >= 0 || StringFind(comment, "Zone") >= 0);
            bool isAnyStack   = (StringFind(comment, "Stack") >= 0);
            bool matchesMode  = isBasketMode ? (isGridOrZone || isAnyStack) : (!isGridOrZone);

            // Filter: Basket mode checks Grid/Zone/Stack trades; Normal mode checks Master + Normal Stack trades
            if(matchesMode)
              {
               long openTimeMsc = PositionGetInteger(POSITION_TIME_MSC);
               // Find the most recent one
               if(openTimeMsc >= lastOpenTimeMsc)
                 {
                  lastOpenTimeMsc = openTimeMsc;
                  lastTicket = ticket;
                  lastType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
                  lastOpenPrice = PositionGetDouble(POSITION_PRICE_OPEN);
                 }
              }
           }
        }
     }

   if(lastTicket == 0)
      return false; // No position found

// 3. Get Current Price
   double currentPrice = (lastType == POSITION_TYPE_BUY) ?
                         SymbolInfoDouble(trackingSymbol, SYMBOL_BID) :
                         SymbolInfoDouble(trackingSymbol, SYMBOL_ASK);

// 4. Get Current Stop Loss
   double currentSL = 0;
   if(!isBasketMode)
     {
      // For standard trades, use the Master SL
      currentSL = SymbolData[symbolIndex].MasterSL;
     }
   else
     {
      // For Grid/Zone trades, use the Basket SL
      currentSL = SymbolData[symbolIndex].GridBasketStopLoss;
     }

   if(currentSL == 0)
      return false; // No SL set, definitely not locked in

// 5. Check Safety Condition: Stop Loss must be moved beyond entry price to lock in profit
   if(lastType == POSITION_TYPE_BUY)
     {
      // For Buy: SL must be at or above open price (profit locked), and current price must be above SL
      if(currentSL < lastOpenPrice || currentPrice <= currentSL)
         return false;
     }
   else
     {
      // For Sell: SL must be at or below open price (profit locked), and current price must be below SL
      if(currentSL > lastOpenPrice || currentPrice >= currentSL)
         return false;
     }

   return true;
  }

//+------------------------------------------------------------------+
//| Get Dynamic Profit Target (Scales with Grid/Zone Level)          |
//+------------------------------------------------------------------+
double GetDynamicProfitTarget(int symbolIndex)
  {
   // 1. Determine Base Profit based on Mode
   double baseProfit = 0.0;
   int currentLevel = 0;

   if(RiskMode == RISK_MODE_ZONE_RECOVERY)
     {
      baseProfit = ZoneTP_Amount;
      // For Zone, use Sequence Count. If 0 (Entry), next is 1.
      currentLevel = SymbolData[symbolIndex].ZoneSeqCount; 
     }
   else
     {
      baseProfit = GridTP_Amount;
      // For Grid, use GridLevels.
      currentLevel = SymbolData[symbolIndex].GridLevels;
     }

   // 2. If Scaling is OFF, return static base
   if(!UseDynamicProfitScaling) 
      return baseProfit;

   // 3. Calculate Scaled Target for the NEXT trade
   // Example: If we are at Level 2, we are opening Level 3. Target = Base * 3.
   int nextLevel = currentLevel + 1;
   
   if(nextLevel < 1) nextLevel = 1;

   return baseProfit * nextLevel;
  }

//+------------------------------------------------------------------+
//| Calculate take profit (FIXED FOR REAL EXECUTION)                 |
//+------------------------------------------------------------------+
double CalculateTakeProfit(int symbolIndex, ENUM_ORDER_TYPE orderType, double entryPrice, double sl)
  {
// --- FIX: USE DYNAMIC EXECUTION SYMBOL ---
   string execSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   string symbol     = SymbolData[symbolIndex].symbol;
   double tp         = 0;
   double symbolPoint = SymbolInfoDouble(symbol, SYMBOL_POINT);

// 1. FIXED POINTS
   if(TakeProfitType == TP_FIXED)
     {
      if(FixedTP <= 0.0)
         return 0.0;
      tp = (orderType == ORDER_TYPE_BUY) ?
           entryPrice + (FixedTP * symbolPoint) :
           entryPrice - (FixedTP * symbolPoint);
     }
// 2. RISK : REWARD RATIO
   else
      if(TakeProfitType == TP_RR)
        {
         if(TP_Ratio <= 0.0)
            return 0.0;
         if(sl != 0)
           {
            double risk = MathAbs(entryPrice - sl);
            tp = (orderType == ORDER_TYPE_BUY) ?
                 entryPrice + (risk * TP_Ratio) :
                 entryPrice - (risk * TP_Ratio);
           }
        }
      // 3. ATR MULTIPLE (NEW)
      else
         if(TakeProfitType == TP_ATR)
           {
            if(TP_ATR_Multiplier <= 0.0)
               return 0.0;
            double atrVal=0.0;
            if(!GetStableATR(symbolIndex,atrVal))
               return 0.0;
            tp = (orderType == ORDER_TYPE_BUY) ?
                 entryPrice + (atrVal * TP_ATR_Multiplier) :
                 entryPrice - (atrVal * TP_ATR_Multiplier);
           }

// VALIDATE AGAINST REAL SYMBOL RULES
   if(tp != 0)
     {
      int stopsLevel = (int)SymbolInfoInteger(execSymbol, SYMBOL_TRADE_STOPS_LEVEL);
      double realPoint = SymbolInfoDouble(execSymbol, SYMBOL_POINT);
      double minDistance = (stopsLevel + 2) * realPoint;

      // Ensure TP is not too close to entry (Broker restriction)
      if(MathAbs(entryPrice - tp) < minDistance)
        {
         tp = (orderType == ORDER_TYPE_BUY) ?
              entryPrice + minDistance :
              entryPrice - minDistance;
        }

      // Normalize to Real Symbol Tick Size
      tp = NormalizePrice(execSymbol, tp);
     }

   return tp;
  }
  
//+------------------------------------------------------------------+
//| Count grid/zone positions                                        |
//+------------------------------------------------------------------+
int CountGridPositions(int symbolIndex, bool includeStackTrades = true)
  {
   string trackingSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   int count = 0;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == trackingSymbol &&
            IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;
            // FIX: logic handles Zone trades too
            bool isRelevant = (StringFind(comment, "Grid") >= 0 || StringFind(comment, "Zone") >= 0);

            if(includeStackTrades)
              {
               if(isRelevant || StringFind(comment, "Stack") >= 0)
                  count++;
              }
            else
              {
               // Count only original levels (Grid/Zone), not Stacks
               if(isRelevant && StringFind(comment, "Stack") < 0)
                  count++;
              }
           }
        }
     }
   return count;
  }

bool IsGridZoneSequenceTradeComment(const string comment)
  {
   return (StringFind(comment, "Grid") >= 0 ||
           StringFind(comment, "Zone") >= 0 ||
           StringFind(comment, "Stack") >= 0);
  }

int CountOpenTradesForMaxOpenTradesFilter(int symbolIndex)
  {
   if(Filter_MaxOpenTrades <= 0)
      return 0;

   string checkSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   int count = 0;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(!IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;

      string posSymbol = PositionGetString(POSITION_SYMBOL);
      if(Filter_GlobalTradeCount || posSymbol == checkSymbol)
         count++;
     }

   return count;
  }

bool CloseSmallestGridZoneSequenceTradeForRoom(int symbolIndex)
  {
   string execSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   ulong smallestTicket = 0;
   double smallestLot = DBL_MAX;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(PositionGetString(POSITION_SYMBOL) != execSymbol)
         continue;
      if(!IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
         continue;

      string comment = PositionGetString(POSITION_COMMENT);
      if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
         continue;
      if(!IsGridZoneSequenceTradeComment(comment))
         continue;

      double lot = PositionGetDouble(POSITION_VOLUME);
      if(lot < smallestLot)
        {
         smallestLot = lot;
         smallestTicket = ticket;
        }
     }

   if(smallestTicket == 0)
      return false;

   bool protectedTicket = SmartHedge_IsProtectedTicket(smallestTicket);
   if(!Trade.PositionClose(smallestTicket))
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) PrintFormat("MaxOpenTrades room-making failed: basket=%d ticket=%I64u error=%d",
                  MathMax(1, SymbolData[symbolIndex].BasketId),
                  smallestTicket,
                  GetLastError());
      return false;
     }

   if(!protectedTicket && IsBridgeRuntimeEnabled())
      SmartHedge_QueueSlaveClose(smallestTicket, execSymbol);

   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat("MaxOpenTrades room-making: closed smallest sequence trade ticket=%I64u lot=%.2f symbol=%s basket=%d",
               smallestTicket,
               smallestLot,
               execSymbol,
               MathMax(1, SymbolData[symbolIndex].BasketId));

   if(MBP_ShouldAllowBlockingTradeWait("max_open_trade_room"))
      Sleep(250);
   return true;
  }

bool EnsureGridZoneMaxOpenTradeRoom(int symbolIndex, int slotsNeeded)
  {
   if(Filter_MaxOpenTrades <= 0)
      return true;
   if(RiskMode != RISK_MODE_GRID && RiskMode != RISK_MODE_ZONE_RECOVERY)
      return true;

   slotsNeeded = MathMax(1, slotsNeeded);
   int currentCount = CountOpenTradesForMaxOpenTradesFilter(symbolIndex);
   if(currentCount + slotsNeeded <= Filter_MaxOpenTrades)
      return true;

   if(!InpGridZoneRecycleSmallestAtMaxTrades)
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) PrintFormat("Grid/zone continuation blocked by MaxOpenTrades: current=%d needed=%d limit=%d symbol=%s basket=%d",
                  currentCount,
                  slotsNeeded,
                  Filter_MaxOpenTrades,
                  GetBaseSymbol(SymbolData[symbolIndex].symbol),
                  MathMax(1, SymbolData[symbolIndex].BasketId));
      return false;
     }

   int guard = 0;
   while(currentCount + slotsNeeded > Filter_MaxOpenTrades && guard++ < 100)
     {
      if(!CloseSmallestGridZoneSequenceTradeForRoom(symbolIndex))
         return false;
      currentCount = CountOpenTradesForMaxOpenTradesFilter(symbolIndex);
     }

   return (currentCount + slotsNeeded <= Filter_MaxOpenTrades);
  }

//+------------------------------------------------------------------+
//| Calculate grid/zone basket metrics                               |
//+------------------------------------------------------------------+
void CalculateGridBasket(int symbolIndex)
  {
   string symbol = SymbolData[symbolIndex].symbol;
// Use Real Symbol
   string execSymbol = GetBaseSymbol(symbol);

   double totalVolume = 0;
   double totalValue = 0;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == execSymbol &&
            IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;
            // FIX: Added "Zone" to calculation
            if(StringFind(comment, "Grid") >= 0 ||
               StringFind(comment, "Stack") >= 0 ||
               StringFind(comment, "Zone") >= 0)
              {
               double volume = PositionGetDouble(POSITION_VOLUME);
               double entryPrice = PositionGetDouble(POSITION_PRICE_OPEN);

               totalVolume += volume;
               totalValue += volume * entryPrice;
              }
           }
        }
     }

   if(totalVolume > 0)
     {
      SymbolData[symbolIndex].GridBasketEntry = totalValue / totalVolume;
      SymbolData[symbolIndex].GridBasketVolume = totalVolume;
     }
  }

//+------------------------------------------------------------------+
//| Check take profit                                                |
//+------------------------------------------------------------------+
bool CheckTakeProfit(ENUM_POSITION_TYPE posType, double currentPrice, double tpPrice)
  {
   if(posType == POSITION_TYPE_BUY)
     {
      return currentPrice >= tpPrice;
     }
   else
     {
      return currentPrice <= tpPrice;
     }
  }

//+------------------------------------------------------------------+
//| Close all global positions                                       |
//+------------------------------------------------------------------+
bool CloseAllGlobalPositions(string reason)
  {
   int closed = 0;
   for(int i = PositionsTotal()-1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string execSymbol = GetBaseSymbol(PositionGetString(POSITION_SYMBOL));
            bool protectedTicket = SmartHedge_IsProtectedTicket(ticket);
            if(Trade.PositionClose(ticket))
              {
               if(!protectedTicket && IsBridgeRuntimeEnabled())
                  SmartHedge_QueueSlaveClose(ticket, execSymbol);
               closed++;
              }
           }
        }
     }

   bool remaining = false;
   for(int i = PositionsTotal()-1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket > 0 && PositionSelectByTicket(ticket) &&
         IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
        {
         remaining = true;
         break;
        }
     }

   if(closed > 0)
     {
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("Closed ", closed, " global positions: ", reason);
      //SendAlert("All Global Positions Closed", reason);
     }
   if(remaining && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      Print("Close job pending: bot positions remain after close requests (", reason, "). Will retry.");
   return !remaining;
  }

//+------------------------------------------------------------------+
//| Helper: Check if the last opened trade was a BUY                 |
//+------------------------------------------------------------------+
bool IsLastTradeBuy(int symbolIndex)
  {
   string execSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   datetime lastTime = 0;
   bool wasBuy = false;
   bool found = false;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == execSymbol &&
            IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;
            datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
            if(openTime > lastTime)
              {
               lastTime = openTime;
               wasBuy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
               found = true;
              }
           }
        }
     }
   return (
             found && wasBuy);
  }

//+------------------------------------------------------------------+
//| Helper: Check if the last opened trade was a SELL                |
//+------------------------------------------------------------------+
bool IsLastTradeSell(int symbolIndex)
  {
   string execSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   datetime lastTime = 0;
   bool wasSell = false;
   bool found = false;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == execSymbol &&
            IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;
            datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
            if(openTime > lastTime)
              {
               lastTime = openTime;
               wasSell = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_SELL);
               found = true;
              }
           }
        }
     }
   return (found && wasSell);
  }

//+------------------------------------------------------------------+
//| Helper: Calculate Total Net Profit for Symbol                    |
//+------------------------------------------------------------------+
double GetTotalProfit(int symbolIndex)
  {
   string execSymbol = GetBaseSymbol(SymbolData[symbolIndex].symbol);
   double totalProfit = 0.0;

   for(int i = 0; i < PositionsTotal(); i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
        {
         if(PositionGetString(POSITION_SYMBOL) == execSymbol &&
            IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
           {
            string comment = PositionGetString(POSITION_COMMENT);
            if(InpEnableMultiBaskets && !IsPositionInBasket(symbolIndex, comment))
               continue;
            ulong posID = PositionGetInteger(POSITION_IDENTIFIER);
            double p = PositionGetDouble(POSITION_PROFIT);
            double s = PositionGetDouble(POSITION_SWAP);
            double c = GetPositionCommission(posID);

            totalProfit += (p + s + c);
           }
        }
     }
   return totalProfit;
  }

//+------------------------------------------------------------------+
//| V3 Bridge Runtime Helpers                                        |
//+------------------------------------------------------------------+
bool V3_SqliteBridgeEnabled()
{
   return (InpV3_EnableSQLiteBridge && StringLen(InpV3_SQLitePath) > 0);
}

void V3_PumpBridgeService()
{
   if(!V3_SqliteBridgeEnabled()) return;

   static bool schemaReady = false;
   if(!schemaReady)
      schemaReady = V3_EnsureRuntimeSchema(InpV3_SQLitePath);

   static ulong lastHbMs = 0;
   uint intervalMs = MBP_Speed_BridgeKeepaliveMs();
   ulong nowMs = GetTickCount();
   if(nowMs - lastHbMs < intervalMs) return;
   lastHbMs = nowMs;

   string primaryCh = MBP_GetPrimaryBridgeChannel();
   string hb = "V3BridgeHeartbeat_" + primaryCh;
   GlobalVariableSet(hb, (double)TimeCurrent());
}

void AppendDebtLedgerEvent(string symbol, string eventType, double deltaAmount, double pruningBal, double criticalBal)
{
   string primaryCh = MBP_GetPrimaryBridgeChannel();
   if(V3_SqliteBridgeEnabled())
   {
      string metadata = StringFormat("{\"source\":\"master\",\"symbol\":\"%s\"}", symbol);
      V3_InsertDebtLedgerRow(InpV3_SQLitePath,
                             primaryCh,
                             symbol,
                             eventType,
                             deltaAmount,
                             pruningBal,
                             criticalBal,
                             metadata);
   }

   string ledgerFile = "DebtLedger_" + MBP_SanitizeChannelToken(primaryCh) + ".csv";
   string row = TimeToString(TimeCurrent(), TIME_DATE|TIME_SECONDS) + "," +
                symbol + "," + eventType + "," +
                DoubleToString(deltaAmount, 2) + "," +
                DoubleToString(pruningBal, 2) + "," +
                DoubleToString(criticalBal, 2);

   string fullLedgerPath = TerminalInfoString(TERMINAL_COMMONDATA_PATH) + "\\Files\\" + ledgerFile;
   if(MBP_Gov_QueueAsyncFileAppend(fullLedgerPath, row))
      return;

   int h = FileOpen(ledgerFile, FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h == INVALID_HANDLE)
      h = FileOpen(ledgerFile, FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);

   if(h == INVALID_HANDLE)
      return;

   FileSeek(h, 0, SEEK_END);
   FileWriteString(h, row + "\r\n");
   FileClose(h);
}

//+------------------------------------------------------------------+
//| Helper: Check if Hedge Master has blocked trading                |
//+------------------------------------------------------------------+
bool IsHedgeBlocked(string &blockReason)
{
   blockReason = "";
   if(!IsBridgeRuntimeEnabled()) return false;

   string primaryCh = MBP_GetPrimaryBridgeChannel();
   // Stop flag (hard block across all configured channels)
   if(IsMasterRiskStopActive())
   {
      if(m_total_stop_hit)
         blockReason = "master total stop flag";
      else if(m_daily_stop_hit)
         blockReason = "master daily stop flag";
      else
         blockReason = "master hard-stop flag";
      return true;
   }

   // A pause is temporary and must be tied to its expiry. Older builds only
   // checked this flag, so a denial/kill feedback could block entries forever.
   string pauseVar = primaryCh + "_PAUSE_FLAG";
   if(GlobalVariableCheck(pauseVar) && GlobalVariableGet(pauseVar) > 0.1)
   {
      string cooldownVar = primaryCh + "_COOLDOWN_TIMER";
      double resumeAt = 0.0;
      bool hasCooldown = GlobalVariableCheck(cooldownVar);
      if(hasCooldown)
         resumeAt = GlobalVariableGet(cooldownVar);

      double now = (double)TimeCurrent();
      if(hasCooldown && resumeAt > now)
      {
         blockReason = StringFormat("hedge cooldown (%d sec remaining)", (int)MathCeil(resumeAt - now));
         return true;
      }

      // Expired or orphaned pause: clear it once, so every worker on this
      // shared hedge channel resumes consistently without a master reset.
      bool cleared = GlobalVariableDel(pauseVar);
      if(hasCooldown)
         GlobalVariableDel(cooldownVar);
      if(cleared && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
         PrintFormat("Hedge channel pause expired/invalid; trading gate reopened | channel=%s", primaryCh);
   }

   return false;
}

bool IsHedgeBlocked()
{
   string blockReason;
   return IsHedgeBlocked(blockReason);
}

bool IsHedgeStopFlagActive()
{
   if(!IsBridgeRuntimeEnabled())
      return false;

   string channels[];
   int count = MBP_ParseMasterBridgeChannels(channels);
   for(int i = 0; i < count; i++)
   {
      string stopVar = channels[i] + "_STOP_FLAG";
      if(GlobalVariableCheck(stopVar) && GlobalVariableGet(stopVar) > 0.1)
         return true;
   }
   return false;
}

bool IsMasterRiskStopActive()
{
   return (m_daily_stop_hit || m_total_stop_hit || IsHedgeStopFlagActive());
}

string GetSymbolHedgeCooldownGVName(const string symbol)
{
   string base = GetBaseSymbol(symbol);
   if(base == "")
      base = symbol;
   StringToUpper(base);
   return MBP_GetPrimaryBridgeChannel() + "_SYM_CD_" + base;
}

void SetSymbolHedgeCooldown(const string symbol, const int cooldownMinutes)
{
   if(symbol == "")
      return;
   int mins = (cooldownMinutes > 0) ? cooldownMinutes : 2;
   double resumeAt = (double)(TimeCurrent() + (mins * 60));
   GlobalVariableSet(GetSymbolHedgeCooldownGVName(symbol), resumeAt);
}

bool IsSymbolHedgeBlocked(const int symbolIndex, string &blockReason)
{
   blockReason = "";
   if(!IsBridgeRuntimeEnabled() || symbolIndex < 0 || symbolIndex >= ArraySize(SymbolData))
      return false;

   string sym = GetManagedBaseSymbol(symbolIndex);
   if(sym == "")
      sym = SymbolData[symbolIndex].symbol;
   if(sym == "")
      return false;

   string cooldownVar = GetSymbolHedgeCooldownGVName(sym);
   if(!GlobalVariableCheck(cooldownVar))
      return false;

   double resumeAt = GlobalVariableGet(cooldownVar);
   double now = (double)TimeCurrent();
   if(resumeAt > now)
   {
      blockReason = StringFormat("symbol hedge cooldown (%d sec remaining)", (int)MathCeil(resumeAt - now));
      return true;
   }

   if(GlobalVariableDel(cooldownVar) && MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT))
      PrintFormat("Symbol hedge cooldown expired; trading gate reopened | channel=%s symbol=%s", MBP_GetPrimaryBridgeChannel(), sym);
   return false;
}

bool IsSymbolHedgeBlocked(const int symbolIndex)
{
   string blockReason;
   return IsSymbolHedgeBlocked(symbolIndex, blockReason);
}

//+------------------------------------------------------------------+
//| Helper: Remove Signal Arrows (Stops Infinite Re-entry Loop)      |
//+------------------------------------------------------------------+
void RemoveSignalArrows()
{
   // Adjust object names based on what your bot actually draws
   ObjectsDeleteAll(0, "SignalArrow", 0, OBJ_ARROW);
   ObjectsDeleteAll(0, "Arrow", 0, OBJ_ARROW); 
   // If your bot uses specific prefixes, add them here
} 

//+------------------------------------------------------------------+
//| NUCLEAR CLEANUP: Force Delete All Bot Objects                    |
//+------------------------------------------------------------------+
void ForceDeleteAllBotObjects()
{
   // 1. Define keywords to wipe
   // ADDED: "BoxLine_", "MP_", "NewsIcon_", "Signal_" to catch missing objects
   string targetPrefixes[] = {
      "BoxSeg_", "BoxVert_", "BoxLine_", // Box Indicator
      "ZoneTop_", "ZoneBot_",            // Zone Lines
      "Grid_NextLevel_",                 // Grid Lines
      "OR_High_", "OR_Low_",             // OR Lines
      "NewsLine_", "NewsPaint_", "NewsIcon_", // News
      "MAN_", "BTN_", "Btn_",            // GUI Panel & Buttons
      "Dash_", "Header_", "Row_", "WK_", // Master Dashboard Elements
      "Set2_", "Trd_", "Mod_",           // Settings / Trade / Modify Panels
      "HedgeSlave_", "HedgeMaster_",     // Hedge Bridge Panels
      "MP_",                             // Modification Lines (SL/TP Draggers)
      "SignalArrow", "Arrow", "Signal_", // Signal Arrows
      "Debt_",                           // Visual Debt debugs
      MBV_PREFIX                           // Indicator overlay visuals
   };

   // 2. Scan ALL objects on the chart
   int total = ObjectsTotal(0, -1, -1);
   for(int i = total - 1; i >= 0; i--)
   {
      string name = ObjectName(0, i, -1, -1);
      
      // Check for match
      for(int k = 0; k < ArraySize(targetPrefixes); k++)
      {
         // Use StringFind to catch anything containing these tags
         if(StringFind(name, targetPrefixes[k]) >= 0) 
         {
            ObjectDelete(0, name);
            break; 
         }
      }
   }
   
   // 3. Restore scroll lock, clear comment, and force strict redraw to clear "ghost" pixels
   ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
   Comment("");
   ChartRedraw(0);
}

int GetRealBarIndex(int symbolIdx, int requestedIndex)
{
   // Published custom feeds are consumed directly without hidden bar remapping.
   return MathMax(0, requestedIndex);
}

ENUM_TIMEFRAMES GetManagedSeriesTimeframe(int symbolIdx)
{
   if(symbolIdx < 0 || symbolIdx >= ArraySize(SymbolData))
      return (ENUM_TIMEFRAMES)ChartPeriod(0);

   if(MBP_IsSyntheticDataMode(SymbolData[symbolIdx].DataMode))
      return PERIOD_M1;
   if(MBP_IsExternalCustomAnalysisSymbol(GetManagedAnalysisSymbol(symbolIdx)))
      return PERIOD_M1;

   return (ENUM_TIMEFRAMES)ChartPeriod(0);
}

bool GetManagedSyntheticBarFromFactory(int symbolIdx, int index, SMBPCustomBar &bar)
{
   if(symbolIdx < 0 || symbolIdx >= ArraySize(SymbolData))
      return false;
   if(!MBP_IsSyntheticDataMode(SymbolData[symbolIdx].DataMode))
      return false;
   if(CheckPointer(SymbolData[symbolIdx].ChartFactories) == POINTER_INVALID)
      return false;

   for(int i = 0; i < SymbolData[symbolIdx].ChartFactories.Total(); i++)
   {
      CChartFactory *factory = (CChartFactory*)SymbolData[symbolIdx].ChartFactories.At(i);
      if(CheckPointer(factory) == POINTER_INVALID)
         continue;
      if(factory.GetBar(index, bar))
         return true;
   }

   return false;
}

bool GetManagedBar(int symbolIdx, int index, SMBPCustomBar &bar)
{
   if(symbolIdx < 0 || symbolIdx >= ArraySize(SymbolData))
      return false;

   string symbol = SymbolData[symbolIdx].symbol;
   if(symbol == "")
      return false;

   if(GetManagedSyntheticBarFromFactory(symbolIdx, index, bar))
      return true;

   ENUM_TIMEFRAMES tf = GetManagedSeriesTimeframe(symbolIdx);
   int barIndex = MBP_IsSyntheticDataMode(SymbolData[symbolIdx].DataMode) ? GetRealBarIndex(symbolIdx, index) : index;
   MqlRates rates[];
   if(CopyRates(symbol, tf, barIndex, 1, rates) <= 0)
      return false;

   bar.open = rates[0].open;
   bar.high = rates[0].high;
   bar.low = rates[0].low;
   bar.close = rates[0].close;
   bar.time = rates[0].time;
   bar.tick_volume = rates[0].tick_volume;
   return true;
}

long GetManagedVolume(int symbolIdx, int index)
{
   if(symbolIdx < 0 || symbolIdx >= ArraySize(SymbolData))
      return 0;

   SMBPCustomBar bar;
   if(GetManagedSyntheticBarFromFactory(symbolIdx, index, bar))
      return bar.tick_volume;

   ENUM_TIMEFRAMES tf = GetManagedSeriesTimeframe(symbolIdx);
   int barIndex = MBP_IsSyntheticDataMode(SymbolData[symbolIdx].DataMode) ? GetRealBarIndex(symbolIdx, index) : index;
   return iVolume(SymbolData[symbolIdx].symbol, tf, barIndex);
}

//+------------------------------------------------------------------+
//| DATA ABSTRACTION LAYER: Smart Getters                            |
//| Replaces direct iClose/iHigh calls throughout the bot            |
//+------------------------------------------------------------------+
double GetClose(int symbolIdx, int index)
{
   SMBPCustomBar bar;
   if(GetManagedBar(symbolIdx, index, bar))
      return bar.close;

   if(symbolIdx >= 0 && symbolIdx < ArraySize(SymbolData) &&
      MBP_IsExternalCustomAnalysisSymbol(GetManagedAnalysisSymbol(symbolIdx)))
      return iClose(GetManagedAnalysisSymbol(symbolIdx), PERIOD_M1, MathMax(0, index));

   return SymbolInfoDouble(SymbolData[symbolIdx].symbol, SYMBOL_BID);
}

double GetOpen(int symbolIdx, int index)
{
   SMBPCustomBar bar;
   if(GetManagedBar(symbolIdx, index, bar))
      return bar.open;

   if(symbolIdx >= 0 && symbolIdx < ArraySize(SymbolData) &&
      MBP_IsExternalCustomAnalysisSymbol(GetManagedAnalysisSymbol(symbolIdx)))
      return iOpen(GetManagedAnalysisSymbol(symbolIdx), PERIOD_M1, MathMax(0, index));

   return SymbolInfoDouble(SymbolData[symbolIdx].symbol, SYMBOL_ASK);
}

double GetHigh(int symbolIdx, int index)
{
   SMBPCustomBar bar;
   if(GetManagedBar(symbolIdx, index, bar))
      return bar.high;

   if(symbolIdx >= 0 && symbolIdx < ArraySize(SymbolData) &&
      MBP_IsExternalCustomAnalysisSymbol(GetManagedAnalysisSymbol(symbolIdx)))
      return iHigh(GetManagedAnalysisSymbol(symbolIdx), PERIOD_M1, MathMax(0, index));

   return SymbolInfoDouble(SymbolData[symbolIdx].symbol, SYMBOL_ASK);
}

double GetLow(int symbolIdx, int index)
{
   SMBPCustomBar bar;
   if(GetManagedBar(symbolIdx, index, bar))
      return bar.low;

   if(symbolIdx >= 0 && symbolIdx < ArraySize(SymbolData) &&
      MBP_IsExternalCustomAnalysisSymbol(GetManagedAnalysisSymbol(symbolIdx)))
      return iLow(GetManagedAnalysisSymbol(symbolIdx), PERIOD_M1, MathMax(0, index));

   return SymbolInfoDouble(SymbolData[symbolIdx].symbol, SYMBOL_BID);
}

datetime GetTime(int symbolIdx, int index)
{
   SMBPCustomBar bar;
   if(GetManagedBar(symbolIdx, index, bar))
      return bar.time;

   return TimeCurrent();
}

//+------------------------------------------------------------------+
//| Load Shadow Master Config from JSON                              |
//+------------------------------------------------------------------+
void LoadShadowConfig(int symbolIndex, const bool refreshHandles = true)
{
   if(!InpEnableShadowMaster) return;

   string sym = SymbolData[symbolIndex].symbol;
   string runtimeSym = ShadowMaster_RuntimeSymbolForIndex(symbolIndex);
   if(runtimeSym == "")
      runtimeSym = ShadowMaster_NormalizeOptimizerSymbol(sym);
   if(runtimeSym == "")
      runtimeSym = sym;

   string filename = InpShadowConfigName + "_" + runtimeSym + ".json";
   if(!FileIsExist(filename))
   {
      string baseSym = GetBaseSymbol(sym);
      if(baseSym != "" && StringCompare(baseSym, sym, false) != 0)
         filename = InpShadowConfigName + "_" + baseSym + ".json";
   }

   // Check if ShadowMaster.exe has generated the optimized settings file.
   if(FileIsExist(filename)) 
   {
      int h = FileOpen(filename, FILE_READ|FILE_TXT|FILE_ANSI);
      if(h != INVALID_HANDLE) 
      {
         string json = "";
         while(!FileIsEnding(h)) 
         {
            json += FileReadString(h);
         }
         FileClose(h);

         // Track old values to see if handles need refreshing
         int old_ma1 = SymbolData[symbolIndex].Dyn_MA1_Period;
         int old_ma2 = SymbolData[symbolIndex].Dyn_MA2_Period;
         int old_adx = SymbolData[symbolIndex].Dyn_ADX_Period;
         int old_box = SymbolData[symbolIndex].Dyn_Box_Lookback;
         // Extract and Assign (Using your existing V3_ExtractJSONValue func)
         string str_ma1 = V3_ExtractJSONValue(json, "MA1_Period");
         if(str_ma1 != "") SymbolData[symbolIndex].Dyn_MA1_Period = (int)StringToInteger(str_ma1);

         string str_ma2 = V3_ExtractJSONValue(json, "MA2_Period");
         if(str_ma2 != "") SymbolData[symbolIndex].Dyn_MA2_Period = (int)StringToInteger(str_ma2);

         string str_box = V3_ExtractJSONValue(json, "Box_Lookback");
         if(str_box != "") SymbolData[symbolIndex].Dyn_Box_Lookback = (int)StringToInteger(str_box);

         string str_adx_p = V3_ExtractJSONValue(json, "ADX_Period");
         if(str_adx_p != "") SymbolData[symbolIndex].Dyn_ADX_Period = (int)StringToInteger(str_adx_p);

         string str_adx_min = V3_ExtractJSONValue(json, "ADX_MinLevel");
         if(str_adx_min != "") SymbolData[symbolIndex].Dyn_ADX_MinLevel = StringToDouble(str_adx_min);

         string str_delta = V3_ExtractJSONValue(json, "CurrencyStrengthDelta");
         if(str_delta != "") SymbolData[symbolIndex].Dyn_CurrencyStrengthDelta = StringToDouble(str_delta);

         string str_grid = V3_ExtractJSONValue(json, "GridMultiplier");
         if(str_grid != "") SymbolData[symbolIndex].Dyn_GridMultiplier = StringToDouble(str_grid);

         string str_nlp = V3_ExtractJSONValue(json, "NLP_Killswitch");
         if(str_nlp != "") SymbolData[symbolIndex].Dyn_NLP_Killswitch = (str_nlp == "True" || str_nlp == "true");
         // ---------------------------

         string str_score = V3_ExtractJSONValue(json, "Score");
         string str_trades = V3_ExtractJSONValue(json, "Trades");
         string str_run_id = V3_ExtractJSONValue(json, "run_id");
         string configSignature = str_run_id + "|" + str_score + "|" +
                                  IntegerToString(SymbolData[symbolIndex].Dyn_MA1_Period) + "|" +
                                  IntegerToString(SymbolData[symbolIndex].Dyn_MA2_Period) + "|" +
                                  IntegerToString(SymbolData[symbolIndex].Dyn_Box_Lookback) + "|" +
                                  IntegerToString(SymbolData[symbolIndex].Dyn_ADX_Period) + "|" +
                                  DoubleToString(SymbolData[symbolIndex].Dyn_ADX_MinLevel, 2) + "|" +
                                  DoubleToString(SymbolData[symbolIndex].Dyn_CurrencyStrengthDelta, 2) + "|" +
                                  DoubleToString(SymbolData[symbolIndex].Dyn_GridMultiplier, 2) + "|" +
                                  (SymbolData[symbolIndex].Dyn_NLP_Killswitch ? "1" : "0");

         static string lastAppliedConfigSignature[100];
         if(symbolIndex >= 0 && symbolIndex < 100 &&
            StringCompare(lastAppliedConfigSignature[symbolIndex], configSignature, false) != 0)
         {
            if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiBrain(), " ShadowMaster optimization result loaded for ", sym,
                  " | file=", filename,
                  " runtime_symbol=", runtimeSym,
                  " score=", (str_score != "" ? str_score : "n/a"),
                  " trades=", (str_trades != "" ? str_trades : "n/a"),
                  " MA=", SymbolData[symbolIndex].Dyn_MA1_Period, "/", SymbolData[symbolIndex].Dyn_MA2_Period,
                  " ADX=", SymbolData[symbolIndex].Dyn_ADX_Period,
                  " min=", DoubleToString(SymbolData[symbolIndex].Dyn_ADX_MinLevel, 2),
                  " box=", SymbolData[symbolIndex].Dyn_Box_Lookback,
                  " delta=", DoubleToString(SymbolData[symbolIndex].Dyn_CurrencyStrengthDelta, 2),
                  " grid=", DoubleToString(SymbolData[symbolIndex].Dyn_GridMultiplier, 2),
                  " nlp_kill=", (SymbolData[symbolIndex].Dyn_NLP_Killswitch ? "true" : "false"));
            lastAppliedConfigSignature[symbolIndex] = configSignature;
         }

         SymbolData[symbolIndex].LastShadowUpdate = TimeCurrent();

         // --- DYNAMIC HANDLE REFRESH ---
         // If Python changed the periods, rebuild the indicators
         if(refreshHandles)
         {
            if(old_ma1 != SymbolData[symbolIndex].Dyn_MA1_Period) RefreshIndicator_MA1(symbolIndex);
            if(old_ma2 != SymbolData[symbolIndex].Dyn_MA2_Period) RefreshIndicator_MA2(symbolIndex);
            if(old_adx != SymbolData[symbolIndex].Dyn_ADX_Period) RefreshIndicator_ADX(symbolIndex);
            if(old_box != SymbolData[symbolIndex].Dyn_Box_Lookback) BackfillBoxHistory(symbolIndex);
         }
      }
   }
   else
   {
      static ulong lastMissingConfigLogMs[100];
      ulong nowMs = GetTickCount64();
      if(symbolIndex >= 0 && symbolIndex < 100 &&
         (lastMissingConfigLogMs[symbolIndex] == 0 || (nowMs - lastMissingConfigLogMs[symbolIndex]) >= 300000))
      {
         if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print(EmojiWarning(), " ShadowMaster config not found yet for ", sym,
               " | expected=", filename, ".");
         lastMissingConfigLogMs[symbolIndex] = nowMs;
      }
   }
}

//+------------------------------------------------------------------+
//| Sends a Proposal to the Slave and Locks the Master               |
//+------------------------------------------------------------------+
bool SendBridgeProposal(ulong mockTicket, double lots, int type, string sym, double riskMoney)
{
   if(G_HandshakePending) return false; // Block multiple requests

   BridgeProposal prop;
   ZeroMemory(prop);
   prop.ticket     = mockTicket; // A generated ID to track this proposal
   prop.lots       = lots;
   prop.type       = type;
   prop.action     = 10;         // 10 = Proposal Request
   prop.time_msc   = GetTickCount();
   prop.risk_money = riskMoney;
   StringToCharArray(sym, prop.symbol);

   string propFile = GetProposalFile(MBP_GetPrimaryBridgeChannel());
   int h = FileOpenRobust(propFile, FILE_WRITE|FILE_BIN|FILE_COMMON);
   
   if(h != INVALID_HANDLE) 
   {
      FileWriteStruct(h, prop);
      FileClose(h);
      
      // Lock the Master
      G_HandshakePending = true;
      G_HandshakeStartTime = GetTickCount();
      G_PendingProposalTicket = mockTicket;
      
      if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🛡️ Handshake sent for ", sym, ". Waiting for slave approval.");
      return true;
   }
   
   if(MBP_LogTierEnabled(MBP_LOG_TIER_CRITICAL)) Print("⚠️ Could not write the handshake proposal file.");
   return false;
}

//+------------------------------------------------------------------+
//| Hide All Stops During Close Block                                |
//+------------------------------------------------------------------+
void HideAllStops()
{
    if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🔒 Close block started: hiding broker SL/TP.");
    for(int i = PositionsTotal()-1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(PositionSelectByTicket(ticket))
        {
            if(IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
            {
                double currentSL = PositionGetDouble(POSITION_SL);
                double currentTP = PositionGetDouble(POSITION_TP);
                if(currentSL != 0 || currentTP != 0)
                {
                    Trade.PositionModify(ticket, 0, 0); // Zero out SL/TP
                }
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Restore All Stops After Close Block                              |
//+------------------------------------------------------------------+
void RestoreAllStops()
{
    if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🔓 Close block ended: restoring broker SL/TP.");
    for(int i = 0; i < ArraySize(SymbolData); i++)
    {
        if(!SymbolData[i].active) continue;
        
        // 1. Grid/Zone Mode: Reapply Basket SL natively
        if(RiskMode == RISK_MODE_GRID || RiskMode == RISK_MODE_ZONE_RECOVERY)
        {
            if(SymbolData[i].GridPhase2Active)
            {
                UpdateAllGridStopLosses(i);
            }
        }
        // 2. Normal Mode: Reapply Master & Stack SL/TP
        else if(RiskMode == RISK_MODE_NONE)
        {
            string trackingSymbol = GetBaseSymbol(SymbolData[i].symbol);
            double restoreSL = SymbolData[i].MasterSL;
            double restoreTP = UseTrailing ? 0 : SymbolData[i].InitialTP;

            for(int p=PositionsTotal()-1; p>=0; p--)
            {
                ulong ticket = PositionGetTicket(p);
                if(PositionSelectByTicket(ticket))
                {
                   if(PositionGetString(POSITION_SYMBOL) == trackingSymbol && IsAppTrade(PositionGetInteger(POSITION_MAGIC)))
                   {
                       string comment = PositionGetString(POSITION_COMMENT);
                       if(ticket == SymbolData[i].MasterTicket)
                       {
                           Trade.PositionModify(ticket, restoreSL, restoreTP);
                       }
                       else if(StringFind(comment, "Stack") >= 0)
                       {
                           Trade.PositionModify(ticket, restoreSL, 0); // Stacks inherit SL only
                       }
                   }
                }
            }
        }
    }
}

//+------------------------------------------------------------------+
//| NUCLEAR CLEANUP: Completely Delete Terminal Global Variables     |
//+------------------------------------------------------------------+
void WipeAllTerminalGlobalVariables()
  {
   int total = GlobalVariablesTotal();
   int deletedCount = 0;

   // List all prefixes your bot uses to store data
   string wipeChannels[];
   int wipeChCount = MBP_ParseMasterBridgeChannels(wipeChannels);
   string targetPrefixes[];
   ArrayResize(targetPrefixes, 4 + wipeChCount);
   targetPrefixes[0] = "MBP_";                // Pruning/Critical Banks
   targetPrefixes[1] = "Debt_";               // Legacy Banks
   targetPrefixes[2] = "Hedge";               // Hedge state files/flags
   targetPrefixes[3] = "V3BridgeHeartbeat";   // Bridge Communications
   for(int wc = 0; wc < wipeChCount; wc++)
      targetPrefixes[4 + wc] = wipeChannels[wc];

   // Loop BACKWARDS when deleting from the global terminal array
   for(int i = total - 1; i >= 0; i--)
     {
      string varName = GlobalVariableName(i);
      if(StringFind(varName, "MBP_COORD_") == 0)
         continue; // Never delete coordinator IPC communication variables!
      
      // Check if the variable contains any of our bot's prefixes
      for(int p = 0; p < ArraySize(targetPrefixes); p++)
        {
         if(StringFind(varName, targetPrefixes[p]) >= 0)
           {
            GlobalVariableDel(varName);
            deletedCount++;
            break; // Stop checking prefixes and move to the next variable
           }
        }
     }
   
   if(MBP_LogTierEnabled(MBP_LOG_TIER_IMPORTANT)) Print("🧹 Cleared ", deletedCount, " bot terminal global variables.");
  }
  
//+------------------------------------------------------------------+






#endif // __MULTIBOTPRO_HELPERS_MQH__

