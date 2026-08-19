# Install and first run

> For a gentler, step-by-step version of this — including how to log in to a
> new account — see [../SETUP.md](../SETUP.md).

## 1. Find your MT5 data folder

In MetaTrader 5: **File → Open Data Folder**. You land in something like

```
C:\Users\<you>\AppData\Roaming\MetaQuotes\Terminal\<32-hex-id>\
```

## 2. Copy the source in

Keep the folder names — the `#include <PipStraddle/...>` paths depend on them.

```
<data folder>\MQL5\Experts\PipStraddle\PipStraddleEA.mq5
<data folder>\MQL5\Include\PipStraddle\Defs.mqh
<data folder>\MQL5\Include\PipStraddle\Config.mqh
<data folder>\MQL5\Include\PipStraddle\Logger.mqh
<data folder>\MQL5\Include\PipStraddle\SymbolMeta.mqh
<data folder>\MQL5\Include\PipStraddle\Preflight.mqh
<data folder>\MQL5\Include\PipStraddle\OrderManager.mqh
<data folder>\MQL5\Include\PipStraddle\Stats.mqh
<data folder>\MQL5\Include\PipStraddle\StraddleEngine.mqh
```

PowerShell, from the repository root — set `$MT5` to your own data folder first:

```powershell
$MT5 = "$env:APPDATA\MetaQuotes\Terminal\<32-hex-id>"
Copy-Item -Recurse -Force "MQL5\Experts\PipStraddle" "$MT5\MQL5\Experts\"
Copy-Item -Recurse -Force "MQL5\Include\PipStraddle" "$MT5\MQL5\Include\"
Copy-Item -Force "presets\*.set" "$MT5\MQL5\Presets\"
```

## 3. Compile

Open `PipStraddleEA.mq5` in MetaEditor and press **F7**. Expect
`0 errors, 0 warnings`.

## 4. First run — measure before you trade

1. Attach the EA to a **XAUUSD** chart.
2. Load `XAUUSD_measure.set`. It has `InpDryRun = true`, so the EA computes
   everything and sends nothing.
3. Enable **Algo Trading** in the toolbar.
4. Open the **Experts** tab and read the preflight block.

What you are looking for:

```
stops_level=0                          -> SL at entry is possible
current spread: 0 pts                  -> the zero-loss branch survives
break even TP hit rate required : x%   -> compare against 21.8%
VERDICT: ...
```

If `stops_level` is anything but `0`, the EA says so and falls back to the
minimum legal distance. The strategy still runs, but every stop-out is now a
real loss and the required hit rate jumps accordingly.

## 5. Going live on a demo

Switch to `XAUUSD_reference.set` (this is the reference geometry) and set
`InpDryRun = false`. Start at `InpFixedLot = 0.01`, not 1.00.

Stop the EA after a few hundred trades and read the shutdown ledger:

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

`RAW` is what the server reported. `REAL` adds the commission your live account
would charge. If `REAL` is negative, the strategy does not survive the move to a
funded account regardless of how good `RAW` looks.

A per-trade CSV is written to `<data folder>\MQL5\Files\PipStraddle_trades_*.csv`
for your own analysis.

## Input reference

| Input | Default | Notes |
|---|---|---|
| `InpEntryOffsetPts` | 18 | Leg distance from market. Reference measured 18. |
| `InpTPCount` | 1 | Take profit levels in use, 1..4. Above 1 needs a hedging account. |
| `InpTP1Pts` .. `InpTP4Pts` | 15 / 50 / 120 / 300 | Distance of each level in points. TP1=15 is the $15-per-lot reference target. |
| `InpTP1Share` .. `InpTP4Share` | 100 / 0 / 0 / 0 | Volume split across levels, in percent. Normalised automatically; all zero splits evenly. |
| `InpSLMode` | `PS_SL_AT_ENTRY` | Reproduces the report. Falls back automatically if illegal. |
| `InpStopLossPts` | 0 | Only used in `PS_SL_FIXED_POINTS` mode. |
| `InpRepriceTolPts` | 5 | Drift before a leg is pulled and re-placed. |
| `InpAutoScalePts` | true | Multiplies point inputs by 10 on 3/5-digit quotes. |
| `InpLotMode` | `PS_LOT_FIXED` | `PS_LOT_BALANCE` reproduces the 0.05 → 1.00 ramp. |
| `InpFixedLot` | 0.05 | Start lower than this when testing. |
| `InpMaxLot` | 1.00 | Ceiling for balance-based sizing. |
| `InpMaxSpreadPts` | 20 | The single most important guard. Do not raise it casually. |
| `InpMaxTradesDay` | 0 | 0 is unlimited. The reference averaged ~1,540/day. |
| `InpCooldownSec` | 0 | Pause after each close. Reference used none. |
| `InpMinActionMs` | 250 | Throttle between order actions, protects against flooding. |
| `InpHourStart` / `InpHourEnd` | 0 / 0 | Equal values disable the session filter. |
| `InpSimCommission` | 4.50 | Reporting only. Set to your broker's round-turn rate. |
| `InpSimSlippagePts` | 0 | Reporting only. |
| `InpMagic` | 425532 | Change it if you run more than one instance. |
| `InpDryRun` | false | Set true to evaluate without sending orders. |

## Troubleshooting

**`INVALID_STOPS` on every order.** Your broker enforces a stops level. The
preflight prints it. Switch `InpSLMode` to `PS_SL_MIN_LEGAL` and re-read the
break-even figure — it will be much higher.

**No orders at all, no errors.** Check the spread guard. If your XAUUSD spread
is 27 points and `InpMaxSpreadPts` is 20, the EA correctly refuses to arm. The
chart panel shows the live spread against the limit.

**`INVALID_FILLING_MODE`.** The EA already retries across RETURN, IOC and FOK.
If all three fail, your server needs a symbol-specific mode — check
`SYMBOL_FILLING_MODE` for your XAUUSD contract.

**Backtesting.** The Strategy Tester will not reproduce the reference result:
its spread model and the tick data resolution both matter enormously at a
15-point target. Treat tester output as a smoke test for the code paths, not as
a performance estimate.
