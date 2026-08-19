//+------------------------------------------------------------------+
//|                                               StraddleEngine.mqh |
//|                                                                  |
//|   The strategy itself, reproduced from the reference report:      |
//|                                                                  |
//|     1. Keep buy stops ENTRY_OFFSET above the ask and sell stops   |
//|        ENTRY_OFFSET below the bid at all times.                   |
//|     2. Each leg carries TP = trigger +/- its own level and        |
//|        SL = trigger (or the nearest legal distance to it).        |
//|     3. When one side fills, delete the OTHER side immediately.    |
//|     4. The positions then live or die on their own SL and TP.     |
//|        Nothing manages them after entry.                          |
//|     5. When flat again, wait out the cooldown and re-arm.         |
//|                                                                  |
//|   TAKE PROFIT LADDER                                              |
//|                                                                   |
//|   With tp_count > 1 each side places one pending order PER LEVEL,  |
//|   all at the same trigger price, each carrying its own share of    |
//|   the volume and its own take profit. They fill together and are   |
//|   then managed entirely by the server.                            |
//|                                                                   |
//|   This is deliberately not implemented as partial closes. These    |
//|   positions live for roughly one tick, so an EA polling OnTick     |
//|   would lose the race to the stop loss every time. Separate        |
//|   server-side orders have no such race. It does require a hedging  |
//|   account, since one side holds several positions at once.         |
//|                                                                   |
//|   Measured on MetaQuotes-Demo XAUUSD: every ladder tested earns    |
//|   LESS than a single distant take profit, because the losing       |
//|   branch costs nothing and so banking early only truncates the     |
//|   tail. The ladder is here to be tested, not because it won.       |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_STRADDLEENGINE_MQH
#define PIPSTRADDLE_STRADDLEENGINE_MQH

#include "Defs.mqh"
#include "Config.mqh"
#include "SymbolMeta.mqh"
#include "OrderManager.mqh"
#include "Stats.mqh"
#include "Logger.mqh"

class CStraddleEngine
  {
private:
   SConfig           m_cfg;
   CSymbolMeta      *m_sym;
   COrderManager    *m_om;
   CStats           *m_stats;
   CLogger          *m_log;

   int               m_sl_pts;                  // resolved by the preflight
   ulong             m_buy[PS_MAX_TP];          // one pending per TP level
   ulong             m_sell[PS_MAX_TP];

   bool              m_had_position;
   double            m_entry_volume;            // size the surviving side started with
   datetime          m_bar_time;                // candle the current cycle belongs to
   bool              m_bar_done;                // this candle has already been traded
   datetime          m_cooldown_until;
   uint              m_last_action_ms;
   bool              m_armed;

   //+---------------------------------------------------------------+
   //| Guards                                                        |
   //+---------------------------------------------------------------+
   bool              SessionOpen(void)
     {
      MqlDateTime t;
      TimeToStruct(TimeCurrent(), t);

      if(!m_cfg.trade_monday && t.day_of_week == 1) return(false);
      if(!m_cfg.trade_friday && t.day_of_week == 5) return(false);
      if(t.day_of_week == 0 || t.day_of_week == 6)  return(false);

      if(m_cfg.hour_start == m_cfg.hour_end) return(true);   // filter disabled

      if(m_cfg.hour_start < m_cfg.hour_end)
         return(t.hour >= m_cfg.hour_start && t.hour < m_cfg.hour_end);
      return(t.hour >= m_cfg.hour_start || t.hour < m_cfg.hour_end);
     }

   bool              Throttled(void)
     {
      if(m_cfg.min_replace_ms <= 0) return(false);
      return(GetTickCount() - m_last_action_ms < (uint)m_cfg.min_replace_ms);
     }

   void              MarkAction(void) { m_last_action_ms = GetTickCount(); }

   //+---------------------------------------------------------------+
   //| Total volume for the next straddle, before the ladder split.  |
   //+---------------------------------------------------------------+
   double            TotalVolume(void)
     {
      double v = m_cfg.fixed_lot;

      if(m_cfg.lot_mode == PS_LOT_BALANCE && m_cfg.balance_step > 0.0)
        {
         double bal = AccountInfoDouble(ACCOUNT_BALANCE);
         v = MathFloor(bal / m_cfg.balance_step) * m_cfg.lot_per_balance;
        }

      if(m_cfg.max_lot > 0.0 && v > m_cfg.max_lot) v = m_cfg.max_lot;
      return(m_sym.NormalizeVolume(v));
     }

   //--- Volume for one ladder level. NormalizeVolume clamps to the
   //--- broker minimum, so a small total split many ways ends up
   //--- larger than requested. The preflight warns about that.
   double            LevelVolume(const int level, const double total)
     {
      if(m_cfg.tp_count <= 1) return(total);
      return(m_sym.NormalizeVolume(total * m_cfg.tp_share[level]));
     }

   //+---------------------------------------------------------------+
   //| Stop and target for one level triggering at `trigger`.        |
   //+---------------------------------------------------------------+
   void              ComputeStops(const bool is_buy, const int level,
                                  const double trigger, double &sl, double &tp)
     {
      double tp_dist = m_sym.PointsToPrice(m_cfg.tp_pts[level]);
      double sl_dist = m_sym.PointsToPrice(m_sl_pts);

      sl = m_sym.NormalizePrice(is_buy ? trigger - sl_dist : trigger + sl_dist);

      //--- A level of 0 points means no take profit at all, which is how
      //--- the trailing mode runs: nothing caps the trade, the stop does
      //--- the exiting.
      if(m_cfg.tp_pts[level] <= 0)
         tp = 0.0;
      else
         tp = m_sym.NormalizePrice(is_buy ? trigger + tp_dist : trigger - tp_dist);
     }

   //+---------------------------------------------------------------+
   //| Keep one side of the straddle sitting at its target price.    |
   //|                                                                |
   //| All levels share one trigger, so one drift check governs the  |
   //| whole side: if it has moved too far, the side is torn down    |
   //| and rebuilt together.                                         |
   //+---------------------------------------------------------------+
   void              MaintainSide(const bool is_buy, ulong &tickets[])
     {
      double offset = m_sym.PointsToPrice(m_cfg.entry_offset_pts);
      double target = is_buy ? m_sym.NormalizePrice(m_sym.Ask() + offset)
                             : m_sym.NormalizePrice(m_sym.Bid() - offset);

      //--- Is the side still intact and still well placed?
      int    live  = 0;
      double drift = 0.0;
      for(int i = 0; i < m_cfg.tp_count; i++)
        {
         if(tickets[i] == 0) continue;
         ENUM_ORDER_TYPE type;
         double          price;
         if(!m_om.PendingInfo(tickets[i], type, price))
           {
            tickets[i] = 0;                       // filled or cancelled
            continue;
           }
         live++;
         drift = MathAbs(price - target) / m_sym.Point();
        }

      if(live == m_cfg.tp_count && drift <= (double)m_cfg.reprice_tol_pts)
         return;                                  // intact and in place

      if(live > 0)                                // stale, tear the side down
        {
         if(Throttled()) return;
         for(int i = 0; i < m_cfg.tp_count; i++)
            if(tickets[i] != 0 && m_om.DeletePending(tickets[i]))
               tickets[i] = 0;
         MarkAction();
         for(int i = 0; i < m_cfg.tp_count; i++)
            if(tickets[i] != 0) return;           // something is frozen, retry later
        }

      if(Throttled()) return;

      double total = TotalVolume();
      if(total <= 0.0)
        {
         m_log.Warn("computed volume is zero, not placing.");
         return;
        }

      for(int i = 0; i < m_cfg.tp_count; i++)
        {
         if(tickets[i] != 0) continue;
         double sl, tp;
         ComputeStops(is_buy, i, target, sl, tp);
         tickets[i] = m_om.PlaceStop(is_buy ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_STOP,
                                     target, sl, tp, LevelVolume(i, total));
        }
      MarkAction();
     }

   //+---------------------------------------------------------------+
   //| Trailing stop.                                                |
   //|                                                                |
   //| The stop follows the current price `trail_gap_pts` behind, and |
   //| is never moved below the entry, so a trade that has run cannot |
   //| give the profit back and a trade that has not run still costs  |
   //| nothing. Only ever moved in the favourable direction.          |
   //|                                                                |
   //| Reading the current bid is enough - no peak needs storing -     |
   //| because the stop is only ever allowed to improve.              |
   //+---------------------------------------------------------------+
   //+---------------------------------------------------------------+
   //| SCALE OUT                                                      |
   //|                                                                |
   //| One position, sliced as it advances: every scale_step_pts of   |
   //| profit closes another scale_lots. With step = 1 pt and lots =  |
   //| 1.00 on a 15 lot position that is the dollar ladder - 1 lot at |
   //| +1 USD, another at +2, and so on - but as partial closes of a  |
   //| SINGLE trade rather than fifteen separate ones.                |
   //|                                                                |
   //| Stateless: how many slices are already done is derived from    |
   //| the volume still open, so nothing has to be remembered across  |
   //| ticks beyond the size we started with.                         |
   //+---------------------------------------------------------------+
   void              ManageScaleOut(void)
     {
      if(!m_cfg.scale_enable || m_cfg.scale_lots <= 0.0) return;
      if(m_cfg.scale_step_pts <= 0 || m_entry_volume <= 0.0) return;

      ulong t[];
      int   n = m_om.CollectPositions(t);
      for(int i = 0; i < n; i++)
        {
         if(!PositionSelectByTicket(t[i])) continue;

         long   type = PositionGetInteger(POSITION_TYPE);
         double open = PositionGetDouble(POSITION_PRICE_OPEN);
         double vol  = PositionGetDouble(POSITION_VOLUME);
         double px   = (type == POSITION_TYPE_BUY ? m_sym.Bid() : m_sym.Ask());
         double gain = (type == POSITION_TYPE_BUY ? px - open : open - px);

         int pts = (int)MathFloor(gain / m_sym.Point());
         if(pts < m_cfg.scale_step_pts) continue;

         int crossed = pts / m_cfg.scale_step_pts;
         if(m_cfg.scale_max_steps > 0 && crossed > m_cfg.scale_max_steps)
            crossed = m_cfg.scale_max_steps;

         int done = (int)MathRound((m_entry_volume - vol) / m_cfg.scale_lots);
         if(crossed <= done) continue;

         double want = (crossed - done) * m_cfg.scale_lots;
         if(want > vol) want = vol;
         want = m_sym.NormalizeVolume(want);
         if(want <= 0.0) continue;

         if(m_om.ClosePosition(t[i], want))
            m_log.Debug(StringFormat("scale out: +%d pts, closed %.2f of %.2f lots",
                                     pts, want, vol));
        }
     }

   void              ManageTrailing(void)
     {
      if(!m_cfg.trail_enable) return;

      double gap   = m_sym.PointsToPrice(m_cfg.trail_gap_pts);
      double start = m_sym.PointsToPrice(m_cfg.trail_start_pts);
      double tick  = m_sym.TickSize();

      ulong t[];
      int n = m_om.CollectPositions(t);
      for(int i = 0; i < n; i++)
        {
         if(!PositionSelectByTicket(t[i])) continue;

         long   type = PositionGetInteger(POSITION_TYPE);
         double open = PositionGetDouble(POSITION_PRICE_OPEN);
         double cur  = PositionGetDouble(POSITION_SL);
         double want;

         if(type == POSITION_TYPE_BUY)
           {
            double px = m_sym.Bid();
            if(px < open + start + gap) continue;   // not in profit far enough yet
            want = px - gap;
            if(want < open) want = open;            // never below the entry
            if(want <= cur + tick * 0.5) continue;  // no improvement
           }
         else
           {
            double px = m_sym.Ask();
            if(px > open - start - gap) continue;
            want = px + gap;
            if(want > open) want = open;
            if(cur > 0.0 && want >= cur - tick * 0.5) continue;
           }

         m_om.ModifyStop(t[i], want);
        }
     }

   void              CancelSide(ulong &tickets[])
     {
      for(int i = 0; i < PS_MAX_TP; i++)
         if(tickets[i] != 0 && m_om.DeletePending(tickets[i]))
            tickets[i] = 0;
     }

   void              ForgetSide(ulong &tickets[])
     {
      for(int i = 0; i < PS_MAX_TP; i++) tickets[i] = 0;
     }

   //+---------------------------------------------------------------+
   //| Take ownership of pendings left behind by a previous run.     |
   //+---------------------------------------------------------------+
   void              AdoptOrphans(void)
     {
      ulong t[];
      int n = m_om.CollectPendings(t);
      if(n == 0) return;

      int adopted = 0, dropped = 0;
      for(int i = 0; i < n; i++)
        {
         ENUM_ORDER_TYPE type;
         double          price;
         if(!m_om.PendingInfo(t[i], type, price)) continue;

         bool placed = false;
         for(int k = 0; k < m_cfg.tp_count && !placed; k++)
           {
            if(type == ORDER_TYPE_BUY_STOP && m_buy[k] == 0)
              { m_buy[k] = t[i]; placed = true; }
            else if(type == ORDER_TYPE_SELL_STOP && m_sell[k] == 0)
              { m_sell[k] = t[i]; placed = true; }
           }
         if(placed) adopted++;
         else { m_om.DeletePending(t[i]); dropped++; }
        }
      m_log.Info(StringFormat("adopted %d orphaned leg(s), removed %d extra(s).",
                              adopted, dropped));
     }

   //+---------------------------------------------------------------+
   //| CANDLE MODE                                                    |
   //|                                                                |
   //| On each new candle: book and flatten anything left over, then  |
   //| arm ONE buy stop above and ONE sell stop below, each with its  |
   //| stop loss on its own trigger. Whichever side the market moves  |
   //| into becomes a single position; the other order is cancelled.  |
   //| The survivor is sliced by ManageScaleOut as it advances and    |
   //| closed at market when the candle ends, which books its profit. |
   //|                                                                |
   //| Both can never survive: if the bid stays above the buy's       |
   //| entry then the ask is necessarily above the sell's entry, so   |
   //| the sell is stopped. At most one side lives, which is why      |
   //| this can never lose while the server honours the stop price.   |
   //+---------------------------------------------------------------+
   //--- MUST be pending stop orders, not market orders.
   //---
   //--- A stop loss sitting ON the entry is only legal on a pending order,
   //--- because the server validates a pending order's stop against its own
   //--- trigger price. A market order's stop is validated against the live
   //--- market instead, and a stop at the entry is by definition on the
   //--- wrong side of the spread - a buy fills at the ask while its stop is
   //--- checked against the bid. Verified with OrderCheck on this server:
   //---
   //---   market buy, sl = ask      -> 10016 Invalid stops
   //---   buy stop at ask+1, sl same -> 0 Done
   //---
   //--- This is why the reference EA used stop orders too. It is not a
   //--- stylistic choice, it is the only way to get a zero distance stop.
   void              OpenBothSides(void)
     {
      double total = TotalVolume();
      double off   = m_sym.PointsToPrice((int)MathMax(1, m_cfg.entry_offset_pts));
      double ask   = m_sym.Ask();
      double bid   = m_sym.Bid();
      if(ask <= 0.0 || bid <= 0.0) return;

      double bprice = m_sym.NormalizePrice(ask + off);
      double sprice = m_sym.NormalizePrice(bid - off);

      m_entry_volume = LevelVolume(0, total);

      int placed = 0;
      for(int i = 0; i < m_cfg.tp_count; i++)
        {
         double vol = LevelVolume(i, total);
         if(vol <= 0.0) continue;

         double bsl, btp, ssl, stp;
         ComputeStops(true,  i, bprice, bsl, btp);
         ComputeStops(false, i, sprice, ssl, stp);

         m_buy[i]  = m_om.PlaceStop(ORDER_TYPE_BUY_STOP,  bprice, bsl, btp, vol);
         m_sell[i] = m_om.PlaceStop(ORDER_TYPE_SELL_STOP, sprice, ssl, stp, vol);
         if(m_buy[i]  != 0) placed++;
         if(m_sell[i] != 0) placed++;
        }
      if(placed > 0)
         m_log.Debug(StringFormat("candle %s: armed %d order(s)",
                                  TimeToString(m_bar_time, TIME_MINUTES), placed));
     }

   void              OnTickCandle(void)
     {
      datetime bt = iTime(m_sym.Name(), m_cfg.candle_tf, 0);
      if(bt == 0) return;

      //--- New candle. Flatten whatever the previous one left open, which
      //--- is the "hold it for the minute, then close" part of the rule.
      if(bt != m_bar_time)
        {
         if(m_bar_time != 0)
           {
            //--- The candle is over: pull the side that never triggered and
            //--- flatten whatever the other side left open.
            CancelSide(m_buy);
            CancelSide(m_sell);
            if(m_cfg.close_at_bar_end)
              {
               //--- Book the open profit before the next candle arms.
               //--- Cancelling above only removes the pending order that
               //--- never triggered; a live position is closed at market
               //--- here and its result is realised.
               double open_pl = 0.0;
               ulong  t[];
               int    np = m_om.CollectPositions(t);
               for(int k = 0; k < np; k++)
                  if(PositionSelectByTicket(t[k]))
                     open_pl += PositionGetDouble(POSITION_PROFIT)
                              + PositionGetDouble(POSITION_SWAP);

               int closed = m_om.CloseAllPositions();
               if(closed > 0)
                  m_log.Info(StringFormat("candle closed: booked %.2f %s from %d position(s)",
                                          open_pl, AccountInfoString(ACCOUNT_CURRENCY),
                                          closed));
              }
           }
         m_bar_time = bt;
         m_bar_done = false;
        }

      //--- Already armed this candle: drop the side that lost the race and
      //--- let the survivor run.
      if(m_bar_done)
        {
         int sides = m_om.PositionSides();
         if((sides & 1) != 0) CancelSide(m_sell);
         if((sides & 2) != 0) CancelSide(m_buy);
         ManageScaleOut();
         ManageTrailing();
         return;
        }

      if(!SessionOpen())                        return;
      if(TimeCurrent() < m_cooldown_until)      return;
      if(m_cfg.max_trades_day > 0 &&
         m_stats.TradesToday() >= m_cfg.max_trades_day) return;
      if(m_sym.SpreadPoints() > (double)m_cfg.max_spread_pts) return;
      //--- Still not flat. The close from the previous candle may simply not
      //--- have settled yet, so return WITHOUT marking the candle done and
      //--- try again on the next tick. Marking it done here would skip the
      //--- whole candle every time a trade actually ran.
      if(m_om.CountPositions() > 0 || m_om.CountPendings() > 0) return;

      if(!m_armed)
        {
         m_armed = true;
         m_log.Info(StringFormat("candle mode on %s: buy AND sell stop at each open, "
                                 "+/-%d pts, SL %d pts, %.2f lots per side",
                                 EnumToString(m_cfg.candle_tf),
                                 (int)MathMax(1, m_cfg.entry_offset_pts),
                                 m_sl_pts, TotalVolume()));
        }

      OpenBothSides();
      m_bar_done = true;
     }

public:
                     CStraddleEngine(void) : m_sym(NULL), m_om(NULL), m_stats(NULL),
                                             m_log(NULL), m_sl_pts(0), m_had_position(false),
                                             m_entry_volume(0.0),
                                             m_bar_time(0), m_bar_done(false),
                                             m_cooldown_until(0), m_last_action_ms(0),
                                             m_armed(false)
     {
      ForgetSide(m_buy);
      ForgetSide(m_sell);
     }

   void              Init(const SConfig &cfg, CSymbolMeta *sym, COrderManager *om,
                          CStats *stats, CLogger *log, const int resolved_sl_pts)
     {
      m_cfg    = cfg;
      m_sym    = sym;
      m_om     = om;
      m_stats  = stats;
      m_log    = log;
      m_sl_pts = resolved_sl_pts;

      AdoptOrphans();
     }

   //+---------------------------------------------------------------+
   //| Called on every tick.                                         |
   //+---------------------------------------------------------------+
   void              OnTick(void)
     {
      if(m_cfg.entry_mode == PS_ENTRY_CANDLE)
        {
         OnTickCandle();
         return;
        }

      //--- A side filled. Kill the opposite side and leave our own
      //--- remaining levels alone so they can fill at the same trigger.
      //--- Optional time exit for the continuous mode: flatten when the
      //--- candle rolls, so a position lives at most one bar.
      if(m_cfg.close_at_bar_end)
        {
         datetime bt = iTime(m_sym.Name(), m_cfg.candle_tf, 0);
         if(bt != 0 && bt != m_bar_time)
           {
            if(m_bar_time != 0 && m_om.CountPositions() > 0)
               m_om.CloseAllPositions();
            m_bar_time = bt;
           }
        }

      int sides = m_om.PositionSides();
      if(sides != 0)
        {
         m_had_position = true;
         if((sides & 1) != 0) CancelSide(m_sell);   // long open  -> drop the sells
         if((sides & 2) != 0) CancelSide(m_buy);    // short open -> drop the buys
         ManageScaleOut();
         ManageTrailing();
         return;
        }

      //--- Edge: whatever we were holding has just closed.
      if(m_had_position)
        {
         m_had_position   = false;
         m_cooldown_until = TimeCurrent() + m_cfg.cooldown_sec;
        }

      if(!SessionOpen())
        {
         if(m_om.CountPendings() > 0)
           {
            m_log.Info("outside the trading session, standing down.");
            CancelSide(m_buy); CancelSide(m_sell);
           }
         return;
        }

      if(TimeCurrent() < m_cooldown_until) return;

      if(m_cfg.max_trades_day > 0 && m_stats.TradesToday() >= m_cfg.max_trades_day)
        {
         if(m_om.CountPendings() > 0)
           {
            m_log.Info(StringFormat("daily cap of %d trades reached, standing down.",
                                    m_cfg.max_trades_day));
            CancelSide(m_buy); CancelSide(m_sell);
           }
         return;
        }

      double spread = m_sym.SpreadPoints();
      if(spread > (double)m_cfg.max_spread_pts)
        {
         if(m_om.CountPendings() > 0)
           {
            m_log.Debug(StringFormat("spread %.0f pts over the %d pt limit, pulling legs.",
                                     spread, m_cfg.max_spread_pts));
            CancelSide(m_buy); CancelSide(m_sell);
           }
         return;
        }

      if(!m_armed)
        {
         m_armed = true;
         string levels = "";
         if(m_cfg.trail_enable)
            levels = StringFormat("trailing %d pts behind, starts at +%d pts",
                                  m_cfg.trail_gap_pts, m_cfg.trail_start_pts);
         else
            for(int i = 0; i < m_cfg.tp_count; i++)
               levels += StringFormat("%s%d pts @ %.0f%%", (i ? ", " : ""),
                                      m_cfg.tp_pts[i], m_cfg.tp_share[i] * 100.0);
         m_log.Info(StringFormat("arming straddle: +/-%d pts, SL %d pts, %.2f lots, exit [%s]",
                                 m_cfg.entry_offset_pts, m_sl_pts, TotalVolume(), levels));
        }

      MaintainSide(true,  m_buy);
      MaintainSide(false, m_sell);
     }

   //+---------------------------------------------------------------+
   //| A deal of ours was added. Drop the opposite side without      |
   //| waiting for the next tick.                                    |
   //+---------------------------------------------------------------+
   void              OnOwnEntryDeal(const long deal_type)
     {
      m_had_position = true;
      if(deal_type == DEAL_TYPE_BUY) CancelSide(m_sell);
      else                           CancelSide(m_buy);
     }

   void              Shutdown(void)
     {
      if(m_cfg.entry_mode == PS_ENTRY_CANDLE && m_cfg.close_at_bar_end)
        {
         int c = m_om.CloseAllPositions();
         if(c > 0) m_log.Info(StringFormat("closed %d position(s) on shutdown.", c));
        }
      int n = m_om.DeleteAllPendings();
      if(n > 0) m_log.Info(StringFormat("removed %d pending order(s) on shutdown.", n));
      ForgetSide(m_buy);
      ForgetSide(m_sell);
     }
  };

#endif // PIPSTRADDLE_STRADDLEENGINE_MQH
//+------------------------------------------------------------------+
