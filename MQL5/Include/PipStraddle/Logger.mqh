//+------------------------------------------------------------------+
//|                                                       Logger.mqh |
//|   Level filtered logging to the Experts journal and an optional  |
//|   plain text file under MQL5/Files.                              |
//+------------------------------------------------------------------+
#ifndef PIPSTRADDLE_LOGGER_MQH
#define PIPSTRADDLE_LOGGER_MQH

#include "Defs.mqh"

class CLogger
  {
private:
   ENUM_PS_LOG_LEVEL m_level;
   int               m_handle;
   string            m_prefix;

   void              Emit(const string tag, const string msg)
     {
      string line = TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS)
                    + " [" + tag + "] " + m_prefix + msg;
      Print(line);
      if(m_handle != INVALID_HANDLE)
        {
         FileWrite(m_handle, line);
         FileFlush(m_handle);
        }
     }

public:
                     CLogger(void) : m_level(PS_LOG_INFO), m_handle(INVALID_HANDLE), m_prefix("") {}
                    ~CLogger(void) { Close(); }

   void              Init(const ENUM_PS_LOG_LEVEL level, const string prefix, const bool toFile)
     {
      m_level  = level;
      m_prefix = (prefix == "" ? "" : prefix + ": ");
      if(toFile)
        {
         string name = PS_TAG + "_" + _Symbol + "_"
                       + IntegerToString((int)AccountInfoInteger(ACCOUNT_LOGIN)) + ".log";
         m_handle = FileOpen(name, FILE_WRITE | FILE_TXT | FILE_ANSI);
         if(m_handle == INVALID_HANDLE)
            Print("[WARN] ", PS_TAG, ": could not open log file ", name,
                  " err=", GetLastError());
        }
     }

   void              Close(void)
     {
      if(m_handle != INVALID_HANDLE)
        {
         FileClose(m_handle);
         m_handle = INVALID_HANDLE;
        }
     }

   void              Error(const string m) { if(m_level >= PS_LOG_ERROR) Emit("ERROR", m); }
   void              Warn (const string m) { if(m_level >= PS_LOG_WARN ) Emit("WARN ", m); }
   void              Info (const string m) { if(m_level >= PS_LOG_INFO ) Emit("INFO ", m); }
   void              Debug(const string m) { if(m_level >= PS_LOG_DEBUG) Emit("DEBUG", m); }

   //--- Always printed, used for the preflight report and the final summary.
   void              Raw(const string m)
     {
      Print(m);
      if(m_handle != INVALID_HANDLE) { FileWrite(m_handle, m); FileFlush(m_handle); }
     }
  };

#endif // PIPSTRADDLE_LOGGER_MQH
//+------------------------------------------------------------------+
