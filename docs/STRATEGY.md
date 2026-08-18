# Strategy notes

Everything here is derived from `reports/ReportHistory-425532.xlsx`. Nothing is
guessed; each figure is reproducible with `tools/analyze_report.py`.

## Account

```
Name     : DEMO_024
Account  : 425532 (USD, FusionMarkets-Demo, demo, Hedge)
Company  : Fusion Markets Pty Ltd
Period   : 2026.07.31 14:04  ..  2026.08.11 17:17   (8 trading days)
EA tag   : PIPITAN PREMIUM AI V2
Deposit  : 100.00      Final balance : 15,704.75
```

## The order flow

The `Working Orders` section captured the EA mid-cycle, which shows the whole
design in one line:

```
Open Time            Order      Symbol  Type      Volume  Price     S/L       T/P       Market
2026.08.11 17:17:36  507306564  XAUUSD  buy stop  1 / 0   4389.17   4389.17   4389.32   4389.09
```

Stop loss **equals** the trigger price. Take profit is trigger + 0.15.

Each cycle:

1. Place `buy stop` at `ask + 0.18` and `sell stop` at `bid - 0.18`.
   Median measured width between the two legs: **36 points**.
2. Both legs carry `SL = own trigger price`, `TP = trigger ± 15 points`.
3. Price touches one leg. It fills. The other is cancelled — measured median
   pending lifetime for cancelled orders is **1 second**.
4. The position is untouched from that moment. It exits on its own SL or TP.
5. Repeat. 12,325 positions in 8 days, ~1,540/day.

## Measured distributions

```
take profit distance : 15 pts   (12,325 of 12,325 — no exceptions)
stop loss distance   :  0 pts   11,468   (93.0%)
                        2 pts      688
                        6 pts       82
                        5 pts       55
```

The non-zero stop distances are slippage on the fill, not a different setting.
Some of it was favourable: 176 trades closed at +$0.10 and 112 at +$2.00, which
is a 2-point favourable slip on 0.05 and 1.00 lot respectively.

```
outcome         count     share
TP hit          2,685     21.8%
break even      9,640     78.2%
loss                0      0.0%

hold seconds    p50 0   p90 1   p99 1   max 22
```

Volumes used: `0.05` × 7,677, `1.00` × 4,638, `0.10` × 7, `2.00` × 3. The step
from 0.05 to 1.00 tracks balance growth, which is why the EA offers a
`PS_LOT_BALANCE` sizing mode.

Order outcomes: 24,650 filled, 17,011 cancelled, 12 rejected (`deleted [no
money]`). The cancel-to-fill ratio of roughly 1.4:1 is the repricing loop —
legs that drifted too far from the market were pulled and re-placed.

## Why the loss column is empty

The obvious explanation is a zero-spread feed. It is wrong.

FusionMarkets-Demo's own tick history for 2026-07-31 to 2026-08-11:

```
ticks in period      : 2,332,178
spread median        : 7 pts     p95 14 pts     max 593 pts
ticks at zero spread : 1
spread at trade entry: median 10 pts, p95 19 pts   (12,295 of 12,325 matched)
```

The spread was normal throughout. What was abnormal is the fill.

For a **buy**:

- The `buy stop` triggers when the **ask** reaches `P`. You are filled at
  `ask = P`.
- A buy position's stop loss is evaluated against the **bid**, which at that
  instant is `P - 10` points.
- The stop condition is already met, so the position closes on the next tick.
- **The server closed it at `P`** — the stop price — not at the bid.

That is why 9,640 stop-outs recorded a close price identical to the entry and a
profit of exactly `0.00`, and why the median hold time is 0 seconds. It is a
price-guaranteed stop, which is a demo execution model. A live venue closes at
the bid and each of those trades costs the spread.

The same mechanism explains the 21.8% that reached target: MT5 evaluates SL and
TP on the tick *after* the fill. When that next tick carried the bid above `P`,
the stop was not hit and the trade got a free run at the target. The strategy is
effectively a free option on the next tick, and it is free only because the
stop is honoured at its own price.

`Gross Loss: -0.00` and the blank `Profit Factor` are the fingerprints.

## The economics

Per 1.00 lot on XAUUSD (contract size 100 oz, so 1 point = $1.00):

```
win   = TP           - commission
lose  = SL + spread  + commission      (model B: filled at market)
lose  = SL           + commission      (model A: stop price honoured)

break-even p = (commission + loss) / (TP + loss)
```

With `SL = 0` and `TP = 15`:

| Model | Spread | Commission/lot | Break-even hit rate |
|---|---:|---:|---:|
| A — stop honoured | any | $0.00 | **0.0%** |
| A — stop honoured | any | $4.50 | 23.1% |
| B — market fill | 7 pts | $0.00 | 31.8% |
| B — market fill | 10 pts | $0.00 | **40.0%** |
| B — market fill | 10 pts | $3.00 | 52.0% |
| B — market fill | 10 pts | $4.50 | **58.0%** |
| B — market fill | 19 pts | $4.50 | 69.1% |

The reference achieved **21.8%**. It clears row one only.

Re-costing the actual 12,325 trades against the real spread at each entry:

```
reported gross profit               +15,604.75
9,640 stop-outs filled at market    -44,293.00
net @ $0.00/lot commission          -28,688.25
net @ $3.00/lot commission          -43,773.90
net @ $4.50/lot commission          -51,316.73
```

Note that even at **zero commission** it loses $28.7k. Commission is not the
problem; the guaranteed stop fill is the entire edge.

## Cross-server evidence

The stop-fill theory was tested directly with `tools/probe_execution.py`:
the same straddle, 0.01 lot, on a second server.

```
server        : MetaQuotes-Demo   XAUUSD   stops_level 0
geometry      : legs +/-18 pts, TP 15 pts, SL at entry
completed     : 23 trades (SL 23, TP 0)
stop filled AT the stop price : 23 of 23 (100.0 pct)
average slip beyond the stop  : 0.0 pts   (average spread 27.3 pts)
total P/L                     : +0.00
account balance               : unchanged, to the cent
```

Twenty-three stop-outs at an average spread of **27.3 points**, and every
single one closed at exactly the stop price for exactly zero. A venue filling
at market would have charged ~0.27 USD each.

So both demo servers honour the stop price, at very different spreads. That
is strong evidence this is a **demo execution model**, not a quirk of one
broker. Nothing about the reference result was broker-specific.

### The second finding: wider spread crushes the payoff

The first 23-trade probe produced 0 take profit hits, which was too small a
sample to state as a rate. Extended to **75 trades** the real figure is:

```
magic 100115   trades 75 | TP hits 2 (2.7 pct) | flat 73 | losses 0 | net +0.30
```

So the hit rate here is **2.7 percent**, against the reference's 21.8 percent -
an eightfold collapse, with still zero losses across all 75 trades.

The reason is geometric. A buy fills at `ask = P` with the stop on `P`. Both
stop and target are evaluated against the **bid**, which starts at
`P - spread`. So:

```
to reach the stop   : bid moves 0 points        (already through it)
to reach the target : bid moves spread + TP points

FusionMarkets-Demo  : 10 + 15 = 25 points needed   -> 21.8 pct hit
MetaQuotes-Demo     : 27 + 15 = 42 points needed   ->  2.7 pct hit
```

The strategy is a free option on the next tick, struck `spread + TP` away.
Widen the spread and the option almost never finishes in the money. Both
servers still refuse to charge for the losing side, so neither can lose - but
only the tight-spread one generates meaningful fake profit.

Which means there are two independent conditions, and the reference account
happened to have both:

1. the server honours the stop price (otherwise every stop-out costs spread)
2. the spread is small relative to TP (otherwise nothing ever reaches target)

Condition 1 never holds on a live venue. Condition 2 rules out most demos too.

## What this means for the EA

The code in `MQL5/` is a faithful implementation, and the three levers that
decide whether it works are all exposed as inputs:

- `InpMaxSpreadPts` — the EA refuses to arm above this. Default 20, chosen
  from the measured p95 of 19 points on this feed. On a server that honours the
  stop price this barely matters; on one that fills at market, every point of it
  is paid on every stop-out.
- `InpSLMode` — `PS_SL_AT_ENTRY` reproduces the report. `PS_SL_MIN_LEGAL` is
  what most live servers will force you into.
- `InpSimCommission` / `InpSimSlippagePts` — do not change behaviour, only the
  REAL column of the shutdown ledger, so you can see the true result even on a
  zero-commission demo.

## Where to take it next

If the preflight says your broker allows a zero-distance stop *and* your spread
is genuinely near zero, the geometry is worth measuring. Two things to test:

1. **Does the 21.8% hit rate survive a directional filter?** The reference
   traded blind — 6,530 long and 5,795 short, no bias. Any edge that raises the
   hit rate above the break-even line is where a real strategy would live.
2. **Does a wider TP change the ratio?** 15 points is arbitrary. Sweeping
   `InpTakeProfitPts` against the measured hit rate tells you whether the
   distribution has any exploitable shape or is just noise around the spread.
