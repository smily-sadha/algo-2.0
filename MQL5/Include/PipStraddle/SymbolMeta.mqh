//+------------------------------------------------------------------+
//|                                                   SymbolMeta.mqh |
//|   Caches the symbol contract specification and provides the      |
//|   point / money conversions the strategy needs.                  |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_SYMBOLMETA_MQH
#define PIPSTRADDLE_SYMBOLMETA_MQH

#include "Defs.mqh"

class CSymbolMeta
  {
private:
   string            m_symbol;
   int               m_digits;
   double            m_point;
   double            m_tick_size;
   double            m_tick_value;
   double            m_contract;
   double            m_vol_min;
   double            m_vol_max;
   double            m_vol_step;
   int               m_stops_level;
   int               m_freeze_level;
   long              m_filling_mask;

public:
                     CSymbolMeta(void) : m_symbol(""), m_digits(0), m_point(0.0), m_tick_size(0.0),
                                         m_tick_value(0.0), m_contract(0.0), m_vol_min(0.0),
                                         m_vol_max(0.0), m_vol_step(0.0), m_stops_level(0),
                                         m_freeze_level(0), m_filling_mask(0) {}

   bool              Init(const string symbol)
     {
      m_symbol = symbol;
      if(!SymbolSelect(m_symbol, true))
         return(false);

      m_digits       = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      m_point        = SymbolInfoDouble (m_symbol, SYMBOL_POINT);
      m_tick_size    = SymbolInfoDouble (m_symbol, SYMBOL_TRADE_TICK_SIZE);
      m_tick_value   = SymbolInfoDouble (m_symbol, SYMBOL_TRADE_TICK_VALUE);
      m_contract     = SymbolInfoDouble (m_symbol, SYMBOL_TRADE_CONTRACT_SIZE);
      m_vol_min      = SymbolInfoDouble (m_symbol, SYMBOL_VOLUME_MIN);
      m_vol_max      = SymbolInfoDouble (m_symbol, SYMBOL_VOLUME_MAX);
      m_vol_step     = SymbolInfoDouble (m_symbol, SYMBOL_VOLUME_STEP);
      m_stops_level  = (int)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL);
      m_freeze_level = (int)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_FREEZE_LEVEL);
      m_filling_mask = SymbolInfoInteger(m_symbol, SYMBOL_FILLING_MODE);

      if(m_point <= 0.0 || m_tick_size <= 0.0 || m_tick_value <= 0.0)
         return(false);
      return(true);
     }

   //--- accessors
   string            Name(void)        const { return m_symbol; }
   int               Digits(void)      const { return m_digits; }
   double            Point(void)       const { return m_point; }
   double            TickSize(void)    const { return m_tick_size; }
   double            TickValue(void)   const { return m_tick_value; }
   double            ContractSize(void)const { return m_contract; }
   double            VolMin(void)      const { return m_vol_min; }
   double            VolMax(void)      const { return m_vol_max; }
   double            VolStep(void)     const { return m_vol_step; }
   int               StopsLevel(void)  const { return m_stops_level; }
   int               FreezeLevel(void) const { return m_freeze_level; }

   //--- live quotes
   double            Ask(void) const { return SymbolInfoDouble(m_symbol, SYMBOL_ASK); }
   double            Bid(void) const { return SymbolInfoDouble(m_symbol, SYMBOL_BID); }

   double            SpreadPoints(void) const
     {
      double a = Ask(), b = Bid();
      if(a <= 0.0 || b <= 0.0) return(1e9);
      return((a - b) / m_point);
     }

   //--- conversions
   double            PointsToPrice(const int pts) const { return pts * m_point; }
   int               PriceToPoints(const double d) const { return (int)MathRound(d / m_point); }

   double            NormalizePrice(const double p) const
     {
      if(m_tick_size <= 0.0) return NormalizeDouble(p, m_digits);
      return NormalizeDouble(MathRound(p / m_tick_size) * m_tick_size, m_digits);
     }

   double            NormalizeVolume(const double v) const
     {
      double step = (m_vol_step > 0.0 ? m_vol_step : 0.01);
      double r    = MathFloor(v / step + 1e-8) * step;
      if(r < m_vol_min) r = m_vol_min;
      if(r > m_vol_max) r = m_vol_max;
      return NormalizeDouble(r, 2);
     }

   //--- Money value of a `pts` move on `lots`, in account currency.
   //
   //  SYMBOL_TRADE_TICK_VALUE is NOT reliable across servers. FusionMarkets
   //  reports 1.0 for XAUUSD while MetaQuotes-Demo reports 0.1 for the same
   //  contract size, and only one of them agrees with what the server
   //  actually pays. OrderCalcProfit asks the server directly, so use it and
   //  keep the tick value only as a fallback for when it fails.
   double            MoneyForPoints(const int pts, const double lots) const
     {
      double price = Ask();
      if(price <= 0.0) price = Bid();

      double profit = 0.0;
      if(price > 0.0 && lots > 0.0 &&
         OrderCalcProfit(ORDER_TYPE_BUY, m_symbol, lots,
                         price, price + PointsToPrice(pts), profit))
         return(MathAbs(profit));

      if(m_tick_size <= 0.0) return(0.0);
      return (PointsToPrice(pts) / m_tick_size) * m_tick_value * lots;
     }

   //--- Account currency per single point on 1.00 lot, verified with the
   //--- server. Printed by the preflight so the discrepancy above is visible.
   double            MoneyPerPoint(void) const { return MoneyForPoints(1, 1.0); }

   string            Describe(void) const
     {
      return StringFormat(
               "%s | digits=%d point=%s tick=%s tickval=%.5f contract=%.2f | "
               "vol %.2f-%.2f step %.2f | stops_level=%d freeze=%d",
               m_symbol, m_digits,
               DoubleToString(m_point, 8), DoubleToString(m_tick_size, 8),
               m_tick_value, m_contract,
               m_vol_min, m_vol_max, m_vol_step,
               m_stops_level, m_freeze_level);
     }
  };

#endif // PIPSTRADDLE_SYMBOLMETA_MQH
//+------------------------------------------------------------------+
