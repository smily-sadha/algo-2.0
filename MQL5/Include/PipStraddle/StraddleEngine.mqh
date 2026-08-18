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

public:
                     CStraddleEngine(void) : m_sym(NULL), m_om(NULL), m_stats(NULL),
                                             m_log(NULL), m_sl_pts(0), m_had_position(false),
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
      //--- A side filled. Kill the opposite side and leave our own
      //--- remaining levels alone so they can fill at the same trigger.
      int sides = m_om.PositionSides();
      if(sides != 0)
        {
         m_had_position = true;
         if((sides & 1) != 0) CancelSide(m_sell);   // long open  -> drop the sells
         if((sides & 2) != 0) CancelSide(m_buy);    // short open -> drop the buys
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
         for(int i = 0; i < m_cfg.tp_count; i++)
            levels += StringFormat("%s%d pts @ %.0f%%", (i ? ", " : ""),
                                   m_cfg.tp_pts[i], m_cfg.tp_share[i] * 100.0);
         m_log.Info(StringFormat("arming straddle: +/-%d pts, SL %d pts, %.2f lots, TP [%s]",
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
      int n = m_om.DeleteAllPendings();
      if(n > 0) m_log.Info(StringFormat("removed %d pending order(s) on shutdown.", n));
      ForgetSide(m_buy);
      ForgetSide(m_sell);
     }
  };

#endif // PIPSTRADDLE_STRADDLEENGINE_MQH
//+------------------------------------------------------------------+
