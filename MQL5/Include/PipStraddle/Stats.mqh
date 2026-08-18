//+------------------------------------------------------------------+
//|                                                        Stats.mqh |
//|   Runtime accounting for the strategy.                           |
//|                                                                  |
//|   Three things are measured, in order of importance:             |
//|                                                                  |
//|   1. STOP FILL QUALITY. When a stop loss triggers, did the       |
//|      server close the position at the stop price, or at the      |
//|      market? This is the single fact the whole strategy rests    |
//|      on. The reference account closed 9,640 stop-outs at         |
//|      EXACTLY the entry price while the broker tick history for   |
//|      the same period shows a median spread of 10 points. A live  |
//|      venue fills at market and each of those would have cost     |
//|      the spread instead of nothing.                              |
//|                                                                  |
//|   2. RAW ledger - what the server reported.                      |
//|   3. REAL ledger - the same trades with a simulated commission   |
//|      and slippage charge applied on top.                         |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_STATS_MQH
#define PIPSTRADDLE_STATS_MQH

#include "Defs.mqh"
#include "Config.mqh"
#include "SymbolMeta.mqh"
#include "Logger.mqh"

class CStats
  {
private:
   CSymbolMeta      *m_sym;
   CLogger          *m_log;
   SConfig           m_cfg;
   int               m_expected_sl_pts;  // distance the engine asked for

   //--- outcome counters
   int               m_trades;
   int               m_wins;
   int               m_breakevens;
   int               m_losses;

   //--- stop fill quality
   int               m_sl_closes;        // closed by stop loss
   int               m_tp_closes;        // closed by take profit
   int               m_sl_exact;         // stop filled at the requested price
   double            m_sl_excess_sum;    // points worse than requested, summed
   double            m_sl_excess_max;

   //--- observed spread
   double            m_spread_sum;
   int               m_spread_n;

   //--- money
   double            m_gross_profit;
   double            m_gross_loss;
   double            m_commission;
   double            m_swap;
   double            m_volume;

   double            m_sim_cost;
   double            m_real_equity;
   double            m_real_peak;
   double            m_real_maxdd;

   //--- daily throttle
   int               m_opened_today;
   datetime          m_today;

   int               m_csv;

   datetime          DayStart(const datetime t) const { return(t - (t % 86400)); }

   void              RollDay(const datetime t)
     {
      datetime d = DayStart(t);
      if(d != m_today) { m_today = d; m_opened_today = 0; }
     }

   //--- Entry price of the position this closing deal belongs to.
   double            EntryPriceOf(const long position_id)
     {
      if(!HistorySelectByPosition(position_id)) return(0.0);
      int n = HistoryDealsTotal();
      for(int k = 0; k < n; k++)
        {
         ulong d = HistoryDealGetTicket(k);
         if(d == 0) continue;
         if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN)
            return(HistoryDealGetDouble(d, DEAL_PRICE));
        }
      return(0.0);
     }

public:
                     CStats(void) : m_sym(NULL), m_log(NULL), m_expected_sl_pts(0),
                                    m_trades(0), m_wins(0), m_breakevens(0), m_losses(0),
                                    m_sl_closes(0), m_tp_closes(0), m_sl_exact(0),
                                    m_sl_excess_sum(0.0), m_sl_excess_max(0.0),
                                    m_spread_sum(0.0), m_spread_n(0),
                                    m_gross_profit(0.0), m_gross_loss(0.0), m_commission(0.0),
                                    m_swap(0.0), m_volume(0.0), m_sim_cost(0.0),
                                    m_real_equity(0.0), m_real_peak(0.0), m_real_maxdd(0.0),
                                    m_opened_today(0), m_today(0), m_csv(INVALID_HANDLE) {}
                    ~CStats(void) { Close(); }

   void              Init(CSymbolMeta *sym, CLogger *log, const SConfig &cfg,
                          const int expected_sl_pts)
     {
      m_sym             = sym;
      m_log             = log;
      m_cfg             = cfg;
      m_expected_sl_pts = expected_sl_pts;
      RollDay(TimeCurrent());

      if(cfg.write_csv)
        {
         string name = PS_TAG + "_trades_" + _Symbol + "_"
                       + IntegerToString((int)AccountInfoInteger(ACCOUNT_LOGIN)) + ".csv";
         m_csv = FileOpen(name, FILE_WRITE | FILE_CSV | FILE_ANSI, ',');
         if(m_csv == INVALID_HANDLE)
            m_log.Warn("could not open trade CSV " + name +
                       " err=" + IntegerToString(GetLastError()));
         else
            FileWrite(m_csv, "close_time", "position", "reason", "volume",
                      "entry_price", "close_price", "slip_pts", "spread_pts",
                      "raw_profit", "commission", "swap", "raw_net", "sim_cost", "real_net");
        }
     }

   void              Close(void)
     {
      if(m_csv != INVALID_HANDLE) { FileClose(m_csv); m_csv = INVALID_HANDLE; }
     }

   int               TradesToday(void) { RollDay(TimeCurrent()); return(m_opened_today); }

   void              OnDealIn(void)
     {
      RollDay(TimeCurrent());
      m_opened_today++;
     }

   //+---------------------------------------------------------------+
   //| One of our positions closed.                                  |
   //+---------------------------------------------------------------+
   void              OnDealOut(const ulong deal)
     {
      if(!HistoryDealSelect(deal)) return;

      //--- Read everything off the deal BEFORE touching the history
      //--- selection, which EntryPriceOf() will change.
      double   profit = HistoryDealGetDouble (deal, DEAL_PROFIT);
      double   comm   = HistoryDealGetDouble (deal, DEAL_COMMISSION);
      double   swap   = HistoryDealGetDouble (deal, DEAL_SWAP);
      double   vol    = HistoryDealGetDouble (deal, DEAL_VOLUME);
      double   price  = HistoryDealGetDouble (deal, DEAL_PRICE);
      long     posid  = HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      long     reason = HistoryDealGetInteger(deal, DEAL_REASON);
      datetime ctime  = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);

      double spread = m_sym.SpreadPoints();
      if(spread < 1e8) { m_spread_sum += spread; m_spread_n++; }

      double entry = EntryPriceOf(posid);

      //--- Stop fill quality. The engine asked for a stop
      //--- m_expected_sl_pts away from the entry. How far away did it
      //--- actually fill? Anything above zero is real execution;
      //--- exactly zero means the server honoured the stop price.
      double slip = 0.0;
      string rtxt = "other";
      if(reason == DEAL_REASON_SL)
        {
         rtxt = "sl";
         m_sl_closes++;
         if(entry > 0.0)
           {
            double realised = MathAbs(price - entry) / m_sym.Point();
            slip = realised - (double)m_expected_sl_pts;
            if(slip < 0.0) slip = 0.0;
            if(slip < 0.5) m_sl_exact++;
            m_sl_excess_sum += slip;
            if(slip > m_sl_excess_max) m_sl_excess_max = slip;
           }
        }
      else if(reason == DEAL_REASON_TP)
        {
         rtxt = "tp";
         m_tp_closes++;
        }

      double raw_net = profit + comm + swap;
      double sim     = vol * m_cfg.sim_commission
                       + m_sym.MoneyForPoints((int)MathRound(m_cfg.sim_slippage_pts), vol);
      double real_net = raw_net - sim;

      m_trades++;
      m_volume     += vol;
      m_commission += comm;
      m_swap       += swap;
      m_sim_cost   += sim;

      if(raw_net > 0.0)      { m_wins++;   m_gross_profit += raw_net; }
      else if(raw_net < 0.0) { m_losses++; m_gross_loss   += raw_net; }
      else                     m_breakevens++;

      m_real_equity += real_net;
      if(m_real_equity > m_real_peak) m_real_peak = m_real_equity;
      double dd = m_real_peak - m_real_equity;
      if(dd > m_real_maxdd) m_real_maxdd = dd;

      if(m_csv != INVALID_HANDLE)
         FileWrite(m_csv,
                   TimeToString(ctime, TIME_DATE | TIME_SECONDS),
                   IntegerToString(posid),
                   rtxt,
                   DoubleToString(vol, 2),
                   DoubleToString(entry, m_sym.Digits()),
                   DoubleToString(price, m_sym.Digits()),
                   DoubleToString(slip, 1),
                   DoubleToString(spread, 1),
                   DoubleToString(profit, 2),
                   DoubleToString(comm, 2),
                   DoubleToString(swap, 2),
                   DoubleToString(raw_net, 2),
                   DoubleToString(sim, 2),
                   DoubleToString(real_net, 2));
     }

   //+---------------------------------------------------------------+
   //| Final report.                                                 |
   //+---------------------------------------------------------------+
   void              Report(void)
     {
      string ccy      = AccountInfoString(ACCOUNT_CURRENCY);
      double raw_net  = m_gross_profit + m_gross_loss + m_commission + m_swap;
      double hit      = (m_trades > 0 ? 100.0 * m_wins / m_trades : 0.0);
      double avg_sprd = (m_spread_n > 0 ? m_spread_sum / m_spread_n : 0.0);

      m_log.Raw("");
      m_log.Raw("=== " + PS_TAG + " session summary =========================");
      m_log.Raw(StringFormat("  trades          : %d   (volume %.2f lots)", m_trades, m_volume));
      m_log.Raw(StringFormat("  TP hits         : %d  (%.1f pct)", m_wins, hit));
      m_log.Raw(StringFormat("  break even      : %d", m_breakevens));
      m_log.Raw(StringFormat("  losses          : %d", m_losses));
      m_log.Raw(StringFormat("  avg spread seen : %.1f pts", avg_sprd));

      //--- The decisive block ---------------------------------------
      m_log.Raw("  ---------------------------------------------------");
      m_log.Raw(StringFormat("  closed by SL    : %d      by TP : %d", m_sl_closes, m_tp_closes));
      if(m_sl_closes > 0)
        {
         double exact_pct = 100.0 * m_sl_exact / m_sl_closes;
         double avg_slip  = m_sl_excess_sum / m_sl_closes;
         m_log.Raw(StringFormat("  stop filled at the requested price : %d of %d (%.1f pct)",
                                m_sl_exact, m_sl_closes, exact_pct));
         m_log.Raw(StringFormat("  average slip beyond the stop       : %.1f pts (worst %.1f)",
                                avg_slip, m_sl_excess_max));

         if(exact_pct > 95.0 && avg_sprd > 1.0)
           {
            double cost = m_sym.MoneyForPoints((int)MathRound(avg_sprd), 1.0);
            m_log.Raw("  >> This server honours the stop price. With an average spread of");
            m_log.Raw(StringFormat("     %.1f pts, a venue that filled at market would have charged",
                                   avg_sprd));
            m_log.Raw(StringFormat("     about %.2f %s per lot on every one of those %d stop-outs.",
                                   cost, ccy, m_sl_closes));
            m_log.Raw(StringFormat("     Estimated true cost of this session: %.2f %s",
                                   cost * m_volume * m_sl_closes / MathMax(1, m_trades), ccy));
            m_log.Raw("     That is the gap between this result and a live account.");
           }
         else if(exact_pct <= 95.0)
            m_log.Raw("  >> This server fills stops at market. The zero loss result from the "
                      "reference report is not reproducible here.");
        }

      m_log.Raw("  ---------------------------------------------------");
      m_log.Raw(StringFormat("  RAW  gross win  : %+10.2f %s", m_gross_profit, ccy));
      m_log.Raw(StringFormat("  RAW  gross loss : %+10.2f %s", m_gross_loss, ccy));
      m_log.Raw(StringFormat("  RAW  commission : %+10.2f %s", m_commission, ccy));
      m_log.Raw(StringFormat("  RAW  swap       : %+10.2f %s", m_swap, ccy));
      m_log.Raw(StringFormat("  RAW  net        : %+10.2f %s", raw_net, ccy));
      m_log.Raw("  ---------------------------------------------------");
      m_log.Raw(StringFormat("  simulated cost  : %+10.2f %s  (%.2f/lot comm, %.0f pts slip)",
                             -m_sim_cost, ccy, m_cfg.sim_commission, m_cfg.sim_slippage_pts));
      m_log.Raw(StringFormat("  REAL net        : %+10.2f %s", m_real_equity, ccy));
      m_log.Raw(StringFormat("  REAL max DD     : %10.2f %s", m_real_maxdd, ccy));
      if(m_trades > 0)
         m_log.Raw(StringFormat("  per trade       : RAW %+.4f   REAL %+.4f %s",
                                raw_net / m_trades, m_real_equity / m_trades, ccy));
      m_log.Raw("=== end summary =======================================");
      m_log.Raw("");
     }
  };

#endif // PIPSTRADDLE_STATS_MQH
//+------------------------------------------------------------------+
