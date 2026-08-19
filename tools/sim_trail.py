"""Compare a trailing stop against fixed take profits on the straddle entry.

The trade fills at the ask with its stop on the entry. A trailing stop keeps
the stop `gap` points behind the best bid seen, never below the entry, so the
trade can never lose and books whatever it actually reached.
"""
import datetime, sys
import numpy as np
import MetaTrader5 as mt5

mt5.initialize()
SYM = "XAUUSD"
info = mt5.symbol_info(SYM)
pt = info.point
chunks = []
d = datetime.datetime(2026, 8, 12)
while d < datetime.datetime(2026, 8, 19):
    t = mt5.copy_ticks_range(SYM, d, d + datetime.timedelta(days=1), mt5.COPY_TICKS_ALL)
    if t is not None and len(t):
        chunks.append(t)
    d += datetime.timedelta(days=1)
mt5.shutdown()

T = np.concatenate(chunks)
T = T[(T["ask"] > 0) & (T["bid"] > 0)]
bid, ask, ms = T["bid"], T["ask"], T["time_msc"].astype(np.int64)
n = len(bid)
OFF, TH = 18 * pt, 250
GAPS = [1, 2, 3, 5, 8, 12, 20, 35, 60]

# outcome per fill: trailing exit for each gap, plus the plain MFE
trail = [[] for _ in GAPS]
mfe = []
k = 0
while k < n - 2:
    P = ask[k] + OFF
    j, hit = k + 1, False
    while j < n and ms[j] - ms[k] <= TH:
        if ask[j] >= P:
            hit = True
            break
        j += 1
    if not hit:
        k = j if j > k else k + 1
        continue

    # one forward pass resolves every gap at once
    # Walk until the bid returns to the entry, which is where a stop sitting
    # ON the entry would close. Stopping earlier truncates the path and
    # understates the fixed take profits, so the loop must run the full way.
    peak = -1e9
    done = [None] * len(GAPS)
    for m in range(j, min(j + 20000, n)):
        b = (bid[m] - P) / pt
        if b > peak:
            peak = b
        for q, g in enumerate(GAPS):
            if done[q] is None:
                lock = max(0.0, peak - g)
                if b <= lock:
                    done[q] = lock
        if b <= 0.0:
            break
    for q in range(len(GAPS)):
        trail[q].append(done[q] if done[q] is not None else max(0.0, peak - GAPS[q]))
    mfe.append(peak)
    k = j + 1

mfe = np.array(mfe)
print(f"simulated fills: {len(mfe)}")
print()
print("TRAILING STOP - one position, 1.00 lot, stop never below entry")
print(" gap   avg booked   pct of trades that booked > 0   best single")
for q, g in enumerate(GAPS):
    a = np.array(trail[q])
    won = (a > 0.001).mean()
    print("  %3d    $%.4f            %6.3f%%               $%.0f"
          % (g, a.mean(), 100 * won, a.max()))

print()
print("FIXED TAKE PROFIT for comparison - same 1.00 lot")
for l in (15, 50, 120, 200, 300):
    print("  TP %3d pts : $%.4f per trade" % (l, l * (mfe >= l).mean()))
best = max(((l, l * (mfe >= l).mean()) for l in range(5, 501, 5)), key=lambda x: x[1])
print("  best fixed TP: %d pts -> $%.4f" % best)

print()
bq = max(range(len(GAPS)), key=lambda q: np.array(trail[q]).mean())
bt = np.array(trail[bq]).mean()
print("best trailing gap: %d pts -> $%.4f per trade" % (GAPS[bq], bt))
print("advantage over the best fixed TP: %.2fx" % (bt / best[1]))
print()
print("what a trailing exit actually books, when it books anything (gap %d):" % GAPS[bq])
a = np.array(trail[bq]); w = a[a > 0.001]
for p in (10, 25, 50, 75, 90, 99):
    print("   %2dth percentile : $%.2f" % (p, np.percentile(w, p)))
print("   mean $%.2f   max $%.0f" % (w.mean(), w.max()))
