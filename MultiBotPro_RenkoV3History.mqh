#ifndef MULTIBOTPRO_RENKO_V3_HISTORY
#define MULTIBOTPRO_RENKO_V3_HISTORY

// Convert one V3 history candle into its assumed intraminute price path.
// The feed supplies closed candles and drains each price before moving on.
int MBP_RenkoV3MinutePath(const MqlRates &bar, const double trade_tick_size,
                          long &prices[])
{
   if(trade_tick_size <= 0 || ArraySize(prices) < 3 || bar.time <= 0 ||
      bar.low <= 0 || bar.high < bar.low || bar.open < bar.low || bar.open > bar.high ||
      bar.close < bar.low ||
      bar.close > bar.high)
      return 0;

   const bool rising = bar.close > bar.open;
   prices[0] = (long)MathRound((rising ? bar.low : bar.high) / trade_tick_size);
   prices[1] = (long)MathRound((rising ? bar.high : bar.low) / trade_tick_size);
   prices[2] = (long)MathRound(bar.close / trade_tick_size);
   return 3;
}

#endif
