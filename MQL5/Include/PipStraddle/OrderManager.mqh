//+------------------------------------------------------------------+
//|                                                 OrderManager.mqh |
//|   Thin, explicit wrapper around OrderSend. Owns nothing but the  |
//|   mechanics of placing, deleting and enumerating the orders that |
//|   carry our magic number on our symbol.                          |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_ORDERMANAGER_MQH
#define PIPSTRADDLE_ORDERMANAGER_MQH

#include "Defs.mqh"
#include "Config.mqh"
#include "SymbolMeta.mqh"
#include "Logger.mqh"

class COrderManager
  {
private:
   CSymbolMeta      *m_sym;
   CLogger          *m_log;
   long              m_magic;
   string            m_comment;
   bool              m_dry_run;

   uint              m_last_retcode;
   int               m_sent;
   int               m_rejected;

   //--- Filling modes to try, in order, when the server refuses one.
   ENUM_ORDER_TYPE_FILLING m_fill_ladder[3];
   int               m_fill_index;

   bool              Send(MqlTradeRequest &req, MqlTradeResult &res)
     {
      ZeroMemory(res);
      if(m_dry_run)
        {
         m_log.Info(StringFormat("DRY RUN would send action=%d type=%d price=%s sl=%s tp=%s vol=%.2f",
                                 (int)req.action, (int)req.type,
                                 DoubleToString(req.price, m_sym.Digits()),
                                 DoubleToString(req.sl,    m_sym.Digits()),
                                 DoubleToString(req.tp,    m_sym.Digits()),
                                 req.volume));
         res.retcode = TRADE_RETCODE_DONE;
         res.order   = 1;
         return(true);
        }

      bool ok = OrderSend(req, res);
      m_last_retcode = res.retcode;
      m_sent++;
      if(!ok || (res.retcode != TRADE_RETCODE_DONE && res.retcode != TRADE_RETCODE_PLACED))
        {
         m_rejected++;
         return(false);
        }
      return(true);
     }

public:
                     COrderManager(void) : m_sym(NULL), m_log(NULL), m_magic(0), m_comment(""),
                                           m_dry_run(false), m_last_retcode(0), m_sent(0),
                                           m_rejected(0), m_fill_index(0) {}

   void              Init(CSymbolMeta *sym, CLogger *log, const SConfig &cfg)
     {
      m_sym     = sym;
      m_log     = log;
      m_magic   = cfg.magic;
      m_comment = cfg.order_comment;
      m_dry_run = cfg.dry_run;

      m_fill_ladder[0] = ORDER_FILLING_RETURN;
      m_fill_ladder[1] = ORDER_FILLING_IOC;
      m_fill_ladder[2] = ORDER_FILLING_FOK;
      m_fill_index     = 0;
     }

   uint              LastRetcode(void) const { return m_last_retcode; }
   int               SentCount(void)   const { return m_sent; }
   int               RejectCount(void) const { return m_rejected; }

   //+---------------------------------------------------------------+
   //| Place one leg of the straddle. Returns the ticket or 0.       |
   //+---------------------------------------------------------------+
   ulong             PlaceStop(const ENUM_ORDER_TYPE type, const double price,
                               const double sl, const double tp, const double volume)
     {
      if(!PsIsStraddleLeg(type))
        {
         m_log.Error("PlaceStop called with a non stop order type.");
         return(0);
        }

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);

      req.action       = TRADE_ACTION_PENDING;
      req.symbol       = m_sym.Name();
      req.magic        = m_magic;
      req.volume       = volume;
      req.type         = type;
      req.price        = m_sym.NormalizePrice(price);
      req.sl           = (sl > 0.0 ? m_sym.NormalizePrice(sl) : 0.0);
      req.tp           = (tp > 0.0 ? m_sym.NormalizePrice(tp) : 0.0);
      req.type_time    = ORDER_TIME_GTC;
      req.type_filling = m_fill_ladder[m_fill_index];
      req.comment      = m_comment;

      //--- One retry per unsupported filling mode, then give up for this tick.
      for(int attempt = 0; attempt < 3; attempt++)
        {
         if(Send(req, res))
           {
            m_log.Debug(StringFormat("placed #%I64u %s %.2f @ %s sl=%s tp=%s",
                                     res.order, EnumToString(type), volume,
                                     DoubleToString(req.price, m_sym.Digits()),
                                     DoubleToString(req.sl,    m_sym.Digits()),
                                     DoubleToString(req.tp,    m_sym.Digits())));
            return(res.order);
           }

         if(res.retcode == TRADE_RETCODE_INVALID_FILL && attempt < 2)
           {
            m_fill_index     = (m_fill_index + 1) % 3;
            req.type_filling = m_fill_ladder[m_fill_index];
            m_log.Warn("filling mode refused, retrying with " +
                       EnumToString(req.type_filling));
            continue;
           }

         m_log.Warn(StringFormat("place %s @ %s rejected: %s (err %d)",
                                 EnumToString(type),
                                 DoubleToString(req.price, m_sym.Digits()),
                                 PsRetcodeText(res.retcode), GetLastError()));
         if(res.retcode == TRADE_RETCODE_INVALID_STOPS)
            m_log.Warn("  INVALID_STOPS usually means the SL or TP is inside the broker "
                       "stops level. Check the preflight report above.");
         return(0);
        }
      return(0);
     }

   //+---------------------------------------------------------------+
   //| Delete a pending order. Safe to call on a stale ticket.       |
   //+---------------------------------------------------------------+
   bool              DeletePending(const ulong ticket)
     {
      if(ticket == 0) return(true);
      if(!m_dry_run && !OrderSelect(ticket)) return(true); // already gone or filled

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      req.action = TRADE_ACTION_REMOVE;
      req.order  = ticket;

      if(Send(req, res))
        {
         m_log.Debug(StringFormat("deleted pending #%I64u", ticket));
         return(true);
        }

      //--- FROZEN means the order is inside the freeze level, it will
      //--- resolve itself on a later tick. Everything else is noise
      //--- from a race with the server filling the order.
      if(res.retcode != TRADE_RETCODE_FROZEN)
         m_log.Debug(StringFormat("delete #%I64u -> %s", ticket, PsRetcodeText(res.retcode)));
      return(false);
     }

   //+---------------------------------------------------------------+
   //| Move a live position's stop loss. Keeps the take profit as is. |
   //+---------------------------------------------------------------+
   bool              ModifyStop(const ulong ticket, const double new_sl)
     {
      if(!PositionSelectByTicket(ticket)) return(false);

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      req.action   = TRADE_ACTION_SLTP;
      req.symbol   = m_sym.Name();
      req.magic    = m_magic;
      req.position = ticket;
      req.sl       = m_sym.NormalizePrice(new_sl);
      req.tp       = PositionGetDouble(POSITION_TP);

      if(Send(req, res)) return(true);

      //--- FROZEN and INVALID_STOPS just mean price is too close right now;
      //--- the next tick will try again. Not worth a warning per tick.
      if(res.retcode != TRADE_RETCODE_FROZEN &&
         res.retcode != TRADE_RETCODE_INVALID_STOPS &&
         res.retcode != TRADE_RETCODE_NO_CHANGES)
         m_log.Debug(StringFormat("trail #%I64u -> %s", ticket,
                                  PsRetcodeText(res.retcode)));
      return(false);
     }

   //+---------------------------------------------------------------+
   //| Open a position at market. Returns the deal ticket or 0.      |
   //|                                                                |
   //| The stop is requested at the price we asked for. If the fill   |
   //| slips, PinStopToEntry on the next tick corrects it to the      |
   //| actual open price so the zero-risk property stays exact.       |
   //+---------------------------------------------------------------+
   ulong             OpenMarket(const ENUM_ORDER_TYPE type, const double volume,
                                const double sl, const double tp)
     {
      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);

      req.action       = TRADE_ACTION_DEAL;
      req.symbol       = m_sym.Name();
      req.magic        = m_magic;
      req.volume       = volume;
      req.type         = type;
      req.price        = (type == ORDER_TYPE_BUY ? m_sym.Ask() : m_sym.Bid());
      req.sl           = (sl > 0.0 ? m_sym.NormalizePrice(sl) : 0.0);
      req.tp           = (tp > 0.0 ? m_sym.NormalizePrice(tp) : 0.0);
      req.deviation    = 20;
      req.type_filling = m_fill_ladder[m_fill_index];
      req.comment      = m_comment;

      for(int attempt = 0; attempt < 3; attempt++)
        {
         if(Send(req, res))
           {
            m_log.Debug(StringFormat("opened %s %.2f @ %s sl=%s tp=%s",
                                     EnumToString(type), volume,
                                     DoubleToString(req.price, m_sym.Digits()),
                                     DoubleToString(req.sl,    m_sym.Digits()),
                                     DoubleToString(req.tp,    m_sym.Digits())));
            return(res.deal);
           }
         if(res.retcode == TRADE_RETCODE_INVALID_FILL && attempt < 2)
           {
            m_fill_index     = (m_fill_index + 1) % 3;
            req.type_filling = m_fill_ladder[m_fill_index];
            continue;
           }
         if(res.retcode == TRADE_RETCODE_PRICE_CHANGED ||
            res.retcode == TRADE_RETCODE_REQUOTE)
           {
            req.price = (type == ORDER_TYPE_BUY ? m_sym.Ask() : m_sym.Bid());
            if(sl > 0.0) req.sl = m_sym.NormalizePrice(req.price);
            continue;
           }
         m_log.Warn(StringFormat("open %s rejected: %s", EnumToString(type),
                                 PsRetcodeText(res.retcode)));
         return(0);
        }
      return(0);
     }

   //--- Close every position we own. Returns how many were closed.
   int               CloseAllPositions(void)
     {
      ulong t[];
      int n = CollectPositions(t);
      int closed = 0;
      for(int i = 0; i < n; i++)
         if(ClosePosition(t[i])) closed++;
      return(closed);
     }

   //+---------------------------------------------------------------+
   //| Close a live position at market.                              |
   //+---------------------------------------------------------------+
   bool              ClosePosition(const ulong ticket, const double volume = 0.0)
     {
      if(!PositionSelectByTicket(ticket)) return(true);

      ENUM_POSITION_TYPE ptype = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      req.action       = TRADE_ACTION_DEAL;
      req.symbol       = m_sym.Name();
      req.magic        = m_magic;
      req.position     = ticket;
      //--- volume 0 means the whole position; anything smaller is a
      //--- partial close, which is how the scale-out ladder is served.
      double have      = PositionGetDouble(POSITION_VOLUME);
      req.volume       = (volume > 0.0 && volume < have ? volume : have);
      req.type         = (ptype == POSITION_TYPE_BUY ? ORDER_TYPE_SELL : ORDER_TYPE_BUY);
      req.price        = (ptype == POSITION_TYPE_BUY ? m_sym.Bid() : m_sym.Ask());
      req.deviation    = 20;
      req.type_filling = m_fill_ladder[m_fill_index];
      req.comment      = m_comment + " close";

      return(Send(req, res));
     }

   //+---------------------------------------------------------------+
   //| Enumeration helpers, scoped to our magic and symbol.          |
   //+---------------------------------------------------------------+
   int               CollectPendings(ulong &tickets[])
     {
      ArrayResize(tickets, 0);
      int total = OrdersTotal();
      for(int i = total - 1; i >= 0; i--)
        {
         ulong t = OrderGetTicket(i);
         if(t == 0) continue;
         if(OrderGetInteger(ORDER_MAGIC) != m_magic) continue;
         if(OrderGetString(ORDER_SYMBOL) != m_sym.Name()) continue;
         if(!PsIsStraddleLeg((ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE))) continue;
         int n = ArraySize(tickets);
         ArrayResize(tickets, n + 1);
         tickets[n] = t;
        }
      return(ArraySize(tickets));
     }

   int               CollectPositions(ulong &tickets[])
     {
      ArrayResize(tickets, 0);
      int total = PositionsTotal();
      for(int i = total - 1; i >= 0; i--)
        {
         ulong t = PositionGetTicket(i);
         if(t == 0) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_sym.Name()) continue;
         int n = ArraySize(tickets);
         ArrayResize(tickets, n + 1);
         tickets[n] = t;
        }
      return(ArraySize(tickets));
     }

   int               CountPositions(void)
     {
      ulong t[];
      return(CollectPositions(t));
     }

   int               CountPendings(void)
     {
      ulong t[];
      return(CollectPendings(t));
     }

   //--- Which directions we currently hold, as a bitmask.
   //--- bit 0 = a long is open, bit 1 = a short is open.
   int               PositionSides(void)
     {
      ulong t[];
      int n = CollectPositions(t);
      int mask = 0;
      for(int i = 0; i < n; i++)
        {
         if(!PositionSelectByTicket(t[i])) continue;
         if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) mask |= 1;
         else                                                       mask |= 2;
        }
      return(mask);
     }

   //--- Delete every pending we own. Returns how many were removed.
   int               DeleteAllPendings(void)
     {
      ulong t[];
      int n = CollectPendings(t);
      int removed = 0;
      for(int i = 0; i < n; i++)
         if(DeletePending(t[i])) removed++;
      return(removed);
     }

   //--- Live properties of one pending, false when it no longer exists.
   bool              PendingInfo(const ulong ticket, ENUM_ORDER_TYPE &type, double &price)
     {
      if(!OrderSelect(ticket)) return(false);
      if(OrderGetInteger(ORDER_MAGIC) != m_magic) return(false);
      type  = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      price = OrderGetDouble(ORDER_PRICE_OPEN);
      return(true);
     }
  };

#endif // PIPSTRADDLE_ORDERMANAGER_MQH
//+------------------------------------------------------------------+
