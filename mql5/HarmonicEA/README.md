# HarmonicEA (MetaTrader 5)

A multi-symbol harmonic pattern Expert Advisor. It finds patterns on D1 and H4, waits for H1 confirmation and sizes each trade as a percentage of the current balance.

## Install
1. Copy `HarmonicEA.mq5` to `MQL5/Experts/` (in MT5: File → Open Data Folder).
2. Open it in MetaEditor and press F7 to compile.
3. Attach it to **any one chart**. It trades every symbol in `InpSymbols` from a timer, so you don't need one chart per symbol.
4. Turn on Algo Trading. To use the economic calendar news filter, turn on `UseNewsFilter`.

## How it works
1. **Swings:** on each new D1/H4 bar, ZigZag-style alternating pivots are built from closed bars (`SwingDepth`, `SwingDeviation` × ATR(14), `SwingBackstep`).
2. **Patterns:** the last `PivotCombosToScan` X-A-B-C windows are checked against the ratio table (±`RatioTolerance`). Point D is projected: the **PRZ** is where the AD/XA and CD/BC ranges overlap.
3. **Tracking:** a pattern is dropped when it expires, when price goes past C before reaching the PRZ, when price breaks through the PRZ by `InvalidationATRMult` × ATR, or when the reversal runs `MissedMoveFraction` of CD without a valid entry.
4. **H1 confirmation** (on each closed H1 bar after the PRZ is touched):
   - Strong signals; any enabled one is enough: pin bar, engulfing, or a close beyond the minor H1 swing that formed after the PRZ touch.
   - Optional filters; each one you turn on must also pass: RSI(14) regular divergence, overshoot-and-close-back-inside-PRZ, momentum close.
   - An H1 close beyond the PRZ far edge never counts as a confirmation.
5. **Entry:** checks the loss limits, `MaxOpenTrades`, `MaxTradesPerSymbol`, spread, news, algo-trading permission and the distance from the PRZ. The stop goes beyond the D extreme or PRZ edge, plus `SL_BufferATR` × ATR(H1). The lot size comes from `OrderCalcProfit` at the real stop distance. It is rounded down to the volume step and capped by free margin. If even the minimum lot would risk more than `RiskPercent`, the trade is skipped.
6. **Management:**
   - TP1 and TP2 are partial closes based on the initial volume and R multiples. TP3 is the broker-side take profit.
   - After TP1 the stop moves to break-even. After TP2 it can lock in the TP1 level.
   - Optional ATR trailing stop and optional early exit when an H1 candle closes beyond the PRZ.
   - Each position's state is kept in terminal global variables, so a restart doesn't lose it.

## Risk protection
- **Daily:** equity vs. the day-start balance (server day). New entries are blocked for the rest of the day, and positions are closed if `CloseAllOnLossLimit` is on.
- **Overall:** equity vs. a reference balance saved on first run. Trading stops until you restart with `ResetOverallReference=true`.

## Notes
- Shark and Cypher use the XABCD ratios from the spec (AD/XA). Many traders measure these patterns differently: Shark as 0-X-A-B-C, and Cypher's D at 0.786 of XC. Change the tables in `CHarmonicEngine::Init` if you prefer those.
- The calendar news filter is skipped in the Strategy Tester. Manual news times still apply there.
- Backtest it ("Every tick based on real ticks") and run it on demo before going live.
