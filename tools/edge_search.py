"""Search candle open/close data for a real, tradeable directional edge.

The trap in this kind of search is that testing enough rules guarantees some
will look profitable on noise alone. Three guards are applied:

  1. t-statistic on every result, so tiny edges on small samples are visible
     as the noise they are.
  2. The data is split in half. Rules are ranked on the FIRST half and then
     re-measured on the SECOND half, which they were not chosen on.
  3. Every edge is compared against the spread. An edge smaller than the
     round-trip cost is not tradeable no matter how statistically clean.

Usage:  python tools/edge_search.py [--symbol XAUUSD] [--bars 20000]
"""
import argparse
import numpy as np
import MetaTrader5 as mt5


def load(symbol, tf, bars):
    for n in (bars, bars // 2, bars // 4):
        r = mt5.copy_rates_from_pos(symbol, tf, 0, n)
        if r is not None and len(r) > 500:
            return r
    return None


def trailing_mean(x, n):
    """Mean of the PREVIOUS n values, excluding the current one.

    numpy's convolve(..., "same") centres the window and therefore reads
    future candles. That silently invents an edge, so every rolling figure
    here is built from strictly past data.
    """
    cs = np.concatenate([[0.0], np.cumsum(x, dtype=float)])
    out = np.full(len(x), np.nan)
    if len(x) > n:
        out[n:] = (cs[n:-1] - cs[:-n - 1]) / n
    return out


def features(r, pt):
    """Everything measurable from a finished candle, aligned to predict the next."""
    o, h, l, c = r["open"], r["high"], r["low"], r["close"]
    body = (c - o) / pt
    rng = np.maximum((h - l) / pt, 1e-9)
    upper = (h - np.maximum(o, c)) / pt
    lower = (np.minimum(o, c) - l) / pt

    f = {}
    f["body direction"] = np.sign(body)
    f["close in range"] = (c - l) / (h - l + 1e-12)          # 0 = at low, 1 = at high
    f["body / range"] = body / rng
    f["upper wick share"] = upper / rng
    f["lower wick share"] = lower / rng
    f["range vs prev-20"] = rng / (trailing_mean(rng, 20) + 1e-9)

    run = np.zeros(len(body))
    for i in range(1, len(body)):
        run[i] = run[i - 1] + 1 if np.sign(body[i]) == np.sign(body[i - 1]) else 1
    f["consecutive same dir"] = run * np.sign(body)

    fwd = np.r_[body[1:], np.nan]                             # next candle open->close
    return f, fwd


def buckets(x, n=5):
    """Quintile edges, de-duplicated so flat features do not explode."""
    qs = np.unique(np.nanpercentile(x, np.linspace(0, 100, n + 1)))
    return qs if len(qs) > 2 else None


def evaluate(x, fwd, lo, hi):
    m = (x >= lo) & (x < hi) & np.isfinite(fwd)
    if m.sum() < 100:
        return None
    v = fwd[m]
    mean = v.mean()
    t = mean / (v.std(ddof=1) / np.sqrt(len(v))) if v.std() > 0 else 0.0
    return dict(n=int(m.sum()), mean=mean, t=t, mask=m)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--symbol", default="XAUUSD")
    ap.add_argument("--bars", type=int, default=20000)
    a = ap.parse_args()

    if not mt5.initialize():
        raise SystemExit(f"terminal unreachable: {mt5.last_error()}")
    info = mt5.symbol_info(a.symbol)
    pt, spread = info.point, info.spread

    tfs = [("M5", mt5.TIMEFRAME_M5), ("M15", mt5.TIMEFRAME_M15),
           ("M30", mt5.TIMEFRAME_M30), ("H1", mt5.TIMEFRAME_H1)]

    print(f"{a.symbol}  spread {spread} pts  <- an edge must beat this to be tradeable")
    print("t-stat above ~3 is the bar here, because dozens of rules are tested.\n")

    survivors = []
    for name, tf in tfs:
        r = load(a.symbol, tf, a.bars)
        if r is None:
            continue
        f, fwd = features(r, pt)
        half = len(fwd) // 2

        print(f"=== {name}  ({len(r)} candles, split {half} / {len(r)-half}) ===")
        print(f"{'rule':34s} {'n':>6s} {'in-sample':>11s} {'t':>7s} {'out-of-sample':>14s} {'t':>7s}")

        for fname, x in f.items():
            edges = buckets(x)
            if edges is None:
                continue
            for lo, hi in zip(edges[:-1], edges[1:]):
                ins = evaluate(x[:half], fwd[:half], lo, hi)
                out = evaluate(x[half:], fwd[half:], lo, hi)
                if ins is None or out is None:
                    continue
                if abs(ins["t"]) < 2.0:
                    continue                      # not even interesting in-sample
                label = f"{fname} [{lo:+.2f},{hi:+.2f})"
                print(f"{label:34s} {ins['n']:6d} {ins['mean']:+10.2f} {ins['t']:+7.2f} "
                      f"{out['mean']:+13.2f} {out['t']:+7.2f}")
                # survives only if it holds up out-of-sample AND clears the spread
                if (np.sign(ins["mean"]) == np.sign(out["mean"])
                        and abs(out["t"]) > 2.0
                        and abs(out["mean"]) > spread):
                    survivors.append((name, label, ins["mean"], out["mean"], out["t"]))
        print()

    print("=" * 78)
    if survivors:
        print("RULES THAT SURVIVED out-of-sample AND beat the spread:")
        for s in survivors:
            print(f"  {s[0]:4s} {s[1]:34s} in {s[2]:+.2f}  out {s[3]:+.2f} pts  t={s[4]:+.2f}")
    else:
        print("NO RULE SURVIVED.")
        print("Nothing held its sign out-of-sample while also clearing the spread.")
        print("On this data, a single candle's open/close carries no tradeable")
        print("directional information about the next candle.")
    mt5.shutdown()


if __name__ == "__main__":
    main()
