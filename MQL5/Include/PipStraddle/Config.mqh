//+------------------------------------------------------------------+
//|                                                       Config.mqh |
//|   Plain data holder for every tunable the strategy needs. The    |
//|   EA fills this from its `input` variables so the engine modules |
//|   stay free of MetaTrader input plumbing.                        |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_CONFIG_MQH
#define PIPSTRADDLE_CONFIG_MQH

#include "Defs.mqh"

struct SConfig
  {
   //--- identity
   long              magic;             // magic number owning our orders
   string            order_comment;     // comment stamped on every order

   //--- take profit ladder
   //
   //  Each level becomes its own pending order at the SAME trigger price,
   //  carrying its own share of the volume and its own TP. They all fill
   //  together and are then managed entirely by the server, so a ladder
   //  costs no EA latency - which matters when the position lives for one
   //  tick. Requires a hedging account.
   int               tp_count;          // 1..PS_MAX_TP levels in use
   int               tp_pts[PS_MAX_TP]; // distance of each level
   double            tp_share[PS_MAX_TP];// volume fraction, normalised to 1.0

   //--- entry mode
   //
   //  PENDING is the reference behaviour: stop orders sit above and below
   //  the market and re-price continuously, so a new straddle can arm many
   //  times a minute.
   //
   //  CANDLE opens a buy AND a sell at market on each candle open, both with
   //  the stop on their own entry. One is stopped almost immediately for
   //  nothing; the other runs until the candle closes. Measured at roughly
   //  one seventh the earnings of PENDING, purely because it takes one shot
   //  per candle instead of about seven.
   ENUM_PS_ENTRY_MODE entry_mode;
   ENUM_TIMEFRAMES   candle_tf;
   bool              close_at_bar_end;  // flatten everything when the bar rolls

   //--- scale out
   //
   //  ONE position, closed a slice at a time as it advances. Every
   //  scale_step_pts of profit closes scale_lots more. That gives a dollar
   //  ladder without opening a separate position per level: two orders per
   //  candle instead of thirty, and each slice still pays its own figure.
   bool              scale_enable;
   int               scale_step_pts;    // profit between slices
   double            scale_lots;        // volume closed at each slice
   int               scale_max_steps;   // stop slicing after this many

   //--- trailing stop
   //
   //  One position, no fixed target. The stop follows the best price seen,
   //  `trail_gap_pts` behind it, and is never allowed below the entry. So the
   //  trade still cannot lose, but instead of being capped at a chosen level
   //  it books whatever it actually reached.
   bool              trail_enable;
   int               trail_gap_pts;     // distance the stop keeps behind price
   int               trail_start_pts;   // profit needed before trailing begins

   //--- geometry (all distances in POINTS of the symbol)
   int               entry_offset_pts;  // straddle leg distance from market
   ENUM_PS_SL_MODE   sl_mode;           // how the stop is placed
   int               sl_pts;            // used when sl_mode = PS_SL_FIXED_POINTS
   int               reprice_tol_pts;   // re-place a leg when it drifts this far

   //--- sizing
   ENUM_PS_LOT_MODE  lot_mode;
   double            fixed_lot;         // used when lot_mode = PS_LOT_FIXED
   double            lot_per_balance;   // lots granted per `balance_step` of equity
   double            balance_step;      // currency amount that grants `lot_per_balance`
   double            max_lot;           // hard ceiling on computed volume

   //--- guards
   int               max_spread_pts;    // skip placing while spread is wider
   int               max_trades_day;    // 0 = unlimited
   int               cooldown_sec;      // pause after a position closes
   int               min_replace_ms;    // throttle between order actions

   //--- session filter (server time, 0..23; equal values disable the filter)
   int               hour_start;
   int               hour_end;
   bool              trade_monday;
   bool              trade_friday;

   //--- cost model used by the statistics report
   double            sim_commission;    // simulated commission per lot, round turn
   double            sim_slippage_pts;  // simulated slippage charged per fill

   //--- diagnostics
   ENUM_PS_LOG_LEVEL log_level;
   bool              log_to_file;
   bool              write_csv;
   bool              dry_run;           // evaluate everything, send nothing
  };

#endif // PIPSTRADDLE_CONFIG_MQH
//+------------------------------------------------------------------+
