# Setup guide — start here

A step-by-step guide for someone who has never run this before. Follow it in
order. It takes about 20 minutes, and nothing you do before **Step 8** can
place a trade.

> **Read this first.** This EA reproduces a strategy that turned $100 into
> $15,704 on a *demo* account. The analysis in [README.md](README.md) shows
> that profit does not survive on a live account — the same 12,325 trades,
> re-priced against real spread, come to **−$28,688**. This guide is written
> so you can verify that on your own broker, cheaply and safely, before you
> risk anything. Do not skip to the end.

---

## What you need

| Thing | Notes |
|---|---|
| MetaTrader 5 | Free from your broker or from metatrader5.com |
| A trading account | Demo is fine, and is where you should start |
| Python 3.9+ | Only for the analysis tools, optional |

---

## Step 1 — Log in to your account

**There are no login settings anywhere in this code.** The EA runs *inside*
MT5 and uses whatever account the terminal is logged into. So you set the
account in MT5, not in a file.

In MetaTrader 5:

```
File → Login to Trade Account
```

| Field | What goes in it |
|---|---|
| **Login** | your account number, e.g. `425532` |
| **Password** | the **trading** password — the investor password is read-only and cannot trade |
| **Server** | pick from the dropdown, e.g. `FusionMarkets-Demo` |

If your broker's server is not in the dropdown: `File → Open an Account`, type
the broker's name in the search box, select it, then choose *"Connect with an
existing trade account"*.

**Check it worked:** the bottom-right corner of MT5 shows a green bar with a
ping in milliseconds. Red, or "No connection", means the login failed.

---

## Step 2 — Find your gold symbol

Brokers name gold differently. Open the **Market Watch** panel (`Ctrl+M`),
right-click → **Show All**, and find yours:

| Broker style | Symbol |
|---|---|
| common | `XAUUSD` |
| raw / ECN accounts | `XAUUSD.r`, `XAUUSD.raw`, `XAUUSDm` |
| some others | `GOLD`, `XAUUSD_` |

Open a chart for **your** symbol (double-click it in Market Watch). Any
timeframe works — M1 is easiest to watch.

You do not edit any file for this. The EA reads whichever chart it is attached
to.

---

## Step 3 — Copy the files into MT5

In MT5: `File → Open Data Folder`. This opens the folder that terminal uses,
something like:

```
C:\Users\<you>\AppData\Roaming\MetaQuotes\Terminal\<32-hex-id>\
```

> Each MT5 installation has its **own** data folder. If you later use a second
> terminal, you must copy the files there too and recompile.

Copy so the folder names are preserved — the `#include <PipStraddle/...>`
paths depend on them:

```
<data folder>\MQL5\Experts\PipStraddle\PipStraddleEA.mq5
<data folder>\MQL5\Include\PipStraddle\*.mqh          (all 8 files)
<data folder>\MQL5\Presets\*.set
```

PowerShell, run from this repository's root — set `$MT5` to your own path
first:

```powershell
$MT5 = "$env:APPDATA\MetaQuotes\Terminal\<32-hex-id>"
Copy-Item -Recurse -Force "MQL5\Experts\PipStraddle" "$MT5\MQL5\Experts\"
Copy-Item -Recurse -Force "MQL5\Include\PipStraddle" "$MT5\MQL5\Include\"
Copy-Item -Force "presets\*.set" "$MT5\MQL5\Presets\"
```

---

## Step 4 — Compile

Open MetaEditor (`Tools → MetaQuotes Language Editor`, or press `F4` in MT5).
In the Navigator on the left, open `Experts\PipStraddle\PipStraddleEA.mq5` and
press **F7**.

Expect `0 errors, 0 warnings`. If you get *"cannot open include file"*, the
`Include\PipStraddle\` folder is in the wrong place — recheck Step 3.

Back in MT5 the EA now appears under **Navigator → Expert Advisors →
PipStraddle**. If it does not, right-click the Navigator → **Refresh**.

---

## Step 5 — Understand the three switches

Nothing trades until **all three** of these are on. This is deliberate.

| # | Switch | Where |
|---|---|---|
| 1 | **AutoTrading** button | MT5 toolbar, or `Ctrl+E`. Master kill-switch for the whole terminal. Green = on |
| 2 | **Allow Algo Trading** checkbox | The EA's attach dialog, **Common** tab. Per-EA |
| 3 | **`InpDryRun` = false** | The EA's attach dialog, **Inputs** tab. Per-EA |

While `InpDryRun` is `true`, the EA does everything — reads prices, computes
the straddle, picks the lot size — then writes what it *would* have sent to
the journal and sends nothing:

```
DRY RUN would send action=5 type=4 price=3341.18 sl=3341.18 tp=3341.33 vol=0.01
```

> ⚠️ The compiled default is `InpDryRun = false`. If you attach the EA with
> **default** inputs and AutoTrading is green, it places real orders within
> seconds. Always load a preset (Step 6) rather than accepting the defaults.

---

## Step 6 — First run, in dry run

1. Drag **PipStraddle** from the Navigator onto your gold chart.
2. In the dialog, **Common** tab → tick **Allow Algo Trading**.
3. **Inputs** tab → click **Load** → choose `XAUUSD_measure.set`.
   This sets `InpDryRun=true` and caps lots at `0.01`. Nothing can be sent.
4. Click **OK**.
5. Press `Ctrl+E` to turn on AutoTrading.

**Check it worked:** the top-right of the chart shows a 🙂 smiley. A 🙁 sad
face means switch 1 or 2 is still off.

The EA also draws a status panel on the chart showing your live spread, the
geometry, and how many orders it is holding.

---

## Step 7 — Read the preflight report

This is the actual point of the whole exercise.

Open **Toolbox → Experts** tab (`Ctrl+T`, then click "Experts"). The EA prints
a report the moment it loads. Three lines matter:

```
stops_level=0                          -> SL at entry is legal here
current spread: 9 pts                  -> what a stop-out really costs you
break even TP hit rate required : 40%  -> compare against 21.8%
```

**How to read it:**

| What you see | What it means |
|---|---|
| `stops_level=0` | Your broker allows `SL = entry`. The strategy's geometry is possible |
| `stops_level` is anything else | The EA falls back to the nearest legal distance. Every stop-out becomes a real loss, and the required hit rate jumps |
| `break even ... : 0%` | Demo execution — the server honours the stop price |
| `break even ... : 40%` or higher | Live execution. The reference strategy only achieved **21.8%**, so it loses money |

If the preflight prints `BLOCKED:`, the EA refuses to load at all. It tells you
which of AutoTrading / account permission / symbol trading is disabled.

---

## Step 8 — Measure your broker before risking anything

Two ways to answer the one question that decides everything: *does this server
close a stop at the price I asked for, or at the market?*

**Option A — the Python probe (faster, ~10 minutes)**

Leave MT5 open and logged in. The script attaches to the running terminal; it
holds **no credentials of its own**.

```bash
pip install -r tools/requirements.txt
python tools/probe_execution.py --symbol XAUUSD --trades 30 --minutes 10
```

It places 30 straddles at minimum volume, lets the stops fire, records what
happened, and cleans up every order it made — including on `Ctrl+C`. It prints
which account it attached to, so you can confirm it is the right one.

**Option B — the EA itself**

Load `XAUUSD_reference.set`, set `InpFixedLot = 0.01`, let it run a few hundred
trades, then remove it and read the session summary.

**Either way, this is the verdict line:**

```
stop filled at the requested price : 300 of 300 (100.0 pct)
```

| Result | Meaning |
|---|---|
| Near **100%** | The server honours the stop price. This is the demo artefact the report was built on — profit here is not real |
| Near **0%** | The server fills at market, normal live behaviour. Every stop-out costs you the spread, and the strategy loses money |

Cost of finding out: a few dollars. Cost of not finding out: your balance.

---

## Step 9 — Read the ledger, not the balance

When you remove the EA (right-click the chart → **Expert Advisors → Remove**)
it cancels its pending orders and prints a summary. Remove it properly rather
than just closing MT5, or you lose this.

```
=== PipStraddle session summary =========================
  trades          : 412   (volume 4.12 lots)
  TP hits         : 89  (21.6 pct)
  break even      : 300
  losses          : 23
  ---------------------------------------------------
  RAW  net        :     +12.40 USD
  ---------------------------------------------------
  simulated cost  :     -18.54 USD  (4.50/lot commission, 0 pts slip)
  REAL net        :      -6.14 USD
```

- **RAW** — what the server reported.
- **REAL** — RAW plus the commission and slippage a live account would charge.

**If REAL is negative, the strategy does not survive on a funded account, no
matter how good RAW looks.** RAW being positive on a demo is expected and means
nothing.

A per-trade CSV lands in `<data folder>\MQL5\Files\PipStraddle_trades_*.csv`.

---

## What to change for a different broker

Credentials are automatic. These are not.

| Input | Why change it |
|---|---|
| `InpMaxSpreadPts` | **The most important guard.** Every broker's gold spread differs. Read yours off the chart panel in dry run, then set the limit near it. Too low and the EA sits idle; too high and you trade into guaranteed losses |
| `InpSimCommission` | Set to your broker's real round-turn rate per lot. Affects only the REAL column — which is the whole reason to run this |
| `InpFixedLot` / `InpMaxLot` | Start at `0.01`. Always |
| `InpMagic` | Only if running more than one instance on one account, so they do not grab each other's orders |

The symbol needs no edit — the EA reads whichever chart it is on.

---

## The presets

| File | Lot | Spread cap | DryRun | Use for |
|---|---|---|---|---|
| `XAUUSD_measure.set` | 0.01 | 20 | **true** | **Start here.** Sends nothing |
| `XAUUSD_reference.set` | 0.01 → 1.00 | 20 | false | The reference geometry, on a demo |
| `XAUUSD_live_realistic.set` | 0.01 | 15 | false | TP widened to 30 pts, commission modelled |
| `MQDemo_XAUUSD_probe.set` | 0.01 | 35 | false | MetaQuotes-Demo, wide spread |
| `MQDemo_XAUUSD_1lot.set` | 1.00 | 35 | false | MetaQuotes-Demo at full size |

---

## Troubleshooting

**No orders at all, no errors.** Almost always the spread guard. If your gold
spread is 27 points and `InpMaxSpreadPts` is 20, the EA is correctly refusing
to arm. The chart panel shows live spread against the limit.

**`INVALID_STOPS` on every order.** Your broker enforces a stops level. Switch
`InpSLMode` to `PS_SL_MIN_LEGAL` and re-read the break-even figure — it will be
much higher.

**`INVALID_FILLING_MODE`.** The EA already retries RETURN, IOC and FOK. If all
three fail, check `SYMBOL_FILLING_MODE` for your gold contract.

**🙁 sad face on the chart.** AutoTrading is off (`Ctrl+E`), or **Allow Algo
Trading** was not ticked when you attached it.

**Nothing happens at the weekend.** Correct — the engine hard-blocks Saturday
and Sunday.

**Backtesting looks amazing.** Ignore it. The Strategy Tester's spread model
and tick resolution both matter enormously at a 15-point target. Treat tester
output as a smoke test for the code paths, never as a performance estimate.

---

## Before you consider a live account

Read the honest numbers in [README.md](README.md) and
[docs/STRATEGY.md](docs/STRATEGY.md). The short version:

```
break-even hit rate = (commission + SL + spread) / (TP + SL + spread)
```

| Execution model | Hit rate needed | This strategy achieves |
|---|---|---|
| Stop price honoured (demo) | **0%** | 21.8% ✅ |
| Filled at market, 10 pts | **40%** | 21.8% ❌ |
| Filled at market, + $4.50/lot | **58%** | 21.8% ❌ |

At 1.00 lot that is roughly **−$4.55 per trade** before commission, **−$9.05**
after. No input tuning closes a gap that size — it is structural.

Also worth knowing: the reference account placed **41,673 orders in 8 days**
with roughly 1-second lifetimes. Most brokers classify that as latency abuse,
and it breaches essentially every prop-firm ruleset.

Run the probe. Believe your own measurement.
