//+------------------------------------------------------------------+
//|                    XAU_Momentum_EA.mq5                            |
//|                Expert Advisor for XAUUSD Trading                  |
//+------------------------------------------------------------------+
#property copyright "XAU Momentum EA"
#property link      "https://github.com"
#property version   "1.00"
#property strict
#property description "XAU Momentum EA Pro v1.0"

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\SymbolInfo.mqh>
#include <Trade\DealInfo.mqh>

#include "..\Include\MoneyManager.mqh"
#include "..\Include\ATRManager.mqh"
#include "..\Include\TradeManager.mqh"
#include "..\Include\Dashboard.mqh"
#include "..\Include\Logger.mqh"
#include "..\Include\NewsFilter.mqh"
#include "..\Include\Statistics.mqh"

//--- Input Parameters
input group "=== Indicator Parameters ==="
input int RSI_Period = 14;
input int EMA_Period = 9;
input int WMA_Period = 45;
input int ATR_Period = 14;
input double ATR_Min = 10;

input group "=== Risk Management ==="
input double Risk_Percent = 1.0;
input double SL_Multiplier = 1.5;
input double TP_Multiplier = 2.5;
input double Trail_ATR_Multiplier = 1.2;
input int Confirm_Bars = 2;
input double Exit_Threshold = 5.0;

input group "=== Trading Settings ==="
input int Max_Open_Orders = 2;
input int Consecutive_Loss_Limit = 3;
input double Daily_Loss_Limit = 10.0;
input bool Enable_News_Filter = true;
input int News_Minutes_Before = 30;
input int News_Minutes_After = 30;

input group "=== Money Management ==="
input double Account_Balance = 10000;

//--- Global Variables
CMoneyManager g_money_manager;
CATRManager g_atr_manager;
CTradeManager g_trade_manager;
CDashboard g_dashboard;
CLogger g_logger;
CNewsFilter g_news_filter;
CStatistics g_statistics;

int g_indicator_handle = INVALID_HANDLE;
int g_trend_handle = INVALID_HANDLE;

double g_rsi_buffer[];
double g_ema_rsi_buffer[];
double g_wma_rsi_buffer[];
double g_buy_signal_buffer[];
double g_sell_signal_buffer[];

bool g_buy_setup = false;
bool g_sell_setup = false;
int g_confirm_bars_buy = 0;
int g_confirm_bars_sell = 0;

datetime g_last_bar_time = 0;
ulong g_magic_number = 123456789;

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   //--- Set Magic Number
   g_trade_manager.SetMagic(g_magic_number);

   //--- Initialize ATR Manager
   if(!g_atr_manager.Init(ATR_Period, ATR_Min))
   {
      Print("Failed to initialize ATR Manager");
      return INIT_FAILED;
   }

   //--- Initialize Money Manager
   g_money_manager.SetRiskPercent(Risk_Percent);
   g_money_manager.SetBalance(AccountInfoDouble(ACCOUNT_BALANCE));
   g_money_manager.SetTickValue(SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE));
   g_money_manager.SetTickSize(SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE));
   g_money_manager.SetVolumeStep(SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP));

   //--- Initialize Indicator Handle
   g_indicator_handle = iCustom(_Symbol, PERIOD_M15, "XAU_Momentum_Filter", 
                                 RSI_Period, EMA_Period, WMA_Period);
   if(g_indicator_handle == INVALID_HANDLE)
   {
      Print("Failed to create XAU_Momentum_Filter indicator");
      return INIT_FAILED;
   }

   //--- Initialize Trend Filter (EMA200 on H1)
   g_trend_handle = iMA(_Symbol, PERIOD_H1, 200, 0, MODE_EMA, PRICE_CLOSE);
   if(g_trend_handle == INVALID_HANDLE)
   {
      Print("Failed to create EMA200 trend filter");
      return INIT_FAILED;
   }

   //--- Set array buffers
   ArraySetAsSeries(g_rsi_buffer, true);
   ArraySetAsSeries(g_ema_rsi_buffer, true);
   ArraySetAsSeries(g_wma_rsi_buffer, true);
   ArraySetAsSeries(g_buy_signal_buffer, true);
   ArraySetAsSeries(g_sell_signal_buffer, true);

   //--- Initialize Logger
   g_logger.Init("TradeLog.csv");

   //--- Initialize News Filter
   g_news_filter.SetNewsFilter(Enable_News_Filter, News_Minutes_Before, News_Minutes_After);

   //--- Initialize Statistics
   g_statistics.SetDailyLossLimit(Daily_Loss_Limit);

   //--- Initialize Dashboard
   g_dashboard.SetFont("Arial", 9, clrWhite, clrDarkSlateGray);
   g_dashboard.SetPosition(10, 20);

   //--- Log EA start
   Print("=== XAU Momentum EA Started ===");
   Print("Symbol: ", _Symbol, " | Timeframe: ", _Period);
   Print("Magic Number: ", g_magic_number);

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   //--- Release indicator handles
   if(g_indicator_handle != INVALID_HANDLE)
      IndicatorRelease(g_indicator_handle);

   if(g_trend_handle != INVALID_HANDLE)
      IndicatorRelease(g_trend_handle);

   //--- Close logger
   g_logger.Deinit();

   //--- Log EA stop
   Print("=== XAU Momentum EA Stopped ===");
   Print("Reason Code: ", reason);
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   //--- Check if new bar on M15
   if(g_last_bar_time == iTime(_Symbol, PERIOD_M15, 0))
      return;

   g_last_bar_time = iTime(_Symbol, PERIOD_M15, 0);

   //--- Update ATR
   if(!g_atr_manager.Update())
   {
      Print("Error updating ATR");
      return;
   }

   double current_atr = g_atr_manager.GetATR();
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);

   //--- Update Money Manager
   g_money_manager.SetBalance(balance);
   g_money_manager.SetATR(current_atr);

   //--- Reset daily statistics
   g_statistics.ResetDaily();

   //--- Check if trading is allowed
   if(!g_statistics.IsTradingAllowed())
   {
      Print("Trading is stopped due to risk limits");
      return;
   }

   //--- Check news filter
   if(g_news_filter.IsNewsTime())
   {
      Print("News filter active - no trading");
      return;
   }

   //--- Copy indicator buffers
   if(CopyBuffer(g_indicator_handle, 0, 0, 3, g_rsi_buffer) < 3)
      return;
   if(CopyBuffer(g_indicator_handle, 1, 0, 3, g_ema_rsi_buffer) < 3)
      return;
   if(CopyBuffer(g_indicator_handle, 2, 0, 3, g_wma_rsi_buffer) < 3)
      return;
   if(CopyBuffer(g_indicator_handle, 3, 0, 3, g_buy_signal_buffer) < 3)
      return;
   if(CopyBuffer(g_indicator_handle, 4, 0, 3, g_sell_signal_buffer) < 3)
      return;

   //--- Copy trend filter
   double ema200_h1[];
   ArraySetAsSeries(ema200_h1, true);
   if(CopyBuffer(g_trend_handle, 0, 0, 1, ema200_h1) < 1)
      return;

   //--- Get current price
   double close_h1 = iClose(_Symbol, PERIOD_H1, 0);
   double ema200 = ema200_h1[0];

   //--- Get indicator values
   double rsi = g_rsi_buffer[0];
   double ema_rsi = g_ema_rsi_buffer[0];
   double wma_rsi = g_wma_rsi_buffer[0];
   double rsi_prev = g_rsi_buffer[1];
   double ema_rsi_prev = g_ema_rsi_buffer[1];
   double wma_rsi_prev = g_wma_rsi_buffer[1];

   //--- Check ATR filter
   if(!g_atr_manager.IsATRValid())
   {
      Print("ATR is below minimum threshold");
      return;
   }

   //--- Update open trades
   g_trade_manager.UpdateOpenTrades();

   //--- Check for BUY Setup (EMA9 > WMA45)
   if(!g_buy_setup && ema_rsi > wma_rsi && ema_rsi_prev <= wma_rsi_prev)
   {
      g_buy_setup = true;
      Print("BUY Setup formed at ", TimeToString(TimeCurrent()));
   }

   //--- Check for BUY Trigger (EMA9 > RSI after setup)
   if(g_buy_setup && close_h1 > ema200 && 
      ema_rsi > rsi && ema_rsi_prev <= rsi_prev &&
      g_trade_manager.GetOpenOrderCount() < Max_Open_Orders)
   {
      double sl = current_atr * SL_Multiplier;
      double tp = current_atr * TP_Multiplier;
      double lot = g_money_manager.CalculateLot();

      if(lot > 0)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(g_trade_manager.OpenBuy(bid, bid - sl, bid + tp, lot, "BUY Signal"))
         {
            g_buy_setup = false;
            g_confirm_bars_buy = 0;
         }
      }
   }

   //--- Check for SELL Setup (EMA9 < WMA45)
   if(!g_sell_setup && ema_rsi < wma_rsi && ema_rsi_prev >= wma_rsi_prev)
   {
      g_sell_setup = true;
      Print("SELL Setup formed at ", TimeToString(TimeCurrent()));
   }

   //--- Check for SELL Trigger (EMA9 < RSI after setup)
   if(g_sell_setup && close_h1 < ema200 &&
      ema_rsi < rsi && ema_rsi_prev >= rsi_prev &&
      g_trade_manager.GetOpenOrderCount() < Max_Open_Orders)
   {
      double sl = current_atr * SL_Multiplier;
      double tp = current_atr * TP_Multiplier;
      double lot = g_money_manager.CalculateLot();

      if(lot > 0)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         if(g_trade_manager.OpenSell(ask, ask + sl, ask - tp, lot, "SELL Signal"))
         {
            g_sell_setup = false;
            g_confirm_bars_sell = 0;
         }
      }
   }

   //--- Check for exit conditions
   CheckExitConditions(rsi, ema_rsi);

   //--- Update trailing stop
   UpdateTrailingStops(current_atr);

   //--- Update break even
   UpdateBreakEven();

   //--- Draw Dashboard
   int spread = (int)(SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID)) / SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double floating = equity - balance;
   double today_profit = 0; // TODO: Calculate
   double winrate = g_statistics.GetWinrate();
   double drawdown = 0; // TODO: Calculate

   g_dashboard.DrawDashboard(close_h1, current_atr, rsi, ema_rsi, wma_rsi, 
                             spread, balance, equity, floating, lot, today_profit, 
                             winrate, drawdown, "Active", g_magic_number);
}

//+------------------------------------------------------------------+
//| Check Exit Conditions                                            |
//+------------------------------------------------------------------+
void CheckExitConditions(double rsi, double ema_rsi)
{
   for(int i = 0; i < g_trade_manager.GetOpenOrderCount(); i++)
   {
      TradeInfo *trade = g_trade_manager.GetTradeInfo(i);
      if(trade == NULL)
         continue;

      if(trade->type == 0) // BUY
      {
         // Check if EMA9 crosses below RSI
         if(ema_rsi < rsi)
         {
            g_confirm_bars_buy++;

            // Check distance
            double distance = MathAbs(ema_rsi - rsi);
            if(g_confirm_bars_buy >= Confirm_Bars && distance > Exit_Threshold)
            {
               g_trade_manager.CloseTrade(trade->ticket, "Exit - EMA9 below RSI");
               g_confirm_bars_buy = 0;
            }
         }
         else
         {
            g_confirm_bars_buy = 0;
         }
      }
      else // SELL
      {
         // Check if EMA9 crosses above RSI
         if(ema_rsi > rsi)
         {
            g_confirm_bars_sell++;

            // Check distance
            double distance = MathAbs(ema_rsi - rsi);
            if(g_confirm_bars_sell >= Confirm_Bars && distance > Exit_Threshold)
            {
               g_trade_manager.CloseTrade(trade->ticket, "Exit - EMA9 above RSI");
               g_confirm_bars_sell = 0;
            }
         }
         else
         {
            g_confirm_bars_sell = 0;
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Update Trailing Stops                                            |
//+------------------------------------------------------------------+
void UpdateTrailingStops(double current_atr)
{
   double trail_stop = current_atr * Trail_ATR_Multiplier;

   for(int i = 0; i < g_trade_manager.GetOpenOrderCount(); i++)
   {
      TradeInfo *trade = g_trade_manager.GetTradeInfo(i);
      if(trade == NULL)
         continue;

      CPositionInfo pos;
      if(!pos.SelectByTicket(trade->ticket))
         continue;

      if(trade->type == 0) // BUY
      {
         double new_sl = pos.PriceOpen() + trail_stop;
         if(pos.StopLoss() < new_sl)
            g_trade_manager.UpdateTrailingStop(trade->ticket, new_sl);
      }
      else // SELL
      {
         double new_sl = pos.PriceOpen() - trail_stop;
         if(pos.StopLoss() > new_sl)
            g_trade_manager.UpdateTrailingStop(trade->ticket, new_sl);
      }
   }
}

//+------------------------------------------------------------------+
//| Update Break Even                                                |
//+------------------------------------------------------------------+
void UpdateBreakEven(void)
{
   for(int i = 0; i < g_trade_manager.GetOpenOrderCount(); i++)
   {
      TradeInfo *trade = g_trade_manager.GetTradeInfo(i);
      if(trade == NULL)
         continue;

      double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
      g_trade_manager.UpdateBreakEven(trade->ticket, trade->entry_price, spread);
   }
}
