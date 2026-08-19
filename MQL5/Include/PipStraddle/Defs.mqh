//+------------------------------------------------------------------+
//|                                                         Defs.mqh |
//|              Shared enums, constants and helpers for PipStraddle |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_DEFS_MQH
#define PIPSTRADDLE_DEFS_MQH

#define PS_VERSION   "1.0.0"
#define PS_TAG       "PipStraddle"
#define PS_MAX_TP    15         // take profit ladder levels

//--- Where the protective stop sits relative to the trigger price.
enum ENUM_PS_SL_MODE
  {
   PS_SL_AT_ENTRY     = 0, // At entry (zero-risk, needs stops level 0)
   PS_SL_MIN_LEGAL    = 1, // At broker minimum legal distance
   PS_SL_FIXED_POINTS = 2  // Fixed distance in points
  };

//--- How the trade volume is derived.
enum ENUM_PS_LOT_MODE
  {
   PS_LOT_FIXED   = 0, // Fixed lot size
   PS_LOT_BALANCE = 1  // Lots per balance unit (compounding)
  };

//--- How positions are entered.
enum ENUM_PS_ENTRY_MODE
  {
   PS_ENTRY_PENDING = 0, // Continuous: stop orders above and below the market
   PS_ENTRY_CANDLE  = 1  // Once per candle: buy AND sell at market on the open
  };

enum ENUM_PS_LOG_LEVEL
  {
   PS_LOG_ERROR = 0, // Errors only
   PS_LOG_WARN  = 1, // Errors + warnings
   PS_LOG_INFO  = 2, // Normal
   PS_LOG_DEBUG = 3  // Verbose (every order action)
  };

//+------------------------------------------------------------------+
//| Human readable server return code.                               |
//+------------------------------------------------------------------+
string PsRetcodeText(const uint rc)
  {
   switch(rc)
     {
      case TRADE_RETCODE_REQUOTE:            return "REQUOTE";
      case TRADE_RETCODE_REJECT:             return "REJECT";
      case TRADE_RETCODE_CANCEL:             return "CANCEL";
      case TRADE_RETCODE_PLACED:             return "PLACED";
      case TRADE_RETCODE_DONE:               return "DONE";
      case TRADE_RETCODE_DONE_PARTIAL:       return "DONE_PARTIAL";
      case TRADE_RETCODE_ERROR:              return "ERROR";
      case TRADE_RETCODE_TIMEOUT:            return "TIMEOUT";
      case TRADE_RETCODE_INVALID:            return "INVALID_REQUEST";
      case TRADE_RETCODE_INVALID_VOLUME:     return "INVALID_VOLUME";
      case TRADE_RETCODE_INVALID_PRICE:      return "INVALID_PRICE";
      case TRADE_RETCODE_INVALID_STOPS:      return "INVALID_STOPS";
      case TRADE_RETCODE_TRADE_DISABLED:     return "TRADE_DISABLED";
      case TRADE_RETCODE_MARKET_CLOSED:      return "MARKET_CLOSED";
      case TRADE_RETCODE_NO_MONEY:           return "NO_MONEY";
      case TRADE_RETCODE_PRICE_CHANGED:      return "PRICE_CHANGED";
      case TRADE_RETCODE_PRICE_OFF:          return "PRICE_OFF";
      case TRADE_RETCODE_INVALID_EXPIRATION: return "INVALID_EXPIRATION";
      case TRADE_RETCODE_ORDER_CHANGED:      return "ORDER_CHANGED";
      case TRADE_RETCODE_TOO_MANY_REQUESTS:  return "TOO_MANY_REQUESTS";
      case TRADE_RETCODE_NO_CHANGES:         return "NO_CHANGES";
      case TRADE_RETCODE_SERVER_DISABLES_AT: return "SERVER_DISABLES_AUTOTRADING";
      case TRADE_RETCODE_CLIENT_DISABLES_AT: return "CLIENT_DISABLES_AUTOTRADING";
      case TRADE_RETCODE_LOCKED:             return "LOCKED";
      case TRADE_RETCODE_FROZEN:             return "FROZEN";
      case TRADE_RETCODE_INVALID_FILL:       return "INVALID_FILLING_MODE";
      case TRADE_RETCODE_CONNECTION:         return "NO_CONNECTION";
      case TRADE_RETCODE_ONLY_REAL:          return "ONLY_REAL_ACCOUNTS";
      case TRADE_RETCODE_LIMIT_ORDERS:       return "ORDER_LIMIT_REACHED";
      case TRADE_RETCODE_LIMIT_VOLUME:       return "VOLUME_LIMIT_REACHED";
      default:                               return "UNKNOWN(" + IntegerToString(rc) + ")";
     }
  }

//+------------------------------------------------------------------+
//| True when the order type is one of our two straddle legs.        |
//+------------------------------------------------------------------+
bool PsIsStraddleLeg(const ENUM_ORDER_TYPE t)
  {
   return(t == ORDER_TYPE_BUY_STOP || t == ORDER_TYPE_SELL_STOP);
  }

#endif // PIPSTRADDLE_DEFS_MQH
//+------------------------------------------------------------------+
