//+------------------------------------------------------------------+
//|                                                    Preflight.mqh |
//|                                                                  |
//|   Runs once at OnInit. Answers the only question that matters    |
//|   before this strategy is allowed to trade:                      |
//|                                                                  |
//|     On THIS broker, with THIS symbol, can a stop loss sit at     |
//|     the entry price, and what take profit hit rate would the     |
//|     geometry actually need to break even once spread and         |
//|     commission are paid?                                         |
//|                                                                  |
//|   The source report showed a 21.8 percent take profit rate with  |
//|   zero losses, on a feed whose own tick history has a median     |
//|   spread of 10 points. The losses were absent because that       |
//|   server closed stops AT the stop price. A venue that fills at   |
//|   market charges the spread on every one of them. This module    |
//|   prints both models so the difference is visible up front.      |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_PREFLIGHT_MQH
#define PIPSTRADDLE_PREFLIGHT_MQH

#include "Defs.mqh"
#include "Config.mqh"
#include "SymbolMeta.mqh"
#include "Logger.mqh"

struct SPreflightResult
  {
   bool              can_trade;          // hard blockers cleared
   bool              sl_at_entry_legal;  // stops level allows a zero distance stop
   int               effective_sl_pts;   // distance the engine will actually use
   double            spread_cost;        // account currency, per 1.00 lot, at current spread
   double            tp_value;           // account currency, per 1.00 lot, on a TP hit
   double            breakeven_winrate;  // fraction 0..1
  };

class CPreflight
  {
private:
   CSymbolMeta      *m_sym;
   CLogger          *m_log;

   void              Line(const string s) { m_log.Raw("  " + s); }

public:
                     CPreflight(CSymbolMeta *sym, CLogger *log) : m_sym(sym), m_log(log) {}

   SPreflightResult  Run(const SConfig &cfg)
     {
      SPreflightResult r;
      r.can_trade         = true;
      r.sl_at_entry_legal = (m_sym.StopsLevel() == 0);
      r.effective_sl_pts  = 0;
      r.spread_cost       = 0.0;
      r.tp_value          = 0.0;
      r.breakeven_winrate = 0.0;

      m_log.Raw("");
      m_log.Raw("=== " + PS_TAG + " v" + PS_VERSION + " preflight ======================");
      Line(m_sym.Describe());
      Line(StringFormat("account: %d %s | %s | leverage 1:%d",
                        (int)AccountInfoInteger(ACCOUNT_LOGIN),
                        AccountInfoString(ACCOUNT_CURRENCY),
                        AccountInfoString(ACCOUNT_COMPANY),
                        (int)AccountInfoInteger(ACCOUNT_LEVERAGE)));

      //--- 1. hard blockers ------------------------------------------
      if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
        {
         Line("BLOCKED: algo trading is disabled in the terminal.");
         r.can_trade = false;
        }
      if(!AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
        {
         Line("BLOCKED: expert trading is disabled for this account.");
         r.can_trade = false;
        }
      if(SymbolInfoInteger(m_sym.Name(), SYMBOL_TRADE_MODE) == SYMBOL_TRADE_MODE_DISABLED)
        {
         Line("BLOCKED: trading is disabled for " + m_sym.Name());
         r.can_trade = false;
        }

      //--- 2. geometry expressed in money -----------------------------
      double lot        = 1.0;
      int    spread_pts = (int)MathRound(m_sym.SpreadPoints());
      r.spread_cost     = m_sym.MoneyForPoints(spread_pts, lot);

      //--- Volume weighted value of the take profit ladder on 1.00 lot.
      r.tp_value = 0.0;
      for(int i = 0; i < cfg.tp_count; i++)
         r.tp_value += cfg.tp_share[i] * m_sym.MoneyForPoints(cfg.tp_pts[i], lot);

      Line("");
      Line(StringFormat("geometry: straddle +/-%d pts | reprice tol %d pts | %d TP level(s)",
                        cfg.entry_offset_pts, cfg.reprice_tol_pts, cfg.tp_count));
      for(int i = 0; i < cfg.tp_count; i++)
         Line(StringFormat("  TP%d: %4d pts = %s price, %.0f pct of volume, %.2f %s per 1.00 lot",
                           i + 1, cfg.tp_pts[i],
                           DoubleToString(m_sym.PointsToPrice(cfg.tp_pts[i]), m_sym.Digits()),
                           cfg.tp_share[i] * 100.0,
                           m_sym.MoneyForPoints(cfg.tp_pts[i], lot),
                           AccountInfoString(ACCOUNT_CURRENCY)));
      if(cfg.tp_count > 1)
        {
         Line(StringFormat("  weighted TP value: %.2f %s per 1.00 lot",
                           r.tp_value, AccountInfoString(ACCOUNT_CURRENCY)));
         if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
            Line("  WARNING: a TP ladder opens several positions per side and needs a "
                 "HEDGING account. This one is netting - the levels will merge.");
         double smallest = cfg.fixed_lot;
         for(int i = 0; i < cfg.tp_count; i++)
            smallest = MathMin(smallest, cfg.fixed_lot * cfg.tp_share[i]);
         if(smallest < m_sym.VolMin())
            Line(StringFormat("  WARNING: smallest ladder slice is %.4f lots but the broker "
                              "minimum is %.2f. Every level will be rounded UP, so you will "
                              "trade more than %.2f lots in total.",
                              smallest, m_sym.VolMin(), cfg.fixed_lot));

         //--- What the whole side actually costs in margin once it fills.
         double actual = 0.0;
         for(int i = 0; i < cfg.tp_count; i++)
            actual += m_sym.NormalizeVolume(cfg.fixed_lot * cfg.tp_share[i]);

         double need = 0.0, price = m_sym.Ask();
         if(price > 0.0 &&
            !OrderCalcMargin(ORDER_TYPE_BUY, m_sym.Name(), actual, price, need))
            need = 0.0;   // server would not quote it, skip the margin line
         double freem = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
         Line(StringFormat("  total volume across the ladder: %.2f lots", actual));
         if(need > 0.0 && freem > 0.0)
           {
            Line(StringFormat("  margin when a side fills: %.2f of %.2f free (%.1f pct)",
                              need, freem, 100.0 * need / freem));
            if(need > 0.5 * freem)
               Line("  WARNING: over half the free margin goes into a single straddle. "
                    "A gap against you would leave very little room.");
           }
        }
      Line(StringFormat("current spread: %d pts = %.2f per 1.00 lot",
                        spread_pts, r.spread_cost));
      Line(StringFormat("verified point value: %.4f %s per point per 1.00 lot "
                        "(SYMBOL_TRADE_TICK_VALUE reports %.4f)",
                        m_sym.MoneyPerPoint(), AccountInfoString(ACCOUNT_CURRENCY),
                        m_sym.TickValue()));

      //--- 3. can the stop actually sit at the entry price? -----------
      Line("");
      switch(cfg.sl_mode)
        {
         case PS_SL_AT_ENTRY:
            if(r.sl_at_entry_legal)
              {
               r.effective_sl_pts = 0;
               Line("SL mode AT_ENTRY: stops level is 0, a zero distance stop is accepted.");
               Line("NOTE: a buy stop fills on the ASK but its stop loss triggers on the BID,");
               Line("      which is already through the stop. The position is closed on the");
               Line("      next tick. Whether that costs nothing or costs the spread depends");
               Line("      entirely on whether this server closes at the STOP price or at");
               Line("      the MARKET price. The session summary measures which one it does.");
              }
            else
              {
               r.effective_sl_pts = m_sym.StopsLevel() + 1;
               Line(StringFormat("SL mode AT_ENTRY is NOT possible: broker stops level is %d pts.",
                                 m_sym.StopsLevel()));
               Line(StringFormat("  -> falling back to minimum legal distance %d pts (%.2f per lot).",
                                 r.effective_sl_pts,
                                 m_sym.MoneyForPoints(r.effective_sl_pts, lot)));
              }
            break;

         case PS_SL_MIN_LEGAL:
            r.effective_sl_pts = (int)MathMax(1, m_sym.StopsLevel() + 1);
            Line(StringFormat("SL mode MIN_LEGAL: %d pts (%.2f per 1.00 lot).",
                              r.effective_sl_pts,
                              m_sym.MoneyForPoints(r.effective_sl_pts, lot)));
            break;

         case PS_SL_FIXED_POINTS:
            r.effective_sl_pts = cfg.sl_pts;
            if(r.effective_sl_pts < m_sym.StopsLevel())
              {
               Line(StringFormat("SL %d pts is inside the stops level %d, raising it.",
                                 cfg.sl_pts, m_sym.StopsLevel()));
               r.effective_sl_pts = m_sym.StopsLevel() + 1;
              }
            Line(StringFormat("SL mode FIXED: %d pts (%.2f per 1.00 lot).",
                              r.effective_sl_pts,
                              m_sym.MoneyForPoints(r.effective_sl_pts, lot)));
            break;
        }

      for(int i = 0; i < cfg.tp_count; i++)
         if(cfg.tp_pts[i] > 0 && cfg.tp_pts[i] <= m_sym.StopsLevel())
           {
            Line(StringFormat("BLOCKED: TP%d %d pts is inside the stops level %d pts.",
                              i + 1, cfg.tp_pts[i], m_sym.StopsLevel()));
            r.can_trade = false;
           }

      if(cfg.trail_enable)
        {
         Line("");
         Line(StringFormat("TRAILING STOP on: %d pts behind price, starts once %d pts in profit.",
                           cfg.trail_gap_pts, cfg.trail_start_pts));
         Line("  The stop never moves below the entry, so the trade still cannot lose.");
         Line("  No fixed target: the trade books whatever it actually reached.");
         if(cfg.trail_gap_pts < 5)
            Line("  NOTE: a gap under 5 pts asks the EA to modify the stop on almost every "
                 "tick. If it cannot keep up the stop simply stays put, which costs nothing "
                 "but books less than the simulation suggests.");
        }
      if(cfg.entry_offset_pts <= m_sym.StopsLevel())
         Line(StringFormat("WARNING: entry offset %d pts is inside the stops level %d, "
                           "pending orders will be rejected near the market.",
                           cfg.entry_offset_pts, m_sym.StopsLevel()));

      //--- 4. the economics, under both execution models --------------
      //
      //  Everything turns on how the server fills a triggered stop.
      //
      //    A) stop price honoured : loss = SL distance only
      //    B) filled at market    : loss = SL distance + spread
      //
      //  The reference account ran on model A. Its broker tick history
      //  for the same period shows a median spread of 10 points, so the
      //  zero loss column was an execution artefact, not a zero spread
      //  feed. Model B is what a live venue does.
      //
      //  break even p solves   p*TP = comm + (1-p)*loss
      double comm    = cfg.sim_commission;
      double loss_a  = m_sym.MoneyForPoints(r.effective_sl_pts, lot);
      double loss_b  = m_sym.MoneyForPoints(r.effective_sl_pts + spread_pts, lot);
      double need_a  = (r.tp_value + loss_a > 0.0 ? (comm + loss_a) / (r.tp_value + loss_a) : 1.0);
      double need_b  = (r.tp_value + loss_b > 0.0 ? (comm + loss_b) / (r.tp_value + loss_b) : 1.0);
      r.breakeven_winrate = need_b;   // the panel shows the honest one

      Line("");
      Line("--- cost model (per 1.00 lot, commission " +
           DoubleToString(comm, 2) + "/lot) ---");
      Line(StringFormat("win                         : %+.2f", r.tp_value - comm));
      Line(StringFormat("A) stop price honoured  loss: %+.2f   break even hit rate %.1f pct",
                        -(loss_a + comm), need_a * 100.0));
      Line(StringFormat("B) filled at market     loss: %+.2f   break even hit rate %.1f pct",
                        -(loss_b + comm), need_b * 100.0));
      Line("reference achieved 21.8 pct on model A with zero commission.");
      if(need_b > 0.218)
         Line(StringFormat("VERDICT: under model B the reference hit rate loses money here "
                           "(needs %.1f pct). Run the measurement pass and read the stop fill "
                           "quality block before sizing up.", need_b * 100.0));
      else
         Line("VERDICT: costs are low enough that the reference hit rate survives model B.");

      m_log.Raw("=== end preflight ====================================");
      m_log.Raw("");
      return(r);
     }
  };

#endif // PIPSTRADDLE_PREFLIGHT_MQH
//+------------------------------------------------------------------+
