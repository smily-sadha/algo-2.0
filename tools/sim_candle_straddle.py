"""Simulate: at each M1 candle open, buy AND sell at market, both stopped at entry.

One side is stopped almost at once for nothing. The other, if it survives, runs
until the candle closes. Measured on real ticks, with the demo behaviour that a
stop is filled AT the stop price (so a stop-out costs exactly 0.00).
"""
import datetime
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
minute = ms // 60000
starts = np.flatnonzero(np.r_[True, minute[1:] != minute[:-1]])
ends = np.r_[starts[1:], len(bid)]

buy_mfe, sell_mfe, winners = [], [], 0
both_dead = 0
for a, e in zip(starts, ends):
    if e - a < 3:
        continue
    ea, eb = ask[a], bid[a]           # buy fills at ask, sell fills at bid
    b_alive = s_alive = True
    b_peak = s_peak = 0.0
    for m in range(a + 1, e):
        if b_alive:
            if bid[m] <= ea:          # stop sits on the entry
                b_alive = False
            else:
                b_peak = max(b_peak, (bid[m] - ea) / pt)
        if s_alive:
            if ask[m] >= eb:
                s_alive = False
            else:
                s_peak = max(s_peak, (eb - ask[m]) / pt)
        if not b_alive and not s_alive:
            break
    if b_alive or s_alive or b_peak > 0 or s_peak > 0:
        pass
    if b_peak > 0:
        buy_mfe.append(b_peak); winners += 1
    elif s_peak > 0:
        sell_mfe.append(s_peak); winners += 1
    else:
        both_dead += 1

mfe = np.array(buy_mfe + sell_mfe)
total = winners + both_dead
print(f"M1 candles simulated : {total}")
print(f"both sides stopped   : {both_dead}  ({100*both_dead/total:.2f}%)  -> $0.00")
print(f"one side survived    : {winners}  ({100*winners/total:.2f}%)")
print(f"   of those: {len(buy_mfe)} buys, {len(sell_mfe)} sells")
if len(mfe) == 0:
    raise SystemExit("no survivors")

print()
print("How far the survivor ran (points, 1 pt = $1 per 1.00 lot):")
for p in (25, 50, 75, 90, 99):
    print(f"   {p:2d}th pct : {np.percentile(mfe, p):7.1f} pts")
print(f"   mean {mfe.mean():.1f}   max {mfe.max():.0f}")

print()
print("PER CANDLE expected value, 1.00 lot on the surviving side:")
hit = lambda l: (mfe >= l).sum() / total
for l in (1, 3, 5, 10, 15, 30, 60, 120):
    print(f"   single TP {l:3d} pts : ${l*hit(l):.4f}")
ladder = sum(k * hit(k) for k in range(1, 16))
print(f"   $1..$15 ladder, 1.00 lot each (15 lots) : ${ladder:.4f}")
print(f"   hold to candle close, no TP             : ${mfe.mean()*len(mfe)/total:.4f}  (upper bound)")
