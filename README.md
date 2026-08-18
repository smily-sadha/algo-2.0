# PipStraddle

An MT5 Expert Advisor that reproduces the strategy behind
`reports/ReportHistory-425532.xlsx` — a XAUUSD account that turned $100 into
$15,704 in 8 trading days with **zero losing trades**.

The EA implements the mechanics faithfully. It also measures, on your broker,
whether the execution behaviour that made that result possible actually holds.

## What the reference account did

Reconstructed from 12,325 positions and 41,673 orders:

| Element | Value |
|---|---|
| Symbol | XAUUSD |
| Straddle | buy stop + sell stop, median width **36 points** (18 each side) |
| Take profit | **15 points** from the trigger price |
| Stop loss | **at the trigger price itself** (93% of trades exactly, rest slipped) |
| On fill | opposite leg deleted within ~1 second |
| Hold time | p50 **0 seconds**, p90 1s, max 22s |
| Outcome | 21.8% hit TP, 78.2% closed at exactly $0.00, **0 losses** |
| Volume | 0.05 lot early, scaled to 1.00 lot as balance grew |
| Net | +$15,604.75 on 5,028 lots traded |

At 1.00 lot, a 15-point move on gold is **$15.00** — the maximum profit you
spotted. Because the stop sits on the entry, the losing case is $0.00.

## Why it produced no losses

Not because the spread was zero. It wasn't.

Pulling FusionMarkets-Demo's own tick history for the exact report window gives
**2,332,178 ticks, median spread 7 points, and exactly one zero-spread tick**.
At the moment each trade opened, the median spread was **10 points**.

So the losing branch should have cost ~10 points every time. It cost nothing
because **that server closes a triggered stop at the stop price**, not at the
market. A buy fills at the ask, its stop is checked against the bid — already
10 points through the stop — and the server still closed it at exactly the entry
price. All 9,640 of them.

That is a demo execution model. A live venue fills at market:

```
win  : +TP           - commission
lose : -(SL + spread) - commission          <- the spread is the whole cost

break-even hit rate = (commission + SL + spread) / (TP + SL + spread)
```

| Execution model | Commission | Break-even hit rate | Reference achieved |
|---|---|---|---|
| Stop price honoured (the demo) | $0.00 | **0%** | 21.8% ✅ |
| Filled at market, 10 pts | $0.00 | **40.0%** | 21.8% ❌ |
| Filled at market, 10 pts | $4.50/lot | **58.0%** | 21.8% ❌ |

Re-costing the same 12,325 trades tick by tick against the real spread at each
entry:

```
reported gross                  +15,604.75
cost of 9,640 stop-outs at market  -44,293.00
net @ $0.00/lot commission      -28,688.25
net @ $4.50/lot commission      -51,316.73
```

Reproduce it yourself with `python tools/analyze_report.py <report> --mt5`.

This is not a criticism of the code — the code is correct. It is why the EA
leads with a preflight report and a stop-fill-quality measurement instead of a
profit curve.

## Repository layout

```
MQL5/
  Experts/PipStraddle/PipStraddleEA.mq5   entry point, inputs, MT5 event handlers
  Include/PipStraddle/
    Defs.mqh              enums, retcode names, shared constants
    Config.mqh            plain settings struct passed to every module
    Logger.mqh            level-filtered journal + file logging
    SymbolMeta.mqh        contract spec cache, point/money conversions
    Preflight.mqh         startup viability report and cost model
    OrderManager.mqh      OrderSend wrapper, order/position enumeration
    StraddleEngine.mqh    the strategy state machine
    Stats.mqh             RAW vs REAL ledger, per-trade CSV
  Files/                  runtime log and CSV output land here
presets/                  ready-made .set files
tools/analyze_report.py   reverse-engineer any MT5 history export
tools/probe_execution.py  measure how a server fills a stop sitting on the entry
reports/                  the source report
docs/                     strategy notes and install guide
SETUP.md                  step by step setup for a new user
```

## Quick start

New here? Follow **[SETUP.md](SETUP.md)** instead — it covers logging in,
installing, and the safe first run in detail. The short version:

1. Copy `MQL5/Experts/PipStraddle` and `MQL5/Include/PipStraddle` into your
   terminal's data folder (see [docs/INSTALL.md](docs/INSTALL.md)).
2. Compile `PipStraddleEA.mq5` in MetaEditor (F7).
3. Attach to XAUUSD, load `presets/XAUUSD_measure.set`, leave **DryRun = true**.
4. Read the preflight block in the Experts journal. It tells you your stops
   level, your spread, and the hit rate you would need to break even.
5. Only then decide whether to set `DryRun = false`.

## The three questions the EA answers on your broker

1. **Is `SL = entry` even legal here?** Needs `SYMBOL_TRADE_STOPS_LEVEL == 0`.
   The preflight prints yours and falls back to the nearest legal distance if
   not.
2. **What hit rate would break even?** Printed for both execution models, next
   to the 21.8% the reference achieved.
3. **Does this server honour the stop price?** The decisive one. After every
   stop-out the EA compares the actual fill against the stop it asked for and
   reports the ratio in the session summary:

```
  closed by SL    : 300      by TP : 84
  stop filled at the requested price : 300 of 300 (100.0 pct)
  average slip beyond the stop       : 0.0 pts (worst 0.0)
  >> This server honours the stop price. With an average spread of
     9.4 pts, a venue that filled at market would have charged
     about 9.40 USD per lot on every one of those 300 stop-outs.
```

If that ratio is high, you are looking at the same demo artefact the report
was built on. If it is low, the strategy is already paying real costs and the
RAW column will show it.

`tools/probe_execution.py` answers the same question in a few minutes without
attaching the EA. Measured so far:

| Server | Spread | Stops filled at the stop price | TP hits |
|---|---:|---:|---:|
| FusionMarkets-Demo | 7-10 pts | (report) 9,640 of 9,640 | 21.8% |
| MetaQuotes-Demo | 27.3 pts | 75 of 75 (100%) | 2 of 75 (2.7%) |

Both honour the stop price, so both show zero losses. Only the tighter-spread
one also produces fake profit — see [docs/STRATEGY.md](docs/STRATEGY.md).

## Honest limitations

- A buy stop fills on the **ask**; a buy's stop loss triggers on the **bid**.
  With any spread the position is stopped out on the first tick. That much is
  physics. Whether it costs you the spread or nothing is the server's execution
  model, and the EA measures it rather than assuming it.
- 41,673 orders in 8 days with ~1s lifetimes is classified as latency abuse by
  most brokers and breaches essentially every prop-firm ruleset.
- Stop orders become market orders when triggered, so fills slip during fast
  moves. The source report already shows this: 688 trades stopped 2 points off
  the entry, 82 at 6 points.

## Analysing other reports

```bash
python tools/analyze_report.py reports/ReportHistory-425532.xlsx \
    --commission 4.50 --spread 20
```
