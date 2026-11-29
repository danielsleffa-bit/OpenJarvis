//+------------------------------------------------------------------+
//|                                                  HarmonicEA.mq5  |
//|  Confluence harmonic Expert Advisor for MetaTrader 5  (v2.0)     |
//|                                                                  |
//|  Daily schedule                                                  |
//|   08:00 UK time (GMT/BST, Mon-Fri) - one analysis run on D1+H4:  |
//|     harmonic pattern (Gartley, Bat, Butterfly, Shark, Cypher)    |
//|     -> projected PRZ                                             |
//|     -> PRZ must line up with a volume-profile level (POC/VAH/    |
//|        VAL/HVN) AND a key support/resistance level               |
//|   Rest of the day - only those 08:00 setups are watched on H1:   |
//|     price reaches the PRZ + H1 candle confirmation + RSI         |
//|     -> trade, sized by the selected risk profile                 |
//|                                                                  |
//|  Risk engine modelled on FTMO 2-step rules: 5% max daily loss,   |
//|  10% max loss (both from initial balance), daily reset at        |
//|  midnight Prague time, worst-case pre-trade check, safety buffer,|
//|  profit-target stop, trading-day counter.                        |
//+------------------------------------------------------------------+
#property copyright "OpenJarvis"
#property version   "2.00"
#property description "08:00 UK harmonic + PRZ + volume profile + S/R + RSI, H1 execution, prop-firm risk"

#include <Trade\Trade.mqh>

//+------------------------------------------------------------------+
//| Enums used by inputs                                             |
//+------------------------------------------------------------------+
enum ENUM_RISK_PROFILE
  {
   RISK_LOW    = 0,   // Low - 0.25% per trade
   RISK_MEDIUM = 1,   // Medium - 0.50% per trade
   RISK_HIGH   = 2    // High - 0.75% per trade
  };

enum ENUM_CHALLENGE_PHASE
  {
   PHASE_1      = 0,  // Phase 1 - Challenge (10% target)
   PHASE_2      = 1,  // Phase 2 - Verification (5% target)
   PHASE_FUNDED = 2   // Funded - no profit target
  };

enum ENUM_SCAN_SCHEDULE
  {
   SCAN_EVERY_H4   = 0, // Every new H4 bar, 24 hours a day
   SCAN_DAILY_UK   = 1  // Once a day at the UK analysis time
  };

enum ENUM_CONFLUENCE
  {
   CONF_ANY  = 0,       // Volume profile OR support/resistance
   CONF_BOTH = 1,       // Volume profile AND support/resistance
   CONF_NONE = 2        // No confluence filter
  };

enum ENUM_SERVER_TZ
  {
   TZ_AUTO   = 0,     // Auto (live); falls back to US-DST mode in the tester
   TZ_FIXED  = 1,     // Fixed offset (winter value all year)
   TZ_US_DST = 2      // Winter/summer offsets switched on US DST (typical GMT+2/+3 brokers)
  };

//+------------------------------------------------------------------+
//| Inputs                                                           |
//+------------------------------------------------------------------+
input group "=== Symbols ==="
input string InpSymbols              = "NAS100,EURUSD,GBPUSD,GBPJPY"; // Symbols (Nasdaq name is auto-resolved)
input string InpSymbolSuffix         = "";      // Broker suffix, e.g. ".m"
input string NasdaqAliases           = "NAS100,US100,USTEC,NDX100,NQ100,US100.cash,NAS100.cash,USTECH"; // Tried in order

input group "=== Account & prop-firm rules (FTMO 2-step style) ==="
input double MinimumBalance          = 10000.0; // EA refuses to run below this balance (account currency)
input double ChallengeInitialBalance = 0.0;     // Initial account size for the rules, 0 = balance on first run
input ENUM_CHALLENGE_PHASE Phase     = PHASE_1;
input double Phase1TargetPercent     = 10.0;
input double Phase2TargetPercent     = 5.0;
input double MaxDailyLossPercent     = 5.0;     // % of initial balance, from the day-start reference
input double MaxOverallLossPercent   = 10.0;    // % of initial balance (static floor)
input double SafetyBufferPercent     = 1.0;     // EA acts this % of initial balance BEFORE the hard limits
input int    MinTradingDays          = 4;       // Displayed / tracked
input bool   StopAtProfitTarget      = true;    // No new trades once the phase target is reached
input bool   CloseAllAtProfitTarget  = true;    // Close open trades when equity reaches the target
input bool   CloseBeforeWeekend      = false;   // Flatten on Friday (check your account type's rules)
input int    FridayCloseHourUK       = 20;
input double CommissionPerLot        = 7.0;     // Round-turn commission per lot, included in sizing & checks

input group "=== Risk per trade ==="
input ENUM_RISK_PROFILE RiskProfile  = RISK_MEDIUM;
input int    MaxOpenTrades           = 2;       // All symbols
input int    MaxTradesPerSymbol      = 1;
input int    MaxTradesPerDay         = 2;       // New trades per prop-firm day

input group "=== Schedule ==="
input ENUM_SCAN_SCHEDULE ScanSchedule = SCAN_EVERY_H4; // When D1/H4 analysis runs
input int    AnalysisHourUK          = 8;       // Daily mode only
input int    AnalysisMinuteUK        = 0;       // Daily mode only
input int    AnalysisGraceMinutes    = 30;      // Daily mode: run if the terminal starts up to N minutes late
input int    SetupValidHours         = 0;       // 0 = setup lives until the pattern expires; >0 caps it
input ENUM_SERVER_TZ ServerTimeMode  = TZ_AUTO;
input int    ServerUTCOffsetWinter   = 2;       // Used by fixed / US-DST modes (and always in the tester)
input int    ServerUTCOffsetSummer   = 3;
input bool   AnalyzeOnInit           = false;   // TESTING ONLY: also analyse immediately on attach

input group "=== Harmonic patterns ==="
input double RatioTolerance          = 0.025;
input int    SwingDepth              = 5;       // Bars each side of a pivot
input double SwingDeviation          = 0.5;     // Min leg, x ATR(14) of the timeframe
input int    SwingBackstep           = 3;
input int    SwingLookbackBars       = 300;
input int    PivotCombosToScan       = 3;
input int    PatternExpiryBars       = 20;      // Pattern-TF bars after point C
input double InvalidationATRMult     = 0.5;     // PRZ broken beyond this x ATR(pattern TF)
input double MissedMoveFraction      = 0.382;   // Reversal ran this much of CD without an entry -> drop
input bool   EnableGartley           = true;
input bool   EnableBat               = true;
input bool   EnableButterfly         = true;
input bool   EnableShark             = true;
input bool   EnableCypher            = true;

input group "=== Confluence ==="
input ENUM_CONFLUENCE ConfluenceMode = CONF_ANY; // What must line up with the PRZ

input group "=== Volume profile ==="
input bool   UseVolumeProfile        = true;    // Volume profile (POC / VAH / VAL / HVN) counts as confluence
input int    VPLookbackD1            = 120;     // D1 bars for the D1-pattern profile
input int    VPLookbackH4            = 180;     // H4 bars for the H4-pattern profile
input int    VPBins                  = 60;
input double VPValueAreaPercent      = 70.0;
input double HVNThreshold            = 1.5;     // HVN = bin volume >= this x average, local peak
input double ConfluenceATR           = 0.25;    // PRZ widened by this x ATR(pattern TF) for confluence

input group "=== Support / resistance ==="
input bool   UseSupportResistance    = true;    // Key S/R level counts as confluence
input double SRClusterATR            = 0.25;    // Pivots within this x ATR(D1) form one level
input int    SRMinTouches            = 2;
input bool   SRIncludePrevDayWeek    = true;    // Previous day / week high & low are key levels

input group "=== RSI ==="
input bool   UseRSIFilter            = true;    // H1 RSI divergence OR RSI extreme at the PRZ
input int    RSIPeriod               = 14;
input double RSIBullMax              = 40.0;    // Longs: H1 RSI <= this in the recent bars
input double RSIBearMin              = 60.0;    // Shorts: H1 RSI >= this in the recent bars
input int    RSIExtremeBars          = 3;
input int    RSIDivLookback          = 30;
input int    RSIDivRecentBars        = 5;

input group "=== H1 entry confirmation (any one) ==="
input bool   UsePinBar               = true;
input bool   UseEngulfing            = true;
input bool   UseStructureBreak       = true;
input double PinWickRatio            = 0.60;
input double PinMaxBodyRatio         = 0.35;
input int    StructureLookback       = 6;
input double PRZTouchToleranceATR    = 0.10;    // x ATR(H1)
input double MaxEntryDistanceATR     = 1.5;     // x ATR(H1) from the PRZ, otherwise no chase

input group "=== Trade management ==="
input double SL_BufferATR            = 0.5;     // SL beyond D extreme / PRZ edge, x ATR(H1)
input double TP1_R                   = 1.0;
input double TP2_R                   = 2.0;
input double TP3_R                   = 3.0;     // Broker-side TP, 0 = none
input double TP1_ClosePercent        = 40.0;    // % of initial volume
input double TP2_ClosePercent        = 30.0;
input double BreakEvenOffsetR        = 0.0;     // SL at entry + this many R after TP1
input bool   UseTrailingStop         = true;
input int    TrailStartAfterTP       = 2;       // Trail after TP2 (1 = after TP1, 0 = immediately)
input double TrailATRMult            = 1.5;     // x ATR(H1)
input bool   CloseOnH1CloseBeyondPRZ = false;

input group "=== Filters ==="
input double MaxSpreadATR            = 0.15;    // Spread must be <= this x ATR(H1)
input bool   UseNewsFilter           = true;
input bool   UseCalendarNews         = true;    // MT5 calendar, high impact (live only)
input string ManualNewsTimes         = "";      // Server time "YYYY.MM.DD HH:MI;..."
input int    NewsMinutesBefore       = 30;
input int    NewsMinutesAfter        = 15;

input group "=== Execution ==="
input ulong  MagicNumber             = 20261129;
input int    TimerSeconds            = 1;
input bool   VerboseLogging          = true;
input bool   ShowDashboard           = true;

//+------------------------------------------------------------------+
//| Structs / enums                                                  |
//+------------------------------------------------------------------+
enum ENUM_PATTERN_STATE { PATTERN_WAITING = 0, PATTERN_TRADED = 1, PATTERN_DEAD = 2 };

struct SSwing
  {
   double   price;
   datetime time;
   int      type;     // +1 high, -1 low
   int      index;
  };

struct SPatternDef
  {
   string name;
   double abMin, abMax, bcMin, bcMax, cdMin, cdMax, adMin, adMax;
  };

struct SPattern
  {
   string            id;
   string            name;
   ENUM_TIMEFRAMES   tf;
   bool              bullish;
   double            X, A, B, C;
   datetime          tX, tA, tB, tC;
   double            rAB, rBC;
   double            przLow, przHigh;
   double            invBuf;
   datetime          expiry;
   int               state;
   bool              touched;
   datetime          touchTime;
   bool              overshoot;
   double            extreme;
   string            confluence;
  };

//+------------------------------------------------------------------+
//| Helpers                                                          |
//+------------------------------------------------------------------+
void Log(const string msg)  { Print("[HarmonicEA] ", msg); }
void LogV(const string msg) { if(VerboseLogging) Print("[HarmonicEA] ", msg); }

string TfName(const ENUM_TIMEFRAMES tf)
  {
   string s = EnumToString(tf);
   StringReplace(s, "PERIOD_", "");
   return s;
  }

string Px(const string sym, const double v)
  {
   return DoubleToString(v, (int)SymbolInfoInteger(sym, SYMBOL_DIGITS));
  }

string Money(const double v) { return DoubleToString(v, 2); }

double NormPrice(const string sym, const double price)
  {
   int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double ts     = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(ts <= 0.0) return NormalizeDouble(price, digits);
   return NormalizeDouble(MathRound(price / ts) * ts, digits);
  }

int VolumeDigits(const double step)
  {
   int d = 0;
   while(d < 8)
     {
      double scaled = step * MathPow(10.0, d);
      if(MathAbs(scaled - MathRound(scaled)) < 1e-8) break;
      d++;
     }
   return d;
  }

double NormVolumeDown(const string sym, const double vol)
  {
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(step <= 0.0) step = 0.01;
   return NormalizeDouble(MathFloor(vol / step + 1e-9) * step, VolumeDigits(step));
  }

double BufferValue(const int handle, const int buffer, const int shift)
  {
   if(handle == INVALID_HANDLE) return 0.0;
   double b[1];
   if(CopyBuffer(handle, buffer, shift, 1, b) != 1) return 0.0;
   return b[0];
  }

bool InRange(const double v, const double lo, const double hi, const double tol)
  {
   return (v >= lo - tol && v <= hi + tol);
  }

int DayKey(const datetime t)
  {
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return dt.year * 10000 + dt.mon * 100 + dt.day;
  }

uint HashString(const string s)
  {
   uint h = 5381;
   int  n = StringLen(s);
   for(int i = 0; i < n; i++)
      h = ((h << 5) + h) + (uint)StringGetCharacter(s, i);
   return h;
  }

double RiskPercentForProfile()
  {
   if(RiskProfile == RISK_LOW)  return 0.25;
   if(RiskProfile == RISK_HIGH) return 0.75;
   return 0.50;
  }

string GvPrefix() { return "HEA_" + IntegerToString((long)MagicNumber) + "_"; }

//+------------------------------------------------------------------+
//| Time zones: server -> UTC -> UK / Prague                         |
//+------------------------------------------------------------------+
datetime MakeTime(const int y, const int mo, const int d, const int h = 0, const int mi = 0)
  {
   MqlDateTime t;
   ZeroMemory(t);
   t.year = y; t.mon = mo; t.day = d; t.hour = h; t.min = mi; t.sec = 0;
   return StructToTime(t);
  }

//--- last Sunday of a month at hour:00 UTC
datetime LastSundayUTC(const int y, const int mo, const int hour)
  {
   int ny = (mo == 12) ? y + 1 : y;
   int nm = (mo == 12) ? 1 : mo + 1;
   datetime d = MakeTime(ny, nm, 1) - 86400;
   MqlDateTime s;
   TimeToStruct(d, s);
   d -= s.day_of_week * 86400;
   return d + hour * 3600;
  }

//--- n-th Sunday of a month at hour:00 UTC
datetime NthSundayUTC(const int y, const int mo, const int n, const int hour)
  {
   datetime d = MakeTime(y, mo, 1);
   MqlDateTime s;
   TimeToStruct(d, s);
   int add = (7 - s.day_of_week) % 7;
   d += (add + (n - 1) * 7) * 86400;
   return d + hour * 3600;
  }

//--- EU (UK & Prague) summer time: last Sun of March 01:00 UTC -> last Sun of October 01:00 UTC
bool IsEUSummer(const datetime utc)
  {
   MqlDateTime s;
   TimeToStruct(utc, s);
   return (utc >= LastSundayUTC(s.year, 3, 1) && utc < LastSundayUTC(s.year, 10, 1));
  }

//--- US summer time: 2nd Sun of March 07:00 UTC -> 1st Sun of November 06:00 UTC
bool IsUSSummer(const datetime utc)
  {
   MqlDateTime s;
   TimeToStruct(utc, s);
   return (utc >= NthSundayUTC(s.year, 3, 2, 7) && utc < NthSundayUTC(s.year, 11, 1, 6));
  }

datetime ServerNow() { return TimeTradeServer(); }

int ServerOffsetSeconds()
  {
   if(ServerTimeMode == TZ_AUTO && !MQLInfoInteger(MQL_TESTER))
     {
      long diff = (long)TimeTradeServer() - (long)TimeGMT();
      return (int)(MathRound(diff / 1800.0) * 1800);
     }
   if(ServerTimeMode == TZ_FIXED)
      return ServerUTCOffsetWinter * 3600;
   datetime approxUtc = ServerNow() - ServerUTCOffsetWinter * 3600;
   return (IsUSSummer(approxUtc) ? ServerUTCOffsetSummer : ServerUTCOffsetWinter) * 3600;
  }

datetime UtcNow()                     { return ServerNow() - ServerOffsetSeconds(); }
datetime UkTime(const datetime u)     { return u + (IsEUSummer(u) ? 3600 : 0); }
datetime PragueTime(const datetime u) { return u + 3600 + (IsEUSummer(u) ? 3600 : 0); }

//--- forward declarations
double GetH1ATR(const string sym);
double TakePendingPrzFar(const string sym);

//+------------------------------------------------------------------+
//| CSwingDetector: alternating pivots on closed bars                |
//+------------------------------------------------------------------+
class CSwingDetector
  {
public:
   SSwing            swings[];

   bool              Update(const string sym, const ENUM_TIMEFRAMES tf, const int lookback,
                            const int depth, const double minMove, const int backstep)
     {
      MqlRates r[];
      ArraySetAsSeries(r, false);
      int n = CopyRates(sym, tf, 1, lookback, r);
      if(n < depth * 2 + 10) return false;
      ArrayResize(swings, 0);
      for(int i = depth; i < n - depth; i++)
        {
         bool isHigh = true, isLow = true;
         for(int k = 1; k <= depth; k++)
           {
            if(r[i - k].high >= r[i].high) isHigh = false;
            if(r[i + k].high >  r[i].high) isHigh = false;
            if(r[i - k].low  <= r[i].low)  isLow  = false;
            if(r[i + k].low  <  r[i].low)  isLow  = false;
           }
         if(isHigh && isLow)
           {
            int last = ArraySize(swings) > 0 ? swings[ArraySize(swings) - 1].type : 0;
            if(last == 0) continue;
            isHigh = (last == -1);
            isLow  = (last == 1);
           }
         if(isHigh) AddPivot(r[i].high, r[i].time, 1, i, minMove, backstep);
         if(isLow)  AddPivot(r[i].low, r[i].time, -1, i, minMove, backstep);
        }
      return true;
     }

private:
   void              AddPivot(const double price, const datetime time, const int type,
                              const int index, const double minMove, const int backstep)
     {
      int n = ArraySize(swings);
      if(n > 0)
        {
         if(swings[n - 1].type == type)
           {
            bool better = (type == 1) ? (price > swings[n - 1].price) : (price < swings[n - 1].price);
            if(better) { swings[n - 1].price = price; swings[n - 1].time = time; swings[n - 1].index = index; }
            return;
           }
         if(MathAbs(price - swings[n - 1].price) < minMove) return;
         if(index - swings[n - 1].index < backstep) return;
        }
      ArrayResize(swings, n + 1);
      swings[n].price = price; swings[n].time = time; swings[n].type = type; swings[n].index = index;
     }
  };

//+------------------------------------------------------------------+
//| CHarmonicEngine: ratio tables (Crab excluded) + PRZ projection   |
//+------------------------------------------------------------------+
class CHarmonicEngine
  {
private:
   SPatternDef       m_defs[];

   void              AddDef(const string name, double abMin, double abMax, double bcMin, double bcMax,
                            double cdMin, double cdMax, double adMin, double adMax)
     {
      int n = ArraySize(m_defs);
      ArrayResize(m_defs, n + 1);
      m_defs[n].name = name;
      m_defs[n].abMin = abMin; m_defs[n].abMax = abMax;
      m_defs[n].bcMin = bcMin; m_defs[n].bcMax = bcMax;
      m_defs[n].cdMin = cdMin; m_defs[n].cdMax = cdMax;
      m_defs[n].adMin = adMin; m_defs[n].adMax = adMax;
     }

public:
   void              Init()
     {
      ArrayResize(m_defs, 0);
      //                        AB/XA          BC/AB          CD/BC          AD/XA
      if(EnableGartley)   AddDef("Gartley",   0.618, 0.618,  0.382, 0.886,  1.272, 1.618,  0.786, 0.786);
      if(EnableBat)       AddDef("Bat",       0.382, 0.500,  0.382, 0.886,  1.618, 2.618,  0.886, 0.886);
      if(EnableButterfly) AddDef("Butterfly", 0.786, 0.786,  0.382, 0.886,  1.618, 2.618,  1.270, 1.618);
      if(EnableShark)     AddDef("Shark",     0.446, 0.618,  1.130, 1.618,  1.618, 2.240,  0.886, 1.130);
      if(EnableCypher)    AddDef("Cypher",    0.382, 0.618,  1.130, 1.414,  1.272, 2.000,  0.786, 0.786);
     }

   int               DefCount() const { return ArraySize(m_defs); }

   int               FindPatterns(const string sym, const ENUM_TIMEFRAMES tf, const SSwing &sw[], SPattern &out[])
     {
      ArrayResize(out, 0);
      int    n = ArraySize(sw);
      double tol = RatioTolerance;
      int    lastC = MathMax(3, n - MathMax(1, PivotCombosToScan));
      for(int c = n - 1; c >= lastC; c--)
        {
         if(sw[c - 3].type == sw[c - 2].type || sw[c - 2].type == sw[c - 1].type || sw[c - 1].type == sw[c].type)
            continue;
         double X = sw[c - 3].price, A = sw[c - 2].price, B = sw[c - 1].price, C = sw[c].price;
         bool   bullish = (sw[c - 3].type == -1);
         double XA = MathAbs(A - X), AB = MathAbs(A - B), BC = MathAbs(C - B);
         if(XA <= 0.0 || AB <= 0.0 || BC <= 0.0) continue;
         double rAB = AB / XA, rBC = BC / AB;
         for(int d = 0; d < ArraySize(m_defs); d++)
           {
            if(!InRange(rAB, m_defs[d].abMin, m_defs[d].abMax, tol)) continue;
            if(!InRange(rBC, m_defs[d].bcMin, m_defs[d].bcMax, tol)) continue;
            double d1 = A + (m_defs[d].adMin - tol) * (X - A);
            double d2 = A + (m_defs[d].adMax + tol) * (X - A);
            double d3 = C + (m_defs[d].cdMin - tol) * (B - C);
            double d4 = C + (m_defs[d].cdMax + tol) * (B - C);
            double lo = MathMax(MathMin(d1, d2), MathMin(d3, d4));
            double hi = MathMin(MathMax(d1, d2), MathMax(d3, d4));
            if(lo >= hi) continue;
            if(bullish && hi >= C) continue;
            if(!bullish && lo <= C) continue;
            int k = ArraySize(out);
            ArrayResize(out, k + 1);
            out[k].name = m_defs[d].name; out[k].tf = tf; out[k].bullish = bullish;
            out[k].X = X; out[k].A = A; out[k].B = B; out[k].C = C;
            out[k].tX = sw[c - 3].time; out[k].tA = sw[c - 2].time; out[k].tB = sw[c - 1].time; out[k].tC = sw[c].time;
            out[k].rAB = rAB; out[k].rBC = rBC;
            out[k].przLow = lo; out[k].przHigh = hi;
            out[k].invBuf = 0.0;
            out[k].expiry = sw[c].time + PatternExpiryBars * PeriodSeconds(tf);
            out[k].state = PATTERN_WAITING;
            out[k].touched = false; out[k].touchTime = 0; out[k].overshoot = false; out[k].extreme = 0.0;
            out[k].confluence = "";
            out[k].id = sym + "|" + TfName(tf) + "|" + m_defs[d].name + "|" + (bullish ? "B" : "S") + "|" +
                        IntegerToString((long)sw[c - 3].time) + "|" + IntegerToString((long)sw[c].time);
           }
        }
      return ArraySize(out);
     }
  };

//+------------------------------------------------------------------+
//| CVolumeProfile: POC / value area / HVNs from bar volume          |
//+------------------------------------------------------------------+
class CVolumeProfile
  {
public:
   bool              ok;
   double            poc, vah, val;
   double            hvn[];

                     CVolumeProfile() { ok = false; poc = vah = val = 0.0; }

   bool              Build(const string sym, const ENUM_TIMEFRAMES tf, const int lookback)
     {
      ok = false;
      ArrayResize(hvn, 0);
      MqlRates r[];
      int n = CopyRates(sym, tf, 1, lookback, r);
      int bins = MathMax(10, VPBins);
      if(n < 20) return false;
      double lo = r[0].low, hi = r[0].high;
      for(int i = 1; i < n; i++) { lo = MathMin(lo, r[i].low); hi = MathMax(hi, r[i].high); }
      if(hi <= lo) return false;
      double bs = (hi - lo) / bins;
      double vol[];
      ArrayResize(vol, bins);
      ArrayInitialize(vol, 0.0);
      double total = 0.0;
      for(int i = 0; i < n; i++)
        {
         double v = (r[i].real_volume > 0) ? (double)r[i].real_volume : (double)r[i].tick_volume;
         int b0 = (int)MathFloor((r[i].low - lo) / bs);
         int b1 = (int)MathFloor((r[i].high - lo) / bs);
         b0 = MathMax(0, MathMin(bins - 1, b0));
         b1 = MathMax(0, MathMin(bins - 1, b1));
         double share = v / (b1 - b0 + 1);           // spread bar volume evenly over its range
         for(int b = b0; b <= b1; b++) vol[b] += share;
         total += v;
        }
      if(total <= 0.0) return false;

      int pocBin = ArrayMaximum(vol, 0, WHOLE_ARRAY);
      //--- value area: grow from the POC towards the heavier side
      double inArea = vol[pocBin];
      int up = pocBin, dn = pocBin;
      while(inArea < total * VPValueAreaPercent / 100.0 && (up < bins - 1 || dn > 0))
        {
         double vUp = (up < bins - 1) ? vol[up + 1] : -1.0;
         double vDn = (dn > 0) ? vol[dn - 1] : -1.0;
         if(vUp >= vDn) { up++; inArea += vol[up]; }
         else           { dn--; inArea += vol[dn]; }
        }
      poc = lo + (pocBin + 0.5) * bs;
      vah = lo + (up + 1) * bs;
      val = lo + dn * bs;

      double mean = total / bins;
      for(int b = 1; b < bins - 1; b++)
         if(vol[b] >= HVNThreshold * mean && vol[b] >= vol[b - 1] && vol[b] >= vol[b + 1] && b != pocBin)
           {
            int k = ArraySize(hvn);
            ArrayResize(hvn, k + 1);
            hvn[k] = lo + (b + 0.5) * bs;
           }
      ok = true;
      return true;
     }

   bool              Confluence(const string sym, const double zLo, const double zHi, string &what) const
     {
      if(!ok) return false;
      if(poc >= zLo && poc <= zHi) { what = "VP POC " + Px(sym, poc); return true; }
      if(vah >= zLo && vah <= zHi) { what = "VP VAH " + Px(sym, vah); return true; }
      if(val >= zLo && val <= zHi) { what = "VP VAL " + Px(sym, val); return true; }
      for(int i = 0; i < ArraySize(hvn); i++)
         if(hvn[i] >= zLo && hvn[i] <= zHi) { what = "VP HVN " + Px(sym, hvn[i]); return true; }
      return false;
     }
  };

//+------------------------------------------------------------------+
//| CSupportResistance: clustered D1/H4 pivots + prev day/week H/L   |
//+------------------------------------------------------------------+
class CSupportResistance
  {
public:
   double            levels[];
   string            labels[];

   void              Build(const string sym, const SSwing &a[], const SSwing &b[], const double clusterDist)
     {
      ArrayResize(levels, 0);
      ArrayResize(labels, 0);
      double pr[];
      int na = ArraySize(a), nb = ArraySize(b);
      ArrayResize(pr, na + nb);
      for(int i = 0; i < na; i++) pr[i] = a[i].price;
      for(int i = 0; i < nb; i++) pr[na + i] = b[i].price;
      int n = ArraySize(pr);
      if(n > 0)
        {
         ArraySort(pr);
         int i = 0;
         while(i < n)
           {
            int j = i;
            double sum = 0.0;
            while(j < n && pr[j] - pr[i] <= clusterDist) { sum += pr[j]; j++; }
            int cnt = j - i;
            if(cnt >= SRMinTouches)
               Add(sum / cnt, "S/R " + IntegerToString(cnt) + " touches");
            i = j;
           }
        }
      if(SRIncludePrevDayWeek)
        {
         Add(iHigh(sym, PERIOD_D1, 1), "prev-day high");
         Add(iLow(sym, PERIOD_D1, 1),  "prev-day low");
         Add(iHigh(sym, PERIOD_W1, 1), "prev-week high");
         Add(iLow(sym, PERIOD_W1, 1),  "prev-week low");
        }
     }

   bool              Confluence(const string sym, const double zLo, const double zHi, string &what) const
     {
      for(int i = 0; i < ArraySize(levels); i++)
         if(levels[i] >= zLo && levels[i] <= zHi)
           {
            what = labels[i] + " " + Px(sym, levels[i]);
            return true;
           }
      return false;
     }

private:
   void              Add(const double lvl, const string label)
     {
      if(lvl <= 0.0) return;
      int k = ArraySize(levels);
      ArrayResize(levels, k + 1);
      ArrayResize(labels, k + 1);
      levels[k] = lvl;
      labels[k] = label;
     }
  };

//+------------------------------------------------------------------+
//| CSymbolContext                                                   |
//+------------------------------------------------------------------+
class CSymbolContext
  {
public:
   string             sym;
   int                hAtrD1, hAtrH4, hAtrH1, hRsi;
   datetime           lastH1, lastH4;
   string             knownIds[];
   CSwingDetector     swD1, swH4;
   CVolumeProfile     vpD1, vpH4;
   CSupportResistance sr;
   SPattern           pats[];
   double             pendingPrzFar;
   datetime           newsCheckTime;
   bool               newsBlocked;
   string             newsWhy;
   string             report;

                     CSymbolContext()
     {
      hAtrD1 = hAtrH4 = hAtrH1 = hRsi = INVALID_HANDLE;
      lastH1 = 0; lastH4 = 0; pendingPrzFar = 0.0; newsCheckTime = 0; newsBlocked = false;
      newsWhy = ""; report = "awaiting first analysis";
     }

   bool              IsKnown(const string id) const
     {
      for(int i = 0; i < ArraySize(knownIds); i++)
         if(knownIds[i] == id) return true;
      return false;
     }

   void              Remember(const string id)
     {
      int n = ArraySize(knownIds);
      if(n >= 500)
        {
         for(int i = 1; i < n; i++) knownIds[i - 1] = knownIds[i];
         n--;
        }
      ArrayResize(knownIds, n + 1);
      knownIds[n] = id;
     }

                    ~CSymbolContext()
     {
      if(hAtrD1 != INVALID_HANDLE) IndicatorRelease(hAtrD1);
      if(hAtrH4 != INVALID_HANDLE) IndicatorRelease(hAtrH4);
      if(hAtrH1 != INVALID_HANDLE) IndicatorRelease(hAtrH1);
      if(hRsi   != INVALID_HANDLE) IndicatorRelease(hRsi);
     }

   bool              Init(const string s)
     {
      sym = s;
      hAtrD1 = iATR(sym, PERIOD_D1, 14);
      hAtrH4 = iATR(sym, PERIOD_H4, 14);
      hAtrH1 = iATR(sym, PERIOD_H1, 14);
      hRsi   = iRSI(sym, PERIOD_H1, RSIPeriod, PRICE_CLOSE);
      if(hAtrD1 == INVALID_HANDLE || hAtrH4 == INVALID_HANDLE || hAtrH1 == INVALID_HANDLE || hRsi == INVALID_HANDLE)
        {
         Log(sym + ": indicator handles failed, error " + IntegerToString(GetLastError()));
         return false;
        }
      lastH1 = iTime(sym, PERIOD_H1, 0);
      return true;
     }

   double            Atr(const ENUM_TIMEFRAMES tf) const
     {
      if(tf == PERIOD_D1) return BufferValue(hAtrD1, 0, 1);
      if(tf == PERIOD_H4) return BufferValue(hAtrH4, 0, 1);
      return BufferValue(hAtrH1, 0, 1);
     }
  };

CSymbolContext *g_ctx[];

CSymbolContext *FindContext(const string sym)
  {
   for(int i = 0; i < ArraySize(g_ctx); i++)
      if(g_ctx[i] != NULL && g_ctx[i].sym == sym) return g_ctx[i];
   return NULL;
  }

double GetH1ATR(const string sym)
  {
   CSymbolContext *c = FindContext(sym);
   return (c == NULL) ? 0.0 : c.Atr(PERIOD_H1);
  }

double TakePendingPrzFar(const string sym)
  {
   CSymbolContext *c = FindContext(sym);
   if(c == NULL) return 0.0;
   double v = c.pendingPrzFar;
   c.pendingPrzFar = 0.0;
   return v;
  }

//+------------------------------------------------------------------+
//| CPropRiskManager: FTMO 2-step style guard                        |
//|  - Daily floor  = day-start reference - 5% x initial balance     |
//|    (reference = max(balance, equity) at midnight Prague time)    |
//|  - Overall floor = initial balance x (1 - 10%)                   |
//|  - EA acts SafetyBufferPercent earlier than both floors          |
//|  - Pre-trade: equity if EVERY open stop AND the new stop are hit |
//|    must stay above both internal floors                          |
//+------------------------------------------------------------------+
class CPropRiskManager
  {
private:
   double            m_init, m_dayRef;
   int               m_dayKey;
   bool              m_dailyHit, m_overallHit, m_targetHit;

   string            Gv(const string k) const { return GvPrefix() + k; }

public:
   bool              Init()
     {
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      if(bal < MinimumBalance)
        {
         Log("Balance " + Money(bal) + " " + AccountInfoString(ACCOUNT_CURRENCY) +
             " is below the required minimum " + Money(MinimumBalance) + " - EA will not run");
         return false;
        }
      if(ChallengeInitialBalance > 0.0)
         GlobalVariableSet(Gv("Init"), ChallengeInitialBalance);
      else if(!GlobalVariableCheck(Gv("Init")))
         GlobalVariableSet(Gv("Init"), bal);
      m_init = GlobalVariableGet(Gv("Init"));
      m_dailyHit = m_overallHit = m_targetHit = false;
      m_dayKey = 0;
      Refresh();
      Log("Prop rules: initial " + Money(m_init) + ", daily floor " + Money(DailyFloor()) +
          ", overall floor " + Money(OverallFloor()) + ", buffer " + DoubleToString(SafetyBufferPercent, 1) + "%");
      return true;
     }

   double            Initial() const      { return m_init; }
   double            DayRef() const       { return m_dayRef; }
   double            DailyFloor() const   { return m_dayRef - MaxDailyLossPercent / 100.0 * m_init; }
   double            OverallFloor() const { return m_init * (1.0 - MaxOverallLossPercent / 100.0); }
   double            SafeDaily() const    { return DailyFloor() + SafetyBufferPercent / 100.0 * m_init; }
   double            SafeOverall() const  { return OverallFloor() + SafetyBufferPercent / 100.0 * m_init; }
   double            TargetPercent() const
     {
      if(Phase == PHASE_1) return Phase1TargetPercent;
      if(Phase == PHASE_2) return Phase2TargetPercent;
      return 0.0;
     }
   double            TargetEquity() const { return m_init * (1.0 + TargetPercent() / 100.0); }
   int               PragueDayKey() const { return DayKey(PragueTime(UtcNow())); }

   //--- New prop-firm day at midnight Prague time
   void              Refresh()
     {
      int key = PragueDayKey();
      if(key == m_dayKey) return;
      if(GlobalVariableCheck(Gv("DayKey")) && (int)GlobalVariableGet(Gv("DayKey")) == key && GlobalVariableCheck(Gv("DayRef")))
         m_dayRef = GlobalVariableGet(Gv("DayRef"));
      else
        {
         m_dayRef = MathMax(AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
         GlobalVariableSet(Gv("DayKey"), key);
         GlobalVariableSet(Gv("DayRef"), m_dayRef);
         if(m_dailyHit) Log("New prop-firm day: daily lock released");
         m_dailyHit = false;
         Log("Day-start reference " + Money(m_dayRef) + ", daily floor " + Money(DailyFloor()));
        }
      m_dayKey = key;
     }

   //--- returns true when positions must be closed now
   bool              CheckLimits(string &why)
     {
      Refresh();
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      bool flatten = false;
      if(!m_overallHit && eq <= SafeOverall())
        {
         m_overallHit = true; flatten = true;
         why = "overall loss guard (equity " + Money(eq) + " <= " + Money(SafeOverall()) + ")";
         Log("OVERALL LOSS GUARD: " + why + " - trading stopped permanently");
        }
      if(!m_dailyHit && eq <= SafeDaily())
        {
         m_dailyHit = true; flatten = true;
         why = "daily loss guard (equity " + Money(eq) + " <= " + Money(SafeDaily()) + ")";
         Log("DAILY LOSS GUARD: " + why + " - no trading until the next prop-firm day");
        }
      if(TargetPercent() > 0.0 && StopAtProfitTarget && !m_targetHit && eq >= TargetEquity())
        {
         m_targetHit = true;
         flatten = flatten || CloseAllAtProfitTarget;
         why = "profit target reached (" + DoubleToString(TargetPercent(), 1) + "%)";
         Log("PROFIT TARGET REACHED: equity " + Money(eq) + " - no new trades. Trading days: " +
             IntegerToString(TradingDays()) + " / " + IntegerToString(MinTradingDays));
        }
      return flatten;
     }

   bool              Blocked(string &why) const
     {
      if(m_overallHit) { why = "overall loss guard"; return true; }
      if(m_dailyHit)   { why = "daily loss guard";   return true; }
      if(m_targetHit)  { why = "profit target reached"; return true; }
      return false;
     }

   //--- Equity if every stop in the account is hit (all positions, not only this EA)
   double            EquityAtAllStops(bool &unprotected) const
     {
      unprotected = false;
      double eq = AccountInfoDouble(ACCOUNT_BALANCE);
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         string sym = PositionGetString(POSITION_SYMBOL);
         double vol = PositionGetDouble(POSITION_VOLUME);
         double op  = PositionGetDouble(POSITION_PRICE_OPEN);
         double sl  = PositionGetDouble(POSITION_SL);
         if(sl <= 0.0) { unprotected = true; continue; }
         ENUM_ORDER_TYPE ot = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
         double pr = 0.0;
         if(OrderCalcProfit(ot, sym, vol, op, sl, pr)) eq += pr;
         eq += PositionGetDouble(POSITION_SWAP);
         eq -= CommissionPerLot * vol;
        }
      return eq;
     }

   //--- Lot size for the risk profile; never exceeds the target risk
   double            CalcLots(const string sym, const ENUM_ORDER_TYPE type, const double entry, const double sl,
                              double &lossMoney, string &why) const
     {
      lossMoney = 0.0;
      double riskMoney = AccountInfoDouble(ACCOUNT_BALANCE) * RiskPercentForProfile() / 100.0;
      double lossPerLot = 0.0, profit = 0.0;
      if(OrderCalcProfit(type, sym, 1.0, entry, sl, profit) && profit < 0.0)
         lossPerLot = -profit;
      else
        {
         double ts = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
         double tv = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_LOSS);
         if(tv <= 0.0) tv = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
         if(ts > 0.0) lossPerLot = MathAbs(entry - sl) / ts * tv;
        }
      if(lossPerLot <= 0.0) { why = "cannot value the stop distance"; return 0.0; }
      lossPerLot += CommissionPerLot;

      double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      double vmax = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
      double lots = NormVolumeDown(sym, riskMoney / lossPerLot);
      if(lots < vmin)
        {
         why = "min lot " + DoubleToString(vmin, 2) + " would risk " + Money(lossPerLot * vmin) +
               " > allowed " + Money(riskMoney);
         return 0.0;
        }
      if(vmax > 0.0 && lots > vmax) lots = NormVolumeDown(sym, vmax);
      double margin = 0.0, free = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(OrderCalcMargin(type, sym, lots, entry, margin) && margin > free * 0.5)
        {
         lots = NormVolumeDown(sym, lots * free * 0.5 / margin);
         if(lots < vmin) { why = "insufficient free margin"; return 0.0; }
        }
      lossMoney = lots * lossPerLot;
      return lots;
     }

   bool              WorstCaseOk(const double newLoss, string &why) const
     {
      bool unprotected = false;
      double worst = EquityAtAllStops(unprotected) - newLoss;
      if(unprotected) { why = "a position without a stop loss is open"; return false; }
      if(worst < SafeDaily())   { why = "worst case " + Money(worst) + " breaches daily guard " + Money(SafeDaily()); return false; }
      if(worst < SafeOverall()) { why = "worst case " + Money(worst) + " breaches overall guard " + Money(SafeOverall()); return false; }
      return true;
     }

   void              RecordTrade()
     {
      int key = PragueDayKey();
      GlobalVariableSet(Gv("TD" + IntegerToString(key)), 1);
      string c = Gv("TC" + IntegerToString(key));
      GlobalVariableSet(c, (GlobalVariableCheck(c) ? GlobalVariableGet(c) : 0) + 1);
     }

   int               TradesToday() const
     {
      string c = Gv("TC" + IntegerToString(PragueDayKey()));
      return GlobalVariableCheck(c) ? (int)GlobalVariableGet(c) : 0;
     }

   int               TradingDays() const
     {
      string head = Gv("TD");
      int n = 0;
      for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
         if(StringFind(GlobalVariableName(i), head) == 0) n++;
      return n;
     }
  };

//+------------------------------------------------------------------+
//| CNewsFilter                                                      |
//+------------------------------------------------------------------+
class CNewsFilter
  {
private:
   datetime          m_manual[];

public:
   void              Init()
     {
      ArrayResize(m_manual, 0);
      string parts[];
      int n = StringSplit(ManualNewsTimes, ';', parts);
      for(int i = 0; i < n; i++)
        {
         string s = parts[i];
         StringTrimLeft(s); StringTrimRight(s);
         if(s == "") continue;
         datetime t = StringToTime(s);
         if(t <= 0) { Log("News filter: cannot parse '" + s + "'"); continue; }
         int k = ArraySize(m_manual);
         ArrayResize(m_manual, k + 1);
         m_manual[k] = t;
        }
     }

   bool              IsBlackout(CSymbolContext *ctx, string &why)
     {
      if(!UseNewsFilter) return false;
      datetime now = ServerNow();
      if(now - ctx.newsCheckTime < 60) { why = ctx.newsWhy; return ctx.newsBlocked; }
      ctx.newsCheckTime = now; ctx.newsBlocked = false; ctx.newsWhy = "";
      //--- an event at e blocks [e - before, e + after]  <=>  e in [now - after, now + before]
      datetime from = now - NewsMinutesAfter * 60;
      datetime to   = now + NewsMinutesBefore * 60;
      for(int i = 0; i < ArraySize(m_manual); i++)
         if(m_manual[i] >= from && m_manual[i] <= to)
           { ctx.newsBlocked = true; ctx.newsWhy = "manual news " + TimeToString(m_manual[i]); }

      if(!ctx.newsBlocked && UseCalendarNews && !MQLInfoInteger(MQL_TESTER))
        {
         string cur[3];
         cur[0] = SymbolInfoString(ctx.sym, SYMBOL_CURRENCY_BASE);
         cur[1] = SymbolInfoString(ctx.sym, SYMBOL_CURRENCY_PROFIT);
         cur[2] = SymbolInfoString(ctx.sym, SYMBOL_CURRENCY_MARGIN);
         for(int c = 0; c < 3 && !ctx.newsBlocked; c++)
           {
            if(cur[c] == "" || (c > 0 && cur[c] == cur[c - 1])) continue;
            MqlCalendarValue values[];
            if(CalendarValueHistory(values, from, to, NULL, cur[c]) <= 0) continue;
            for(int i = 0; i < ArraySize(values); i++)
              {
               MqlCalendarEvent ev;
               if(CalendarEventById(values[i].event_id, ev) && ev.importance == CALENDAR_IMPORTANCE_HIGH)
                 {
                  ctx.newsBlocked = true;
                  ctx.newsWhy = cur[c] + " " + ev.name + " @ " + TimeToString(values[i].time);
                  break;
                 }
              }
           }
        }
      why = ctx.newsWhy;
      return ctx.newsBlocked;
     }
  };

//+------------------------------------------------------------------+
//| CH1Confirmation: candle trigger + RSI                            |
//+------------------------------------------------------------------+
class CH1Confirmation
  {
private:
   bool              NearPRZ(const MqlRates &b, const SPattern &p, const double tol) const
     {
      if(p.bullish) return (b.low <= p.przHigh + tol && b.low >= p.przLow - p.invBuf);
      return (b.high >= p.przLow - tol && b.high <= p.przHigh + p.invBuf);
     }

   bool              IsPinBar(const MqlRates &b, const bool bull) const
     {
      double range = b.high - b.low;
      if(range <= 0.0) return false;
      double body  = MathAbs(b.close - b.open);
      double lower = MathMin(b.open, b.close) - b.low;
      double upper = b.high - MathMax(b.open, b.close);
      if(body / range > PinMaxBodyRatio) return false;
      if(bull) return (lower / range >= PinWickRatio && (b.close - b.low) / range >= 0.5);
      return (upper / range >= PinWickRatio && (b.high - b.close) / range >= 0.5);
     }

   bool              IsEngulfing(const MqlRates &cur, const MqlRates &prev, const bool bull) const
     {
      if(MathAbs(cur.close - cur.open) < MathAbs(prev.close - prev.open)) return false;
      if(bull) return (cur.close > cur.open && prev.close < prev.open && cur.close > prev.high);
      return (cur.close < cur.open && prev.close > prev.open && cur.close < prev.low);
     }

   bool              IsStructureBreak(const MqlRates &h[], const SPattern &p) const
     {
      int  L = MathMin(StructureLookback, ArraySize(h) - 1);
      bool found = false;
      double lvl = 0.0;
      for(int i = 1; i <= L; i++)
        {
         if(h[i].time < p.touchTime) break;
         if(!found) { lvl = p.bullish ? h[i].high : h[i].low; found = true; }
         else lvl = p.bullish ? MathMax(lvl, h[i].high) : MathMin(lvl, h[i].low);
        }
      if(!found) return false;
      return p.bullish ? (h[0].close > lvl) : (h[0].close < lvl);
     }

public:
   //--- RSI: regular divergence on H1, or RSI stretched in the reversal direction
   bool              RSIAligned(CSymbolContext *ctx, const bool bull, string &what) const
     {
      int L = MathMax(RSIDivLookback, RSIDivRecentBars + 5);
      int R = RSIDivRecentBars;
      double  rsi[];
      MqlRates h[];
      ArraySetAsSeries(rsi, true);
      ArraySetAsSeries(h, true);
      if(CopyBuffer(ctx.hRsi, 0, 1, L, rsi) != L) return false;
      if(CopyRates(ctx.sym, PERIOD_H1, 1, L, h) != L) return false;
      int r = 0, o = R + 2;
      for(int i = 0; i < R; i++)     if(bull ? (h[i].low < h[r].low) : (h[i].high > h[r].high)) r = i;
      for(int i = R + 2; i < L; i++) if(bull ? (h[i].low < h[o].low) : (h[i].high > h[o].high)) o = i;
      bool div = bull ? (h[r].low < h[o].low && rsi[r] > rsi[o]) : (h[r].high > h[o].high && rsi[r] < rsi[o]);
      if(div) { what = "RSI divergence"; return true; }
      for(int i = 0; i < MathMin(RSIExtremeBars, L); i++)
        {
         if(bull && rsi[i] <= RSIBullMax)  { what = "RSI " + DoubleToString(rsi[i], 1); return true; }
         if(!bull && rsi[i] >= RSIBearMin) { what = "RSI " + DoubleToString(rsi[i], 1); return true; }
        }
      return false;
     }

   bool              Check(CSymbolContext *ctx, const SPattern &p, string &trig) const
     {
      trig = "";
      if(!p.touched) return false;
      MqlRates h[];
      ArraySetAsSeries(h, true);
      if(CopyRates(ctx.sym, PERIOD_H1, 1, MathMax(StructureLookback + 2, 3), h) < 3) return false;
      double tol  = PRZTouchToleranceATR * ctx.Atr(PERIOD_H1);
      bool   bull = p.bullish;
      if(bull && h[0].close < p.przLow)   return false;   // closed beyond the PRZ: no
      if(!bull && h[0].close > p.przHigh) return false;

      if(UsePinBar && IsPinBar(h[0], bull) && NearPRZ(h[0], p, tol)) trig = "PinBar";
      else if(UseEngulfing && IsEngulfing(h[0], h[1], bull) && (NearPRZ(h[0], p, tol) || NearPRZ(h[1], p, tol))) trig = "Engulfing";
      else if(UseStructureBreak && IsStructureBreak(h, p)) trig = "StructureBreak";
      if(trig == "") return false;

      if(UseRSIFilter)
        {
         string rw = "";
         if(!RSIAligned(ctx, bull, rw))
           {
            LogV(ctx.sym + " " + p.name + ": " + trig + " rejected - RSI not aligned");
            return false;
           }
         trig += " + " + rw;
        }
      return true;
     }
  };

//+------------------------------------------------------------------+
//| CTradeManager                                                    |
//+------------------------------------------------------------------+
class CTradeManager
  {
private:
   CTrade            m_trade;

   string            Gv(const ulong ticket, const string key) const
     { return GvPrefix() + "P" + IntegerToString((long)ticket) + "_" + key; }

   void              Prepare(const string sym)
     {
      double point = SymbolInfoDouble(sym, SYMBOL_POINT);
      double atr   = GetH1ATR(sym);
      int dev = 10;
      if(point > 0.0 && atr > 0.0) dev = (int)MathMax(10.0, MathRound(0.05 * atr / point));
      m_trade.SetDeviationInPoints(dev);
      m_trade.SetTypeFillingBySymbol(sym);
     }

   bool              Ok() const
     {
      uint rc = m_trade.ResultRetcode();
      return (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL);
     }

   bool              MoveStop(const ulong ticket, const double rawSl, const string reason)
     {
      if(!PositionSelectByTicket(ticket)) return false;
      string sym = PositionGetString(POSITION_SYMBOL);
      bool   buy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double sl  = PositionGetDouble(POSITION_SL);
      double tp  = PositionGetDouble(POSITION_TP);
      double nsl = NormPrice(sym, rawSl);
      double point = SymbolInfoDouble(sym, SYMBOL_POINT);
      if(buy && sl > 0.0 && nsl <= sl + point * 0.5) return false;
      if(!buy && sl > 0.0 && nsl >= sl - point * 0.5) return false;
      MqlTick tk;
      if(!SymbolInfoTick(sym, tk)) return false;
      double minDist = MathMax((double)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL),
                               (double)SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL)) * point;
      if(buy && tk.bid - nsl <= minDist)  return false;
      if(!buy && nsl - tk.ask <= minDist) return false;
      Prepare(sym);
      if(m_trade.PositionModify(ticket, nsl, tp) && Ok())
        {
         Log(sym + " #" + IntegerToString((long)ticket) + " SL -> " + Px(sym, nsl) + " (" + reason + ")");
         return true;
        }
      Log(sym + " #" + IntegerToString((long)ticket) + " SL modify failed: " + m_trade.ResultRetcodeDescription());
      return false;
     }

   bool              ClosePart(const ulong ticket, const double wanted, const string reason)
     {
      if(!PositionSelectByTicket(ticket)) return false;
      string sym  = PositionGetString(POSITION_SYMBOL);
      double cur  = PositionGetDouble(POSITION_VOLUME);
      double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      double vol  = NormVolumeDown(sym, MathMin(wanted, cur));
      if(vol < vmin || cur - vol < vmin - 1e-9)
        {
         LogV(sym + " #" + IntegerToString((long)ticket) + " " + reason + ": volume too small to split, skipped");
         return false;
        }
      Prepare(sym);
      if(m_trade.PositionClosePartial(ticket, vol) && Ok())
        {
         Log(sym + " #" + IntegerToString((long)ticket) + " closed " + DoubleToString(vol, 2) + " lots (" + reason + ")");
         return true;
        }
      Log(sym + " #" + IntegerToString((long)ticket) + " partial close failed: " + m_trade.ResultRetcodeDescription());
      return false;
     }

public:
   void              Init()
     {
      m_trade.SetExpertMagicNumber(MagicNumber);
      m_trade.SetMarginMode();
      m_trade.LogLevel(LOG_LEVEL_ERRORS);
     }

   int               Count(const string sym = "") const
     {
      int n = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
         if(sym != "" && PositionGetString(POSITION_SYMBOL) != sym) continue;
         n++;
        }
      return n;
     }

   bool              Open(const string sym, const bool buy, const double lots, const double sl,
                          const double tp, const string comment)
     {
      Prepare(sym);
      bool sent = buy ? m_trade.Buy(lots, sym, 0.0, sl, tp, comment) : m_trade.Sell(lots, sym, 0.0, sl, tp, comment);
      if(sent && Ok()) return true;
      Log(sym + " order failed: " + IntegerToString((int)m_trade.ResultRetcode()) + " " + m_trade.ResultRetcodeDescription());
      return false;
     }

   void              CloseAll(const string reason)
     {
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
         string sym = PositionGetString(POSITION_SYMBOL);
         Prepare(sym);
         if(m_trade.PositionClose(t) && Ok()) Log(sym + " #" + IntegerToString((long)t) + " closed (" + reason + ")");
         else Log(sym + " #" + IntegerToString((long)t) + " close failed: " + m_trade.ResultRetcodeDescription());
        }
     }

   //--- TP1: partial + SL to entry. TP2: partial + SL to TP1. Then ATR trailing.
   void              Manage()
     {
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
         string sym  = PositionGetString(POSITION_SYMBOL);
         bool   buy  = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         double open = PositionGetDouble(POSITION_PRICE_OPEN);
         double sl   = PositionGetDouble(POSITION_SL);
         double vol  = PositionGetDouble(POSITION_VOLUME);
         if(!GlobalVariableCheck(Gv(ticket, "R")))
           {
            if(sl <= 0.0) continue;
            GlobalVariableSet(Gv(ticket, "R"), MathAbs(open - sl));
            GlobalVariableSet(Gv(ticket, "V"), vol);
            GlobalVariableSet(Gv(ticket, "S"), 0);
            GlobalVariableSet(Gv(ticket, "F"), TakePendingPrzFar(sym));
           }
         double risk  = GlobalVariableGet(Gv(ticket, "R"));
         double vol0  = GlobalVariableGet(Gv(ticket, "V"));
         int    stage = (int)GlobalVariableGet(Gv(ticket, "S"));
         if(risk <= 0.0) continue;
         MqlTick tk;
         if(!SymbolInfoTick(sym, tk)) continue;
         double price = buy ? tk.bid : tk.ask;
         double dir   = buy ? 1.0 : -1.0;
         double rNow  = dir * (price - open) / risk;

         if(stage == 0 && rNow >= TP1_R)
           {
            Log(sym + " #" + IntegerToString((long)ticket) + " TP1 hit (" + DoubleToString(rNow, 2) + "R)");
            ClosePart(ticket, vol0 * TP1_ClosePercent / 100.0, "TP1");
            MoveStop(ticket, open + dir * BreakEvenOffsetR * risk, "TP1 -> SL to entry");
            stage = 1;
            GlobalVariableSet(Gv(ticket, "S"), stage);
           }
         else if(stage == 1 && rNow >= TP2_R)
           {
            Log(sym + " #" + IntegerToString((long)ticket) + " TP2 hit (" + DoubleToString(rNow, 2) + "R)");
            ClosePart(ticket, vol0 * TP2_ClosePercent / 100.0, "TP2");
            MoveStop(ticket, open + dir * TP1_R * risk, "TP2 -> SL to TP1");
            stage = 2;
            GlobalVariableSet(Gv(ticket, "S"), stage);
           }
         if(UseTrailingStop && stage >= TrailStartAfterTP)
           {
            double atr = GetH1ATR(sym);
            if(atr > 0.0) MoveStop(ticket, price - dir * TrailATRMult * atr, "trailing");
           }
        }
     }

   void              CheckPRZInvalidation(const string sym, const double h1Close)
     {
      if(!CloseOnH1CloseBeyondPRZ) return;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
         if(PositionGetString(POSITION_SYMBOL) != sym) continue;
         if(!GlobalVariableCheck(Gv(t, "F"))) continue;
         double far = GlobalVariableGet(Gv(t, "F"));
         if(far <= 0.0 || (int)GlobalVariableGet(Gv(t, "S")) > 0) continue;
         bool buy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         if((buy && h1Close < far) || (!buy && h1Close > far))
           {
            Prepare(sym);
            if(m_trade.PositionClose(t) && Ok())
               Log(sym + " #" + IntegerToString((long)t) + " closed: H1 close beyond PRZ " + Px(sym, far));
           }
        }
     }

   void              CleanupState()
     {
      string head = GvPrefix() + "P";
      for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
        {
         string name = GlobalVariableName(i);
         if(StringFind(name, head) != 0) continue;
         string rest = StringSubstr(name, StringLen(head));
         int us = StringFind(rest, "_");
         if(us <= 0) continue;
         if(!PositionSelectByTicket((ulong)StringToInteger(StringSubstr(rest, 0, us))))
            GlobalVariableDel(name);
        }
     }
  };

//+------------------------------------------------------------------+
//| Globals                                                          |
//+------------------------------------------------------------------+
CHarmonicEngine  g_engine;
CPropRiskManager g_risk;
CTradeManager    g_tm;
CNewsFilter      g_news;
CH1Confirmation  g_confirm;
int              g_lastAnalysisKey = 0;
datetime         g_lastCleanup     = 0;
bool             g_weekendFlat     = false;

//+------------------------------------------------------------------+
//| Pattern helpers                                                  |
//+------------------------------------------------------------------+
string PatternText(const string sym, const SPattern &p)
  {
   return sym + " " + TfName(p.tf) + " " + (p.bullish ? "Bullish " : "Bearish ") + p.name +
          " X=" + Px(sym, p.X) + " A=" + Px(sym, p.A) + " B=" + Px(sym, p.B) + " C=" + Px(sym, p.C) +
          " AB/XA=" + DoubleToString(p.rAB, 3) + " BC/AB=" + DoubleToString(p.rBC, 3) +
          " PRZ=[" + Px(sym, p.przLow) + " - " + Px(sym, p.przHigh) + "]";
  }

string TradedGv(const string id) { return GvPrefix() + "T" + IntegerToString((long)HashString(id)); }

void KillPattern(CSymbolContext *ctx, SPattern &p, const string why)
  {
   p.state = PATTERN_DEAD;
   LogV("Setup dropped: " + ctx.sym + " " + TfName(p.tf) + " " + p.name + " - " + why);
  }

bool ApplyH1Bar(SPattern &p, const MqlRates &b, string &why)
  {
   if(p.bullish)
     {
      if(!p.touched && b.high > p.C) { why = "price exceeded C before the PRZ"; return false; }
      if(!p.touched && b.low <= p.przHigh) { p.touched = true; p.touchTime = b.time; p.extreme = b.low; }
      if(p.touched)
        {
         if(b.low < p.extreme) p.extreme = b.low;
         if(b.low < p.przLow) p.overshoot = true;
         if(b.low < p.przLow - p.invBuf) { why = "PRZ broken"; return false; }
        }
     }
   else
     {
      if(!p.touched && b.low < p.C) { why = "price exceeded C before the PRZ"; return false; }
      if(!p.touched && b.high >= p.przLow) { p.touched = true; p.touchTime = b.time; p.extreme = b.high; }
      if(p.touched)
        {
         if(b.high > p.extreme) p.extreme = b.high;
         if(b.high > p.przHigh) p.overshoot = true;
         if(b.high > p.przHigh + p.invBuf) { why = "PRZ broken"; return false; }
        }
     }
   return true;
  }

bool MoveMissed(const SPattern &p, const MqlRates &b)
  {
   if(!p.touched || b.time <= p.touchTime) return false;
   if(p.bullish) return (b.high >= p.extreme + MissedMoveFraction * (p.C - p.extreme));
   return (b.low <= p.extreme - MissedMoveFraction * (p.extreme - p.C));
  }

bool InitTouchState(CSymbolContext *ctx, SPattern &p, string &why)
  {
   datetime lastClosed = iTime(ctx.sym, PERIOD_H1, 1);
   if(lastClosed <= p.tC) return true;
   MqlRates h[];
   ArraySetAsSeries(h, false);
   int n = CopyRates(ctx.sym, PERIOD_H1, p.tC, lastClosed, h);
   for(int i = 0; i < n; i++)
     {
      if(!ApplyH1Bar(p, h[i], why)) return false;
      if(MoveMissed(p, h[i])) { why = "reversal already played out"; return false; }
     }
   return true;
  }

//+------------------------------------------------------------------+
//| 08:00 UK analysis                                                |
//+------------------------------------------------------------------+
void ScanTimeframe(CSymbolContext *ctx, const ENUM_TIMEFRAMES tf, SPattern &setups[], int &seen)
  {
   double atr = ctx.Atr(tf);
   if(atr <= 0.0) { Log(ctx.sym + " " + TfName(tf) + ": ATR not ready, skipped"); return; }
   CSwingDetector *sw = (tf == PERIOD_D1) ? GetPointer(ctx.swD1) : GetPointer(ctx.swH4);
   CVolumeProfile *vp = (tf == PERIOD_D1) ? GetPointer(ctx.vpD1) : GetPointer(ctx.vpH4);

   SPattern found[];
   int n = g_engine.FindPatterns(ctx.sym, tf, sw.swings, found);
   bool continuous = (ScanSchedule == SCAN_EVERY_H4);
   for(int i = 0; i < n; i++)
     {
      //--- continuous mode: each pattern is evaluated once, when it first appears
      if(continuous)
        {
         if(ctx.IsKnown(found[i].id)) continue;
         ctx.Remember(found[i].id);
        }
      seen++;
      string tag = PatternText(ctx.sym, found[i]);
      if(GlobalVariableCheck(TradedGv(found[i].id))) { LogV("  already traded: " + tag); continue; }
      found[i].invBuf = InvalidationATRMult * atr;
      if(SetupValidHours > 0)
        {
         datetime validUntil = ServerNow() + SetupValidHours * 3600;
         if(validUntil < found[i].expiry) found[i].expiry = validUntil;
        }
      if(ServerNow() > found[i].expiry) { LogV("  expired: " + tag); continue; }

      int shiftC = iBarShift(ctx.sym, tf, found[i].tC, false);
      if(shiftC > 0)
        {
         if(found[i].bullish)
           {
            int hi = iHighest(ctx.sym, tf, MODE_HIGH, shiftC, 0);
            if(hi >= 0 && iHigh(ctx.sym, tf, hi) > found[i].C) { LogV("  C exceeded: " + tag); continue; }
           }
         else
           {
            int lo = iLowest(ctx.sym, tf, MODE_LOW, shiftC, 0);
            if(lo >= 0 && iLow(ctx.sym, tf, lo) < found[i].C) { LogV("  C exceeded: " + tag); continue; }
           }
        }
      string why = "";
      if(!InitTouchState(ctx, found[i], why)) { LogV("  invalid (" + why + "): " + tag); continue; }

      //--- confluence: PRZ must line up with volume profile and/or key S/R (ConfluenceMode)
      double tol = ConfluenceATR * atr;
      double zLo = found[i].przLow - tol, zHi = found[i].przHigh + tol;
      string vpWhat = "-", srWhat = "-";
      bool vpOk = UseVolumeProfile && vp.Confluence(ctx.sym, zLo, zHi, vpWhat);
      bool srOk = UseSupportResistance && ctx.sr.Confluence(ctx.sym, zLo, zHi, srWhat);
      if(ConfluenceMode == CONF_BOTH && !(vpOk && srOk))
        { LogV("  needs volume profile AND S/R (vp " + (vpOk ? "yes" : "no") + ", S/R " + (srOk ? "yes" : "no") + "): " + tag); continue; }
      if(ConfluenceMode == CONF_ANY && !(vpOk || srOk))
        { LogV("  no volume-profile or S/R confluence: " + tag); continue; }
      found[i].confluence = vpWhat + " | " + srWhat;

      int k = ArraySize(setups);
      ArrayResize(setups, k + 1);
      setups[k] = found[i];
     }
  }

void AnalyseSymbol(CSymbolContext *ctx)
  {
   double atrD1 = ctx.Atr(PERIOD_D1), atrH4 = ctx.Atr(PERIOD_H4);
   bool okD1 = atrD1 > 0.0 && ctx.swD1.Update(ctx.sym, PERIOD_D1, SwingLookbackBars, SwingDepth, SwingDeviation * atrD1, SwingBackstep);
   bool okH4 = atrH4 > 0.0 && ctx.swH4.Update(ctx.sym, PERIOD_H4, SwingLookbackBars, SwingDepth, SwingDeviation * atrH4, SwingBackstep);
   if(!okD1 || !okH4)
     {
      ctx.report = "data not ready at analysis";
      Log("ANALYSIS " + ctx.sym + ": history/indicators not ready - no setups today");
      ArrayResize(ctx.pats, 0);
      return;
     }
   ctx.vpD1.Build(ctx.sym, PERIOD_D1, VPLookbackD1);
   ctx.vpH4.Build(ctx.sym, PERIOD_H4, VPLookbackH4);
   ctx.sr.Build(ctx.sym, ctx.swD1.swings, ctx.swH4.swings, SRClusterATR * atrD1);

   SPattern setups[];
   int seen = 0;
   ScanTimeframe(ctx, PERIOD_D1, setups, seen);
   ScanTimeframe(ctx, PERIOD_H4, setups, seen);

   if(ScanSchedule == SCAN_DAILY_UK)
      ArrayResize(ctx.pats, 0);                       // daily mode: today's setups replace yesterday's
   for(int i = 0; i < ArraySize(setups); i++)         // continuous mode: new setups join the live list
     {
      int k = ArraySize(ctx.pats);
      ArrayResize(ctx.pats, k + 1);
      ctx.pats[k] = setups[i];
     }
   if(ScanSchedule == SCAN_EVERY_H4 && ArraySize(setups) == 0)
     {
      ctx.report = IntegerToString(ArraySize(ctx.pats)) + " setup(s) live";
      return;                                         // keep the log quiet on bars with nothing new
     }

   Log("ANALYSIS " + ctx.sym + ": POC(D1) " + Px(ctx.sym, ctx.vpD1.poc) + " VA(D1) " + Px(ctx.sym, ctx.vpD1.val) + "-" +
       Px(ctx.sym, ctx.vpD1.vah) + ", " + IntegerToString(ArraySize(ctx.sr.levels)) + " S/R levels, " +
       IntegerToString(seen) + " harmonic candidate(s), " + IntegerToString(ArraySize(setups)) + " fully aligned");
   for(int i = 0; i < ArraySize(setups); i++)
      Log("  SETUP: " + PatternText(ctx.sym, setups[i]) + " | " + setups[i].confluence +
          (setups[i].touched ? " | PRZ already reached" : "") + " | valid until " + TimeToString(setups[i].expiry));
   ctx.report = (ArraySize(ctx.pats) == 0) ? "no aligned setup" :
                IntegerToString(ArraySize(ctx.pats)) + " setup(s) live";
  }

void RunAnalysis()
  {
   Log("=== DAILY UK ANALYSIS (" + TimeToString(UkTime(UtcNow()), TIME_DATE | TIME_MINUTES) + " UK) ===");
   for(int i = 0; i < ArraySize(g_ctx); i++)
      if(g_ctx[i] != NULL) AnalyseSymbol(g_ctx[i]);
  }

void CheckSchedule()
  {
   if(ScanSchedule == SCAN_EVERY_H4)
     {
      //--- 24h mode: analyse a symbol whenever a new H4 bar opens (D1 is re-read at the same time)
      for(int i = 0; i < ArraySize(g_ctx); i++)
        {
         CSymbolContext *c = g_ctx[i];
         datetime t = iTime(c.sym, PERIOD_H4, 0);
         if(t == 0 || t == c.lastH4) continue;
         c.lastH4 = t;
         AnalyseSymbol(c);
        }
      return;
     }
   datetime uk = UkTime(UtcNow());
   MqlDateTime s;
   TimeToStruct(uk, s);
   if(s.day_of_week == 0 || s.day_of_week == 6) return;
   int key = DayKey(uk);
   if(key == g_lastAnalysisKey) return;
   int nowMin = s.hour * 60 + s.min, target = AnalysisHourUK * 60 + AnalysisMinuteUK;
   if(nowMin < target) return;
   g_lastAnalysisKey = key;
   GlobalVariableSet(GvPrefix() + "LastAnalysis", key);
   if(nowMin > target + AnalysisGraceMinutes)
     {
      Log("08:00 UK analysis window missed today (terminal started late) - no new setups until tomorrow");
      for(int i = 0; i < ArraySize(g_ctx); i++) { ArrayResize(g_ctx[i].pats, 0); g_ctx[i].report = "analysis window missed"; }
      return;
     }
   RunAnalysis();
  }

//+------------------------------------------------------------------+
//| Execution                                                        |
//+------------------------------------------------------------------+
void TickInvalidate(CSymbolContext *ctx)
  {
   MqlTick tk;
   if(!SymbolInfoTick(ctx.sym, tk)) return;
   for(int i = 0; i < ArraySize(ctx.pats); i++)
     {
      if(ctx.pats[i].state != PATTERN_WAITING) continue;
      if(ServerNow() > ctx.pats[i].expiry) { KillPattern(ctx, ctx.pats[i], "expired"); continue; }
      if(ctx.pats[i].bullish)
        {
         if(tk.bid < ctx.pats[i].przLow - ctx.pats[i].invBuf) KillPattern(ctx, ctx.pats[i], "price broke through the PRZ");
         else if(!ctx.pats[i].touched && tk.bid > ctx.pats[i].C) KillPattern(ctx, ctx.pats[i], "price exceeded C");
        }
      else
        {
         if(tk.ask > ctx.pats[i].przHigh + ctx.pats[i].invBuf) KillPattern(ctx, ctx.pats[i], "price broke through the PRZ");
         else if(!ctx.pats[i].touched && tk.ask < ctx.pats[i].C) KillPattern(ctx, ctx.pats[i], "price exceeded C");
        }
     }
  }

bool TryEnter(CSymbolContext *ctx, SPattern &p, const string trig)
  {
   string sym = ctx.sym, why = "";
   string tag = sym + " " + TfName(p.tf) + " " + p.name + " [" + trig + "]";
   if(g_risk.Blocked(why))                     { LogV(tag + " blocked: " + why); return false; }
   if(g_weekendFlat)                           { LogV(tag + " blocked: weekend close window"); return false; }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
     { LogV(tag + " blocked: algo trading disabled"); return false; }
   if(SymbolInfoInteger(sym, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL) { LogV(tag + " blocked: symbol not fully tradable"); return false; }
   if(g_tm.Count() >= MaxOpenTrades)           { LogV(tag + " blocked: MaxOpenTrades"); return false; }
   if(g_tm.Count(sym) >= MaxTradesPerSymbol)   { LogV(tag + " blocked: MaxTradesPerSymbol"); return false; }
   if(g_risk.TradesToday() >= MaxTradesPerDay) { LogV(tag + " blocked: MaxTradesPerDay"); return false; }
   if(g_news.IsBlackout(ctx, why))             { LogV(tag + " blocked by news: " + why); return false; }

   MqlTick tk;
   if(!SymbolInfoTick(sym, tk)) return false;
   double atr = ctx.Atr(PERIOD_H1);
   if(atr <= 0.0) return false;
   if(tk.ask - tk.bid > MaxSpreadATR * atr)    { LogV(tag + " blocked: spread too wide"); return false; }

   bool   buy = p.bullish;
   double entry = buy ? tk.ask : tk.bid;
   if(buy && entry > p.przHigh + MaxEntryDistanceATR * atr) { LogV(tag + " skipped: too far above PRZ"); return false; }
   if(!buy && entry < p.przLow - MaxEntryDistanceATR * atr) { LogV(tag + " skipped: too far below PRZ"); return false; }

   double sl = buy ? MathMin(p.extreme, p.przLow) - SL_BufferATR * atr : MathMax(p.extreme, p.przHigh) + SL_BufferATR * atr;
   double point = SymbolInfoDouble(sym, SYMBOL_POINT);
   double minDist = (double)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL) * point + 2.0 * point;
   if(buy) sl = MathMin(sl, tk.bid - minDist); else sl = MathMax(sl, tk.ask + minDist);
   sl = NormPrice(sym, sl);
   double risk = MathAbs(entry - sl);
   if(risk <= 0.0) return false;
   double tp = (TP3_R > 0.0) ? NormPrice(sym, buy ? entry + TP3_R * risk : entry - TP3_R * risk) : 0.0;

   double lossMoney = 0.0;
   double lots = g_risk.CalcLots(sym, buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, entry, sl, lossMoney, why);
   if(lots <= 0.0) { Log(tag + " skipped: " + why); return false; }
   if(!g_risk.WorstCaseOk(lossMoney, why)) { Log(tag + " skipped by prop-risk check: " + why); return false; }

   string comment = "HEA " + p.name + " " + TfName(p.tf);
   ctx.pendingPrzFar = buy ? p.przLow : p.przHigh;
   if(!g_tm.Open(sym, buy, lots, sl, tp, comment)) { ctx.pendingPrzFar = 0.0; return false; }

   p.state = PATTERN_TRADED;
   GlobalVariableSet(TradedGv(p.id), (double)ServerNow());
   g_risk.RecordTrade();
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   Log("TRADE OPENED: " + (buy ? "BUY " : "SELL ") + DoubleToString(lots, 2) + " " + tag +
       " entry~" + Px(sym, entry) + " SL=" + Px(sym, sl) + " TP3=" + Px(sym, tp) +
       " | risk " + Money(lossMoney) + " = " + DoubleToString(lossMoney / bal * 100.0, 3) + "% (target " +
       DoubleToString(RiskPercentForProfile(), 2) + "%) | " + p.confluence);
   g_tm.Manage();
   return true;
  }

void OnNewH1Bar(CSymbolContext *ctx)
  {
   MqlRates b[];
   ArraySetAsSeries(b, true);
   if(CopyRates(ctx.sym, PERIOD_H1, 1, 1, b) != 1) return;
   g_tm.CheckPRZInvalidation(ctx.sym, b[0].close);
   for(int i = 0; i < ArraySize(ctx.pats); i++)
     {
      if(ctx.pats[i].state != PATTERN_WAITING) continue;
      string why = "";
      bool wasTouched = ctx.pats[i].touched;
      if(!ApplyH1Bar(ctx.pats[i], b[0], why)) { KillPattern(ctx, ctx.pats[i], why); continue; }
      if(!wasTouched && ctx.pats[i].touched)
         Log("PRZ REACHED: " + PatternText(ctx.sym, ctx.pats[i]) + " - waiting for H1 confirmation");
      string trig = "";
      if(g_confirm.Check(ctx, ctx.pats[i], trig))
        {
         Log("H1 CONFIRMATION " + trig + ": " + PatternText(ctx.sym, ctx.pats[i]));
         if(TryEnter(ctx, ctx.pats[i], trig)) continue;
        }
      if(MoveMissed(ctx.pats[i], b[0])) KillPattern(ctx, ctx.pats[i], "reversal ran without a valid entry");
     }
  }

void PurgePatterns(CSymbolContext *ctx)
  {
   for(int i = ArraySize(ctx.pats) - 1; i >= 0; i--)
     {
      if(ctx.pats[i].state == PATTERN_WAITING) continue;
      int n = ArraySize(ctx.pats);
      if(i != n - 1) ctx.pats[i] = ctx.pats[n - 1];
      ArrayResize(ctx.pats, n - 1);
     }
  }

void ProcessSymbol(CSymbolContext *ctx)
  {
   TickInvalidate(ctx);
   datetime t = iTime(ctx.sym, PERIOD_H1, 0);
   if(t != 0 && t != ctx.lastH1)
     {
      bool first = (ctx.lastH1 == 0);
      ctx.lastH1 = t;
      if(!first) OnNewH1Bar(ctx);
     }
   PurgePatterns(ctx);
  }

void CheckWeekend()
  {
   if(!CloseBeforeWeekend) { g_weekendFlat = false; return; }
   MqlDateTime s;
   TimeToStruct(UkTime(UtcNow()), s);
   bool flat = (s.day_of_week == 5 && s.hour >= FridayCloseHourUK) || s.day_of_week == 6 || s.day_of_week == 0;
   if(flat && !g_weekendFlat && g_tm.Count() > 0) g_tm.CloseAll("weekend close");
   g_weekendFlat = flat;
  }

void UpdateDashboard()
  {
   if(!ShowDashboard) return;
   double eq = AccountInfoDouble(ACCOUNT_EQUITY), init = g_risk.Initial();
   string s = "HarmonicEA v2  |  risk " + DoubleToString(RiskPercentForProfile(), 2) + "% per trade  |  UK " +
              TimeToString(UkTime(UtcNow()), TIME_MINUTES) + "\n";
   s += "Balance " + Money(AccountInfoDouble(ACCOUNT_BALANCE)) + "  Equity " + Money(eq) +
        "  P/L " + DoubleToString((eq - init) / init * 100.0, 2) + "%";
   if(g_risk.TargetPercent() > 0.0) s += "  target +" + DoubleToString(g_risk.TargetPercent(), 1) + "%";
   s += "\nDaily floor " + Money(g_risk.DailyFloor()) + " (EA guard " + Money(g_risk.SafeDaily()) + ")   Max-loss floor " +
        Money(g_risk.OverallFloor()) + " (EA guard " + Money(g_risk.SafeOverall()) + ")\n";
   s += "Trading days " + IntegerToString(g_risk.TradingDays()) + "/" + IntegerToString(MinTradingDays) +
        "   trades today " + IntegerToString(g_risk.TradesToday()) + "/" + IntegerToString(MaxTradesPerDay) +
        "   open " + IntegerToString(g_tm.Count()) + "/" + IntegerToString(MaxOpenTrades) + "\n";
   string why = "";
   if(g_risk.Blocked(why)) s += "TRADING BLOCKED: " + why + "\n";
   for(int i = 0; i < ArraySize(g_ctx); i++)
     {
      CSymbolContext *c = g_ctx[i];
      s += c.sym + ": " + c.report;
      for(int k = 0; k < ArraySize(c.pats); k++)
         s += "  [" + TfName(c.pats[k].tf) + " " + (c.pats[k].bullish ? "Bull " : "Bear ") + c.pats[k].name +
              (c.pats[k].touched ? " @PRZ" : "") + "]";
      s += "\n";
     }
   Comment(s);
  }

void RunCycle()
  {
   string why = "";
   if(g_risk.CheckLimits(why)) g_tm.CloseAll(why);
   CheckWeekend();
   CheckSchedule();
   for(int i = 0; i < ArraySize(g_ctx); i++)
      if(g_ctx[i] != NULL) ProcessSymbol(g_ctx[i]);
   g_tm.Manage();
   if(ServerNow() - g_lastCleanup > 300) { g_tm.CleanupState(); g_lastCleanup = ServerNow(); }
   UpdateDashboard();
  }

//+------------------------------------------------------------------+
//| Symbol resolution (Nasdaq names differ per broker)               |
//+------------------------------------------------------------------+
bool IsNasdaqName(const string s)
  {
   string u = s;
   StringToUpper(u);
   return (StringFind(u, "NAS") >= 0 || StringFind(u, "US100") >= 0 || StringFind(u, "USTEC") >= 0 ||
           StringFind(u, "NDX") >= 0 || StringFind(u, "NQ") == 0);
  }

string ResolveSymbol(const string name)
  {
   bool custom = false;
   string full = name + InpSymbolSuffix;
   if(SymbolExist(full, custom)) return full;
   if(SymbolExist(name, custom)) return name;
   if(!IsNasdaqName(name)) return "";
   string al[];
   int n = StringSplit(NasdaqAliases, ',', al);
   for(int i = 0; i < n; i++)
     {
      string a = al[i];
      StringTrimLeft(a); StringTrimRight(a);
      if(a == "") continue;
      if(SymbolExist(a + InpSymbolSuffix, custom)) return a + InpSymbolSuffix;
      if(SymbolExist(a, custom)) return a;
     }
   for(int i = 0; i < SymbolsTotal(false); i++)
     {
      string s = SymbolName(i, false);
      if(IsNasdaqName(s)) return s;
     }
   return "";
  }

bool ValidateInputs()
  {
   if(RatioTolerance < 0.0 || RatioTolerance > 0.2) { Log("RatioTolerance must be in [0, 0.2]"); return false; }
   if(TP1_R <= 0.0 || TP2_R <= TP1_R || (TP3_R > 0.0 && TP3_R <= TP2_R)) { Log("Require 0 < TP1_R < TP2_R < TP3_R"); return false; }
   if(TP1_ClosePercent < 0.0 || TP2_ClosePercent < 0.0 || TP1_ClosePercent + TP2_ClosePercent >= 100.0)
     { Log("TP1_ClosePercent + TP2_ClosePercent must be below 100"); return false; }
   if(MaxDailyLossPercent <= SafetyBufferPercent || MaxOverallLossPercent <= SafetyBufferPercent)
     { Log("SafetyBufferPercent must be smaller than the loss limits"); return false; }
   if(MaxOpenTrades < 1 || MaxTradesPerSymbol < 1 || MaxTradesPerDay < 1) { Log("Trade counts must be >= 1"); return false; }
   if(AnalysisHourUK < 0 || AnalysisHourUK > 23 || AnalysisMinuteUK < 0 || AnalysisMinuteUK > 59) { Log("Invalid analysis time"); return false; }
   if(!UsePinBar && !UseEngulfing && !UseStructureBreak) { Log("Enable at least one H1 confirmation"); return false; }
   return true;
  }

//+------------------------------------------------------------------+
//| Expert events                                                    |
//+------------------------------------------------------------------+
int OnInit()
  {
   if(!ValidateInputs()) return INIT_PARAMETERS_INCORRECT;
   if(!g_risk.Init()) return INIT_FAILED;
   g_engine.Init();
   if(g_engine.DefCount() == 0) { Log("No pattern types enabled"); return INIT_PARAMETERS_INCORRECT; }
   g_tm.Init();
   g_news.Init();

   string parts[];
   int n = StringSplit(InpSymbols, ',', parts);
   for(int i = 0; i < n; i++)
     {
      string s = parts[i];
      StringTrimLeft(s); StringTrimRight(s);
      if(s == "") continue;
      string real = ResolveSymbol(s);
      if(real == "" || !SymbolSelect(real, true)) { Log("Symbol not found at this broker: " + s); continue; }
      if(FindContext(real) != NULL) continue;
      CSymbolContext *c = new CSymbolContext();
      if(!c.Init(real)) { delete c; continue; }
      int k = ArraySize(g_ctx);
      ArrayResize(g_ctx, k + 1);
      g_ctx[k] = c;
      Log("Watching " + real + (real != s ? " (for " + s + ")" : ""));
     }
   if(ArraySize(g_ctx) == 0) { Log("No valid symbols"); return INIT_FAILED; }

   //--- remember today's analysis across restarts so it never runs twice
   if(GlobalVariableCheck(GvPrefix() + "LastAnalysis"))
      g_lastAnalysisKey = (int)GlobalVariableGet(GvPrefix() + "LastAnalysis");

   EventSetTimer((uint)MathMax(1, TimerSeconds));
   Log("Initialised: " + IntegerToString(g_engine.DefCount()) + " harmonic patterns (no Crab), risk " +
       DoubleToString(RiskPercentForProfile(), 2) + "%, analysis " + StringFormat("%02d:%02d", AnalysisHourUK, AnalysisMinuteUK) +
       " UK, server UTC offset " + DoubleToString(ServerOffsetSeconds() / 3600.0, 1) + "h, UK now " +
       TimeToString(UkTime(UtcNow()), TIME_DATE | TIME_MINUTES));
   if(AnalyzeOnInit) { Log("AnalyzeOnInit is ON (testing only)"); RunAnalysis(); }
   RunCycle();
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   for(int i = 0; i < ArraySize(g_ctx); i++)
      if(g_ctx[i] != NULL) delete g_ctx[i];
   ArrayResize(g_ctx, 0);
   Comment("");
  }

void OnTick()  { RunCycle(); }
void OnTimer() { RunCycle(); }
//+------------------------------------------------------------------+
