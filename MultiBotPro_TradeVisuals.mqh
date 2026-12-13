#ifndef MULTIBOTPRO_TRADE_VISUALS_MQH
#define MULTIBOTPRO_TRADE_VISUALS_MQH

struct SMBPTradeVisualEntry
{
   ulong position_id;
   string symbol;
   datetime entry_time;
   double entry_price;
   double volume;
   double spread_points;
   bool buy;
   string comment;
};

SMBPTradeVisualEntry G_TradeVisualEntries[];
datetime G_TradeVisualHistoryStart = 0;

void MasterTradeVisualsInit()
{
   G_TradeVisualHistoryStart = TimeCurrent();
   ArrayResize(G_TradeVisualEntries, 0);
}

int MasterTradeVisualEntryIndex(const ulong position_id)
{
   for(int i=0; i<ArraySize(G_TradeVisualEntries); ++i)
      if(G_TradeVisualEntries[i].position_id == position_id)
         return i;
   return -1;
}

void MasterForgetTradeVisualEntry(const int index)
{
   if(index < 0 || index >= ArraySize(G_TradeVisualEntries))
      return;
   int last = ArraySize(G_TradeVisualEntries)-1;
   if(index != last)
      G_TradeVisualEntries[index] = G_TradeVisualEntries[last];
   ArrayResize(G_TradeVisualEntries, last);
}

int MasterTradeVisualSymbolIndex(const string deal_symbol)
{
   for(int i=0; i<ArraySize(SymbolData); ++i)
   {
      if(!SymbolData[i].active)
         continue;
      string base = SymbolData[i].BaseSymbol;
      if(base == "") base = GetBaseSymbol(SymbolData[i].symbol);
      if(StringCompare(base, deal_symbol, false) == 0)
         return i;
   }
   return -1;
}

void MasterDrawClosedTradeVisual(const int symbol_index,
                                 const ulong position_id,
                                 const ulong deal_ticket,
                                 const datetime entry_time,
                                 const double entry_price,
                                 const datetime exit_time,
                                 const double exit_price,
                                 const double volume,
                                 const bool buy,
                                 const double net_profit,
                                 const double spread_points,
                                 const string comment)
{
   if(symbol_index < 0 || symbol_index >= ArraySize(SymbolData) ||
      CheckPointer(SymbolData[symbol_index].ChartFactories) == POINTER_INVALID)
      return;
   for(int j=0; j<SymbolData[symbol_index].ChartFactories.Total(); ++j)
   {
      CChartFactory *factory = (CChartFactory*)SymbolData[symbol_index].ChartFactories.At(j);
      if(CheckPointer(factory) == POINTER_INVALID ||
         factory.GetChartType() != MBP_CHART_RENKO_V3)
         continue;
      factory.DrawClosedTrade(position_id, deal_ticket, entry_time, entry_price,
                              exit_time, exit_price, volume, buy,
                              net_profit, spread_points, comment);
   }
}

void MasterRecordTradeVisualDeal(const ulong deal_ticket)
{
   if(deal_ticket == 0 || G_TradeVisualHistoryStart <= 0 || !HistoryDealSelect(deal_ticket))
      return;

   const long magic = HistoryDealGetInteger(deal_ticket, DEAL_MAGIC);
   if(!IsAppTrade(magic))
      return;
   const datetime deal_time = (datetime)HistoryDealGetInteger(deal_ticket, DEAL_TIME);
   if(deal_time < G_TradeVisualHistoryStart)
      return;

   const string symbol = HistoryDealGetString(deal_ticket, DEAL_SYMBOL);
   const int symbol_index = MasterTradeVisualSymbolIndex(symbol);
   if(symbol_index < 0)
      return;

   const ulong position_id = (ulong)HistoryDealGetInteger(deal_ticket, DEAL_POSITION_ID);
   if(position_id == 0)
      return;
   const ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal_ticket, DEAL_ENTRY);
   const ENUM_DEAL_TYPE deal_type = (ENUM_DEAL_TYPE)HistoryDealGetInteger(deal_ticket, DEAL_TYPE);
   int visual_index = MasterTradeVisualEntryIndex(position_id);

   if((entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY || entry == DEAL_ENTRY_INOUT) &&
      visual_index >= 0)
   {
      const double net = HistoryDealGetDouble(deal_ticket, DEAL_PROFIT) +
                         HistoryDealGetDouble(deal_ticket, DEAL_SWAP) +
                         HistoryDealGetDouble(deal_ticket, DEAL_COMMISSION) +
                         HistoryDealGetDouble(deal_ticket, DEAL_FEE);
      MasterDrawClosedTradeVisual(symbol_index, position_id, deal_ticket,
                                  G_TradeVisualEntries[visual_index].entry_time,
                                  G_TradeVisualEntries[visual_index].entry_price,
                                  deal_time,
                                  HistoryDealGetDouble(deal_ticket, DEAL_PRICE),
                                  HistoryDealGetDouble(deal_ticket, DEAL_VOLUME),
                                  G_TradeVisualEntries[visual_index].buy,
                                  net,
                                  G_TradeVisualEntries[visual_index].spread_points,
                                  G_TradeVisualEntries[visual_index].comment);
      if(entry == DEAL_ENTRY_INOUT)
         MasterForgetTradeVisualEntry(visual_index);
      else if(!PositionSelectByTicket(position_id))
         MasterForgetTradeVisualEntry(visual_index);
   }

   if(entry == DEAL_ENTRY_IN || entry == DEAL_ENTRY_INOUT)
   {
      visual_index = MasterTradeVisualEntryIndex(position_id);
      if(visual_index >= 0)
         MasterForgetTradeVisualEntry(visual_index);
      const int count = ArraySize(G_TradeVisualEntries);
      if(ArrayResize(G_TradeVisualEntries, count+1) != count+1)
         return;
      string comment = HistoryDealGetString(deal_ticket, DEAL_COMMENT);
      double spread_points = 0.0;
      MqlTick quote;
      double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
      if(point > 0.0 && SymbolInfoTick(symbol, quote) && quote.bid > 0.0 && quote.ask >= quote.bid)
         spread_points = (quote.ask - quote.bid) / point;
      G_TradeVisualEntries[count].position_id = position_id;
      G_TradeVisualEntries[count].symbol = symbol;
      G_TradeVisualEntries[count].entry_time = deal_time;
      G_TradeVisualEntries[count].entry_price = HistoryDealGetDouble(deal_ticket, DEAL_PRICE);
      G_TradeVisualEntries[count].volume = HistoryDealGetDouble(deal_ticket, DEAL_VOLUME);
      G_TradeVisualEntries[count].spread_points = spread_points;
      G_TradeVisualEntries[count].buy = (deal_type == DEAL_TYPE_BUY);
      G_TradeVisualEntries[count].comment = comment;
   }
}

#endif
