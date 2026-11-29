# HarmonicEA v2 (MetaTrader 5)

HarmonicEA is a confluence harmonic Expert Advisor. It runs one analysis on D1 and H4 at **08:00 UK time** each weekday. It places trades on **H1**, and only from setups found in that 08:00 run. Its risk rules are modelled on **FTMO 2-step** accounts.

Markets: Nasdaq 100, EURUSD, GBPUSD and GBPJPY. Brokers name the Nasdaq differently (`NAS100`, `US100`, `USTEC`, ...), so the EA looks for it automatically.

Animated walkthrough: [`video/harmonic-ea-explainer.mp4`](video/harmonic-ea-explainer.mp4). To regenerate it, run `node video/record.js out.mp4` (needs Playwright and ffmpeg).

## Daily flow
1. **08:00 UK (GMT in winter, BST in summer), Mon–Fri:** one analysis run per symbol.
   - Swing points on D1 and H4.
   - Harmonic patterns: **Gartley, Bat, Butterfly, Shark and Cypher**. **Crab** is excluded.
   - The **PRZ** is where the AD/XA and CD/BC targets overlap.
   - The PRZ (widened by `ConfluenceATR` × ATR) must contain:
     - a **volume-profile** level (POC, VAH, VAL or a high-volume node), built from bar volume over the last 120 D1 bars or 180 H4 bars, **and**
     - a **key support/resistance** level: clustered D1/H4 swing points touched at least twice, or the previous day's or week's high or low.
   - Only setups that pass every check are **armed**. They replace the previous day's list and stay valid for `SetupValidHours` (24 h).
   - If the terminal is off at 08:00, the analysis still runs if it starts within `AnalysisGraceMinutes`. Otherwise there are no setups that day.
2. **During the day (H1):**
   - Wait for an armed setup's PRZ to be reached.
   - Then require an H1 **pin bar, engulfing candle or structure break**, **and** RSI: either H1 bullish/bearish divergence, or RSI ≤ 40 for longs / ≥ 60 for shorts.
   - A setup is dropped if price breaks through the PRZ, goes past point C first, or reverses without an entry.
3. **Entry:** the stop goes beyond the D extreme or the PRZ edge, plus a buffer. The lot size comes from the risk profile.
4. **Management:**
   - **TP1** (1R): close 40% and move SL **to entry**.
   - **TP2** (2R): close 30% and move SL **to TP1**.
   - After TP2, an **ATR trailing stop** follows price. **TP3** (3R) is the broker take-profit.

## Risk profiles
| Profile | Risk per trade | On $10,000 |
|---|---|---|
| Low | 0.25% | $25 |
| Medium (default) | 0.50% | $50 |
| High | 0.75% | $75 |

- The risk amount includes commission (`CommissionPerLot`).
- The lot size is rounded **down** to the broker's lot step, so actual risk is as close to the target as possible without going over. The log shows the exact % risked.
- If even the minimum lot would risk more than the target, the trade is skipped.

## Prop-firm (FTMO 2-step style) protection
- **Minimum balance:** the EA refuses to start below `MinimumBalance` (10,000 in the account currency).
- **Max daily loss:** 5% of the initial balance below the day-start reference. The reference is `max(balance, equity)` at midnight Prague time, which is stricter than using balance alone.
- **Max loss:** equity must never fall below 90% of the initial balance.
- **Safety buffer:** the EA acts 1% earlier (at 4% daily and 9% overall). It closes its trades and stops: for the day after the daily guard, or for good after the overall guard.
- **Worst-case check before every trade:** if every stop in the account were hit, plus the new trade's stop, equity must still stay above both guards. Trades from other EAs and manual trades count too. A position with no stop loss blocks new trades.
- **Profit target:** Phase 1 is +10% and Phase 2 is +5%. When it's reached, new trades stop and open trades can be closed (`CloseAllAtProfitTarget`). Choose `Funded` for no target.
- The dashboard tracks trading days against `MinTradingDays` (4).
- `MaxOpenTrades`, `MaxTradesPerSymbol` and `MaxTradesPerDay` limit exposure.
- **News blackout** (MT5 calendar, high impact) and an ATR-based spread filter.
- Optional Friday close (`CloseBeforeWeekend`). Whether you may hold trades over the weekend depends on your account type.

Prop firms change their rules. Check the current rules for your exact account and set the inputs to match.

## Time zones
- The EA converts server time to UTC, then to UK and Prague time, including both daylight-saving switches.
- **Live:** set `ServerTimeMode = Auto` and the offset is detected.
- **Strategy Tester:** the server's real UTC offset isn't available there. Set `ServerUTCOffsetWinter`/`Summer` to your broker's offsets (often +2/+3, switching with US daylight saving). If you don't, the 08:00 run will happen at the wrong hour.

## Install
1. Copy `HarmonicEA.mq5` to `MQL5/Experts/` and compile it in MetaEditor (F7).
2. Attach it to **one** chart. It trades all symbols from a timer.
3. Set `Phase`, `ChallengeInitialBalance` (e.g. 10000, 25000 or 100000) and `RiskProfile`.
4. Backtest with "Every tick based on real ticks", then run it on a demo or free trial before using a paid challenge.

`AnalyzeOnInit` runs the analysis immediately when the EA is attached. Use it for testing only, because it breaks the 08:00-only rule.

## Notes
- Shark and Cypher use the AD/XA ratios from the spec. Change them in `CHarmonicEngine::Init` if you measure those patterns differently.
- The volume profile uses tick volume, because spot FX has no central volume. Nasdaq CFDs use real volume if the broker supplies it.
- Patterns whose D extends beyond X (Butterfly, some Sharks) only pass when the PRZ is inside the volume-profile range, so they trigger less often.
- No strategy guarantees profit. The risk engine limits losses but can't prevent slippage or price gaps beyond a stop. That's why the safety buffer exists.
