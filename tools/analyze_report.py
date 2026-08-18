#!/usr/bin/env python3
"""Reverse engineer a MetaTrader 5 "ReportHistory" export.

Reads the Positions / Orders / Deals sections of the workbook and prints the
numbers that describe what the EA behind it was actually doing: straddle
width, take profit distance, where the stop loss sat relative to the entry,
the hit rate, and what the same trades would have earned once a realistic
commission and spread were charged.

Usage:
    python tools/analyze_report.py reports/ReportHistory-425532.xlsx
    python tools/analyze_report.py reports/*.xlsx --commission 4.50 --spread 20
"""

from __future__ import annotations

import argparse
import collections
import sys
import warnings
from datetime import datetime, timedelta
from pathlib import Path

warnings.filterwarnings("ignore", module="openpyxl")

try:
    import openpyxl
except ImportError:
    sys.exit("openpyxl is required:  pip install openpyxl")


SECTIONS = ("Positions", "Orders", "Deals", "Working Orders", "Results")


def to_dt(value):
    if isinstance(value, datetime):
        return value
    return datetime.strptime(str(value), "%Y.%m.%d %H:%M:%S")


def to_float(value, default=0.0):
    try:
        return float(str(value).split("/")[0].strip())
    except (TypeError, ValueError):
        return default


def load_sections(path: Path) -> dict[str, list[tuple]]:
    """Split the sheet into its named sections, dropping header rows."""
    book = openpyxl.load_workbook(path, read_only=True, data_only=True)
    sheet = book[book.sheetnames[0]]

    sections: dict[str, list[tuple]] = {name: [] for name in SECTIONS}
    current = None
    skip_header = False

    for row in sheet.iter_rows(values_only=True):
        first = row[0]
        if first is None:
            continue
        text = str(first).strip()

        if text in SECTIONS:
            current = text
            skip_header = True
            continue
        if current is None:
            continue
        if skip_header:
            skip_header = False
            continue
        sections[current].append(row)

    book.close()
    return sections


def parse_positions(rows):
    out = []
    for r in rows:
        if r[1] is None:
            continue
        try:
            out.append(
                {
                    "opened": to_dt(r[0]),
                    "id": int(r[1]),
                    "symbol": str(r[2]),
                    "side": str(r[3]),
                    "volume": to_float(r[4]),
                    "entry": to_float(r[5]),
                    "sl": to_float(r[6]),
                    "tp": to_float(r[7]),
                    "closed": to_dt(r[8]),
                    "exit": to_float(r[9]),
                    "commission": to_float(r[10]),
                    "swap": to_float(r[11]),
                    "profit": to_float(r[12]),
                }
            )
        except (ValueError, TypeError):
            continue
    return out


def parse_orders(rows):
    out = []
    for r in rows:
        if r[1] is None:
            continue
        try:
            out.append(
                {
                    "placed": to_dt(r[0]),
                    "id": int(r[1]),
                    "type": str(r[3]),
                    "volume": to_float(r[4]),
                    "price": to_float(r[5]),
                    "sl": to_float(r[6]),
                    "tp": to_float(r[7]),
                    "done": to_dt(r[8]),
                    "state": str(r[9]),
                    "comment": "" if r[11] is None else str(r[11]),
                }
            )
        except (ValueError, TypeError):
            continue
    return out


def percentiles(values, marks=(0.5, 0.9, 0.99)):
    if not values:
        return {}
    ordered = sorted(values)
    return {m: ordered[min(len(ordered) - 1, int(len(ordered) * m))] for m in marks}


def head(title):
    print()
    print(title)
    print("-" * len(title))


def mt5_recost(positions, symbol, point, commission):
    """Re-cost the trades against the broker's own tick history.

    A stop loss sitting at the entry is already through the far side of the
    book the instant the order fills. Whether that costs nothing or costs the
    spread depends on whether the server closes at the stop price or at the
    market. This measures what the market price actually was, tick by tick,
    so the difference stops being a guess.

    Requires the MetaTrader5 package and a running, logged-in terminal.
    """
    try:
        import MetaTrader5 as mt5
        import numpy as np
    except ImportError:
        print("\n(skipping tick re-cost: pip install MetaTrader5 numpy)")
        return

    if not mt5.initialize():
        print(f"\n(skipping tick re-cost: terminal not reachable, {mt5.last_error()})")
        return

    info = mt5.symbol_info(symbol)
    if info is None:
        mt5.shutdown()
        print(f"\n(skipping tick re-cost: {symbol} not available on this server)")
        return

    start = min(p["opened"] for p in positions).replace(hour=0, minute=0, second=0)
    end = max(p["closed"] for p in positions) + timedelta(days=1)

    chunks = []
    cursor = start
    while cursor < end:
        block = mt5.copy_ticks_range(symbol, cursor, cursor + timedelta(days=1),
                                     mt5.COPY_TICKS_ALL)
        if block is not None and len(block):
            chunks.append(block)
        cursor += timedelta(days=1)
    server = mt5.account_info()
    server_name = server.server if server else "unknown"
    mt5.shutdown()

    if not chunks:
        print("\n(skipping tick re-cost: no tick history for this period)")
        return

    ticks = np.concatenate(chunks)
    ticks = ticks[(ticks["ask"] > 0) & (ticks["bid"] > 0)]
    order = np.argsort(ticks["time_msc"])
    times = ticks["time_msc"][order]
    spreads = np.round((ticks["ask"] - ticks["bid"])[order] / point).astype(int)

    head(f"tick re-cost against {server_name}")
    print(f"ticks in period  : {len(times):,}")
    print(f"spread overall   : median {int(np.median(spreads))} pts, "
          f"p95 {int(np.percentile(spreads, 95))} pts, "
          f"zero-spread ticks {int((spreads == 0).sum())}")

    epoch = datetime(1970, 1, 1)
    opened = np.array([int((p["opened"] - epoch).total_seconds() * 1000) for p in positions])
    idx = np.clip(np.searchsorted(times, opened) - 1, 0, len(times) - 1)
    at_open = spreads[idx]
    matched = int((np.abs(times[idx] - opened) / 1000.0 <= 1.0).sum())

    volume = np.array([p["volume"] for p in positions])
    profit = np.array([p["profit"] for p in positions])
    contract = info.trade_contract_size
    stopped = profit <= 0

    print(f"trades matched   : {matched} of {len(positions)} within 1s")
    print(f"spread at entry  : median {int(np.median(at_open))} pts, "
          f"p95 {int(np.percentile(at_open, 95))} pts")

    market_cost = float((at_open[stopped] * point * contract * volume[stopped]).sum())
    head("if the server had filled those stops at market")
    print(f"stop-outs        : {int(stopped.sum())}")
    print(f"their real cost  : {-market_cost:+,.2f}")
    print(f"reported gross   : {profit.sum():+,.2f}")
    for rate in (0.0, commission):
        net = profit.sum() - market_cost - volume.sum() * rate
        print(f"  net @ {rate:.2f}/lot commission : {net:+,.2f}")


def analyse(path: Path, commission: float, spread_pts: float, point: float | None,
            use_mt5: bool = False):
    sections = load_sections(path)
    positions = parse_positions(sections["Positions"])
    orders = parse_orders(sections["Orders"])

    if not positions:
        sys.exit(f"{path}: no positions found, is this a MetaTrader 5 history report?")

    symbols = collections.Counter(p["symbol"] for p in positions)
    symbol = symbols.most_common(1)[0][0]

    # Infer the point size from the quote precision unless told otherwise.
    if point is None:
        decimals = max(
            len(str(p["entry"]).split(".")[-1]) for p in positions[: min(500, len(positions))]
        )
        point = 10 ** -decimals

    head(f"{path.name}  -  {symbol}")
    print(f"positions       : {len(positions)}")
    print(f"orders          : {len(orders)}")
    print(f"symbols         : {dict(symbols)}")
    print(f"period          : {positions[0]['opened']}  ..  {positions[-1]['closed']}")
    print(f"inferred point  : {point}")

    # --- geometry ---------------------------------------------------
    tp_dist = collections.Counter(round(abs(p["tp"] - p["entry"]) / point) for p in positions)
    sl_dist = collections.Counter(round(abs(p["sl"] - p["entry"]) / point) for p in positions)

    head("geometry (distance from entry, in points)")
    print(f"take profit     : {tp_dist.most_common(5)}")
    print(f"stop loss       : {sl_dist.most_common(5)}")
    zero_sl = sl_dist.get(0, 0)
    print(f"SL sitting exactly on the entry: {zero_sl} of {len(positions)} "
          f"({100.0 * zero_sl / len(positions):.1f} pct)")

    # --- straddle width from paired pendings ------------------------
    by_second: dict[datetime, dict[str, float]] = collections.defaultdict(dict)
    for o in orders:
        if o["type"] in ("buy stop", "sell stop"):
            by_second[o["placed"]][o["type"]] = o["price"]
    widths = [
        round((v["buy stop"] - v["sell stop"]) / point)
        for v in by_second.values()
        if "buy stop" in v and "sell stop" in v
    ]
    if widths:
        head("straddle")
        print(f"paired placements : {len(widths)}")
        print(f"median width      : {sorted(widths)[len(widths) // 2]} pts "
              f"({sorted(widths)[len(widths) // 2] // 2} pts each side)")
        print(f"most common       : {collections.Counter(widths).most_common(5)}")

    states = collections.Counter(o["state"] for o in orders)
    types = collections.Counter(o["type"] for o in orders)
    if states:
        print(f"order states      : {dict(states)}")
        print(f"order types       : {dict(types)}")

    # --- outcomes ---------------------------------------------------
    wins = [p for p in positions if p["profit"] > 0]
    flat = [p for p in positions if p["profit"] == 0]
    lose = [p for p in positions if p["profit"] < 0]
    holds = [(p["closed"] - p["opened"]).total_seconds() for p in positions]
    pct = percentiles(holds)

    head("outcomes")
    print(f"take profit hits : {len(wins):6d}  ({100.0 * len(wins) / len(positions):.1f} pct)")
    print(f"break even       : {len(flat):6d}  ({100.0 * len(flat) / len(positions):.1f} pct)")
    print(f"losses           : {len(lose):6d}  ({100.0 * len(lose) / len(positions):.1f} pct)")
    print(f"hold seconds     : p50 {pct.get(0.5)}  p90 {pct.get(0.9)}  "
          f"p99 {pct.get(0.99)}  max {max(holds):.0f}")

    volume = sum(p["volume"] for p in positions)
    gross = sum(p["profit"] for p in positions)
    charged = sum(p["commission"] for p in positions)
    swap = sum(p["swap"] for p in positions)

    head("ledger as reported")
    print(f"volume traded    : {volume:.2f} lots")
    print(f"gross profit     : {gross:+.2f}")
    print(f"commission       : {charged:+.2f}")
    print(f"swap             : {swap:+.2f}")
    print(f"net              : {gross + charged + swap:+.2f}")

    # --- what the same trades cost with real friction ---------------
    # Every fill pays the spread, because a stop loss at the entry is already
    # through the far side of the book the instant the order fills.
    contract = 100.0 if "XAU" in symbol.upper() else 100000.0
    spread_cost_per_lot = spread_pts * point * contract
    sim_commission = volume * commission
    sim_spread = sum(p["volume"] for p in positions if p["profit"] <= 0) * spread_cost_per_lot

    head(f"ledger with {commission:.2f}/lot commission and {spread_pts:.0f} pts spread")
    print(f"assumed contract size : {contract:.0f}")
    print(f"spread cost per lot   : {spread_cost_per_lot:.2f}")
    print(f"simulated commission  : {-sim_commission:+.2f}")
    print(f"simulated spread loss : {-sim_spread:+.2f}")
    print(f"net                   : {gross + charged + swap - sim_commission - sim_spread:+.2f}")

    # Break even hit rate for this geometry under those costs.
    tp_pts = tp_dist.most_common(1)[0][0]
    tp_value = tp_pts * point * contract
    loss_value = spread_cost_per_lot
    denom = tp_value + loss_value
    if denom > 0:
        need = (commission + loss_value) / denom
        actual = len(wins) / len(positions)
        head("break even analysis (per 1.00 lot)")
        print(f"win              : {tp_value:+.2f} minus {commission:.2f} commission")
        print(f"lose             : {-loss_value:+.2f} minus {commission:.2f} commission")
        print(f"hit rate needed  : {need * 100:.1f} pct")
        print(f"hit rate achieved: {actual * 100:.1f} pct")
        print(f"verdict          : {'PROFITABLE' if actual >= need else 'LOSS MAKING'} "
              f"at these costs")

    if use_mt5:
        mt5_recost(positions, symbol, point, commission)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("reports", nargs="+", type=Path, help="ReportHistory-*.xlsx files")
    ap.add_argument("--commission", type=float, default=4.50,
                    help="commission per lot, round turn (default 4.50)")
    ap.add_argument("--spread", type=float, default=20.0,
                    help="assumed spread in points (default 20)")
    ap.add_argument("--point", type=float, default=None,
                    help="override the inferred point size")
    ap.add_argument("--mt5", action="store_true",
                    help="re-cost against the live terminal tick history")
    args = ap.parse_args()

    for path in args.reports:
        if not path.exists():
            print(f"skipping missing file: {path}", file=sys.stderr)
            continue
        analyse(path, args.commission, args.spread, args.point, args.mt5)


if __name__ == "__main__":
    main()
