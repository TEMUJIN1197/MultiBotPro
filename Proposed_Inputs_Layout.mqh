//+------------------------------------------------------------------+
//|                                        Proposed_Inputs_Layout.mqh |
//|     Proposed Reorganized Input Layout for MultiBotPro (Reference) |
//+------------------------------------------------------------------+
//
// PURPOSE:
//   Standalone design proposal reorganizing all 380 `input` parameters from
//   MultiBotPro.mq5 into 16 intuitive, sequentially numbered groups (`01`..`16`)
//   with clear `sinput` subgroup dividers and human-readable display comments.
//
// IMPORTANT:
//   - MultiBotPro.mq5 now uses this input ordering directly.
//   - Input types and identifiers remain stable; defaults reflect the user-provided
//     settings file so the EA and its supplied presets start with matching values.
//
// KEY ORGANIZATIONAL IMPROVEMENTS:
//   1. Logical top-to-bottom setup flow: License & Core Modes -> Markets ->
//      Strategies -> Sizing -> SL/TP/Trailing -> Stacking -> Grid -> Zone ->
//      Pruning -> Schedule/News -> Breakers -> Master -> Slave -> Price Engine ->
//      Visuals -> Alerts/Logging/System.
//   2. Master & Slave Hedge Bridge settings are placed back-to-back (12 & 13).
//   3. All Visuals (Dashboard, Box lines, News lines/tint, MA & VWAP overlays)
//      are consolidated into one section (15).
//   4. Untangled Recovery, Grid, Zone, Stacking, Fractal Grid, and Trailing
//      inputs, with clear mode-applicability labels in comments.
//   5. Clarified shared/unused inputs:
//      - `ATR_Timeframe` & `ATR_Period` are shared across SL, TP, Trailing,
//        Grid, Zone, and Stacking (grouped explicitly under Shared ATR Reference).
//      - `TrailBox_Levels` & `TrailBox_StepLevels` are currently unused in code
//        (box trailing derives levels from `TrailATR_Multiplier * 0.5` and
//        `TrailATR_Update * 0.5`), flagged clearly in their comments.
//
//+------------------------------------------------------------------+

// ============================================================================
// === 01. License & Core Mode ===
// ============================================================================
input group "=== 01. License & Core Mode ==="

sinput string DIV_LICENSE = "--- License ---";
input string InpLicenseKey = "testkey1"; // License key

sinput string DIV_CORE_MODES = "--- Operating Modes ---";
input ENUM_BOT_MODE BotSystemMode = BOT_MODE_STANDALONE; // Bridge role: Standalone, Master, or Slave
input ENUM_OP_MODE OperationMode = MODE_MIXED; // Trade control: Bot auto, Manual semi-auto, or Mixed
input ENUM_RISK_MODE RiskMode = RISK_MODE_GRID; // Exit/recovery mode: Normal SL/TP, Grid, or Zone Recovery
input bool ReverseStrategy = false; // Invert entry signals (Buy <-> Sell)

sinput string DIV_TRADE_IDENTITY = "--- Trade Identity & Execution ---";
input int    MagicNumber = 12345; // Base EA magic number (workers add offset)
input string TradeComment = "MultiBotPro"; // Order comment prefix (used for basket/grid/stack tags)
input int    Slippage = 3; // Max order slippage (points)


// ============================================================================
// === 02. Markets, Timeframes & Multi-Basket ===
// ============================================================================
input group "=== 02. Markets, Timeframes & Multi-Basket ==="

sinput string DIV_SYMBOLS = "--- Traded Symbols ---";
input string ManualSymbols = "AUDNZD,CHFJPY,EURGBP,USDCAD"; // Comma-separated symbols to trade
input bool   TradeAllMarketWatch = false; // Trade all symbols in Market Watch
input bool   UseChartSymbol = false; // Include the chart symbol where the EA is attached
input string ExcludeSymbols = ""; // Comma-separated symbols to ignore

sinput string DIV_TIMEFRAMES = "--- Signal Timeframes ---";
input bool UseM1 = true; // Analyze M1 timeframe
input bool UseM3 = false; // Analyze M3 timeframe
input bool UseM15 = true; // Analyze M15 timeframe
input bool UseH1 = false; // Analyze H1 timeframe
input bool UseH4 = false; // Analyze H4 timeframe
input bool UseD1 = false; // Analyze D1 timeframe
input bool UseW1 = false; // Analyze W1 timeframe

sinput string DIV_SIGNAL_TIMING = "--- Signal Cadence ---";
input bool InpProcessSignalsPerBar = true; // Evaluate entry signals once per closed bar (false = every tick)

sinput string DIV_MULTI_BASKET = "--- Multi-Basket Controls ---";
input bool   InpEnableMultiBaskets = true; // Allow multiple concurrent baskets per symbol
input int    InpMaxBasketsPerSymbol = 3; // Max simultaneous baskets per symbol
input double InpMinBasketDistanceATR = 5.0; // Min price distance between baskets (x ATR)
input bool   InpAllowOppositeDirectionBaskets = false; // Allow simultaneous Buy and Sell baskets on same symbol


// ============================================================================
// === 03. Entry Strategies & Filters ===
// ============================================================================
input group "=== 03. Entry Strategies & Filters ==="

sinput string DIV_MA_1 = "--- Moving Average 1 (Fastest) ---";
input ENUM_MY_MA_SOURCE MA1_Source = MY_SRC_CLOSE; // MA1 price source
input int               MA1_Period = 5; // MA1 period (bars)
input ENUM_MY_MA_METHOD MA1_Method = MY_MODE_EMA; // MA1 smoothing method

sinput string DIV_MA_2 = "--- Moving Average 2 ---";
input ENUM_MY_MA_SOURCE MA2_Source = MY_SRC_CLOSE; // MA2 price source
input int               MA2_Period = 10; // MA2 period (bars)
input ENUM_MY_MA_METHOD MA2_Method = MY_MODE_EMA; // MA2 smoothing method

sinput string DIV_MA_3 = "--- Moving Average 3 ---";
input ENUM_MY_MA_SOURCE MA3_Source = MY_SRC_CLOSE; // MA3 price source
input int               MA3_Period = 20; // MA3 period (bars)
input ENUM_MY_MA_METHOD MA3_Method = MY_MODE_EMA; // MA3 smoothing method

sinput string DIV_MA_4 = "--- Moving Average 4 ---";
input ENUM_MY_MA_SOURCE MA4_Source = MY_SRC_CLOSE; // MA4 price source
input int               MA4_Period = 50; // MA4 period (bars)
input ENUM_MY_MA_METHOD MA4_Method = MY_MODE_EMA; // MA4 smoothing method

sinput string DIV_MA_5 = "--- Moving Average 5 (Trend) ---";
input ENUM_MY_MA_SOURCE MA5_Source = MY_SRC_CLOSE; // MA5 price source
input int               MA5_Period = 200; // MA5 period (bars)
input ENUM_MY_MA_METHOD MA5_Method = MY_MODE_EMA; // MA5 smoothing method

sinput string DIV_VWAP_MAIN = "--- VWAP Entry & Confirmation ---";
input bool UseVWAP = false; // Enable VWAP-based entry signals
input bool RequireVWAPConfirmation = true; // Require MA signals to align with VWAP bias

sinput string DIV_VWAP_CONT = "--- Continuous VWAP (VWAP1) ---";
input bool               UseVWAP1 = true; // Enable continuous resetting VWAP
input ENUM_APPLIED_PRICE VWAP1_PriceSource = PRICE_WEIGHTED; // Continuous VWAP price source
input int                VWAP1_ResetHour = 18; // Daily reset hour (New York time)
input int                VWAP1_ResetMinute = 0; // Daily reset minute (New York time)

sinput string DIV_VWAP_ANCH = "--- Anchored High/Low VWAP (VWAP2) ---";
input bool               UseVWAP2 = true; // Enable day high/low anchored VWAP bands
input ENUM_APPLIED_PRICE VH_Source = PRICE_LOW; // High-anchor VWAP price source
input ENUM_APPLIED_PRICE VL_Source = PRICE_MEDIAN; // Low-anchor VWAP price source

sinput string DIV_VWAP_SESS = "--- Session VWAP (VWAP3) ---";
input bool               UseVWAP3 = false; // Enable session-start anchored VWAP
input ENUM_APPLIED_PRICE VWAP3_PriceSource = PRICE_WEIGHTED; // Session VWAP price source
input int                VWAP3_StartHour = 9; // Session start hour (New York time)
input int                VWAP3_StartMinute = 30; // Session start minute (New York time)

sinput string DIV_OR_REVERSAL = "--- Opening Range Reversal ---";
input bool            UseORReversal = false; // Use Opening Range Reversal instead of MA/VWAP entries
input ENUM_TIMEFRAMES OR_EntryTF = PERIOD_M5; // Entry candle timeframe for OR breakout/reversal
input int             OR_StartHour = 9; // Opening range start hour (New York time)
input int             OR_StartMinute = 30; // Opening range start minute (New York time)
input int             OR_WindowMinutes = 60; // Active OR trading window length (minutes)
input double          OR_ATR_Threshold = 0.2; // Min opening range size vs Daily ATR (x ATR)

sinput string DIV_ADX = "--- ADX Trend Strength Filter ---";
input bool   UseADX = false; // Filter entries by ADX trend strength
input int    ADX_Period = 14; // ADX calculation period (bars)
input double ADX_MinLevel = 25.0; // ADX threshold level
input bool   ADX_TradeAbove = true; // True = require ADX above threshold (trending); False = below (ranging)

sinput string DIV_MACRO = "--- Currency Strength Matrix ---";
input bool   UseCurrencyStrength = false; // Filter FX entries by relative currency strength
input double CurrencyStrengthDelta = 5.0; // Min strength difference between base and quote currencies

sinput string DIV_BOX_TREND = "--- Box Structure Trend Filter ---";
input bool UseBoxTrendFilter = false; // Require multi-timeframe swing box trend alignment
input int  BoxTrend_TFs_Count = 2; // Number of active timeframes that must align
input bool BoxTrend_ReqBreakout = false; // Also require a fresh box breakout on the lowest active TF


// ============================================================================
// === 04. Position Sizing & Order Safety ===
// ============================================================================
input group "=== 04. Position Sizing & Order Safety ==="

sinput string DIV_BASE_RISK = "--- Base Lot Sizing (Normal Mode) ---";
input ENUM_RISK_TYPE RiskType = RISK_FIXED_MONEY; // Normal-mode lot sizing method
input double RiskPercent = 2.0; // Risk per trade (% of balance/equity, when RiskType = Percent)
input double RiskMoney = 50.0; // Risk per trade in account currency (when RiskType = Fixed Money)
input double FixedLot = 0.01; // Fixed lot size (when RiskType = Fixed Lot)

sinput string DIV_DYN_STAKE = "--- Dynamic Equity Staking ---";
input bool   UseDynamicStake = false; // Scale lot multiplier up/down as equity changes from baseline
input double EquityThreshold = 2.0; // Equity change step (%) to trigger multiplier adjustment
input double StakeMultiplier = 2.0; // Growth multiplier applied per equity threshold step
input double MaxStakeMultiplier = 20.0; // Upper cap on dynamic stake multiplier
input double lotCap = 50.0; // Max lot cap multiplier applied to base sizing

sinput string DIV_SAFETY_CAPS = "--- Order & Spread Safety Caps ---";
input double MaxLotSizePerTrade = 50.0; // Max volume per single broker ticket (larger orders split)
input int    MaxSplitTrades = 10; // Max split tickets allowed for one logical order
input double MaxSpreadATR = 0.5; // Max allowed spread relative to ATR (0 = spread filter off)


// ============================================================================
// === 05. Stop Loss, Take Profit & Trailing ===
// ============================================================================
input group "=== 05. Stop Loss, Take Profit & Trailing ==="

sinput string DIV_SHARED_ATR = "--- Shared ATR Reference (SL/TP/Trail/Grid/Zone/Stack) ---";
input ENUM_TIMEFRAMES ATR_Timeframe = PERIOD_M1; // Shared ATR timeframe used across stops, trailing, grid, zone, and stacking
input int             ATR_Period = 100; // Shared ATR period (bars)

sinput string DIV_SL_MAIN = "--- Initial Stop Loss (Normal Mode) ---";
input ENUM_SL_TYPE          StopLossType = SL_ATR; // Initial SL method (Normal mode)
input double                ATR_Multiplier = 5.0; // ATR stop-loss distance (x ATR, when StopLossType = ATR)
input int                   Box_Lookback = 2; // Swing pivot lookback bars per side (Box SL & visuals)
input int                   Box_SL_Levels = 2; // Number of recent swing levels scanned for Box SL
input ENUM_BOX_BREAKOUT_SRC BoxBreakoutMethod = BOX_BREAK_HIGHLOW; // Price source for swing box levels (Close vs High/Low wicks)
input int                   MA_SL_Period = 20; // Moving average SL period (when StopLossType = MA)
input ENUM_MY_MA_METHOD     MA_SL_Method = MY_MODE_EMA; // Moving average SL smoothing method
input ENUM_MY_MA_SOURCE     MA_SL_Source = MY_SRC_CLOSE; // Moving average SL price source

sinput string DIV_TP = "--- Initial Take Profit (Normal Mode) ---";
input ENUM_TP_TYPE TakeProfitType = TP_ATR; // Initial TP method (Normal mode; hidden if trailing is on)
input double       TP_ATR_Multiplier = 5.0; // ATR take-profit distance (x ATR, when TakeProfitType = ATR)
input double       TP_Ratio = 1.5; // Reward-to-risk ratio vs SL (when TakeProfitType = R/R)
input double       FixedTP = 100.0; // Fixed take-profit distance in points (when TakeProfitType = Fixed)

sinput string DIV_TRAIL_STOP = "--- Trailing Stop (Normal & Grid/Zone Phase 2) ---";
input bool            UseTrailing = true; // Enable trailing stop (Normal mode + Grid/Zone Phase 2)
input ENUM_TRAIL_TYPE TrailType = TRAIL_ATR; // Trailing model (Grid/Zone Phase 2 supports ATR or Box; Normal adds Points)
input ENUM_LOCK_TRAIL LockTrail = LOCK_TRAIL_TP_HIT; // Normal mode only: delay trailing until Break-Even or TP is reached
input double          TrailATR_Multiplier = 1.2; // ATR trail distance (also hard floor for progressive stack trail)
input double          TrailATR_Update = 3.6; // Min favorable ATR move per trail update (also starting gap if progressive)
input double          TrailPoints = 500.0; // Normal mode only: trail distance in points (when TrailType = Points)
input double          TrailPointsStep = 250.0; // Normal mode only: min favorable move in points per update (TrailType = Points)
input int             TrailBox_Levels = 2; // [Currently unused] Box trail derives lookback from TrailATR_Multiplier * 0.5
input int             TrailBox_StepLevels = 1; // [Currently unused] Box trail derives step from TrailATR_Update * 0.5


// ============================================================================
// === 06. Stacking (Pyramiding Winners) ===
// ============================================================================
input group "=== 06. Stacking (Pyramiding Winners) ==="

sinput string DIV_STACK_CORE = "--- Stack Trigger & Spacing ---";
input bool   StackMode = true; // Pyramid extra trades into winning trends (Normal + Grid/Zone Phase 2)
input int    StackStart = 1; // Profitable SL moves required before opening first stack
input bool   UseStackMinSpacing = true; // Gate each stack by minimum favorable travel from previous fill
input double StackMinSpacingATR = 3.0; // Min favorable distance from last fill (x ATR; or rounded x 0.5 box levels)

sinput string DIV_STACK_LOTS = "--- Stack Lot Progression ---";
input double StackInitial = 1.0; // 1st stack lot as multiple of Master/initial basket lot
input double StackBoost = 0.25; // Growth per later stack (0.25 = multiply previous stack lot by 1.25)
input double MinStackMultiplier = 0.1; // Min stack lot relative to initial basket lot
input double MaxStackMultiplier = 64.0; // Max stack lot relative to initial basket lot

sinput string DIV_STACK_TRAIL = "--- Progressive Trail Tightening (Grid/Zone Phase 2) ---";
input bool UseProgressiveStackTrail = false; // Tighten Phase 2 basket trail distance by 25% per stack
input int  StackTrailTightenStartLevel = 3; // First stack level where Phase 2 trail begins tightening


// ============================================================================
// === 07. Grid Recovery Mode ===
// ============================================================================
input group "=== 07. Grid Recovery Mode ==="

sinput string DIV_GRID_CORE = "--- Grid Strategy & Phase 1->2 Transition ---";
input ENUM_GRID_STRATEGY      GridStrategy = GRID_STRAT_CONSERVATIVE; // Grid math: Conservative (fixed mult) or Aggressive (retracement target)
input bool                    GridCloseOnTP = false; // Close entire grid at Phase 1 target (false = lock SL & trail in Phase 2)
input ENUM_TARGET_PROFIT_TYPE GridTargetType = TARGET_PROFIT_ATR; // Phase 1 multi-trade target basis (Dollars or ATR)
input double                  GridTP_Amount = 5.0; // Target profit ($) for multi-leg grid & aggressive recovery math
input double                  GridTargetATR = 1.0; // Favorable move target (x ATR) when GridTargetType = ATR
input bool                    UseDynamicProfitScaling = true; // Multiply dollar target by grid level count
input double                  GridImpulseATR = 2.0; // Single-leg Phase 1 impulse target (x ATR) when GridTargetType = Dollars
input ENUM_GRID_DISTANCE_TYPE GridTransitionType = GRID_DIST_ATR; // Unit for Phase 1->2 confirmation buffer (ATR or Points)
input double                  GridTransitionDist = 1.0; // Extra favorable buffer past target before locking Phase 2 SL

sinput string DIV_GRID_LOTS = "--- Grid Opening Leg Lot Sizing ---";
input bool           UseGridLotPerEquity = false; // Size opening grid leg proportionally to account balance
input double         GridLot_Per_Equity_Size = 0.01; // Lot chunk per balance step (when UseGridLotPerEquity = true)
input double         GridLot_Per_Equity_Step = 10000.0; // Account balance step size (when UseGridLotPerEquity = true)
input ENUM_RISK_TYPE GridRiskType = RISK_FIXED_MONEY; // Fallback/standard grid leg sizing model (when Lot-Per-Equity is off)
input double         GridRiskMoney = 10.0; // Money risk per opening grid leg (when GridRiskType = Fixed Money)
input double         GridRiskPercent = 0.2; // Risk % per opening grid leg (when GridRiskType = Percent)
input double         GridFixedLot = 0.01; // Fixed opening grid lot (when GridRiskType = Fixed Lot)

sinput string DIV_GRID_DIST = "--- Grid Level Spacing & Caps ---";
input ENUM_GRID_DISTANCE_TYPE GridDistanceType = GRID_DIST_ATR; // Unit for spacing between grid levels (ATR or Points)
input double                  GridDistance = 5.0; // Base distance between grid legs (ATR multiple or points)
input double                  GridMultiplier = 1.5; // Spacing growth multiplier per level
input int                     GridDistanceStartLevel = 3; // First grid level where spacing multiplier applies
input double                  MinGridDistance = 20.0; // Hard floor for grid spacing (points)
input int                     MaxGridDistanceATRPeriod = 14; // Daily (D1) ATR period used solely for max spacing cap
input double                  MaxGridDistanceDailyATR = 5.0; // Max grid spacing cap (x D1 ATR; 0 = uncapped)

sinput string DIV_GRID_AGGR = "--- Aggressive Grid Recovery Target ---";
input ENUM_GRID_DISTANCE_TYPE GridAggressiveDistType = GRID_DIST_ATR; // Unit for aggressive recovery retracement target
input double                  GridAggressiveRecovDist = 4.0; // Assumed retracement distance solved by aggressive lot sizing
input double                  GridAggressiveRecovMult = 1.2; // Multiplier applied to aggressive recovery distance per level

sinput string DIV_GRID_CONS = "--- Conservative Grid Progression & Stake Cap ---";
input double GridStakeMultiplier = 1.25; // Lot multiplier per level (Conservative grid)
input int    GridStakeStartLevel = 1; // First grid level where stake multiplier applies
input double GridMaxStake = 0.0; // Hard lot cap per grid/stack leg (0 = no cap)

sinput string DIV_FRACTAL_GRID = "--- Fractal Elastic Grid (Hurst Volatility) ---";
input bool   InpUseFractalGrid = false; // Dynamically stretch/contract grid spacing using Hurst exponent
input int    InpHurstPeriod = 30; // Hurst exponent lookback (bars)
input double InpHurstTrendingThreshold = 0.6; // Hurst above this = trending regime (stretches spacing)
input double InpHurstRangingThreshold = 0.4; // Hurst below this = ranging regime (contracts spacing)
input double InpHurstStretchMult = 1.5; // Grid distance multiplier when market is trending
input double InpHurstContractMult = 0.8; // Grid distance multiplier when market is ranging


// ============================================================================
// === 08. Zone Recovery Mode ===
// ============================================================================
input group "=== 08. Zone Recovery Mode ==="

sinput string DIV_ZONE_GEOM = "--- Zone Boundaries & Target Geometry ---";
input ENUM_ZONE_GAP_TYPE ZoneGapType = ZONE_GAP_ATR; // Unit for hedge zone width (ATR or Points)
input double             ZoneGapATR = 5.0; // Zone width between Buy and Sell triggers (x ATR)
input double             ZoneGapPoints = 50.0; // Zone width in points (when ZoneGapType = Points)
input double             ZoneTargetMult = 2.0; // Assumed breakout distance (x zone gap) used to solve hedge lots

sinput string DIV_ZONE_TARGET = "--- Zone Profit Target & Phase 1->2 Transition ---";
input bool                    ZoneCloseOnTP = false; // Close zone basket at target (false = lock common exit & trail Phase 2)
input ENUM_TARGET_PROFIT_TYPE ZoneTargetType = TARGET_PROFIT_DOLLARS; // Multi-hedge Phase 1 target basis (Dollars or ATR)
input double                  ZoneTP_Amount = 2.0; // Target profit ($) for multi-leg zone & hedge lot solver
input double                  ZoneTargetATR = 1.0; // Favorable move target (x ATR) when ZoneTargetType = ATR
input double                  ZoneImpulseATR = 2.0; // Single-leg Phase 1 impulse target (x ATR) when ZoneTargetType = Dollars
input double                  ZoneTransitionDist = 2.0; // Extra favorable buffer (x ATR) past target before locking Phase 2


// ============================================================================
// === 09. Pruning & Loss Debt Recovery ===
// ============================================================================
input group "=== 09. Pruning & Loss Debt Recovery ==="

sinput string DIV_PRUNE_CORE = "--- FIFO Pruning & Debt Recovery Bank ---";
input bool               UseGridPruning = false; // Close oldest/all legs when Grid/Zone depth exceeds PruningLevel
input ENUM_PRUNING_STYLE PruningStyle = PRUNING_SOFT; // Soft = close oldest leg (FIFO); Hard = close entire sequence
input int                PruningLevel = 5; // Sequence leg count threshold that triggers pruning
input bool               UsePruningRecovery = false; // Bank pruned/closed losses and add recovery target to later cycles
input double             PruningRecovPercent = 25.0; // Share (%) of banked debt targeted per recovery cycle


// ============================================================================
// === 10. Sessions, Schedule & News Filter ===
// ============================================================================
input group "=== 10. Sessions, Schedule & News Filter ==="

sinput string DIV_TIMEZONE = "--- Clock & Timezone Calibration ---";
input int InpServerGMTOffset = 2; // Fallback broker server UTC offset (hours, used if auto-detect fails)
input int InpNYManualShift = 0; // Manual New York time shift (hours) for VWAP/OR/session clocks

sinput string DIV_SESSION_MAIN = "--- Trading Sessions ---";
input bool UseTimeFilter = false; // Restrict new entries to configured trading sessions
input bool CloseTradesOnSessionExit = false; // Close open positions when active session ends

sinput string DIV_SESS_1 = "--- Session 1 ---";
input bool UseSession1 = true; // Enable trading Session 1
input int  Session1_StartHour = 8; // Session 1 start hour
input int  Session1_StartMinute = 0; // Session 1 start minute
input int  Session1_EndHour = 12; // Session 1 end hour
input int  Session1_EndMinute = 0; // Session 1 end minute

sinput string DIV_SESS_2 = "--- Session 2 ---";
input bool UseSession2 = false; // Enable trading Session 2
input int  Session2_StartHour = 13; // Session 2 start hour
input int  Session2_StartMinute = 0; // Session 2 start minute
input int  Session2_EndHour = 16; // Session 2 end hour
input int  Session2_EndMinute = 0; // Session 2 end minute

sinput string DIV_SESS_3 = "--- Session 3 ---";
input bool UseSession3 = false; // Enable trading Session 3
input int  Session3_StartHour = 19; // Session 3 start hour
input int  Session3_StartMinute = 0; // Session 3 start minute
input int  Session3_EndHour = 23; // Session 3 end hour
input int  Session3_EndMinute = 0; // Session 3 end minute

sinput string DIV_DAYS = "--- Allowed Trading Days ---";
input bool TradeMonday = true; // Allow trading on Monday
input bool TradeTuesday = true; // Allow trading on Tuesday
input bool TradeWednesday = true; // Allow trading on Wednesday
input bool TradeThursday = true; // Allow trading on Thursday
input bool TradeFriday = true; // Allow trading on Friday
input bool TradeSaturday = true; // Allow trading on Saturday
input bool TradeSunday = true; // Allow trading on Sunday

sinput string DIV_HARD_STOPS = "--- Scheduled Hard-Stop Windows ---";
input bool ClosePositionsAtBlockStart = false; // Flatten positions as soon as a hard-stop block begins
input bool UseCloseBlock = false; // Enable daily hard-stop blackout window
input bool HideSLTPDuringCloseBlock = false; // Suppress broker SL/TP modifications & closes during daily block
input int  CloseBlock_StartHour = 16; // Daily block start hour
input int  CloseBlock_StartMinute = 30; // Daily block start minute
input int  CloseBlock_EndHour = 18; // Daily block end hour
input int  CloseBlock_EndMinute = 0; // Daily block end minute
input bool UseFridayHardStop = false; // Enable Friday-specific blackout window
input int  FridayStop_StartHour = 16; // Friday block start hour
input int  FridayStop_StartMinute = 30; // Friday block start minute
input int  FridayStop_EndHour = 18; // Friday block end hour
input int  FridayStop_EndMinute = 0; // Friday block end minute

sinput string DIV_NEWS_MAIN = "--- Economic Calendar Filter ---";
input bool UseNewsFilter = true; // Pause new entries around economic calendar events
input bool NewsIncludeHigh = true; // Block around high-impact events
input bool NewsIncludeMedium = true; // Block around medium-impact events
input bool NewsIncludeLow = false; // Block around low-impact events
input bool NewsIncludeHolidays = true; // Block around bank/market holidays
input bool NewsFilterSymbolCurrency = true; // Filter events to only currencies in the traded symbol
input int  NewsMinutesBefore = 5; // Minutes before news event to block entries
input int  NewsMinutesAfter = 5; // Minutes after news event before resuming entries
input bool CloseOnNews = false; // Close open positions when a filtered news window starts


// ============================================================================
// === 11. Account Limits & Circuit Breakers ===
// ============================================================================
input group "=== 11. Account Limits & Circuit Breakers ==="

sinput string DIV_MONEY_LIMITS = "--- Hard Money & Equity Limits ---";
input double                  GlobalTP_Amount = 0.0; // Floating profit ($) across bot trades to close all (0 = off)
input double                  GlobalSL_Amount = 0.0; // Floating loss ($) across bot trades to close all (0 = off)
input bool                    UseAccountLimits = true; // Enable % equity profit/loss circuit breakers
input double                  AccountProfitLimitPct = 10.0; // Close all & stop/cooldown when equity rises by (%)
input double                  AccountLossLimitPct = 1.0; // Close & stop/cooldown when equity drops by (%)
input ENUM_ACCOUNT_LOSS_SCOPE AccountLossScope = ACCOUNT_LOSS_PER_SYMBOL; // Evaluate loss cap account-wide or per symbol
input bool                    RestartAfterLimit = true; // Automatically resume after cooldown when a limit is hit
input int                     AccountLimitCooldownMinutes = 2; // Cooldown duration (minutes) before restarting

sinput string DIV_PERF_FILTER = "--- Trade Count & Performance Breakers ---";
input ENUM_FILTER_RESET FilterResetMode = FILTER_RESET_DAILY; // When win/loss/streak counters reset (Daily or Session)
input int               Filter_MaxOpenTrades = 0; // Max concurrent open trades allowed (0 = unlimited)
input bool              Filter_GlobalTradeCount = true; // Count max open trades across whole account vs per symbol
input bool              InpGridZoneRecycleSmallestAtMaxTrades = false; // Grid/Zone: close smallest trade to free a slot at max trades
input int               Filter_MaxWins = 0; // Stop trading after N wins in period (0 = off)
input int               Filter_MaxLosses = 0; // Stop trading after N losses in period (0 = off)
input int               Filter_MaxWinStreak = 0; // Stop trading after N consecutive wins (0 = off)
input int               Filter_MaxLossStreak = 0; // Stop trading after N consecutive losses (0 = off)
input double            Filter_MaxPctLoss = 0.0; // Stop trading if session drawdown reaches % (0 = off)
input double            Filter_MaxPctGain = 0.0; // Stop trading if session gain reaches % (0 = off)
input int               Filter_BlockWins = 0; // Max wins allowed per trading block/window (0 = off)
input int               Filter_BlockLosses = 0; // Max losses allowed per trading block/window (0 = off)

sinput string DIV_VELOCITY_PAUSE = "--- Tick Velocity Pause ---";
input bool InpUseVelocityPause = true; // Pause new entries during extreme tick bursts
input int  InpVelocityTicksPerSec = 80; // Tick rate threshold (ticks/sec) that triggers pause
input int  InpVelocityPauseSeconds = 10; // Pause duration (seconds) after a velocity spike


// ============================================================================
// === 12. Hedge Bridge: Master Settings ===
// ============================================================================
input group "=== 12. Hedge Bridge: Master Settings ==="

sinput string DIV_BRIDGE_COMMS = "--- Master Channel & IPC Bridge ---";
input string InpHedgeChannel = "HEDGE_A"; // Shared bridge channel ID (must match Slave_InpChannelName)
input string InpSignalPrefix = "Signal"; // File prefix for legacy file-based signal queue
input bool   InpV3_EnableSQLiteBridge = true; // Use SQLite IPC database for Master<->Slave communication
input string InpV3_SQLitePath = "MultiBotPro_v3.db"; // Shared SQLite database filename (Common Files)
input bool   InpV3_AsyncHandshake = true; // Non-blocking async Slave approval handshake before entry
input int    InpV3_HandshakeTimeoutMs = 3000; // Max wait for Slave proposal approval (ms)
input int    InpV3_HandshakePollMs = 100; // Polling interval while waiting for Slave reply (ms)
input int    InpV3_AsyncExecTimeoutSec = 5; // Timeout for async execution completion (seconds)
input int    InpV3_PauseCooldownMinutes = 2; // Cooldown after bridge stop/pause event (minutes)
input int    InpV3_SpreadCheckMs = 1000; // Spread check cadence on Master bridge (ms)
input int    InpV3_HeartbeatIntervalMs = 1000; // Master state publish interval to Slave (ms)
input int    InpSlaveMirrorGraceSec = 60; // Grace window (s) for Slave mirror reconciliation before alerting

sinput string DIV_HEDGE_MAIN = "--- Master Account Drawdown & Target Limits ---";
input ENUM_RISK_MODE_MASTER InpMasterRiskMode = RISK_TRAILING; // Master risk mode: Static drawdown or Trailing max loss
input double                InpStartingBalance = 5000.0; // Reference starting balance for risk % math (0 = auto equity)
input double                InpMasterRisk = 1000.0; // Max Master risk ($) when InpMasterRiskMode = Static
input double                InpTrailPercent = 10.0; // Max Master risk (% of starting base) when InpMasterRiskMode = Trailing
input ENUM_TRAIL_BASE       InpTrailBase = TRAIL_EQUITY; // Trailing high-water mark basis (Balance, Equity, or Max)
input double                InpMasterTargetProfit = 800.0; // Master account target profit ($)
input double                InpMasterDailyLoss = 300.0; // Master daily loss limit ($)
input double                InpMasterDailyProfit = 400.0; // Master daily profit target ($)
input double                InpSlaveGain = 100.0; // Target Slave account hedge gain ($) used for Slave lot ratio

sinput string DIV_SMART_HEDGE = "--- Smart Hedge Auto-Release ---";
input bool InpEnableSmartHedge = false; // Close/release Slave hedge after 2nd protected SL move on Master


// ============================================================================
// === 13. Hedge Bridge: Slave Settings ===
// ============================================================================
input group "=== 13. Hedge Bridge: Slave Settings ==="

sinput string DIV_SLAVE_CORE = "--- Slave Channel, Identity & Clock ---";
input string Slave_InpChannelName = "HEDGE_A"; // Shared bridge channel ID (must match Master InpHedgeChannel)
input string Slave_InpSymbolMap = ""; // Symbol translation map (e.g. "USTEC=NAS100,EURUSD=EURUSD.pro")
input long   Slave_InpSlaveMagic = 123456; // Magic number for Slave hedge orders
input int    Slave_InpHeartbeat = 250; // Slave timer cadence (ms, clamped >= 100ms)
input int    Slave_FailsafeTimeoutSeconds = 30; // Stale Master heartbeat failsafe timeout (seconds)
input int    Slave_InpNYManualShift = 2; // Slave New York timezone shift (hours)

sinput string DIV_SLAVE_SQLITE = "--- Slave IPC Bridge ---";
input bool   Slave_InpV3_EnableSQLiteBridge = true; // Read Master signals/state via SQLite bridge
input bool   Slave_InpV3_EnableFileFallback = true; // Fall back to Common/Files binary IPC if SQLite unavailable
input string Slave_InpV3_SQLitePath = "MultiBotPro_v3.db"; // SQLite bridge database filename (must match Master)

sinput string DIV_SLAVE_HEDGE = "--- Slave Hedge Sizing & Symbol Limits ---";
input double Slave_InpEstCommCost = 8.0; // Estimated round-trip commission per lot ($) factored into Slave sizing
input int    Slave_InpMaxConcurrentSymbols = 0; // Max simultaneously hedged symbols on Slave (0 = unlimited)
input bool   Slave_InpEnableLateStageSingleSymbolLock = false; // Restrict Slave to a single active symbol near account limits


// ============================================================================
// === 14. Price Engine & Synthetic Charts ===
// ============================================================================
input group "=== 14. Price Engine & Synthetic Charts ==="

sinput string DIV_DATA_ENGINE = "--- Price Feed Mode ---";
input ENUM_MBP_DATA_MODE InpDataMode = MBP_DATA_LIVE; // Live broker bars, Heiken Ashi, or custom-time bars
input int                InpSyntheticPumpIntervalMs = 100; // Synthetic tick-replay pump cadence (ms, 0 = every cycle)

sinput string DIV_DATA_CUSTOM_TIME = "--- Custom Time Bars ---";
input int    InpCustomTimeValue = 45; // Custom bar duration value
input bool   InpCustomTimeUseSeconds = true; // Interpret InpCustomTimeValue as seconds (false = minutes)
input int    InpCustomTimeHistoryDays = 5; // Days of history to build for custom-time charts
input string InpCustomTimeSuffix = "CT"; // Custom symbol suffix for custom-time charts

sinput string DIV_DATA_HEIKEN_ASHI = "--- Heiken Ashi ---";
input string InpHeikenAshiSuffix = "HA"; // Custom symbol suffix for Heiken Ashi charts
input int    InpHeikenAshiHistoryDays = 5; // Days of history to build for Heiken Ashi charts


// ============================================================================
// === 15. Visuals, Dashboard & Chart Overlays ===
// ============================================================================
input group "=== 15. Visuals, Dashboard & Chart Overlays ==="

sinput string DIV_DASHBOARD = "--- Dashboard & Visual Refresh ---";
input bool ShowDashboard = true; // Display the interactive EA dashboard on chart
input bool InpShowWorkerPanels = false; // Show panels on spawned coordinator worker charts
input bool InpLiveDragging = true; // Move the full panel live while dragging
input bool InpOpaquePanel = true; // Make panel opaque so chart objects behind it don't bleed through
input bool InpRefreshVisualsPerBar = true; // Refresh overlays, box levels, and visuals once per bar (saves CPU)

sinput string DIV_BOX_VISUALS = "--- Swing Box Lines ---";
input bool            ShowBoxLines = true; // Draw swing high/low box lines on the chart
input int             BoxLines_History = 2000; // Max historical bars scanned when drawing box lines
input color           BoxLines_ColorHigh = 32768; // Upper swing box line color
input color           BoxLines_ColorLow = 255; // Lower swing box line color
input int             BoxLines_Width = 1; // Swing box line width
input ENUM_LINE_STYLE BoxLines_Style = STYLE_DASHDOTDOT; // Swing box line style

sinput string DIV_NEWS_VISUAL = "--- News Chart Visuals ---";
input bool            ShowNewsLines = true; // Draw vertical event lines for economic news
input color           NewsColorHigh = 255; // High-impact news line color
input color           NewsColorMed = 42495; // Medium-impact news line color
input color           NewsColorLow = 65535; // Low-impact news line color
input color           NewsColorHoliday = 16777215; // Bank holiday line color
input ENUM_LINE_STYLE NewsLineStyle = STYLE_DASHDOTDOT; // News vertical line style
input bool            NewsWindowColorEnable = true; // Shade chart background during active news pause window
input color           NewsWindowColor = 16711935; // News blackout window shading color

sinput string DIV_OVERLAY_GENERAL = "--- Indicator Overlays: General & Labels ---";
input bool InpShowIndicatorOverlay = false; // Master toggle for MA and VWAP chart overlays
input bool InpOverlayUseChartSymbol = true; // Draw overlays using current chart symbol instead of focus symbol
input bool InpShowIndicatorOverlayLabels = true; // Show text labels next to overlay lines
input int  InpIndicatorOverlayLabelOffsetPts = 100; // Vertical label offset from line (points)
input int  InpIndicatorOverlayLabelShiftBars = 3; // Horizontal label shift right of latest bar (bars)
input int  InpIndicatorOverlayLabelFontSize = 9; // Overlay label font size

sinput string DIV_OVERLAY_MA = "--- Indicator Overlays: Moving Averages (MA1-MA5) ---";
input bool            InpShowMA1Overlay = false; // Show MA1 line on chart
input color           InpMA1OverlayColor = 65280; // MA1 line color
input ENUM_LINE_STYLE InpMA1OverlayStyle = STYLE_SOLID; // MA1 line style
input int             InpMA1OverlayWidth = 1; // MA1 line width
input bool            InpShowMA2Overlay = false; // Show MA2 line on chart
input color           InpMA2OverlayColor = 32768; // MA2 line color
input ENUM_LINE_STYLE InpMA2OverlayStyle = STYLE_SOLID; // MA2 line style
input int             InpMA2OverlayWidth = 1; // MA2 line width
input bool            InpShowMA3Overlay = true; // Show MA3 line on chart
input color           InpMA3OverlayColor = 16711680; // MA3 line color
input ENUM_LINE_STYLE InpMA3OverlayStyle = STYLE_SOLID; // MA3 line style
input int             InpMA3OverlayWidth = 1; // MA3 line width
input bool            InpShowMA4Overlay = true; // Show MA4 line on chart
input color           InpMA4OverlayColor = 2330219; // MA4 line color
input ENUM_LINE_STYLE InpMA4OverlayStyle = STYLE_SOLID; // MA4 line style
input int             InpMA4OverlayWidth = 2; // MA4 line width
input bool            InpShowMA5Overlay = false; // Show MA5 line on chart
input color           InpMA5OverlayColor = 255; // MA5 line color
input ENUM_LINE_STYLE InpMA5OverlayStyle = STYLE_SOLID; // MA5 line style
input int             InpMA5OverlayWidth = 2; // MA5 line width

sinput string DIV_OVERLAY_VWAP = "--- Indicator Overlays: VWAP & Cloud ---";
input bool            InpShowVWAP1Overlay = false; // Show Continuous VWAP (VWAP1) line
input color           InpVWAP1OverlayColor = 16776960; // VWAP1 line color
input ENUM_LINE_STYLE InpVWAP1OverlayStyle = STYLE_DASHDOT; // VWAP1 line style
input int             InpVWAP1OverlayWidth = 2; // VWAP1 line width
input bool            InpShowVWAP3Overlay = true; // Show Session VWAP (VWAP3) line
input color           InpVWAP3OverlayColor = 55295; // VWAP3 line color
input ENUM_LINE_STYLE InpVWAP3OverlayStyle = STYLE_SOLID; // VWAP3 line style
input int             InpVWAP3OverlayWidth = 2; // VWAP3 line width
input bool            InpShowVWAPHighOverlay = true; // Show Anchored High VWAP line
input color           InpVWAPHighOverlayColor = 16711935; // Anchored High VWAP line color
input ENUM_LINE_STYLE InpVWAPHighOverlayStyle = STYLE_DOT; // Anchored High VWAP line style
input int             InpVWAPHighOverlayWidth = 1; // Anchored High VWAP line width
input bool            InpShowVWAPLowOverlay = true; // Show Anchored Low VWAP line
input color           InpVWAPLowOverlayColor = 16711935; // Anchored Low VWAP line color
input ENUM_LINE_STYLE InpVWAPLowOverlayStyle = STYLE_DOT; // Anchored Low VWAP line style
input int             InpVWAPLowOverlayWidth = 1; // Anchored Low VWAP line width
input bool            InpShowVWAPCloud = false; // Fill shaded cloud between High and Low Anchored VWAPs
input color           InpVWAPCloudColor = 16775408; // Anchored VWAP cloud fill color


// ============================================================================
// === 16. Alerts, Logging & System Engine ===
// ============================================================================
input group "=== 16. Alerts, Logging & System Engine ==="

sinput string DIV_NOTIFICATIONS = "--- Notifications ---";
input bool EnableAlerts = true; // Show MetaTrader popup alerts on trade/risk events
input bool EnableEmailAlerts = true; // Send email notifications (requires MT5 email setup)
input bool EnablePushAlerts = true; // Send mobile push notifications (requires MetaQuotes ID)

sinput string DIV_LOG_TIERS = "--- Journal Logging & Diagnostics ---";
input bool InpLogCritical = true; // Log Tier 1: critical errors, safety stops, and failures
input bool InpLogImportant = true; // Log Tier 2: trade opens/closes, phase transitions, and key events
input bool InpLogDebug = true; // Log Tier 3: verbose debug/trace diagnostics
input bool InpLogEntrySignalDiagnostics = true; // Print per-bar indicator values and filter pass/fail reasons

sinput string DIV_COORDINATOR_BACKEND = "--- Coordinator, Workers & Compute Backend ---";
input bool                 InpEnableCoordinator = true; // Run current chart as coordinator & spawn per-symbol worker charts
input int                  InpParallelMaxWorkerCharts = 8; // Max worker charts to spawn (extra symbols share last worker)
input int                  InpParallelWorkerHeartbeatMs = 1000; // Worker heartbeat publish cadence (ms)
input ENUM_COMPUTE_BACKEND InpPrimaryComputeBackend = COMPUTE_BACKEND_DLL; // Compute engine: C++ DLL, Python AI, or Native MQL5
input bool                 InpAutoFailoverToPython = true; // Fall back to Python backend if primary DLL fails
input bool                 ForceTimerExecution = false; // Run trading loop on timer instead of OnTick (useful in low-tick tests)

sinput string DIV_SHADOW_AI = "--- Shadow Master AI Integration ---";
input bool   InpEnableShadowMaster = true; // Enable Shadow Master dynamic AI parameter updates
input int    InpShadowMasterCycleHours = 6; // How often Shadow Master refreshes AI parameters (hours)
input string InpShadowConfigName = "ShadowConfig"; // Config file prefix for Shadow Master overrides


// ============================================================================
// NOTE: Internal #define macros kept in MultiBotPro.mq5 (not inputs):
//   #define InpCustomTimeSeconds ((InpCustomTimeUseSeconds) ? (InpCustomTimeValue) : ((InpCustomTimeValue) * 60))
//   #define InpShowSyntheticVisuals false
//   #define InpCustomNameTag ""
// ============================================================================
