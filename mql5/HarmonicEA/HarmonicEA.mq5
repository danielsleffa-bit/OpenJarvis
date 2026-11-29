//+------------------------------------------------------------------+
//|                                                  HarmonicEA.mq5  |
//|  Multi-symbol harmonic pattern Expert Advisor for MetaTrader 5   |
//|                                                                  |
//|  - Detects Gartley, Bat, Butterfly, Crab, Shark and Cypher       |
//|    patterns on D1 and H4 (XABC confirmed, D projected as a PRZ). |
//|  - Waits for price to reach the PRZ and for an H1 confirmation   |
//|    (pin bar / engulfing / minor structure break, with optional   |
//|    RSI divergence, PRZ-reclaim and momentum filters).            |
//|  - Sizes every trade from the real stop distance as a % of the   |
//|    current balance (account-size agnostic).                      |
//|  - Partial take profits, break-even, optional ATR trailing stop, |
//|    daily / overall loss protection, spread and news filters.     |
//+------------------------------------------------------------------+
#property copyright "OpenJarvis"
#property version   "1.00"
#property description "Harmonic pattern EA: D1/H4 detection, H1 confirmation, % risk sizing"

#include <Trade\Trade.mqh>

//+------------------------------------------------------------------+
//| Inputs                                                           |
//+------------------------------------------------------------------+
input group "=== Symbols ==="
input string InpSymbols              = "EURUSD,GBPUSD,GBPJPY"; // Comma-separated symbols
input string InpSymbolSuffix         = "";                     // Broker suffix, e.g. ".m"

input group "=== Risk ==="
input double RiskPercent             = 0.5;   // Risk per trade, % of current balance
input double MaxDailyLossPercent     = 5.0;   // Max daily loss, % of day-start balance (equity based)
input double MaxOverallLossPercent   = 10.0;  // Max overall loss, % of reference balance
input bool   CloseAllOnLossLimit     = true;  // Close EA positions when a loss limit is hit
input bool   ResetOverallReference   = false; // Reset overall reference balance to current balance on init
input int    MaxOpenTrades           = 1;     // Max simultaneous EA positions (all symbols)
input int    MaxTradesPerSymbol      = 1;     // Max simultaneous EA positions per symbol

input group "=== Pattern detection ==="
input bool   ScanD1                  = true;  // Detect patterns on D1
input bool   ScanH4                  = true;  // Detect patterns on H4
input double RatioTolerance          = 0.025; // Fibonacci ratio tolerance (+/-)
input int    SwingDepth              = 5;     // Swing depth: bars on each side of a pivot
input double SwingDeviation          = 0.5;   // Min leg size between pivots, x ATR(14) of the pattern TF
input int    SwingBackstep           = 3;     // Min bars between consecutive pivots
input int    SwingLookbackBars       = 300;   // Bars scanned for swings
input int    PivotCombosToScan       = 3;     // How many recent XABC pivot windows to test
input int    PatternExpiryBars       = 20;    // Pattern expires N pattern-TF bars after point C
input double InvalidationATRMult     = 0.5;   // PRZ invalid when price goes this x ATR(pattern TF) beyond it
input double MissedMoveFraction      = 0.382; // Drop pattern if price retraces this fraction of CD with no entry
input bool   EnableGartley           = true;
input bool   EnableBat               = true;
input bool   EnableButterfly         = true;
input bool   EnableCrab              = true;
input bool   EnableShark             = true;
input bool   EnableCypher            = true;

input group "=== H1 confirmation (strong: any one enabled) ==="
input bool   UsePinBar               = true;  // Pin bar / rejection candle at the PRZ
input bool   UseEngulfing            = true;  // Engulfing candle closing beyond previous high/low
input bool   UseStructureBreak       = true;  // Close beyond the minor H1 swing formed since the PRZ touch
input double PinWickRatio            = 0.60;  // Pin bar: rejection wick / range >=
input double PinMaxBodyRatio         = 0.35;  // Pin bar: body / range <=
input int    StructureLookback       = 6;     // H1 bars examined for the minor structure

input group "=== H1 secondary filters (optional, all must pass when on) ==="
input bool   RequireRSIDivergence    = false; // Regular RSI divergence on H1
input int    RSIPeriod               = 14;
input int    RSIDivLookback          = 30;    // Bars searched for divergence
input int    RSIDivRecentBars        = 5;     // Window holding the most recent extreme
input bool   RequireCloseInsidePRZ   = false; // Overshoot of PRZ then close back inside it
input bool   RequireMomentumClose    = false; // Confirmation candle closes in trade direction
input double PRZTouchToleranceATR    = 0.10;  // Candle "at the PRZ" tolerance, x ATR(H1)
input double MaxEntryDistanceATR     = 1.5;   // Skip entry if price is further than this x ATR(H1) from the PRZ

input group "=== Trade management ==="
input double SL_BufferATR            = 0.5;   // Stop beyond PRZ / D extreme by this x ATR(H1)
input double TP1_R                   = 1.0;   // TP1 in R multiples
input double TP2_R                   = 2.0;   // TP2 in R multiples
input double TP3_R                   = 3.0;   // TP3 (broker TP) in R multiples, 0 = none
input double TP1_ClosePercent        = 40.0;  // % of initial volume closed at TP1
input double TP2_ClosePercent        = 30.0;  // % of initial volume closed at TP2
input bool   MoveToBreakEvenAfterTP1 = true;  // Move SL to break-even after TP1
input double BreakEvenOffsetPips     = 1.0;   // Break-even offset (pips in profit)
input bool   LockTP1AfterTP2         = true;  // After TP2 move SL to the TP1 level
input bool   UseTrailingStop         = false; // ATR trailing stop
input int    TrailStartAfterTP       = 1;     // Start trailing after TP1 (1) or TP2 (2), 0 = immediately
input double TrailATRMult            = 1.5;   // Trailing distance, x ATR(H1)
input bool   CloseOnH1CloseBeyondPRZ = false; // Close before TP1 if an H1 candle closes beyond the PRZ

input group "=== Filters ==="
input double MaxSpreadPips           = 3.0;   // Max spread for entries (pips)
input bool   UseNewsFilter           = false; // Enable news blackout
input bool   UseCalendarNews         = true;  // Use the MT5 economic calendar (high impact, live only)
input string ManualNewsTimes         = "";    // Extra events, server time "YYYY.MM.DD HH:MI;..."
input int    NewsMinutesBefore       = 60;
input int    NewsMinutesAfter        = 30;

input group "=== Execution ==="
input ulong  MagicNumber             = 20261127;
input double SlippagePips            = 2.0;
input int    TimerSeconds            = 1;
input bool   VerboseLogging          = true;
input bool   ShowDashboard           = true;

//+------------------------------------------------------------------+
//| Enums / structs                                                  |
//+------------------------------------------------------------------+
enum ENUM_PATTERN_STATE
  {
   PATTERN_WAITING = 0,   // waiting for PRZ + confirmation
   PATTERN_TRADED  = 1,   // trade opened from it
   PATTERN_DEAD    = 2    // invalidated / expired
  };

struct SSwing
  {
   double   price;
   datetime time;
   int      type;     // +1 swing high, -1 swing low
   int      index;    // bar index (oldest = 0) inside the scanned window
  };

struct SPatternDef
  {
   string name;
   double abMin, abMax;   // AB / XA
   double bcMin, bcMax;   // BC / AB
   double cdMin, cdMax;   // CD / BC
   double adMin, adMax;   // AD / XA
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
   double            invBuf;      // invalidation distance beyond the PRZ
   datetime          expiry;
   int               state;
   bool              touched;     // an H1 candle reached the PRZ
   datetime          touchTime;
   bool              overshoot;   // price traded beyond the PRZ far edge
   double            extreme;     // D extreme since the touch
  };

//+------------------------------------------------------------------+
//| Small helpers                                                    |
//+------------------------------------------------------------------+
void Log(const string msg)  { Print("[HarmonicEA] ", msg); }
void LogV(const string msg) { if(VerboseLogging) Print("[HarmonicEA] ", msg); }

string TfName(const ENUM_TIMEFRAMES tf)
  {
   string s = EnumToString(tf);
   StringReplace(s, "PERIOD_", "");
   return s;
  }

//--- 1 pip = 10 points on 3/5-digit quotes, 1 point otherwise
double PipSize(const string sym)
  {
   int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double point  = SymbolInfoDouble(sym, SYMBOL_POINT);
   return (digits == 3 || digits == 5) ? point * 10.0 : point;
  }

string Px(const string sym, const double v)
  {
   return DoubleToString(v, (int)SymbolInfoInteger(sym, SYMBOL_DIGITS));
  }

double NormPrice(const string sym, const double price)
  {
   int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double ts     = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(ts <= 0.0)
      return NormalizeDouble(price, digits);
   return NormalizeDouble(MathRound(price / ts) * ts, digits);
  }

int VolumeDigits(const double step)
  {
   int d = 0;
   while(d < 8)
     {
      double scaled = step * MathPow(10.0, d);
      if(MathAbs(scaled - MathRound(scaled)) < 1e-8)
         break;
      d++;
     }
   return d;
  }

double NormVolumeDown(const string sym, const double vol)
  {
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(step <= 0.0)
      step = 0.01;
   double v = MathFloor(vol / step + 1e-9) * step;
   return NormalizeDouble(v, VolumeDigits(step));
  }

double BufferValue(const int handle, const int buffer, const int shift)
  {
   if(handle == INVALID_HANDLE)
      return 0.0;
   double b[1];
   if(CopyBuffer(handle, buffer, shift, 1, b) != 1)
      return 0.0;
   return b[0];
  }

bool InRange(const double v, const double lo, const double hi, const double tol)
  {
   return (v >= lo - tol && v <= hi + tol);
  }

//--- forward declarations (defined after the symbol contexts)
double GetH1ATR(const string sym);
double TakePendingPrzFar(const string sym);

//+------------------------------------------------------------------+
//| CSwingDetector: ZigZag-style alternating pivots on closed bars   |
//+------------------------------------------------------------------+
class CSwingDetector
  {
public:
   SSwing            swings[];

   //--- Rebuild the pivot list. minMove is the minimum leg size in price.
   bool              Update(const string sym, const ENUM_TIMEFRAMES tf, const int lookback,
                            const int depth, const double minMove, const int backstep)
     {
      MqlRates r[];
      ArraySetAsSeries(r, false);                       // r[0] = oldest
      int n = CopyRates(sym, tf, 1, lookback, r);       // closed bars only
      if(n < depth * 2 + 10)
         return false;

      ArrayResize(swings, 0);
      for(int i = depth; i < n - depth; i++)
        {
         bool isHigh = true, isLow = true;
         for(int k = 1; k <= depth; k++)
           {
            if(r[i - k].high >= r[i].high) isHigh = false;   // strictly above left side
            if(r[i + k].high >  r[i].high) isHigh = false;   // not exceeded on right side
            if(r[i - k].low  <= r[i].low)  isLow  = false;
            if(r[i + k].low  <  r[i].low)  isLow  = false;
           }
         if(isHigh && isLow)
           {
            //--- outside bar: keep the side that continues alternation
            int last = ArraySize(swings) > 0 ? swings[ArraySize(swings) - 1].type : 0;
            if(last == 0)
               continue;
            isHigh = (last == -1);
            isLow  = (last == 1);
           }
         if(isHigh)
            AddPivot(r[i].high, r[i].time, 1, i, minMove, backstep);
         if(isLow)
            AddPivot(r[i].low, r[i].time, -1, i, minMove, backstep);
        }
      return true;
     }

   int               Count() const { return ArraySize(swings); }

private:
   void              AddPivot(const double price, const datetime time, const int type,
                              const int index, const double minMove, const int backstep)
     {
      int n = ArraySize(swings);
      if(n > 0)
        {
         if(swings[n - 1].type == type)
           {
            //--- same side: keep the more extreme pivot
            bool better = (type == 1) ? (price > swings[n - 1].price) : (price < swings[n - 1].price);
            if(better)
              {
               swings[n - 1].price = price;
               swings[n - 1].time  = time;
               swings[n - 1].index = index;
              }
            return;
           }
         if(MathAbs(price - swings[n - 1].price) < minMove)
            return;
         if(index - swings[n - 1].index < backstep)
            return;
        }
      ArrayResize(swings, n + 1);
      swings[n].price = price;
      swings[n].time  = time;
      swings[n].type  = type;
      swings[n].index = index;
     }
  };

//+------------------------------------------------------------------+
//| CHarmonicEngine: ratio tables + PRZ projection                   |
//+------------------------------------------------------------------+
class CHarmonicEngine
  {
private:
   SPatternDef       m_defs[];

   void              AddDef(const string name,
                            double abMin, double abMax, double bcMin, double bcMax,
                            double cdMin, double cdMax, double adMin, double adMax)
     {
      int n = ArraySize(m_defs);
      ArrayResize(m_defs, n + 1);
      m_defs[n].name  = name;
      m_defs[n].abMin = abMin; m_defs[n].abMax = abMax;
      m_defs[n].bcMin = bcMin; m_defs[n].bcMax = bcMax;
      m_defs[n].cdMin = cdMin; m_defs[n].cdMax = cdMax;
      m_defs[n].adMin = adMin; m_defs[n].adMax = adMax;
     }

public:
   void              Init()
     {
      ArrayResize(m_defs, 0);
      //                       AB/XA          BC/AB          CD/BC          AD/XA
      if(EnableGartley)   AddDef("Gartley",   0.618, 0.618,  0.382, 0.886,  1.272, 1.618,  0.786, 0.786);
      if(EnableBat)       AddDef("Bat",       0.382, 0.500,  0.382, 0.886,  1.618, 2.618,  0.886, 0.886);
      if(EnableButterfly) AddDef("Butterfly", 0.786, 0.786,  0.382, 0.886,  1.618, 2.618,  1.270, 1.618);
      if(EnableCrab)      AddDef("Crab",      0.382, 0.618,  0.382, 0.886,  2.240, 3.618,  1.618, 1.618);
      if(EnableShark)     AddDef("Shark",     0.446, 0.618,  1.130, 1.618,  1.618, 2.240,  0.886, 1.130);
      if(EnableCypher)    AddDef("Cypher",    0.382, 0.618,  1.130, 1.414,  1.272, 2.000,  0.786, 0.786);
     }

   int               DefCount() const { return ArraySize(m_defs); }

   //--- Test the most recent XABC pivot windows against every definition.
   //    D is not known yet: the PRZ is the overlap of the AD/XA and CD/BC projections.
   int               FindPatterns(const string sym, const ENUM_TIMEFRAMES tf,
                                  const SSwing &sw[], SPattern &out[])
     {
      ArrayResize(out, 0);
      int    n   = ArraySize(sw);
      double tol = RatioTolerance;
      int    lastC = MathMax(3, n - MathMax(1, PivotCombosToScan));

      for(int c = n - 1; c >= lastC; c--)
        {
         if(sw[c - 3].type == sw[c - 2].type || sw[c - 2].type == sw[c - 1].type ||
            sw[c - 1].type == sw[c].type)
            continue;

         double X = sw[c - 3].price, A = sw[c - 2].price, B = sw[c - 1].price, C = sw[c].price;
         bool   bullish = (sw[c - 3].type == -1);   // X low -> D low -> buy
         double XA = MathAbs(A - X), AB = MathAbs(A - B), BC = MathAbs(C - B);
         if(XA <= 0.0 || AB <= 0.0 || BC <= 0.0)
            continue;
         double rAB = AB / XA, rBC = BC / AB;

         for(int d = 0; d < ArraySize(m_defs); d++)
           {
            if(!InRange(rAB, m_defs[d].abMin, m_defs[d].abMax, tol)) continue;
            if(!InRange(rBC, m_defs[d].bcMin, m_defs[d].bcMax, tol)) continue;

            //--- D candidates from AD/XA (measured from A towards X)
            double d1 = A + (m_defs[d].adMin - tol) * (X - A);
            double d2 = A + (m_defs[d].adMax + tol) * (X - A);
            //--- D candidates from CD/BC (measured from C towards B)
            double d3 = C + (m_defs[d].cdMin - tol) * (B - C);
            double d4 = C + (m_defs[d].cdMax + tol) * (B - C);

            double lo = MathMax(MathMin(d1, d2), MathMin(d3, d4));
            double hi = MathMin(MathMax(d1, d2), MathMax(d3, d4));
            if(lo >= hi)
               continue;                              // projections do not overlap
            if(bullish && hi >= C) continue;          // PRZ must lie beyond C in the D direction
            if(!bullish && lo <= C) continue;

            int k = ArraySize(out);
            ArrayResize(out, k + 1);
            out[k].name     = m_defs[d].name;
            out[k].tf       = tf;
            out[k].bullish  = bullish;
            out[k].X = X; out[k].A = A; out[k].B = B; out[k].C = C;
            out[k].tX = sw[c - 3].time; out[k].tA = sw[c - 2].time;
            out[k].tB = sw[c - 1].time; out[k].tC = sw[c].time;
            out[k].rAB = rAB; out[k].rBC = rBC;
            out[k].przLow = lo; out[k].przHigh = hi;
            out[k].invBuf = 0.0;
            out[k].expiry = sw[c].time + PatternExpiryBars * PeriodSeconds(tf);
            out[k].state = PATTERN_WAITING;
            out[k].touched = false;
            out[k].touchTime = 0;
            out[k].overshoot = false;
            out[k].extreme = 0.0;
            out[k].id = sym + "|" + TfName(tf) + "|" + m_defs[d].name + "|" + (bullish ? "B" : "S") +
                        "|" + IntegerToString((long)sw[c - 3].time) + "|" + IntegerToString((long)sw[c].time);
           }
        }
      return ArraySize(out);
     }
  };

//+------------------------------------------------------------------+
//| CSymbolContext: per-symbol state, handles and swing detectors    |
//+------------------------------------------------------------------+
class CSymbolContext
  {
public:
   string            sym;
   int               hAtrD1, hAtrH4, hAtrH1, hRsi;
   datetime          lastD1, lastH4, lastH1;
   CSwingDetector    swD1, swH4;
   SPattern          pats[];
   string            knownIds[];
   double            pendingPrzFar;
   datetime          newsCheckTime;
   bool              newsBlocked;
   string            newsWhy;

                     CSymbolContext()
     {
      hAtrD1 = hAtrH4 = hAtrH1 = hRsi = INVALID_HANDLE;
      lastD1 = lastH4 = lastH1 = 0;
      pendingPrzFar = 0.0;
      newsCheckTime = 0;
      newsBlocked = false;
      newsWhy = "";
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
      sym    = s;
      hAtrD1 = iATR(sym, PERIOD_D1, 14);
      hAtrH4 = iATR(sym, PERIOD_H4, 14);
      hAtrH1 = iATR(sym, PERIOD_H1, 14);
      hRsi   = iRSI(sym, PERIOD_H1, RSIPeriod, PRICE_CLOSE);
      if(hAtrD1 == INVALID_HANDLE || hAtrH4 == INVALID_HANDLE ||
         hAtrH1 == INVALID_HANDLE || hRsi == INVALID_HANDLE)
        {
         Log(sym + ": failed to create indicator handles, error " + IntegerToString(GetLastError()));
         return false;
        }
      lastH1 = iTime(sym, PERIOD_H1, 0);   // do not evaluate an old H1 bar on start-up
      return true;
     }

   double            Atr(const ENUM_TIMEFRAMES tf) const
     {
      if(tf == PERIOD_D1) return BufferValue(hAtrD1, 0, 1);
      if(tf == PERIOD_H4) return BufferValue(hAtrH4, 0, 1);
      return BufferValue(hAtrH1, 0, 1);
     }

   bool              IsKnown(const string id) const
     {
      for(int i = 0; i < ArraySize(knownIds); i++)
         if(knownIds[i] == id)
            return true;
      return false;
     }

   void              Remember(const string id)
     {
      int n = ArraySize(knownIds);
      if(n >= 500)
        {
         for(int i = 1; i < n; i++)
            knownIds[i - 1] = knownIds[i];
         n--;
        }
      ArrayResize(knownIds, n + 1);
      knownIds[n] = id;
     }
  };

CSymbolContext *g_ctx[];

CSymbolContext *FindContext(const string sym)
  {
   for(int i = 0; i < ArraySize(g_ctx); i++)
      if(g_ctx[i] != NULL && g_ctx[i].sym == sym)
         return g_ctx[i];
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
   if(c == NULL)
      return 0.0;
   double v = c.pendingPrzFar;
   c.pendingPrzFar = 0.0;
   return v;
  }

//+------------------------------------------------------------------+
//| CRiskManager: % risk sizing, daily and overall loss protection   |
//+------------------------------------------------------------------+
class CRiskManager
  {
private:
   string            m_gvInit, m_gvDayKey, m_gvDayBal;
   double            m_initBal, m_dayStartBal;
   bool              m_dailyHit, m_overallHit;

   int               DayKey(const datetime t) const
     {
      MqlDateTime dt;
      TimeToStruct(t, dt);
      return dt.year * 10000 + dt.mon * 100 + dt.day;
     }

public:
   void              Init(const ulong magic)
     {
      string prefix = "HEA_" + IntegerToString((long)magic) + "_";
      m_gvInit   = prefix + "InitBal";
      m_gvDayKey = prefix + "DayKey";
      m_gvDayBal = prefix + "DayBal";
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      if(ResetOverallReference || !GlobalVariableCheck(m_gvInit))
         GlobalVariableSet(m_gvInit, bal);
      m_initBal    = GlobalVariableGet(m_gvInit);
      m_dailyHit   = false;
      m_overallHit = false;
      RefreshDay();
      Log("Risk reference balance " + DoubleToString(m_initBal, 2) +
          ", day-start balance " + DoubleToString(m_dayStartBal, 2));
     }

   void              RefreshDay()
     {
      int key = DayKey(TimeCurrent());
      if(GlobalVariableCheck(m_gvDayKey) && (int)GlobalVariableGet(m_gvDayKey) == key &&
         GlobalVariableCheck(m_gvDayBal))
        {
         m_dayStartBal = GlobalVariableGet(m_gvDayBal);
        }
      else
        {
         m_dayStartBal = AccountInfoDouble(ACCOUNT_BALANCE);
         GlobalVariableSet(m_gvDayKey, key);
         GlobalVariableSet(m_gvDayBal, m_dayStartBal);
         if(m_dailyHit)
            Log("New trading day: daily loss lock released");
         m_dailyHit = false;
        }
     }

   double            DailyLossPct() const
     {
      if(m_dayStartBal <= 0.0) return 0.0;
      return (m_dayStartBal - AccountInfoDouble(ACCOUNT_EQUITY)) / m_dayStartBal * 100.0;
     }

   double            OverallLossPct() const
     {
      if(m_initBal <= 0.0) return 0.0;
      return (m_initBal - AccountInfoDouble(ACCOUNT_EQUITY)) / m_initBal * 100.0;
     }

   //--- returns true the moment a limit is newly breached
   bool              CheckLimits()
     {
      RefreshDay();
      bool newly = false;
      if(!m_dailyHit && MaxDailyLossPercent > 0.0 && DailyLossPct() >= MaxDailyLossPercent)
        {
         m_dailyHit = true;
         newly = true;
         Log("DAILY LOSS LIMIT hit: " + DoubleToString(DailyLossPct(), 2) + "% - no new trades today");
        }
      if(!m_overallHit && MaxOverallLossPercent > 0.0 && OverallLossPct() >= MaxOverallLossPercent)
        {
         m_overallHit = true;
         newly = true;
         Log("OVERALL LOSS LIMIT hit: " + DoubleToString(OverallLossPct(), 2) +
             "% - trading stopped (set ResetOverallReference to resume)");
        }
      return newly;
     }

   bool              TradingBlocked(string &why) const
     {
      if(m_overallHit) { why = "overall loss limit reached"; return true; }
      if(m_dailyHit)   { why = "daily loss limit reached";   return true; }
      return false;
     }

   //--- Lot size from the real stop distance; 0 when the risk cannot be honoured.
   double            CalcLots(const string sym, const ENUM_ORDER_TYPE type,
                              const double entry, const double sl, string &why) const
     {
      double balance   = AccountInfoDouble(ACCOUNT_BALANCE);
      double riskMoney = balance * RiskPercent / 100.0;
      if(riskMoney <= 0.0 || MathAbs(entry - sl) <= 0.0)
        {
         why = "invalid risk inputs";
         return 0.0;
        }

      double lossPerLot = 0.0, profit = 0.0;
      if(OrderCalcProfit(type, sym, 1.0, entry, sl, profit) && profit < 0.0)
         lossPerLot = -profit;
      else
        {
         double tickSize = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
         double tickVal  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_LOSS);
         if(tickVal <= 0.0) tickVal = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
         if(tickSize > 0.0)
            lossPerLot = MathAbs(entry - sl) / tickSize * tickVal;
        }
      if(lossPerLot <= 0.0)
        {
         why = "could not compute loss per lot";
         return 0.0;
        }

      double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      double vmax = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
      double lots = NormVolumeDown(sym, riskMoney / lossPerLot);
      if(lots < vmin)
        {
         why = "risk " + DoubleToString(riskMoney, 2) + " too small for min lot " +
               DoubleToString(vmin, 2) + " (needs " + DoubleToString(lossPerLot * vmin, 2) + ")";
         return 0.0;
        }
      if(vmax > 0.0 && lots > vmax)
         lots = NormVolumeDown(sym, vmax);

      double margin = 0.0, freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(OrderCalcMargin(type, sym, lots, entry, margin) && margin > freeMargin * 0.9)
        {
         lots = NormVolumeDown(sym, lots * freeMargin * 0.9 / margin);
         if(lots < vmin)
           {
            why = "insufficient free margin";
            return 0.0;
           }
         Log(sym + ": volume reduced to " + DoubleToString(lots, 2) + " for margin");
        }
      return lots;
     }
  };

//+------------------------------------------------------------------+
//| CNewsFilter: manual list + MT5 economic calendar                 |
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
         StringTrimLeft(s);
         StringTrimRight(s);
         if(s == "") continue;
         datetime t = StringToTime(s);
         if(t <= 0) { Log("News filter: cannot parse '" + s + "'"); continue; }
         int k = ArraySize(m_manual);
         ArrayResize(m_manual, k + 1);
         m_manual[k] = t;
        }
      if(UseNewsFilter)
         Log("News filter on: " + IntegerToString(ArraySize(m_manual)) + " manual events, calendar " +
             (UseCalendarNews ? "on" : "off"));
     }

   bool              IsBlackout(CSymbolContext *ctx, string &why)
     {
      if(!UseNewsFilter)
         return false;
      datetime now = TimeTradeServer();
      if(now - ctx.newsCheckTime < 60)           // cache for one minute
        {
         why = ctx.newsWhy;
         return ctx.newsBlocked;
        }
      ctx.newsCheckTime = now;
      ctx.newsBlocked   = false;
      ctx.newsWhy       = "";

      //--- an event at time e blocks [e - before, e + after]  <=>  e in [now - after, now + before]
      datetime from = now - NewsMinutesAfter * 60;
      datetime to   = now + NewsMinutesBefore * 60;

      for(int i = 0; i < ArraySize(m_manual); i++)
         if(m_manual[i] >= from && m_manual[i] <= to)
           {
            ctx.newsBlocked = true;
            ctx.newsWhy = "manual news " + TimeToString(m_manual[i]);
           }

      if(!ctx.newsBlocked && UseCalendarNews && !MQLInfoInteger(MQL_TESTER))
        {
         string cur[2];
         cur[0] = SymbolInfoString(ctx.sym, SYMBOL_CURRENCY_BASE);
         cur[1] = SymbolInfoString(ctx.sym, SYMBOL_CURRENCY_PROFIT);
         for(int c = 0; c < 2 && !ctx.newsBlocked; c++)
           {
            MqlCalendarValue values[];
            if(CalendarValueHistory(values, from, to, NULL, cur[c]) <= 0)
               continue;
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
//| CH1Confirmation: candle / structure / RSI rules on H1            |
//+------------------------------------------------------------------+
class CH1Confirmation
  {
private:
   bool              NearPRZ(const MqlRates &b, const SPattern &p, const double tol) const
     {
      if(p.bullish)
         return (b.low <= p.przHigh + tol && b.low >= p.przLow - p.invBuf);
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
      if(bull)
         return (lower / range >= PinWickRatio && (b.close - b.low) / range >= 0.5);
      return (upper / range >= PinWickRatio && (b.high - b.close) / range >= 0.5);
     }

   bool              IsEngulfing(const MqlRates &cur, const MqlRates &prev, const bool bull) const
     {
      double bodyCur  = MathAbs(cur.close - cur.open);
      double bodyPrev = MathAbs(prev.close - prev.open);
      if(bodyCur < bodyPrev) return false;
      if(bull)
         return (cur.close > cur.open && prev.close < prev.open && cur.close > prev.high);
      return (cur.close < cur.open && prev.close > prev.open && cur.close < prev.low);
     }

   //--- close beyond the minor swing formed since the PRZ touch
   bool              IsStructureBreak(const MqlRates &h[], const SPattern &p) const
     {
      int  L = MathMin(StructureLookback, ArraySize(h) - 1);
      bool found = false;
      double lvl = 0.0;
      for(int i = 1; i <= L; i++)
        {
         if(h[i].time < p.touchTime) break;           // only bars after the PRZ touch
         if(!found) { lvl = p.bullish ? h[i].high : h[i].low; found = true; }
         else lvl = p.bullish ? MathMax(lvl, h[i].high) : MathMin(lvl, h[i].low);
        }
      if(!found) return false;
      return p.bullish ? (h[0].close > lvl) : (h[0].close < lvl);
     }

   bool              HasRSIDivergence(CSymbolContext *ctx, const bool bull) const
     {
      int L = RSIDivLookback, R = RSIDivRecentBars;
      if(L < R + 5) return false;
      double  rsi[];
      MqlRates h[];
      ArraySetAsSeries(rsi, true);
      ArraySetAsSeries(h, true);
      if(CopyBuffer(ctx.hRsi, 0, 1, L, rsi) != L) return false;
      if(CopyRates(ctx.sym, PERIOD_H1, 1, L, h) != L) return false;
      int r = 0, o = R + 2;
      for(int i = 0; i < R; i++)
         if(bull ? (h[i].low < h[r].low) : (h[i].high > h[r].high)) r = i;
      for(int i = R + 2; i < L; i++)
         if(bull ? (h[i].low < h[o].low) : (h[i].high > h[o].high)) o = i;
      if(bull)
         return (h[r].low < h[o].low && rsi[r] > rsi[o]);
      return (h[r].high > h[o].high && rsi[r] < rsi[o]);
     }

public:
   //--- Evaluate the last closed H1 candle. Returns the trigger name in trig.
   bool              Check(CSymbolContext *ctx, const SPattern &p, string &trig) const
     {
      trig = "";
      if(!p.touched) return false;
      MqlRates h[];
      ArraySetAsSeries(h, true);                       // h[0] = last closed H1 bar
      int need = MathMax(StructureLookback + 2, 3);
      if(CopyRates(ctx.sym, PERIOD_H1, 1, need, h) < 3) return false;

      double atr = ctx.Atr(PERIOD_H1);
      double tol = PRZTouchToleranceATR * atr;
      bool   bull = p.bullish;

      //--- never confirm on a close beyond the PRZ far edge
      if(bull && h[0].close < p.przLow)   return false;
      if(!bull && h[0].close > p.przHigh) return false;

      if(UsePinBar && IsPinBar(h[0], bull) && NearPRZ(h[0], p, tol))
         trig = "PinBar";
      else if(UseEngulfing && IsEngulfing(h[0], h[1], bull) && (NearPRZ(h[0], p, tol) || NearPRZ(h[1], p, tol)))
         trig = "Engulfing";
      else if(UseStructureBreak && IsStructureBreak(h, p))
         trig = "StructureBreak";
      if(trig == "")
         return false;

      if(RequireRSIDivergence && !HasRSIDivergence(ctx, bull))
        {
         LogV(ctx.sym + " " + p.name + ": " + trig + " rejected - no RSI divergence");
         return false;
        }
      if(RequireCloseInsidePRZ && !(p.overshoot && h[0].close >= p.przLow && h[0].close <= p.przHigh))
        {
         LogV(ctx.sym + " " + p.name + ": " + trig + " rejected - no overshoot/close back inside PRZ");
         return false;
        }
      if(RequireMomentumClose && !(bull ? h[0].close > h[0].open : h[0].close < h[0].open))
        {
         LogV(ctx.sym + " " + p.name + ": " + trig + " rejected - no momentum close");
         return false;
        }
      if(RequireRSIDivergence)   trig += "+RSIdiv";
      if(RequireCloseInsidePRZ)  trig += "+Reclaim";
      if(RequireMomentumClose)   trig += "+Momentum";
      return true;
     }
  };

//+------------------------------------------------------------------+
//| CTradeManager: orders, partials, break-even, trailing            |
//+------------------------------------------------------------------+
class CTradeManager
  {
private:
   CTrade            m_trade;
   string            m_prefix;

   string            Gv(const ulong ticket, const string key) const
     {
      return m_prefix + "P" + IntegerToString((long)ticket) + "_" + key;
     }

   int               DeviationPoints(const string sym) const
     {
      double point = SymbolInfoDouble(sym, SYMBOL_POINT);
      if(point <= 0.0) return 10;
      return (int)MathRound(SlippagePips * PipSize(sym) / point);
     }

   void              Prepare(const string sym)
     {
      m_trade.SetDeviationInPoints(DeviationPoints(sym));
      m_trade.SetTypeFillingBySymbol(sym);
     }

   bool              Ok() const
     {
      uint rc = m_trade.ResultRetcode();
      return (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL);
     }

   //--- Move SL only in the favourable direction, respecting stop/freeze levels.
   bool              MoveStop(const ulong ticket, const double newSlRaw, const string reason)
     {
      if(!PositionSelectByTicket(ticket)) return false;
      string sym  = PositionGetString(POSITION_SYMBOL);
      bool   buy  = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double sl   = PositionGetDouble(POSITION_SL);
      double tp   = PositionGetDouble(POSITION_TP);
      double newSl = NormPrice(sym, newSlRaw);
      double point = SymbolInfoDouble(sym, SYMBOL_POINT);

      if(buy && sl > 0.0 && newSl <= sl + point * 0.5) return false;
      if(!buy && sl > 0.0 && newSl >= sl - point * 0.5) return false;

      MqlTick tk;
      if(!SymbolInfoTick(sym, tk)) return false;
      double minDist = MathMax((double)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL),
                               (double)SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL)) * point;
      if(buy && tk.bid - newSl <= minDist)  return false;
      if(!buy && newSl - tk.ask <= minDist) return false;

      Prepare(sym);
      if(m_trade.PositionModify(ticket, newSl, tp) && Ok())
        {
         Log(sym + " #" + IntegerToString((long)ticket) + " SL -> " + Px(sym, newSl) + " (" + reason + ")");
         return true;
        }
      Log(sym + " #" + IntegerToString((long)ticket) + " SL modify failed: " +
          IntegerToString((int)m_trade.ResultRetcode()) + " " + m_trade.ResultRetcodeDescription());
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
         LogV(sym + " #" + IntegerToString((long)ticket) + " " + reason +
              ": volume too small for a partial close, skipped");
         return false;
        }
      Prepare(sym);
      if(m_trade.PositionClosePartial(ticket, vol) && Ok())
        {
         Log(sym + " #" + IntegerToString((long)ticket) + " partial close " + DoubleToString(vol, 2) +
             " lots (" + reason + ")");
         return true;
        }
      Log(sym + " #" + IntegerToString((long)ticket) + " partial close failed: " +
          IntegerToString((int)m_trade.ResultRetcode()) + " " + m_trade.ResultRetcodeDescription());
      return false;
     }

public:
   void              Init(const ulong magic)
     {
      m_prefix = "HEA_" + IntegerToString((long)magic) + "_";
      m_trade.SetExpertMagicNumber(magic);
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

   bool              Open(const string sym, const bool buy, const double lots,
                          const double sl, const double tp, const string comment)
     {
      Prepare(sym);
      bool sent = buy ? m_trade.Buy(lots, sym, 0.0, sl, tp, comment)
                      : m_trade.Sell(lots, sym, 0.0, sl, tp, comment);
      if(sent && Ok())
         return true;
      Log(sym + " order failed: " + IntegerToString((int)m_trade.ResultRetcode()) + " " +
          m_trade.ResultRetcodeDescription());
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
         if(m_trade.PositionClose(t) && Ok())
            Log(sym + " #" + IntegerToString((long)t) + " closed (" + reason + ")");
         else
            Log(sym + " #" + IntegerToString((long)t) + " close failed: " + m_trade.ResultRetcodeDescription());
        }
     }

   //--- Called every timer/tick: partial TPs, break-even, trailing.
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

         //--- first sight of a new position: persist its initial risk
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
         double rNow  = buy ? (price - open) / risk : (open - price) / risk;
         double dir   = buy ? 1.0 : -1.0;

         if(stage == 0 && TP1_R > 0.0 && rNow >= TP1_R)
           {
            Log(sym + " #" + IntegerToString((long)ticket) + " reached TP1 (" + DoubleToString(rNow, 2) + "R)");
            ClosePart(ticket, vol0 * TP1_ClosePercent / 100.0, "TP1");
            if(MoveToBreakEvenAfterTP1)
               MoveStop(ticket, open + dir * BreakEvenOffsetPips * PipSize(sym), "break-even");
            stage = 1;
            GlobalVariableSet(Gv(ticket, "S"), stage);
           }
         else if(stage == 1 && TP2_R > 0.0 && rNow >= TP2_R)
           {
            Log(sym + " #" + IntegerToString((long)ticket) + " reached TP2 (" + DoubleToString(rNow, 2) + "R)");
            ClosePart(ticket, vol0 * TP2_ClosePercent / 100.0, "TP2");
            if(LockTP1AfterTP2)
               MoveStop(ticket, open + dir * TP1_R * risk, "lock TP1");
            stage = 2;
            GlobalVariableSet(Gv(ticket, "S"), stage);
           }

         if(UseTrailingStop && stage >= TrailStartAfterTP)
           {
            double atr = GetH1ATR(sym);
            if(atr > 0.0)
               MoveStop(ticket, price - dir * TrailATRMult * atr, "trailing");
           }
        }
     }

   //--- Optional early exit: H1 close beyond the PRZ before TP1.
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
         double far   = GlobalVariableGet(Gv(t, "F"));
         int    stage = (int)GlobalVariableGet(Gv(t, "S"));
         if(far <= 0.0 || stage > 0) continue;
         bool buy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         if((buy && h1Close < far) || (!buy && h1Close > far))
           {
            Prepare(sym);
            if(m_trade.PositionClose(t) && Ok())
               Log(sym + " #" + IntegerToString((long)t) + " closed: H1 closed beyond PRZ (" + Px(sym, far) + ")");
           }
        }
     }

   //--- Delete state for positions that no longer exist.
   void              CleanupState()
     {
      string head = m_prefix + "P";
      for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
        {
         string name = GlobalVariableName(i);
         if(StringFind(name, head) != 0) continue;
         string rest = StringSubstr(name, StringLen(head));
         int us = StringFind(rest, "_");
         if(us <= 0) continue;
         ulong ticket = (ulong)StringToInteger(StringSubstr(rest, 0, us));
         if(!PositionSelectByTicket(ticket))
            GlobalVariableDel(name);
        }
     }
  };

//+------------------------------------------------------------------+
//| Globals                                                          |
//+------------------------------------------------------------------+
CHarmonicEngine  g_engine;
CRiskManager     g_risk;
CTradeManager    g_tm;
CNewsFilter      g_news;
CH1Confirmation  g_confirm;
datetime         g_lastCleanup = 0;

//+------------------------------------------------------------------+
//| Pattern lifecycle helpers                                        |
//+------------------------------------------------------------------+
string PatternText(const string sym, const SPattern &p)
  {
   return sym + " " + TfName(p.tf) + " " + (p.bullish ? "Bullish " : "Bearish ") + p.name +
          " X=" + Px(sym, p.X) + " A=" + Px(sym, p.A) + " B=" + Px(sym, p.B) + " C=" + Px(sym, p.C) +
          " AB/XA=" + DoubleToString(p.rAB, 3) + " BC/AB=" + DoubleToString(p.rBC, 3) +
          " PRZ=[" + Px(sym, p.przLow) + " - " + Px(sym, p.przHigh) + "]";
  }

void KillPattern(CSymbolContext *ctx, SPattern &p, const string why)
  {
   p.state = PATTERN_DEAD;
   LogV("Pattern dropped: " + ctx.sym + " " + TfName(p.tf) + " " + p.name + " - " + why);
  }

//--- Update touch / extreme / overshoot with one H1 bar. false = invalid.
bool ApplyH1Bar(SPattern &p, const MqlRates &b, string &why)
  {
   if(p.bullish)
     {
      if(!p.touched && b.high > p.C) { why = "price exceeded C before reaching the PRZ"; return false; }
      if(!p.touched && b.low <= p.przHigh)
        { p.touched = true; p.touchTime = b.time; p.extreme = b.low; }
      if(p.touched)
        {
         if(b.low < p.extreme) p.extreme = b.low;
         if(b.low < p.przLow)  p.overshoot = true;
         if(b.low < p.przLow - p.invBuf) { why = "PRZ broken"; return false; }
        }
     }
   else
     {
      if(!p.touched && b.low < p.C) { why = "price exceeded C before reaching the PRZ"; return false; }
      if(!p.touched && b.high >= p.przLow)
        { p.touched = true; p.touchTime = b.time; p.extreme = b.high; }
      if(p.touched)
        {
         if(b.high > p.extreme) p.extreme = b.high;
         if(b.high > p.przHigh) p.overshoot = true;
         if(b.high > p.przHigh + p.invBuf) { why = "PRZ broken"; return false; }
        }
     }
   return true;
  }

//--- Reversal already ran without us?
bool MoveMissed(const SPattern &p, const MqlRates &b)
  {
   if(!p.touched || b.time <= p.touchTime) return false;
   if(p.bullish)
      return (b.high >= p.extreme + MissedMoveFraction * (p.C - p.extreme));
   return (b.low <= p.extreme - MissedMoveFraction * (p.extreme - p.C));
  }

//--- Replay H1 history since C so a fresh pattern knows if the PRZ was already hit.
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

//--- Scan one pattern timeframe after a new bar.
bool ScanTimeframe(CSymbolContext *ctx, const ENUM_TIMEFRAMES tf)
  {
   double atr = ctx.Atr(tf);
   if(atr <= 0.0) return false;                         // indicator not ready yet, retry later
   CSwingDetector *sw = (tf == PERIOD_D1) ? GetPointer(ctx.swD1) : GetPointer(ctx.swH4);
   if(!sw.Update(ctx.sym, tf, SwingLookbackBars, SwingDepth, SwingDeviation * atr, SwingBackstep))
      return false;

   SPattern found[];
   int n = g_engine.FindPatterns(ctx.sym, tf, sw.swings, found);
   for(int i = 0; i < n; i++)
     {
      if(ctx.IsKnown(found[i].id)) continue;
      ctx.Remember(found[i].id);
      found[i].invBuf = InvalidationATRMult * atr;

      if(TimeCurrent() > found[i].expiry) continue;
      //--- C must still be the extreme of its leg on the pattern timeframe
      int shiftC = iBarShift(ctx.sym, tf, found[i].tC, false);
      if(shiftC > 0)
        {
         if(found[i].bullish)
           {
            int hi = iHighest(ctx.sym, tf, MODE_HIGH, shiftC, 0);
            if(hi >= 0 && iHigh(ctx.sym, tf, hi) > found[i].C) continue;
           }
         else
           {
            int lo = iLowest(ctx.sym, tf, MODE_LOW, shiftC, 0);
            if(lo >= 0 && iLow(ctx.sym, tf, lo) < found[i].C) continue;
           }
        }
      string why = "";
      if(!InitTouchState(ctx, found[i], why))
        {
         LogV("Pattern seen but already invalid (" + why + "): " + PatternText(ctx.sym, found[i]));
         continue;
        }
      int k = ArraySize(ctx.pats);
      ArrayResize(ctx.pats, k + 1);
      ctx.pats[k] = found[i];
      Log("PATTERN DETECTED: " + PatternText(ctx.sym, found[i]) +
          (found[i].touched ? " (PRZ already reached)" : "") +
          " expires " + TimeToString(found[i].expiry));
     }
   return true;
  }

//--- Price-based invalidation, every timer/tick.
void TickInvalidate(CSymbolContext *ctx)
  {
   MqlTick tk;
   if(!SymbolInfoTick(ctx.sym, tk)) return;
   for(int i = 0; i < ArraySize(ctx.pats); i++)
     {
      if(ctx.pats[i].state != PATTERN_WAITING) continue;
      if(TimeCurrent() > ctx.pats[i].expiry) { KillPattern(ctx, ctx.pats[i], "expired"); continue; }
      if(ctx.pats[i].bullish)
        {
         if(tk.bid < ctx.pats[i].przLow - ctx.pats[i].invBuf)
            KillPattern(ctx, ctx.pats[i], "price broke through the PRZ");
         else if(!ctx.pats[i].touched && tk.bid > ctx.pats[i].C)
            KillPattern(ctx, ctx.pats[i], "price exceeded C");
        }
      else
        {
         if(tk.ask > ctx.pats[i].przHigh + ctx.pats[i].invBuf)
            KillPattern(ctx, ctx.pats[i], "price broke through the PRZ");
         else if(!ctx.pats[i].touched && tk.ask < ctx.pats[i].C)
            KillPattern(ctx, ctx.pats[i], "price exceeded C");
        }
     }
  }

//--- All pre-trade checks + order placement.
bool TryEnter(CSymbolContext *ctx, SPattern &p, const string trig)
  {
   string sym = ctx.sym, why = "";
   string tag = sym + " " + TfName(p.tf) + " " + p.name + " [" + trig + "]";

   if(g_risk.TradingBlocked(why))            { LogV(tag + " entry blocked: " + why); return false; }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
     { LogV(tag + " entry blocked: algo trading disabled"); return false; }
   if(SymbolInfoInteger(sym, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
     { LogV(tag + " entry blocked: symbol trade mode is not full"); return false; }
   if(g_tm.Count() >= MaxOpenTrades)         { LogV(tag + " entry blocked: MaxOpenTrades"); return false; }
   if(g_tm.Count(sym) >= MaxTradesPerSymbol) { LogV(tag + " entry blocked: MaxTradesPerSymbol"); return false; }
   if(g_news.IsBlackout(ctx, why))           { LogV(tag + " entry blocked by news: " + why); return false; }

   MqlTick tk;
   if(!SymbolInfoTick(sym, tk)) return false;
   double pip    = PipSize(sym);
   double spread = (tk.ask - tk.bid) / pip;
   if(spread > MaxSpreadPips)
     { LogV(tag + " entry blocked: spread " + DoubleToString(spread, 1) + " pips"); return false; }

   double atr = ctx.Atr(PERIOD_H1);
   if(atr <= 0.0) return false;
   bool   buy = p.bullish;
   double entry = buy ? tk.ask : tk.bid;

   if(buy && entry > p.przHigh + MaxEntryDistanceATR * atr)
     { LogV(tag + " entry skipped: price too far above the PRZ"); return false; }
   if(!buy && entry < p.przLow - MaxEntryDistanceATR * atr)
     { LogV(tag + " entry skipped: price too far below the PRZ"); return false; }

   double sl = buy ? MathMin(p.extreme, p.przLow) - SL_BufferATR * atr
                   : MathMax(p.extreme, p.przHigh) + SL_BufferATR * atr;
   //--- respect the broker's minimum stop distance
   double minDist = (double)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL) * SymbolInfoDouble(sym, SYMBOL_POINT);
   if(buy)  sl = MathMin(sl, tk.bid - minDist - pip);
   else     sl = MathMax(sl, tk.ask + minDist + pip);
   sl = NormPrice(sym, sl);

   double risk = MathAbs(entry - sl);
   if(risk <= 0.0) return false;
   double tp = 0.0;
   if(TP3_R > 0.0)
      tp = NormPrice(sym, buy ? entry + TP3_R * risk : entry - TP3_R * risk);

   double lots = g_risk.CalcLots(sym, buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, entry, sl, why);
   if(lots <= 0.0) { Log(tag + " entry skipped: " + why); return false; }

   string comment = "HEA " + p.name + " " + TfName(p.tf);
   ctx.pendingPrzFar = buy ? p.przLow : p.przHigh;
   if(!g_tm.Open(sym, buy, lots, sl, tp, comment))
     {
      ctx.pendingPrzFar = 0.0;
      return false;
     }
   p.state = PATTERN_TRADED;
   Log("TRADE OPENED: " + (buy ? "BUY " : "SELL ") + DoubleToString(lots, 2) + " " + tag +
       " entry~" + Px(sym, entry) + " SL=" + Px(sym, sl) + " TP3=" + Px(sym, tp) +
       " risk=" + DoubleToString(RiskPercent, 2) + "% (" +
       DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE) * RiskPercent / 100.0, 2) + " " +
       AccountInfoString(ACCOUNT_CURRENCY) + ")");
   g_tm.Manage();   // register the new position's state immediately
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
         Log("PRZ REACHED: " + PatternText(ctx.sym, ctx.pats[i]) + " - watching H1 for confirmation");

      string trig = "";
      if(g_confirm.Check(ctx, ctx.pats[i], trig))
        {
         Log("H1 CONFIRMATION " + trig + ": " + PatternText(ctx.sym, ctx.pats[i]));
         if(TryEnter(ctx, ctx.pats[i], trig))
            continue;
        }
      if(MoveMissed(ctx.pats[i], b[0]))
         KillPattern(ctx, ctx.pats[i], "reversal happened without a valid entry");
     }
  }

void PurgePatterns(CSymbolContext *ctx)
  {
   int n = ArraySize(ctx.pats);
   for(int i = n - 1; i >= 0; i--)
     {
      if(ctx.pats[i].state == PATTERN_WAITING) continue;
      n = ArraySize(ctx.pats);
      if(i != n - 1)
         ctx.pats[i] = ctx.pats[n - 1];
      ArrayResize(ctx.pats, n - 1);
     }
  }

void ProcessSymbol(CSymbolContext *ctx)
  {
   datetime t;
   if(ScanD1)
     {
      t = iTime(ctx.sym, PERIOD_D1, 0);
      if(t != 0 && t != ctx.lastD1 && ScanTimeframe(ctx, PERIOD_D1)) ctx.lastD1 = t;
     }
   if(ScanH4)
     {
      t = iTime(ctx.sym, PERIOD_H4, 0);
      if(t != 0 && t != ctx.lastH4 && ScanTimeframe(ctx, PERIOD_H4)) ctx.lastH4 = t;
     }

   TickInvalidate(ctx);

   t = iTime(ctx.sym, PERIOD_H1, 0);
   if(t != 0 && t != ctx.lastH1)
     {
      bool first = (ctx.lastH1 == 0);
      ctx.lastH1 = t;
      if(!first) OnNewH1Bar(ctx);
     }
   PurgePatterns(ctx);
  }

void UpdateDashboard()
  {
   if(!ShowDashboard) return;
   string s = "HarmonicEA  magic " + IntegerToString((long)MagicNumber) + "\n";
   s += "Balance " + DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2) +
        "  Equity " + DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2) + "\n";
   s += "Daily loss " + DoubleToString(g_risk.DailyLossPct(), 2) + "% / " + DoubleToString(MaxDailyLossPercent, 1) +
        "%   Overall " + DoubleToString(g_risk.OverallLossPct(), 2) + "% / " + DoubleToString(MaxOverallLossPercent, 1) + "%\n";
   string why = "";
   if(g_risk.TradingBlocked(why)) s += "TRADING BLOCKED: " + why + "\n";
   s += "Open trades " + IntegerToString(g_tm.Count()) + " / " + IntegerToString(MaxOpenTrades) + "\n";
   for(int i = 0; i < ArraySize(g_ctx); i++)
     {
      CSymbolContext *c = g_ctx[i];
      s += c.sym + ": " + IntegerToString(ArraySize(c.pats)) + " pattern(s)";
      for(int k = 0; k < ArraySize(c.pats); k++)
         s += "  [" + TfName(c.pats[k].tf) + " " + (c.pats[k].bullish ? "Bull " : "Bear ") + c.pats[k].name +
              (c.pats[k].touched ? " @PRZ" : "") + "]";
      s += "\n";
     }
   Comment(s);
  }

void RunCycle()
  {
   if(g_risk.CheckLimits() && CloseAllOnLossLimit)
      g_tm.CloseAll("loss limit");
   for(int i = 0; i < ArraySize(g_ctx); i++)
      if(g_ctx[i] != NULL)
         ProcessSymbol(g_ctx[i]);
   g_tm.Manage();
   if(TimeCurrent() - g_lastCleanup > 300)
     {
      g_tm.CleanupState();
      g_lastCleanup = TimeCurrent();
     }
   UpdateDashboard();
  }

//+------------------------------------------------------------------+
//| Input validation                                                 |
//+------------------------------------------------------------------+
bool ValidateInputs()
  {
   if(RiskPercent <= 0.0 || RiskPercent > 10.0)          { Log("RiskPercent must be in (0, 10]"); return false; }
   if(RatioTolerance < 0.0 || RatioTolerance > 0.2)      { Log("RatioTolerance must be in [0, 0.2]"); return false; }
   if(SwingDepth < 1 || SwingBackstep < 0)               { Log("Invalid swing settings"); return false; }
   if(TP1_R <= 0.0 || TP2_R <= TP1_R || (TP3_R > 0.0 && TP3_R <= TP2_R))
     { Log("Require 0 < TP1_R < TP2_R < TP3_R (TP3_R = 0 disables the broker TP)"); return false; }
   if(TP1_ClosePercent < 0.0 || TP2_ClosePercent < 0.0 || TP1_ClosePercent + TP2_ClosePercent >= 100.0)
     { Log("TP1_ClosePercent + TP2_ClosePercent must be below 100"); return false; }
   if(MaxOpenTrades < 1 || MaxTradesPerSymbol < 1)       { Log("Max trade counts must be >= 1"); return false; }
   if(!ScanD1 && !ScanH4)                                 { Log("Enable ScanD1 and/or ScanH4"); return false; }
   if(!UsePinBar && !UseEngulfing && !UseStructureBreak) { Log("Enable at least one strong confirmation"); return false; }
   return true;
  }

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
  {
   if(!ValidateInputs())
      return INIT_PARAMETERS_INCORRECT;

   g_engine.Init();
   if(g_engine.DefCount() == 0) { Log("No pattern types enabled"); return INIT_PARAMETERS_INCORRECT; }
   g_risk.Init(MagicNumber);
   g_tm.Init(MagicNumber);
   g_news.Init();

   string parts[];
   int n = StringSplit(InpSymbols, ',', parts);
   for(int i = 0; i < n; i++)
     {
      string s = parts[i];
      StringTrimLeft(s);
      StringTrimRight(s);
      if(s == "") continue;
      s += InpSymbolSuffix;
      if(!SymbolSelect(s, true)) { Log("Symbol not available: " + s); continue; }
      CSymbolContext *c = new CSymbolContext();
      if(!c.Init(s)) { delete c; continue; }
      int k = ArraySize(g_ctx);
      ArrayResize(g_ctx, k + 1);
      g_ctx[k] = c;
      Log("Watching " + s + " (pip " + DoubleToString(PipSize(s), (int)SymbolInfoInteger(s, SYMBOL_DIGITS)) + ")");
     }
   if(ArraySize(g_ctx) == 0) { Log("No valid symbols"); return INIT_FAILED; }

   EventSetTimer((uint)MathMax(1, TimerSeconds));
   Log("Initialised: " + IntegerToString(g_engine.DefCount()) + " pattern types, risk " +
       DoubleToString(RiskPercent, 2) + "% per trade");
   RunCycle();
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   for(int i = 0; i < ArraySize(g_ctx); i++)
      if(g_ctx[i] != NULL)
         delete g_ctx[i];
   ArrayResize(g_ctx, 0);
   Comment("");
  }

void OnTick()  { RunCycle(); }
void OnTimer() { RunCycle(); }
//+------------------------------------------------------------------+
