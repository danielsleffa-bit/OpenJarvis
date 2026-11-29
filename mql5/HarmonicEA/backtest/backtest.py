"""Bar-based Python port of HarmonicEA v2 for a first performance check.

Approximations vs MT5:
 - Yahoo data (mid prices, UTC). FX has no volume -> profile uses time-at-price.
 - H4 resampled from H1 on UTC 4h boundaries; D1 from Yahoo daily bars.
 - Intrabar order is unknown: if a bar touches SL and a TP, SL is assumed first.
 - Fixed spread + commission charged per trade in R terms.
"""
import json, sys, math
from dataclasses import dataclass, field
from zoneinfo import ZoneInfo
import numpy as np
import pandas as pd

DATA = sys.argv[1] if len(sys.argv) > 1 else "data"
UK, PRAGUE = ZoneInfo("Europe/London"), ZoneInfo("Europe/Prague")

# ---------------- parameters (EA defaults) ----------------
P = dict(tol=0.025, depth=5, dev=0.5, backstep=3, lookback=300, combos=3, expiry_bars=20,
         inv_atr=0.5, missed=0.382, vp_d1=120, vp_h4=180, bins=60, va=70.0, hvn=1.5, conf_atr=0.25,
         sr_atr=0.25, sr_touches=2, rsi_period=14, rsi_bull=40, rsi_bear=60, rsi_ext=3, div_lb=30, div_recent=5,
         pin_wick=0.6, pin_body=0.35, struct_lb=6, touch_tol=0.1, max_entry=1.5, sl_buf=0.5,
         tp=(1.0, 2.0, 3.0), closes=(0.4, 0.3), trail_after=2, trail_atr=1.5, valid_h=24,
         use_vp=True, use_sr=True, use_rsi=True, risk=0.005, max_open=2, max_day=2)

DEFS = {  # AB/XA, BC/AB, CD/BC, AD/XA
    "Gartley":   ((0.618, 0.618), (0.382, 0.886), (1.272, 1.618), (0.786, 0.786)),
    "Bat":       ((0.382, 0.500), (0.382, 0.886), (1.618, 2.618), (0.886, 0.886)),
    "Butterfly": ((0.786, 0.786), (0.382, 0.886), (1.618, 2.618), (1.270, 1.618)),
    "Shark":     ((0.446, 0.618), (1.130, 1.618), (1.618, 2.240), (0.886, 1.130)),
    "Cypher":    ((0.382, 0.618), (1.130, 1.414), (1.272, 2.000), (0.786, 0.786)),
}
# spread in price units, commission as $ per lot round turn, $ value of 1.0 price move per lot
COST = {"EURUSD": (0.00008, 7.0, 100000), "GBPUSD": (0.00012, 7.0, 100000),
        "GBPJPY": (0.020, 7.0, 100000 / 150.0), "NDX": (1.5, 0.0, 1.0)}


def load(sym, iv):
    j = json.load(open(f"{DATA}/{sym}_{iv}.json"))["chart"]["result"][0]
    q = j["indicators"]["quote"][0]
    df = pd.DataFrame({"o": q["open"], "h": q["high"], "l": q["low"], "c": q["close"],
                       "v": [v or 0 for v in q["volume"]]},
                      index=pd.to_datetime(j["timestamp"], unit="s", utc=True)).dropna()
    df = df[(df.h >= df.l) & (df.h > 0)]
    return df[~df.index.duplicated()]


def atr(df, n=14):
    pc = df.c.shift(1)
    tr = np.maximum(df.h - df.l, np.maximum((df.h - pc).abs(), (df.l - pc).abs()))
    return tr.rolling(n).mean()


def rsi(c, n=14):
    d = c.diff()
    up, dn = d.clip(lower=0), (-d).clip(lower=0)
    au = up.ewm(alpha=1 / n, adjust=False).mean()
    ad = dn.ewm(alpha=1 / n, adjust=False).mean()
    return 100 - 100 / (1 + au / ad.replace(0, np.nan))


def swings(h, l, depth, min_move, backstep):
    out = []  # [price, idx, type]
    n = len(h)
    for i in range(depth, n - depth):
        lh, rh = h[i - depth:i], h[i + 1:i + depth + 1]
        ll, rl = l[i - depth:i], l[i + 1:i + depth + 1]
        is_h = (lh < h[i]).all() and (rh <= h[i]).all()
        is_l = (ll > l[i]).all() and (rl >= l[i]).all()
        if is_h and is_l:
            if not out: continue
            is_h, is_l = out[-1][2] == -1, out[-1][2] == 1
        for ok, price, t in ((is_h, h[i], 1), (is_l, l[i], -1)):
            if not ok: continue
            if out and out[-1][2] == t:
                if (t == 1 and price > out[-1][0]) or (t == -1 and price < out[-1][0]):
                    out[-1] = [price, i, t]
                continue
            if out and (abs(price - out[-1][0]) < min_move or i - out[-1][1] < backstep): continue
            out.append([price, i, t])
    return out


def find_patterns(sw):
    res, tol, n = [], P["tol"], len(sw)
    for c in range(n - 1, max(3, n - P["combos"]) - 1, -1):
        X, A, B, C = (sw[c - 3][0], sw[c - 2][0], sw[c - 1][0], sw[c][0])
        bull = sw[c - 3][2] == -1
        XA, AB, BC = abs(A - X), abs(A - B), abs(C - B)
        if min(XA, AB, BC) <= 0: continue
        rab, rbc = AB / XA, BC / AB
        for name, (ab, bc, cd, ad) in DEFS.items():
            if not (ab[0] - tol <= rab <= ab[1] + tol and bc[0] - tol <= rbc <= bc[1] + tol): continue
            d1, d2 = A + (ad[0] - tol) * (X - A), A + (ad[1] + tol) * (X - A)
            d3, d4 = C + (cd[0] - tol) * (B - C), C + (cd[1] + tol) * (B - C)
            lo, hi = max(min(d1, d2), min(d3, d4)), min(max(d1, d2), max(d3, d4))
            if lo >= hi or (bull and hi >= C) or (not bull and lo <= C): continue
            res.append(dict(name=name, bull=bull, X=X, A=A, B=B, C=C, ci=sw[c][1], xi=sw[c - 3][1],
                            lo=lo, hi=hi))
    return res


def vprofile(df, use_volume):
    lo, hi = df.l.min(), df.h.max()
    bins = P["bins"]
    if hi <= lo: return None
    bs = (hi - lo) / bins
    vol = np.zeros(bins)
    for h_, l_, v_ in zip(df.h.values, df.l.values, df.v.values):
        w = v_ if (use_volume and v_ > 0) else 1.0
        b0 = min(bins - 1, max(0, int((l_ - lo) / bs))); b1 = min(bins - 1, max(0, int((h_ - lo) / bs)))
        vol[b0:b1 + 1] += w / (b1 - b0 + 1)
    tot = vol.sum()
    poc = int(vol.argmax()); up = dn = poc; area = vol[poc]
    while area < tot * P["va"] / 100 and (up < bins - 1 or dn > 0):
        vu = vol[up + 1] if up < bins - 1 else -1; vd = vol[dn - 1] if dn > 0 else -1
        if vu >= vd: up += 1; area += vol[up]
        else: dn -= 1; area += vol[dn]
    levels = [lo + (poc + .5) * bs, lo + (up + 1) * bs, lo + dn * bs]
    mean = tot / bins
    levels += [lo + (b + .5) * bs for b in range(1, bins - 1)
               if vol[b] >= P["hvn"] * mean and vol[b] >= vol[b - 1] and vol[b] >= vol[b + 1]]
    return levels


def sr_levels(prices, dist, prev):
    pr = sorted(prices); out = []; i = 0
    while i < len(pr):
        j = i
        while j < len(pr) and pr[j] - pr[i] <= dist: j += 1
        if j - i >= P["sr_touches"]: out.append(sum(pr[i:j]) / (j - i))
        i = j
    return out + prev


@dataclass
class Setup:
    sym: str; tf: str; name: str; bull: bool; X: float; A: float; B: float; C: float
    lo: float; hi: float; inv: float; tC: pd.Timestamp; expiry: pd.Timestamp
    touched: bool = False; touch_t: pd.Timestamp = None; over: bool = False; ext: float = 0.0; dead: bool = False


def apply_bar(s, b):
    """b: row (o,h,l,c). Returns False if the setup is invalid."""
    if s.bull:
        if not s.touched and b.h > s.C: return False
        if not s.touched and b.l <= s.hi: s.touched, s.touch_t, s.ext = True, b.name, b.l
        if s.touched:
            s.ext = min(s.ext, b.l); s.over |= b.l < s.lo
            if b.l < s.lo - s.inv: return False
    else:
        if not s.touched and b.l < s.C: return False
        if not s.touched and b.h >= s.lo: s.touched, s.touch_t, s.ext = True, b.name, b.h
        if s.touched:
            s.ext = max(s.ext, b.h); s.over |= b.h > s.hi
            if b.h > s.hi + s.inv: return False
    return True


def missed(s, b):
    if not s.touched or b.name <= s.touch_t: return False
    if s.bull: return b.h >= s.ext + P["missed"] * (s.C - s.ext)
    return b.l <= s.ext - P["missed"] * (s.ext - s.C)


def confirm(s, h1, k, atr1, rsi1):
    """k = index of the just-closed H1 bar."""
    if not s.touched or k < max(P["struct_lb"], P["div_lb"]) + 2: return None
    b, p = h1.iloc[k], h1.iloc[k - 1]
    tol = P["touch_tol"] * atr1[k]
    if s.bull and b.c < s.lo: return None
    if not s.bull and b.c > s.hi: return None
    near = (lambda x: x.l <= s.hi + tol and x.l >= s.lo - s.inv) if s.bull else \
           (lambda x: x.h >= s.lo - tol and x.h <= s.hi + s.inv)
    rng = b.h - b.l; trig = None
    if rng > 0:
        body = abs(b.c - b.o); lw = min(b.o, b.c) - b.l; uw = b.h - max(b.o, b.c)
        if body / rng <= P["pin_body"]:
            if s.bull and lw / rng >= P["pin_wick"] and (b.c - b.l) / rng >= .5 and near(b): trig = "PinBar"
            if not s.bull and uw / rng >= P["pin_wick"] and (b.h - b.c) / rng >= .5 and near(b): trig = "PinBar"
    if not trig and abs(b.c - b.o) >= abs(p.c - p.o):
        eng = (b.c > b.o and p.c < p.o and b.c > p.h) if s.bull else (b.c < b.o and p.c > p.o and b.c < p.l)
        if eng and (near(b) or near(p)): trig = "Engulfing"
    if not trig:
        prev = h1.iloc[k - P["struct_lb"]:k]
        prev = prev[prev.index >= s.touch_t]
        if len(prev):
            if s.bull and b.c > prev.h.max(): trig = "Structure"
            if not s.bull and b.c < prev.l.min(): trig = "Structure"
    if not trig: return None
    if P["use_rsi"]:
        L, R = P["div_lb"], P["div_recent"]
        w = h1.iloc[k - L + 1:k + 1][::-1]; rv = rsi1[k - L + 1:k + 1][::-1]
        lows, highs = w.l.values, w.h.values
        if s.bull:
            r = int(np.argmin(lows[:R])); o = R + 2 + int(np.argmin(lows[R + 2:]))
            ok = lows[r] < lows[o] and rv[r] > rv[o] or (rv[:P["rsi_ext"]] <= P["rsi_bull"]).any()
        else:
            r = int(np.argmax(highs[:R])); o = R + 2 + int(np.argmax(highs[R + 2:]))
            ok = highs[r] > highs[o] and rv[r] < rv[o] or (rv[:P["rsi_ext"]] >= P["rsi_bear"]).any()
        if not ok: return None
    return trig


def run_symbol(sym):
    h1 = load(sym, "1h"); d1 = load(sym, "1d")
    h4 = h1.resample("4h", label="left", closed="left").agg(
        {"o": "first", "h": "max", "l": "min", "c": "last", "v": "sum"}).dropna()
    a1, a4, ad = atr(h1).values, atr(h4), atr(d1)
    r1 = rsi(h1.c, P["rsi_period"]).values
    spread, comm, usd_per_unit = COST[sym]
    use_vol = sym == "NDX"
    trades, h1_idx = [], h1.index
    open_until = h1_idx[0]
    days = pd.date_range(h1_idx[0].date() + pd.Timedelta(days=60), h1_idx[-1].date(), freq="B")
    for day in days:
        t_an = pd.Timestamp(day.year, day.month, day.day, 8, 0, tz=UK).tz_convert("UTC")
        if t_an < open_until: continue  # one position per symbol at a time
        setups = []
        for tf, df, at in (("D1", d1, ad), ("H4", h4, a4)):
            # bars fully closed before the analysis time
            closed = df[df.index.normalize() < t_an.normalize()] if tf == "D1" else df[df.index + pd.Timedelta(hours=4) <= t_an]
            closed = closed.iloc[-P["lookback"]:]
            if len(closed) < 60: continue
            atr_tf = at.loc[closed.index[-1]]
            if not atr_tf > 0: continue
            sw = swings(closed.h.values, closed.l.values, P["depth"], P["dev"] * atr_tf, P["backstep"])
            vp_df = closed.iloc[-(P["vp_d1"] if tf == "D1" else P["vp_h4"]):]
            vp = vprofile(vp_df, use_vol)
            # S/R from D1 + H4 swings and prior day/week extremes
            dcl = d1[d1.index.normalize() < t_an.normalize()].iloc[-P["lookback"]:]
            hcl = h4[h4.index + pd.Timedelta(hours=4) <= t_an].iloc[-P["lookback"]:]
            adv = ad.loc[dcl.index[-1]]
            swd = swings(dcl.h.values, dcl.l.values, P["depth"], P["dev"] * adv, P["backstep"])
            swh = swings(hcl.h.values, hcl.l.values, P["depth"], P["dev"] * a4.loc[hcl.index[-1]], P["backstep"])
            wk = dcl.iloc[-10:]
            prev = [dcl.h.iloc[-1], dcl.l.iloc[-1], wk.h.max(), wk.l.min()]
            srl = sr_levels([s[0] for s in swd + swh], P["sr_atr"] * adv, prev)
            bar_len = pd.Timedelta(days=1) if tf == "D1" else pd.Timedelta(hours=4)
            for pt in find_patterns(sw):
                tC = closed.index[pt["ci"]]
                expiry = min(tC + P["expiry_bars"] * bar_len, t_an + pd.Timedelta(hours=P["valid_h"]))
                if t_an > expiry: continue
                after = closed.iloc[pt["ci"] + 1:]
                if len(after) and ((pt["bull"] and after.h.max() > pt["C"]) or (not pt["bull"] and after.l.min() < pt["C"])):
                    continue
                s = Setup(sym, tf, pt["name"], pt["bull"], pt["X"], pt["A"], pt["B"], pt["C"], pt["lo"], pt["hi"],
                          P["inv_atr"] * atr_tf, tC, expiry)
                hist = h1[(h1_idx >= tC) & (h1_idx < t_an)]
                ok = True
                for _, b in hist.iterrows():
                    if not apply_bar(s, b) or missed(s, b): ok = False; break
                if not ok: continue
                tol = P["conf_atr"] * atr_tf; zl, zh = s.lo - tol, s.hi + tol
                if P["use_vp"] and not (vp and any(zl <= x <= zh for x in vp)): continue
                if P["use_sr"] and not any(zl <= x <= zh for x in srl): continue
                setups.append(s)
        if not setups: continue
        # walk H1 bars after the analysis
        k0 = h1_idx.searchsorted(t_an)
        k_end = h1_idx.searchsorted(t_an + pd.Timedelta(hours=P["valid_h"]))
        entered = None
        for k in range(k0, min(k_end, len(h1) - 1)):
            b = h1.iloc[k]
            if b.name + pd.Timedelta(hours=1) > t_an + pd.Timedelta(hours=P["valid_h"]): break
            for s in setups:
                if s.dead: continue
                if b.name > s.expiry or not apply_bar(s, b): s.dead = True; continue
                trig = confirm(s, h1, k, a1, r1)
                if trig:
                    atr1 = a1[k]; entry = b.c + (spread if s.bull else -spread)
                    if s.bull and entry > s.hi + P["max_entry"] * atr1: trig = None
                    if not s.bull and entry < s.lo - P["max_entry"] * atr1: trig = None
                if trig:
                    entered = (s, k, trig); break
                if missed(s, b): s.dead = True
            if entered: break
        if not entered: continue
        s, k, trig = entered
        t = simulate(h1, a1, k, s, spread, comm, usd_per_unit)
        t.update(sym=sym, tf=s.tf, pattern=s.name, dir="long" if s.bull else "short", trigger=trig)
        trades.append(t)
        open_until = t["exit_time"]
    return trades


def simulate(h1, a1, k, s, spread, comm, usd_per_unit):
    bull, atr1 = s.bull, a1[k]
    entry = h1.c.iloc[k] + (spread if bull else -spread)
    sl = (min(s.ext, s.lo) - P["sl_buf"] * atr1) if bull else (max(s.ext, s.hi) + P["sl_buf"] * atr1)
    R = abs(entry - sl); d = 1 if bull else -1
    tps = [entry + d * m * R for m in P["tp"]]
    # commission as a fraction of 1R: loss per lot = R*usd_per_unit + comm
    comm_R = comm / (R * usd_per_unit + comm) if comm else 0.0
    rem, pnl, stage, events = 1.0, 0.0, 0, []
    exit_time = h1.index[-1]
    for j in range(k + 1, len(h1)):
        b = h1.iloc[j]
        lo, hi = (b.l, b.h) if bull else (-b.h, -b.l)  # mirror shorts
        slm, tpm = d * sl, [d * x for x in tps]
        if lo <= slm:  # stop first (conservative)
            px = (min(sl, b.o) if bull else max(sl, b.o))  # fills at the open if price gapped through
            pnl += rem * d * (px - entry) / R; rem = 0; exit_time = b.name; events.append("SL"); break
        if stage == 0 and hi >= tpm[0]:
            pnl += P["closes"][0] * (P["tp"][0]); rem -= P["closes"][0]; stage = 1; sl = entry; events.append("TP1")
        if stage == 1 and hi >= tpm[1]:
            pnl += P["closes"][1] * (P["tp"][1]); rem -= P["closes"][1]; stage = 2; sl = tps[0]; events.append("TP2")
        if stage == 2 and hi >= tpm[2]:
            pnl += rem * P["tp"][2]; rem = 0; exit_time = b.name; events.append("TP3"); break
        if stage >= P["trail_after"] and not math.isnan(a1[j]):
            nsl = b.c - d * P["trail_atr"] * a1[j]
            if (bull and nsl > sl) or (not bull and nsl < sl): sl = nsl
    else:
        pnl += rem * d * (h1.c.iloc[-1] - entry) / R
    pnl -= comm_R
    return dict(entry_time=h1.index[k], exit_time=exit_time, R=round(pnl, 3), stage=stage,
                path=">".join(events), risk_pts=R)


def portfolio(trades):
    """Apply MaxOpenTrades / MaxTradesPerDay and compound at fixed % risk."""
    trades = sorted(trades, key=lambda t: t["entry_time"])
    taken, open_ = [], []
    per_day = {}
    for t in trades:
        open_ = [o for o in open_ if o["exit_time"] > t["entry_time"]]
        day = t["entry_time"].tz_convert(PRAGUE).date()
        if len(open_) >= P["max_open"] or per_day.get(day, 0) >= P["max_day"]: continue
        per_day[day] = per_day.get(day, 0) + 1
        open_.append(t); taken.append(t)
    eq, peak, mdd, curve = 10000.0, 10000.0, 0.0, []
    for t in sorted(taken, key=lambda t: t["exit_time"]):
        eq += eq * P["risk"] * t["R"]; peak = max(peak, eq); mdd = max(mdd, (peak - eq) / peak)
        curve.append((t["exit_time"], eq))
    return taken, eq, mdd, curve


if __name__ == "__main__":
    mode = sys.argv[2] if len(sys.argv) > 2 else "full"
    if mode == "no_confluence": P.update(use_vp=False, use_sr=False)
    if mode == "no_vp": P.update(use_vp=False)
    if mode == "fast": P.update(depth=3)
    if mode == "fast_noconf": P.update(depth=3, use_vp=False, use_sr=False)
    if mode == "fast_48h": P.update(depth=3, valid_h=48)
    allt = []
    for sym in ["EURUSD", "GBPUSD", "GBPJPY", "NDX"]:
        t = run_symbol(sym); allt += t
        print(f"{sym}: {len(t)} trades", flush=True)
    taken, eq, mdd, curve = portfolio(allt)
    df = pd.DataFrame(taken)
    df.to_csv(f"trades_{mode}.csv", index=False)
    print(json.dumps(dict(mode=mode, candidates=len(allt), trades=len(df), final_equity=round(eq, 2),
                          max_dd_pct=round(mdd * 100, 2)), default=str))
    if len(df):
        print("win rate (R>0):", round((df.R > 0).mean() * 100, 1), "%  avg R:", round(df.R.mean(), 3),
              " total R:", round(df.R.sum(), 2), " profit factor:",
              round(df.R[df.R > 0].sum() / max(1e-9, -df.R[df.R < 0].sum()), 2))
        print(df.groupby("sym").R.agg(["count", "mean", "sum"]).round(2).to_string())
        print(df.groupby("pattern").R.agg(["count", "mean", "sum"]).round(2).to_string())
        print(df.groupby("tf").R.agg(["count", "mean", "sum"]).round(2).to_string())
        print(df.stage.value_counts().sort_index().to_string())
        print(df[["entry_time", "sym", "tf", "pattern", "dir", "trigger", "path", "R"]].to_string(index=False))
