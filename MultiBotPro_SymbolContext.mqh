#ifndef __MULTIBOTPRO_SYMBOLCONTEXT_MQH__
#define __MULTIBOTPRO_SYMBOLCONTEXT_MQH__

//+------------------------------------------------------------------+
//|                                   MultiBotPro_SymbolContext.mqh |
//|                                  Copyright 2026, MetaQuotes Ltd. |
//+------------------------------------------------------------------+

// --- SYMBOL MAPPING HELPERS ---

string NormalizeSymbolLookupValue(string value)
{
   string normalized = value;
   StringTrimLeft(normalized);
   StringTrimRight(normalized);
   StringToUpper(normalized);
   return normalized;
}

bool IsCustomTerminalSymbol(string symbol)
{
   if(symbol == "")
      return false;

   long isCustom = 0;
   if(!SymbolInfoInteger(symbol, SYMBOL_CUSTOM, isCustom))
      return false;

   return (isCustom != 0);
}

bool MBP_IsExternalCustomAnalysisSymbol(const string symbol)
{
   return (IsCustomTerminalSymbol(symbol) && !MBP_OwnsCustomSymbol(symbol));
}

bool MBP_IsSymbolNameSeparator(const ushort ch)
{
   return (ch == '_' || ch == '.' || ch == ' ' || ch == '-' || ch == '/' || ch == '\\');
}

int GetRequestedTradingSymbolMatchRank(string requestedUpper, string candidateUpper)
{
   if(requestedUpper == "" || candidateUpper == "")
      return -1;

   if(candidateUpper == requestedUpper)
      return 0;

   if(StringFind(candidateUpper, requestedUpper) == 0)
      return 1;

   int requestedLen = StringLen(requestedUpper);
   int candidateLen = StringLen(candidateUpper);
   int suffixPos = candidateLen - requestedLen;
   if(suffixPos >= 0 && StringSubstr(candidateUpper, suffixPos, requestedLen) == requestedUpper)
      return 2;

   if(StringFind(candidateUpper, requestedUpper) >= 0)
      return 3;

   return -1;
}

bool ResolveRequestedTradingSymbol(string requestedSymbol, string &resolvedSymbol, bool &usedVariant)
{
   resolvedSymbol = "";
   usedVariant = false;

   string requestedTrimmed = requestedSymbol;
   StringTrimLeft(requestedTrimmed);
   StringTrimRight(requestedTrimmed);
   if(requestedTrimmed == "")
      return false;

   // Exact custom symbols are valid analysis inputs (for example a Renko
   // symbol created by another EA). Keep the requested name intact; callers
   // can derive the execution symbol separately with GetBaseSymbol().
   if(SymbolSelect(requestedTrimmed, true))
     {
      resolvedSymbol = requestedTrimmed;
      return true;
     }

   string requestedUpper = NormalizeSymbolLookupValue(requestedTrimmed);
   string bestCandidate = "";
   string bestCandidateUpper = "";
   int bestRank = 2147483647;
   int bestExtraLength = 2147483647;

   int totalSymbols = SymbolsTotal(false);
   for(int i = 0; i < totalSymbols; i++)
     {
      string candidate = SymbolName(i, false);
      if(candidate == "")
         continue;

      string candidateUpper = NormalizeSymbolLookupValue(candidate);
      int matchRank = GetRequestedTradingSymbolMatchRank(requestedUpper, candidateUpper);
      if(matchRank < 0)
         continue;

      int extraLength = StringLen(candidateUpper) - StringLen(requestedUpper);
      if(extraLength < 0)
         extraLength = 0;

      bool isBetter = false;
      if(matchRank < bestRank)
         isBetter = true;
      else if(matchRank == bestRank && extraLength < bestExtraLength)
         isBetter = true;
      else if(matchRank == bestRank && extraLength == bestExtraLength &&
              (bestCandidateUpper == "" || StringCompare(candidateUpper, bestCandidateUpper) < 0))
         isBetter = true;

      if(!isBetter)
         continue;

      bestCandidate = candidate;
      bestCandidateUpper = candidateUpper;
      bestRank = matchRank;
      bestExtraLength = extraLength;
     }

   if(bestCandidate == "")
      return false;

   if(!SymbolSelect(bestCandidate, true))
      return false;

   resolvedSymbol = bestCandidate;
   usedVariant = (StringCompare(bestCandidate, requestedTrimmed, false) != 0);
   return true;
}

/**
 * Parses the execution symbol from an analysis symbol.
 * Example: "BTCUSD_Renko" -> "BTCUSD", "XAUUSD.m" -> "XAUUSD"
 */
string GetBaseSymbol(string analysisSymbol)
{
   if(analysisSymbol == "")
      return "";

   // For terminal custom symbols, resolve the longest real broker symbol
   // embedded at either end of the custom name. This supports suffixes
   // (ETHUSD_V3, BTCUSD_ATR, EURUSD.raw_Renko) and prefixes (R_EURUSD)
   // without hardcoding a particular external chart producer's naming scheme.
   if(IsCustomTerminalSymbol(analysisSymbol))
   {
      string customUpper = NormalizeSymbolLookupValue(analysisSymbol);
      string bestBase = "";
      int bestLength = 0;
      int total = SymbolsTotal(false);
      for(int i = 0; i < total; i++)
      {
         string candidate = SymbolName(i, false);
         if(candidate == "" || StringCompare(candidate, analysisSymbol, false) == 0)
            continue;
         bool candidateCustom = false;
         if(!SymbolExist(candidate, candidateCustom) || candidateCustom)
            continue;

         string candidateUpper = NormalizeSymbolLookupValue(candidate);
         int pos = StringFind(customUpper, candidateUpper);
         while(pos >= 0)
         {
            int candidateLength = StringLen(candidateUpper);
            int after = pos + candidateLength;
            bool leftBoundary = (pos == 0 || MBP_IsSymbolNameSeparator((ushort)StringGetCharacter(customUpper, pos - 1)));
            bool rightBoundary = (after >= StringLen(customUpper) || MBP_IsSymbolNameSeparator((ushort)StringGetCharacter(customUpper, after)));
            if(leftBoundary && rightBoundary && candidateLength > bestLength)
            {
               bestBase = candidate;
               bestLength = candidateLength;
            }
            pos = StringFind(customUpper, candidateUpper, pos + 1);
         }
      }
      if(bestBase != "")
         return bestBase;

      // Some data providers strip the broker's own suffix from the custom
      // symbol (for example broker ETHUSD.a becomes ETHUSD_V3). Match the
      // longest symbol-like token in the custom name to the start of a real
      // broker symbol, preferring the closest length when several variants
      // share the same root.
      string tokenizedName = customUpper;
      StringReplace(tokenizedName, ".", "_");
      StringReplace(tokenizedName, "-", "_");
      StringReplace(tokenizedName, " ", "_");
      StringReplace(tokenizedName, "/", "_");
      StringReplace(tokenizedName, "\\", "_");
      string nameTokens[];
      int tokenCount = StringSplit(tokenizedName, '_', nameTokens);
      string tokenBase = "";
      int tokenLength = 0;
      int tokenExtra = 2147483647;
      for(int t = 0; t < tokenCount; t++)
      {
         string token = nameTokens[t];
         int len = StringLen(token);
         if(len < 4)
            continue;
         for(int i = 0; i < total; i++)
         {
            string candidate = SymbolName(i, false);
            if(candidate == "")
               continue;
            bool candidateCustom = false;
            if(!SymbolExist(candidate, candidateCustom) || candidateCustom)
               continue;
            string candidateUpper = NormalizeSymbolLookupValue(candidate);
            if(StringFind(candidateUpper, token) != 0)
               continue;
            int extra = StringLen(candidateUpper) - len;
            if(len > tokenLength || (len == tokenLength && extra < tokenExtra))
            {
               tokenBase = candidate;
               tokenLength = len;
               tokenExtra = extra;
            }
         }
      }
      if(tokenBase != "")
         return tokenBase;
   }

   string candidates[];
   string guess = "";
   
   // 1. Try splitting by Dot (Example: "XAUUSD.Renko")
   if(StringSplit(analysisSymbol, '.', candidates) > 1)
   {
      guess = candidates[0];
      if(SymbolSelect(guess, true)) return guess;
   }
   
   // 2. Try splitting by Underscore (Example: "BTCUSD_Renko")
   if(StringSplit(analysisSymbol, '_', candidates) > 1)
   {
      guess = candidates[0];
      if(SymbolSelect(guess, true)) return guess;
   }
   
   // 3. Try splitting by Space
   if(StringSplit(analysisSymbol, ' ', candidates) > 1)
   {
      guess = candidates[0];
      if(SymbolSelect(guess, true)) return guess;
   }

   // 4. Default to original if no match found
   return analysisSymbol; 
}

/**
 * Checks if a symbol is a synthetic/analysis symbol.
 */
bool IsAnalysisSymbol(string symbol)
{
   return (symbol != GetBaseSymbol(symbol));
}

/**
 * Context tracker for active trading symbols.
 */
struct SBP_SymbolStats
{
   string   symbol;
   double   lastAsk;
   double   lastBid;
   ulong    lastTickMs;
   bool     isLive;
};

#endif // __MULTIBOTPRO_SYMBOLCONTEXT_MQH__

