//+------------------------------------------------------------------+
//|                                                 PipStraddleEA.mq5|
//|                                                                  |
//|   Zero-risk breakout straddle, reconstructed from the trade      |
//|   history of account 425532 (FusionMarkets-Demo, XAUUSD).        |
//|                                                                  |
//|   What the reference account did, in one paragraph:              |
//|   it kept a buy stop just above the market and a sell stop just  |
//|   below it, each carrying a take profit 15 points away and a     |
//|   stop loss sitting exactly ON the trigger price. Whichever leg  |
//|   fired, the other was deleted within a second. Because the stop |
//|   loss was at the entry, the losing case cost nothing and the    |
//|   winning case paid 15 points - 15.00 USD on a 1.00 lot. Over    |
//|   8 days that produced 12,325 positions, 21.8 percent of which   |
//|   reached the target, 78.2 percent of which closed at exactly    |
//|   break even, and not one losing trade.                          |
//|                                                                  |
//|   That result depends on two things the report shows and most    |
//|   live accounts do not have: a zero spread feed and zero         |
//|   commission. This EA reproduces the mechanics faithfully and    |
//|   then measures, on your broker, whether those two conditions    |
//|   hold. See the preflight block printed at startup and the       |
//|   RAW vs REAL ledger printed on shutdown.                        |
//+------------------------------------------------------------------+
#property copyright "PipStraddle"
#property version   "1.00"
#property description "Breakout straddle with stop loss at entry. Reconstructed from ReportHistory-425532."

#include <PipStraddle/Defs.mqh>
#include <PipStraddle/Config.mqh>
#include <PipStraddle/Logger.mqh>
#include <PipStraddle/SymbolMeta.mqh>
#include <PipStraddle/Preflight.mqh>
#include <PipStraddle/OrderManager.mqh>
#include <PipStraddle/Stats.mqh>
#include <PipStraddle/StraddleEngine.mqh>

//--- Geometry ------------------------------------------------------
input group                "=== Straddle geometry ==="
input int    InpEntryOffsetPts = 18;               // Leg distance from market (points)
input ENUM_PS_SL_MODE InpSLMode = PS_SL_AT_ENTRY;  // Stop loss placement
input int    InpStopLossPts    = 0;                // SL distance (points, FIXED mode only)
input int    InpRepriceTolPts  = 5;                // Re-place a leg after this much drift
input bool   InpAutoScalePts   = true;             // Auto x10 on 3/5 digit quotes

//--- Take profit ladder --------------------------------------------
//  Count = 1 is the reference geometry: one target, all the volume.
//  Count > 1 gives each level its own pending order at the same
//  trigger, so they fill together and the server manages each target
//  independently. Needs a HEDGING account.
//
//  Measured on MetaQuotes-Demo XAUUSD, expected value per trade at
//  1.00 lot: single TP 15 pts = 0.20 USD, ladder (15,50,120,300) =
//  0.44 USD, single TP 200 pts = 0.62 USD. Aiming further beat every
//  ladder, because the losing branch costs nothing so banking early
//  only truncates the tail. See docs/STRATEGY.md.
input group                "=== Take profit ladder ==="
input int    InpTPCount        = 1;                // Levels in use (1..4)
input int    InpTP1Pts         = 15;               // TP1 distance (points)
input double InpTP1Share       = 100;              // TP1 share of volume (%)
input int    InpTP2Pts         = 50;               // TP2 distance (points)
input double InpTP2Share       = 0;                // TP2 share of volume (%)
input int    InpTP3Pts         = 120;              // TP3 distance (points)
input double InpTP3Share       = 0;                // TP3 share of volume (%)
input int    InpTP4Pts         = 300;              // TP4 distance (points)
input double InpTP4Share       = 0;                // TP4 share of volume (%)

//--- Sizing --------------------------------------------------------
input group                "=== Position sizing ==="
input ENUM_PS_LOT_MODE InpLotMode = PS_LOT_FIXED;  // Volume mode
input double InpFixedLot        = 0.05;            // Fixed lot
input double InpLotPerBalance   = 0.01;            // Lots granted per balance step
input double InpBalanceStep     = 100.0;           // Balance step that grants them
input double InpMaxLot          = 1.00;            // Hard ceiling on volume

//--- Guards --------------------------------------------------------
input group                "=== Guards ==="
input int    InpMaxSpreadPts    = 20;              // Do not arm above this spread (points)
input int    InpMaxTradesDay    = 0;               // Daily trade cap (0 = unlimited)
input int    InpCooldownSec     = 0;               // Pause after a position closes (seconds)
input int    InpMinActionMs     = 250;             // Minimum gap between order actions (ms)

//--- Session -------------------------------------------------------
input group                "=== Session filter (server time) ==="
input int    InpHourStart       = 0;               // Start hour (equal values = no filter)
input int    InpHourEnd         = 0;               // End hour
input bool   InpTradeMonday     = true;            // Trade Mondays
input bool   InpTradeFriday     = true;            // Trade Fridays

//--- Cost model ----------------------------------------------------
input group                "=== Cost model (reporting only) ==="
input double InpSimCommission   = 4.50;            // Simulated commission per lot, round turn
input double InpSimSlippagePts  = 0.0;             // Simulated slippage per fill (points)

//--- Diagnostics ---------------------------------------------------
input group                "=== Diagnostics ==="
input long   InpMagic           = 425532;          // Magic number
input string InpComment         = "PipStraddle";   // Order comment
input ENUM_PS_LOG_LEVEL InpLogLevel = PS_LOG_INFO; // Log level
input bool   InpLogToFile       = true;            // Mirror the log to MQL5/Files
input bool   InpWriteCsv        = true;            // Write a per trade CSV
input bool   InpDryRun          = false;           // Evaluate everything, send nothing
input bool   InpShowPanel       = true;            // Draw the chart status panel

//--- Modules -------------------------------------------------------
SConfig          g_cfg;
CLogger          g_log;
CSymbolMeta      g_sym;
COrderManager    g_om;
CStats           g_stats;
CStraddleEngine  g_engine;
SPreflightResult g_pre;
bool             g_ready = false;

//+------------------------------------------------------------------+
//| Scale a point input for 3 and 5 digit quotes.                    |
//+------------------------------------------------------------------+
int ScalePts(const int pts)
  {
   if(!InpAutoScalePts) return(pts);
   int d = g_sym.Digits();
   return((d == 3 || d == 5) ? pts * 10 : pts);
  }

//+------------------------------------------------------------------+
//| Copy the inputs into the config struct.                          |
//+------------------------------------------------------------------+
void BuildConfig()
  {
   g_cfg.magic            = InpMagic;
   g_cfg.order_comment    = InpComment;

   g_cfg.entry_offset_pts = ScalePts(InpEntryOffsetPts);
   g_cfg.sl_mode          = InpSLMode;
   g_cfg.sl_pts           = ScalePts(InpStopLossPts);
   g_cfg.reprice_tol_pts  = ScalePts(InpRepriceTolPts);

   //--- take profit ladder, shares normalised to sum to 1.0
   g_cfg.tp_count = (int)MathMax(1, MathMin(PS_MAX_TP, InpTPCount));

   int    pts[PS_MAX_TP]   = {0, 0, 0, 0};
   double share[PS_MAX_TP] = {0, 0, 0, 0};
   pts[0] = InpTP1Pts; share[0] = InpTP1Share;
   pts[1] = InpTP2Pts; share[1] = InpTP2Share;
   pts[2] = InpTP3Pts; share[2] = InpTP3Share;
   pts[3] = InpTP4Pts; share[3] = InpTP4Share;

   double sum = 0.0;
   for(int i = 0; i < g_cfg.tp_count; i++)
      sum += MathMax(0.0, share[i]);

   for(int i = 0; i < PS_MAX_TP; i++)
     {
      g_cfg.tp_pts[i] = ScalePts(pts[i]);
      //--- all shares left blank: split the volume evenly
      g_cfg.tp_share[i] = (sum > 0.0 ? MathMax(0.0, share[i]) / sum
                                     : 1.0 / g_cfg.tp_count);
     }

   g_cfg.lot_mode         = InpLotMode;
   g_cfg.fixed_lot        = InpFixedLot;
   g_cfg.lot_per_balance  = InpLotPerBalance;
   g_cfg.balance_step     = InpBalanceStep;
   g_cfg.max_lot          = InpMaxLot;

   g_cfg.max_spread_pts   = ScalePts(InpMaxSpreadPts);
   g_cfg.max_trades_day   = InpMaxTradesDay;
   g_cfg.cooldown_sec     = InpCooldownSec;
   g_cfg.min_replace_ms   = InpMinActionMs;

   g_cfg.hour_start       = InpHourStart;
   g_cfg.hour_end         = InpHourEnd;
   g_cfg.trade_monday     = InpTradeMonday;
   g_cfg.trade_friday     = InpTradeFriday;

   g_cfg.sim_commission   = InpSimCommission;
   g_cfg.sim_slippage_pts = ScalePts((int)InpSimSlippagePts);

   g_cfg.log_level        = InpLogLevel;
   g_cfg.log_to_file      = InpLogToFile;
   g_cfg.write_csv        = InpWriteCsv;
   g_cfg.dry_run          = InpDryRun;
  }

//+------------------------------------------------------------------+
//| Validate the inputs that the preflight cannot infer.             |
//+------------------------------------------------------------------+
string ValidateInputs()
  {
   if(InpEntryOffsetPts <= 0)  return("EntryOffsetPts must be positive.");
   if(InpTPCount < 1 || InpTPCount > PS_MAX_TP)
      return("TPCount must be between 1 and " + IntegerToString(PS_MAX_TP) + ".");
   if(InpTP1Pts <= 0) return("TP1Pts must be positive.");
   if(InpTPCount >= 2 && InpTP2Pts <= 0) return("TP2Pts must be positive.");
   if(InpTPCount >= 3 && InpTP3Pts <= 0) return("TP3Pts must be positive.");
   if(InpTPCount >= 4 && InpTP4Pts <= 0) return("TP4Pts must be positive.");
   if(InpRepriceTolPts  <  0)  return("RepriceTolPts cannot be negative.");
   if(InpMaxSpreadPts   <  0)  return("MaxSpreadPts cannot be negative.");
   if(InpLotMode == PS_LOT_FIXED && InpFixedLot <= 0.0)
      return("FixedLot must be positive in FIXED sizing mode.");
   if(InpLotMode == PS_LOT_BALANCE && (InpBalanceStep <= 0.0 || InpLotPerBalance <= 0.0))
      return("BalanceStep and LotPerBalance must be positive in BALANCE sizing mode.");
   if(InpHourStart < 0 || InpHourStart > 23 || InpHourEnd < 0 || InpHourEnd > 23)
      return("Session hours must be within 0..23.");
   return("");
  }

//+------------------------------------------------------------------+
int OnInit()
  {
   if(!g_sym.Init(_Symbol))
     {
      Print("[ERROR] ", PS_TAG, ": could not read the contract specification for ", _Symbol);
      return(INIT_FAILED);
     }

   BuildConfig();
   g_log.Init(g_cfg.log_level, PS_TAG, g_cfg.log_to_file);

   string err = ValidateInputs();
   if(err != "")
     {
      g_log.Error("input validation failed: " + err);
      return(INIT_PARAMETERS_INCORRECT);
     }

   CPreflight pre(GetPointer(g_sym), GetPointer(g_log));
   g_pre = pre.Run(g_cfg);

   if(!g_pre.can_trade)
     {
      g_log.Error("preflight blocked startup, see the report above.");
      return(INIT_FAILED);
     }

   g_om.Init(GetPointer(g_sym), GetPointer(g_log), g_cfg);
   g_stats.Init(GetPointer(g_sym), GetPointer(g_log), g_cfg, g_pre.effective_sl_pts);
   g_engine.Init(g_cfg, GetPointer(g_sym), GetPointer(g_om), GetPointer(g_stats),
                 GetPointer(g_log), g_pre.effective_sl_pts);

   if(g_cfg.dry_run)
      g_log.Warn("DRY RUN is on. Orders are logged, never sent.");

   g_ready = true;
   EventSetTimer(1);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   if(g_ready)
     {
      g_engine.Shutdown();
      g_stats.Report();
     }
   g_stats.Close();
   g_log.Close();
   Comment("");
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   if(!g_ready) return;
   g_engine.OnTick();
  }

//+------------------------------------------------------------------+
//| The panel is refreshed on a timer so it stays alive in a quiet   |
//| market. No trading decision is made here.                        |
//+------------------------------------------------------------------+
void OnTimer()
  {
   if(!g_ready || !InpShowPanel) return;

   ulong pend[];
   ulong pos[];
   int np = g_om.CollectPendings(pend);
   int nq = g_om.CollectPositions(pos);

   string panel = StringFormat(
                    "%s v%s%s\n"
                    "symbol      : %s  (digits %d)\n"
                    "spread      : %.0f pts   limit %d\n"
                    "geometry    : +/-%d pts  SL %d pts  TP x%d\n"
                    "legs / pos  : %d / %d\n"
                    "orders sent : %d   rejected %d\n"
                    "trades today: %d\n"
                    "breakeven TP rate needed: %.1f pct",
                    PS_TAG, PS_VERSION, (g_cfg.dry_run ? "   [DRY RUN]" : ""),
                    g_sym.Name(), g_sym.Digits(),
                    g_sym.SpreadPoints(), g_cfg.max_spread_pts,
                    g_cfg.entry_offset_pts, g_pre.effective_sl_pts, g_cfg.tp_count,
                    np, nq,
                    g_om.SentCount(), g_om.RejectCount(),
                    g_stats.TradesToday(),
                    g_pre.breakeven_winrate * 100.0);
   Comment(panel);
  }

//+------------------------------------------------------------------+
//| Cancel the surviving leg the moment the other one fills, rather  |
//| than waiting for the next tick.                                  |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest     &request,
                        const MqlTradeResult      &result)
  {
   if(!g_ready) return;
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(trans.symbol != _Symbol) return;
   if(trans.deal == 0) return;

   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != g_cfg.magic) return;

   long entry = HistoryDealGetInteger(trans.deal, DEAL_ENTRY);

   if(entry == DEAL_ENTRY_IN)
     {
      g_stats.OnDealIn();
      g_engine.OnOwnEntryDeal(HistoryDealGetInteger(trans.deal, DEAL_TYPE));
     }
   else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
     {
      g_stats.OnDealOut(trans.deal);
     }
  }
//+------------------------------------------------------------------+
