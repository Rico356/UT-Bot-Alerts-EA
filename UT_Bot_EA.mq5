//+------------------------------------------------------------------+
//|                                                   UT_Bot_EA.mq5  |
//|                        Converted from Pine Script "UT Bot Alerts" |
//|                                                                    |
//+------------------------------------------------------------------+
#property copyright   "UT Bot EA - Converted from Pine Script"
#property link        ""
#property version     "1.00"
#property description "UT Bot Expert Advisor based on ATR Trailing Stop"
#property description "Original Pine Script by @QuantNomad"

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\SymbolInfo.mqh>

//+------------------------------------------------------------------+
//| Input Parameters                                                   |
//+------------------------------------------------------------------+
input group "=== UT Bot Settings ==="
input double   InpKeyValue       = 1.0;       // Key Value (Sensitivity) - Higher = less sensitive
input int      InpATRPeriod      = 10;        // ATR Period
input bool     InpUseHeikinAshi  = false;     // Use Heikin Ashi Candles for signals

input group "=== Trade Settings ==="
input double   InpLotSize        = 0.1;       // Lot Size
input int      InpMagicNumber    = 12345;     // Magic Number
input int      InpSlippage       = 10;        // Max Slippage (points)
input bool     InpCloseOpposite  = true;      // Close opposite position on new signal

input group "=== Risk Management ==="
input double   InpStopLoss       = 0.0;       // Stop Loss in points (0 = disabled)
input double   InpTakeProfit     = 0.0;       // Take Profit in points (0 = disabled)
input bool     InpUseATRTrailing = true;      // Use ATR Trailing Stop as SL

input group "=== Time Filter ==="
input bool     InpUseTimeFilter  = false;     // Enable Time Filter
input int      InpStartHour      = 8;         // Start Hour (Server Time)
input int      InpEndHour        = 20;        // End Hour (Server Time)

//+------------------------------------------------------------------+
//| Global Variables                                                   |
//+------------------------------------------------------------------+
CTrade         trade;
CPositionInfo  posInfo;
CSymbolInfo    symInfo;

int            handleATR;           // ATR indicator handle
double         bufATR[];            // ATR buffer

double         xATRTrailingStop[];  // Trailing stop values (custom calculated)
int            pos[];               // Position state: 1=long, -1=short, 0=neutral

datetime       lastBarTime = 0;     // Track last processed bar
bool           isInitialized = false;

// Heikin Ashi variables
double         haClose[];
double         haOpen[];
double         haHigh[];
double         haLow[];

//+------------------------------------------------------------------+
//| Expert initialization function                                     |
//+------------------------------------------------------------------+
int OnInit()
{
   // Validate inputs
   if(InpKeyValue <= 0)
   {
      Print("Error: Key Value must be greater than 0");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpATRPeriod <= 0)
   {
      Print("Error: ATR Period must be greater than 0");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpLotSize <= 0)
   {
      Print("Error: Lot Size must be greater than 0");
      return INIT_PARAMETERS_INCORRECT;
   }

   // Initialize symbol info
   symInfo.Name(_Symbol);
   symInfo.Refresh();

   // Setup trade object
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippage);
   trade.SetTypeFilling(ORDER_FILLING_FOK);
   trade.SetMarginMode();

   // Create ATR indicator handle
   handleATR = iATR(_Symbol, PERIOD_CURRENT, InpATRPeriod);
   if(handleATR == INVALID_HANDLE)
   {
      Print("Error creating ATR indicator handle: ", GetLastError());
      return INIT_FAILED;
   }

   // Set array directions
   ArraySetAsSeries(bufATR, true);

   // Initialize custom arrays
   ArrayResize(xATRTrailingStop, 3);
   ArrayResize(pos, 3);
   ArrayInitialize(xATRTrailingStop, 0);
   ArrayInitialize(pos, 0);

   isInitialized = false;
   lastBarTime = 0;

   Print("UT Bot EA initialized successfully");
   Print("Key Value: ", InpKeyValue, " | ATR Period: ", InpATRPeriod,
         " | Heikin Ashi: ", (InpUseHeikinAshi ? "Yes" : "No"));

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                   |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(handleATR != INVALID_HANDLE)
      IndicatorRelease(handleATR);

   // Clean up chart objects
   ObjectsDeleteAll(0, "UTBot_");

   Print("UT Bot EA deinitialized. Reason: ", reason);
}

//+------------------------------------------------------------------+
//| Calculate Heikin Ashi Close                                        |
//+------------------------------------------------------------------+
double GetHAClose(int shift)
{
   double open  = iOpen(_Symbol, PERIOD_CURRENT, shift);
   double high  = iHigh(_Symbol, PERIOD_CURRENT, shift);
   double low   = iLow(_Symbol, PERIOD_CURRENT, shift);
   double close = iClose(_Symbol, PERIOD_CURRENT, shift);

   return (open + high + low + close) / 4.0;
}

//+------------------------------------------------------------------+
//| Get source price (regular or Heikin Ashi close)                   |
//+------------------------------------------------------------------+
double GetSourcePrice(int shift)
{
   if(InpUseHeikinAshi)
      return GetHAClose(shift);
   else
      return iClose(_Symbol, PERIOD_CURRENT, shift);
}

//+------------------------------------------------------------------+
//| Check if new bar has formed                                        |
//+------------------------------------------------------------------+
bool IsNewBar()
{
   datetime currentBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(currentBarTime != lastBarTime)
   {
      lastBarTime = currentBarTime;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Check time filter                                                  |
//+------------------------------------------------------------------+
bool IsWithinTradingHours()
{
   if(!InpUseTimeFilter)
      return true;

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);

   if(InpStartHour < InpEndHour)
      return (dt.hour >= InpStartHour && dt.hour < InpEndHour);
   else // Overnight session
      return (dt.hour >= InpStartHour || dt.hour < InpEndHour);
}

//+------------------------------------------------------------------+
//| Count positions by type                                            |
//+------------------------------------------------------------------+
int CountPositions(ENUM_POSITION_TYPE posType)
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i))
      {
         if(posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
         {
            if(posInfo.PositionType() == posType)
               count++;
         }
      }
   }
   return count;
}

//+------------------------------------------------------------------+
//| Close all positions of given type                                  |
//+------------------------------------------------------------------+
bool ClosePositions(ENUM_POSITION_TYPE posType)
{
   bool result = true;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i))
      {
         if(posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
         {
            if(posInfo.PositionType() == posType)
            {
               if(!trade.PositionClose(posInfo.Ticket()))
               {
                  Print("Error closing position #", posInfo.Ticket(), ": ", GetLastError());
                  result = false;
               }
            }
         }
      }
   }
   return result;
}

//+------------------------------------------------------------------+
//| Modify trailing stop for open positions                            |
//+------------------------------------------------------------------+
void UpdateTrailingStop(double trailingStopPrice)
{
   if(!InpUseATRTrailing)
      return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i))
      {
         if(posInfo.Symbol() != _Symbol || posInfo.Magic() != InpMagicNumber)
            continue;

         double newSL = NormalizeDouble(trailingStopPrice, _Digits);
         double currentSL = posInfo.StopLoss();
         double currentTP = posInfo.TakeProfit();

         if(posInfo.PositionType() == POSITION_TYPE_BUY)
         {
            // Only move SL up for buy positions
            if(newSL > currentSL || currentSL == 0)
            {
               // Ensure SL is below current price
               double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
               if(newSL < bid - symInfo.StopsLevel() * _Point)
               {
                  if(MathAbs(newSL - currentSL) > _Point) // Avoid unnecessary modifications
                     trade.PositionModify(posInfo.Ticket(), newSL, currentTP);
               }
            }
         }
         else if(posInfo.PositionType() == POSITION_TYPE_SELL)
         {
            // Only move SL down for sell positions
            if(newSL < currentSL || currentSL == 0)
            {
               // Ensure SL is above current price
               double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
               if(newSL > ask + symInfo.StopsLevel() * _Point)
               {
                  if(MathAbs(newSL - currentSL) > _Point)
                     trade.PositionModify(posInfo.Ticket(), newSL, currentTP);
               }
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Draw arrow on chart                                                |
//+------------------------------------------------------------------+
void DrawSignalArrow(string name, datetime time, double price, int arrowCode, color clr)
{
   ObjectCreate(0, name, OBJ_ARROW, 0, time, price);
   ObjectSetInteger(0, name, OBJPROP_ARROWCODE, arrowCode);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, 2);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
//| Draw trailing stop line on chart                                   |
//+------------------------------------------------------------------+
void DrawTrailingStopLine(datetime time1, double price1, datetime time2, double price2, color clr)
{
   string name = "UTBot_TSLine_" + TimeToString(time2);
   ObjectCreate(0, name, OBJ_TREND, 0, time1, price1, time2, price2);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, 2);
   ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_SOLID);
}

//+------------------------------------------------------------------+
//| Expert tick function                                               |
//+------------------------------------------------------------------+
void OnTick()
{
   // Only process on new bar completion
   if(!IsNewBar())
      return;

   // Refresh symbol info
   symInfo.Refresh();
   symInfo.RefreshRates();

   // We need enough bars for calculation
   int barsAvailable = Bars(_Symbol, PERIOD_CURRENT);
   if(barsAvailable < InpATRPeriod + 10)
   {
      Print("Not enough bars for calculation. Need at least ", InpATRPeriod + 10);
      return;
   }

   // Copy ATR values (we need at least 3 bars: [1], [2] for prev values)
   if(CopyBuffer(handleATR, 0, 1, 3, bufATR) < 3)
   {
      Print("Error copying ATR buffer: ", GetLastError());
      return;
   }

   // ================================================================
   // Core UT Bot Logic (calculated on completed bar [1])
   // ================================================================

   // Current and previous source prices (bar [1] is just-completed, [2] is before that)
   double src      = GetSourcePrice(1);  // Just completed bar
   double srcPrev  = GetSourcePrice(2);  // Bar before that

   // ATR and nLoss
   double xATR  = bufATR[0];           // ATR at bar [1]
   double nLoss = InpKeyValue * xATR;

   // Store previous trailing stop values
   double prevTrailingStop = xATRTrailingStop[0];
   int    prevPos          = pos[0];

   // ================================================================
   // Calculate ATR Trailing Stop
   // Pine Script logic translated:
   //
   // xATRTrailingStop := iff(src > nz(xATRTrailingStop[1], 0) and src[1] > nz(xATRTrailingStop[1], 0), 
   //                        max(nz(xATRTrailingStop[1]), src - nLoss),
   //   iff(src < nz(xATRTrailingStop[1], 0) and src[1] < nz(xATRTrailingStop[1], 0), 
   //                        min(nz(xATRTrailingStop[1]), src + nLoss), 
   //   iff(src > nz(xATRTrailingStop[1], 0), 
   //                        src - nLoss, 
   //                        src + nLoss)))
   // ================================================================

   double newTrailingStop = 0;

   if(src > prevTrailingStop && srcPrev > prevTrailingStop)
   {
      // Price above trailing stop - trailing stop moves up (support)
      newTrailingStop = MathMax(prevTrailingStop, src - nLoss);
   }
   else if(src < prevTrailingStop && srcPrev < prevTrailingStop)
   {
      // Price below trailing stop - trailing stop moves down (resistance)
      newTrailingStop = MathMin(prevTrailingStop, src + nLoss);
   }
   else if(src > prevTrailingStop)
   {
      // Price crossed above trailing stop
      newTrailingStop = src - nLoss;
   }
   else
   {
      // Price crossed below trailing stop
      newTrailingStop = src + nLoss;
   }

   // Update trailing stop array
   xATRTrailingStop[2] = xATRTrailingStop[1];
   xATRTrailingStop[1] = xATRTrailingStop[0];
   xATRTrailingStop[0] = newTrailingStop;

   // ================================================================
   // Calculate Position State
   // Pine Script logic:
   // pos := iff(src[1] < nz(xATRTrailingStop[1], 0) and src > nz(xATRTrailingStop[1], 0), 1,
   //    iff(src[1] > nz(xATRTrailingStop[1], 0) and src < nz(xATRTrailingStop[1], 0), -1, 
   //    nz(pos[1], 0)))
   //
   // Note: In pine, src[1] = previous src, xATRTrailingStop[1] = previous trailing stop
   // Here: srcPrev = previous src, prevTrailingStop = previous trailing stop
   // ================================================================

   int newPos = 0;

   if(srcPrev < prevTrailingStop && src > prevTrailingStop)
   {
      newPos = 1;   // Flipped to long
   }
   else if(srcPrev > prevTrailingStop && src < prevTrailingStop)
   {
      newPos = -1;  // Flipped to short
   }
   else
   {
      newPos = prevPos;  // No change
   }

   // Update position state array
   pos[2] = pos[1];
   pos[1] = pos[0];
   pos[0] = newPos;

   // ================================================================
   // EMA(src, 1) in Pine = src itself (EMA with period 1 = the value)
   // So crossover(ema, xATRTrailingStop) = src crosses above trailing stop
   // crossover(xATRTrailingStop, ema) = src crosses below trailing stop
   // ================================================================

   // Crossover detection
   // above = crossover(ema, xATRTrailingStop)
   //       = ema > xATRTrailingStop AND ema[1] <= xATRTrailingStop[1]
   //       = src > newTrailingStop AND srcPrev <= prevTrailingStop
   bool above = (src > newTrailingStop) && (srcPrev <= prevTrailingStop);

   // below = crossover(xATRTrailingStop, ema)
   //       = xATRTrailingStop > ema AND xATRTrailingStop[1] <= ema[1]
   //       = newTrailingStop > src AND prevTrailingStop <= srcPrev
   bool below = (newTrailingStop > src) && (prevTrailingStop <= srcPrev);

   // Buy and Sell signals
   bool buySignal  = (src > newTrailingStop) && above;
   bool sellSignal = (src < newTrailingStop) && below;

   // Bar coloring state (for information)
   bool barBuy  = (src > newTrailingStop);
   bool barSell = (src < newTrailingStop);

   // Skip initial bars until we have valid data
   if(!isInitialized)
   {
      isInitialized = true;
      Print("UT Bot EA: First bar processed, waiting for signals...");
      return;
   }

   // ================================================================
   // Visualization
   // ================================================================

   // Draw trailing stop line
   datetime time1 = iTime(_Symbol, PERIOD_CURRENT, 2);
   datetime time2 = iTime(_Symbol, PERIOD_CURRENT, 1);
   color tsColor = (newPos == 1) ? clrLime : (newPos == -1) ? clrRed : clrDodgerBlue;
   DrawTrailingStopLine(time1, prevTrailingStop, time2, newTrailingStop, tsColor);

   // Draw signal arrows
   if(buySignal)
   {
      string arrowName = "UTBot_Buy_" + TimeToString(time2);
      double arrowPrice = iLow(_Symbol, PERIOD_CURRENT, 1) - 10 * _Point;
      DrawSignalArrow(arrowName, time2, arrowPrice, 233, clrLime); // Up arrow
      Print(">>> BUY SIGNAL at ", TimeToString(time2), " | Price: ", src,
            " | TrailingStop: ", NormalizeDouble(newTrailingStop, _Digits));
   }
   if(sellSignal)
   {
      string arrowName = "UTBot_Sell_" + TimeToString(time2);
      double arrowPrice = iHigh(_Symbol, PERIOD_CURRENT, 1) + 10 * _Point;
      DrawSignalArrow(arrowName, time2, arrowPrice, 234, clrRed); // Down arrow
      Print(">>> SELL SIGNAL at ", TimeToString(time2), " | Price: ", src,
            " | TrailingStop: ", NormalizeDouble(newTrailingStop, _Digits));
   }

   // ================================================================
   // Trade Execution
   // ================================================================

   if(!IsWithinTradingHours())
      return;

   // Calculate SL/TP
   double slPoints = InpStopLoss * _Point;
   double tpPoints = InpTakeProfit * _Point;

   // BUY Signal
   if(buySignal)
   {
      // Close sell positions if configured
      if(InpCloseOpposite && CountPositions(POSITION_TYPE_SELL) > 0)
      {
         Print("Closing SELL positions due to BUY signal");
         ClosePositions(POSITION_TYPE_SELL);
      }

      // Open buy position if none exists
      if(CountPositions(POSITION_TYPE_BUY) == 0)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double sl  = 0;
         double tp  = 0;

         if(InpUseATRTrailing)
         {
            sl = NormalizeDouble(newTrailingStop, _Digits);
         }
         else if(InpStopLoss > 0)
         {
            sl = NormalizeDouble(ask - slPoints, _Digits);
         }

         if(InpTakeProfit > 0)
            tp = NormalizeDouble(ask + tpPoints, _Digits);

         if(!trade.Buy(InpLotSize, _Symbol, ask, sl, tp, "UT Bot Buy"))
         {
            Print("Error opening BUY: ", GetLastError(),
                  " | Ask: ", ask, " | SL: ", sl, " | TP: ", tp);
         }
         else
         {
            Print("BUY order opened at ", ask,
                  " | SL: ", sl, " | TP: ", tp,
                  " | Lot: ", InpLotSize);
         }
      }
   }

   // SELL Signal
   if(sellSignal)
   {
      // Close buy positions if configured
      if(InpCloseOpposite && CountPositions(POSITION_TYPE_BUY) > 0)
      {
         Print("Closing BUY positions due to SELL signal");
         ClosePositions(POSITION_TYPE_BUY);
      }

      // Open sell position if none exists
      if(CountPositions(POSITION_TYPE_SELL) == 0)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double sl  = 0;
         double tp  = 0;

         if(InpUseATRTrailing)
         {
            sl = NormalizeDouble(newTrailingStop, _Digits);
         }
         else if(InpStopLoss > 0)
         {
            sl = NormalizeDouble(bid + slPoints, _Digits);
         }

         if(InpTakeProfit > 0)
            tp = NormalizeDouble(bid - tpPoints, _Digits);

         if(!trade.Sell(InpLotSize, _Symbol, bid, sl, tp, "UT Bot Sell"))
         {
            Print("Error opening SELL: ", GetLastError(),
                  " | Bid: ", bid, " | SL: ", sl, " | TP: ", tp);
         }
         else
         {
            Print("SELL order opened at ", bid,
                  " | SL: ", sl, " | TP: ", tp,
                  " | Lot: ", InpLotSize);
         }
      }
   }

   // ================================================================
   // Update Trailing Stop for existing positions
   // ================================================================
   if(InpUseATRTrailing && !buySignal && !sellSignal)
   {
      UpdateTrailingStop(NormalizeDouble(newTrailingStop, _Digits));
   }

   // Log state for debugging
   if(buySignal || sellSignal)
   {
      Print("--- UT Bot State ---");
      Print("Source: ", NormalizeDouble(src, _Digits),
            " | ATR: ", NormalizeDouble(xATR, _Digits),
            " | nLoss: ", NormalizeDouble(nLoss, _Digits));
      Print("Trailing Stop: ", NormalizeDouble(newTrailingStop, _Digits),
            " | Position: ", newPos,
            " | BarBuy: ", barBuy, " | BarSell: ", barSell);
   }
}

//+------------------------------------------------------------------+
//| Trade transaction handler                                          |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      if(request.magic == InpMagicNumber || trans.order_state == ORDER_STATE_FILLED)
      {
         Print("Trade executed: Deal #", trans.deal,
               " | Order #", trans.order,
               " | Type: ", EnumToString(trans.deal_type),
               " | Volume: ", trans.volume,
               " | Price: ", trans.price);
      }
   }
}

//+------------------------------------------------------------------+
//| Tester event handler (for Strategy Tester)                         |
//+------------------------------------------------------------------+
double OnTester()
{
   // Return custom optimization criterion
   // You can modify this to optimize specific metrics
   double profit = TesterStatistics(STAT_PROFIT);
   double trades = TesterStatistics(STAT_TRADES);
   double profitFactor = TesterStatistics(STAT_PROFIT_FACTOR);

   if(trades < 10)
      return 0;

   return profitFactor;
}
//+------------------------------------------------------------------+
