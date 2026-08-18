#!/usr/bin/env python3
"""Measure how a server fills a stop loss that sits on the entry price.

This is the one fact the PipStraddle geometry depends on, and it cannot be
read from the symbol specification - it only shows up when a stop actually
triggers. So this places the same straddle the EA places, at minimum volume,
and records what the server did with each stop-out.

    entry filled at ASK = P, stop loss at P
    a buy's stop is checked against the BID, already `spread` below P

    -> server closes at P            : stop price honoured   (demo behaviour)
    -> server closes at P - spread   : filled at market       (live behaviour)

Every pending order and position it creates is cleaned up on exit, including
on Ctrl-C.

    python tools/probe_execution.py --symbol XAUUSD --trades 30 --minutes 10
"""

from __future__ import annotations

import argparse
import sys
import time
from datetime import datetime, timedelta

try:
    import MetaTrader5 as mt5
except ImportError:
    sys.exit("MetaTrader5 is required:  pip install MetaTrader5")

MAGIC = 100115
COMMENT = "PipStraddle probe"


def retcode_text(result) -> str:
    if result is None:
        return f"send failed {mt5.last_error()}"
    return f"{result.retcode} {getattr(result, 'comment', '')}".strip()


class Probe:
    def __init__(self, symbol, lot, offset_pts, tp_pts, max_spread_pts):
        self.symbol = symbol
        self.lot = lot
        info = mt5.symbol_info(symbol)
        if info is None:
            raise SystemExit(f"{symbol} not available on this server")
        self.point = info.point
        self.digits = info.digits
        self.stops_level = info.trade_stops_level
        self.offset = offset_pts * self.point
        self.tp = tp_pts * self.point
        self.max_spread_pts = max_spread_pts
        self.tickets: set[int] = set()

    # -- order plumbing -------------------------------------------------
    def _norm(self, price):
        return round(price, self.digits)

    def place(self, is_buy, trigger):
        """Place one leg with the stop loss sitting exactly on the trigger."""
        request = {
            "action": mt5.TRADE_ACTION_PENDING,
            "symbol": self.symbol,
            "volume": self.lot,
            "type": mt5.ORDER_TYPE_BUY_STOP if is_buy else mt5.ORDER_TYPE_SELL_STOP,
            "price": self._norm(trigger),
            "sl": self._norm(trigger),
            "tp": self._norm(trigger + self.tp if is_buy else trigger - self.tp),
            "magic": MAGIC,
            "comment": COMMENT,
            "type_time": mt5.ORDER_TIME_GTC,
            "type_filling": mt5.ORDER_FILLING_RETURN,
        }
        result = mt5.order_send(request)
        if result is None or result.retcode not in (mt5.TRADE_RETCODE_DONE,
                                                    mt5.TRADE_RETCODE_PLACED):
            return None, retcode_text(result)
        self.tickets.add(result.order)
        return result.order, None

    def delete(self, ticket):
        result = mt5.order_send({"action": mt5.TRADE_ACTION_REMOVE, "order": ticket})
        self.tickets.discard(ticket)
        return result is not None and result.retcode == mt5.TRADE_RETCODE_DONE

    def mine_pending(self):
        orders = mt5.orders_get(symbol=self.symbol) or ()
        return [o for o in orders if o.magic == MAGIC]

    def mine_positions(self):
        positions = mt5.positions_get(symbol=self.symbol) or ()
        return [p for p in positions if p.magic == MAGIC]

    def cleanup(self):
        for order in self.mine_pending():
            self.delete(order.ticket)
        for pos in self.mine_positions():
            side = (mt5.ORDER_TYPE_SELL if pos.type == mt5.POSITION_TYPE_BUY
                    else mt5.ORDER_TYPE_BUY)
            tick = mt5.symbol_info_tick(self.symbol)
            mt5.order_send({
                "action": mt5.TRADE_ACTION_DEAL,
                "symbol": self.symbol,
                "volume": pos.volume,
                "type": side,
                "position": pos.ticket,
                "price": tick.bid if pos.type == mt5.POSITION_TYPE_BUY else tick.ask,
                "deviation": 50,
                "magic": MAGIC,
                "type_filling": mt5.ORDER_FILLING_IOC,
            })

    # -- the measurement ------------------------------------------------
    def arm(self):
        """Place both legs. Returns (buy_ticket, sell_ticket, spread_pts)."""
        tick = mt5.symbol_info_tick(self.symbol)
        spread_pts = round((tick.ask - tick.bid) / self.point)
        if spread_pts > self.max_spread_pts:
            return None, None, spread_pts

        buy, err_b = self.place(True, tick.ask + self.offset)
        sell, err_s = self.place(False, tick.bid - self.offset)
        if err_b or err_s:
            print(f"  place rejected: buy={err_b} sell={err_s}")
        return buy, sell, spread_pts

    def wait_for_close(self, timeout=90):
        """Wait for a leg to fill, cancel the sibling, then wait for the exit."""
        deadline = time.time() + timeout
        filled_position = None

        while time.time() < deadline:
            positions = self.mine_positions()
            if positions:
                filled_position = positions[0]
                for order in self.mine_pending():      # kill the survivor
                    self.delete(order.ticket)
                break
            if not self.mine_pending():                # both gone, nothing filled
                return None
            time.sleep(0.02)

        if filled_position is None:
            return None

        while time.time() < deadline:
            if not self.mine_positions():
                return filled_position
            time.sleep(0.02)
        return filled_position


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--symbol", default="XAUUSD")
    ap.add_argument("--lot", type=float, default=0.01)
    ap.add_argument("--offset", type=int, default=18, help="leg distance, points")
    ap.add_argument("--tp", type=int, default=15, help="take profit, points")
    ap.add_argument("--max-spread", type=int, default=35, help="skip above this, points")
    ap.add_argument("--trades", type=int, default=30)
    ap.add_argument("--minutes", type=float, default=10.0)
    args = ap.parse_args()

    if not mt5.initialize():
        sys.exit(f"terminal not reachable: {mt5.last_error()}")

    account = mt5.account_info()
    info = mt5.symbol_info(args.symbol)
    mt5.symbol_select(args.symbol, True)

    print(f"server        : {account.server}  account {account.login}  "
          f"balance {account.balance:.2f} {account.currency}")
    print(f"symbol        : {args.symbol}  stops_level {info.trade_stops_level}  "
          f"point {info.point}")
    print(f"geometry      : legs +/-{args.offset} pts, TP {args.tp} pts, "
          f"SL at entry, {args.lot} lot")
    print(f"budget        : {args.trades} trades or {args.minutes:.0f} minutes\n")

    probe = Probe(args.symbol, args.lot, args.offset, args.tp, args.max_spread)
    started = datetime.now()
    deadline = started + timedelta(minutes=args.minutes)
    results = []
    skipped_spread = 0

    try:
        while len(results) < args.trades and datetime.now() < deadline:
            buy, sell, spread_pts = probe.arm()
            if buy is None and sell is None:
                skipped_spread += 1
                time.sleep(0.5)
                continue

            position = probe.wait_for_close()
            if position is None:
                for order in probe.mine_pending():
                    probe.delete(order.ticket)
                continue

            # the closing deal carries the truth
            deals = list(mt5.history_deals_get(position=position.identifier) or ())
            closing = [d for d in deals if d.entry in (mt5.DEAL_ENTRY_OUT,)]
            if not closing:
                continue
            out = closing[-1]

            entry = position.price_open
            slip_pts = round(abs(out.price - entry) / probe.point, 1)
            reason = "sl" if out.reason == mt5.DEAL_REASON_SL else (
                     "tp" if out.reason == mt5.DEAL_REASON_TP else "other")

            results.append({
                "side": "buy" if position.type == mt5.POSITION_TYPE_BUY else "sell",
                "reason": reason, "entry": entry, "exit": out.price,
                "slip": slip_pts, "spread": spread_pts, "profit": out.profit,
            })
            print(f"  {len(results):3d}. {results[-1]['side']:4s} {reason:5s} "
                  f"entry {entry:.2f} exit {out.price:.2f}  "
                  f"slip {slip_pts:5.1f} pts  spread {spread_pts:3d} pts  "
                  f"P/L {out.profit:+.2f}")
    except KeyboardInterrupt:
        print("\ninterrupted")
    finally:
        probe.cleanup()

    # -- verdict ---------------------------------------------------------
    print(f"\nskipped for spread : {skipped_spread}")
    if not results:
        print("no completed trades - nothing to conclude")
        mt5.shutdown()
        return

    stops = [r for r in results if r["reason"] == "sl"]
    tps = [r for r in results if r["reason"] == "tp"]
    print(f"completed trades   : {len(results)}   (SL {len(stops)}, TP {len(tps)})")

    if stops:
        exact = [r for r in stops if r["slip"] < 0.5]
        pct = 100.0 * len(exact) / len(stops)
        avg_slip = sum(r["slip"] for r in stops) / len(stops)
        avg_spread = sum(r["spread"] for r in stops) / len(stops)
        print(f"stop filled AT the stop price : {len(exact)} of {len(stops)} ({pct:.1f} pct)")
        print(f"average slip beyond the stop  : {avg_slip:.1f} pts "
              f"(average spread {avg_spread:.1f} pts)")
        print(f"total P/L on stop-outs        : {sum(r['profit'] for r in stops):+.2f}")
        print()
        if pct > 95:
            print("VERDICT: this server HONOURS the stop price. Same execution artefact")
            print("         the reference report was built on. Not reproducible live.")
        elif pct < 5:
            print("VERDICT: this server fills stops AT MARKET. Every stop-out costs the")
            print("         spread. The zero loss result is not reproducible here.")
        else:
            print("VERDICT: mixed fills - rerun with more trades for a clean read.")

    mt5.shutdown()


if __name__ == "__main__":
    main()
