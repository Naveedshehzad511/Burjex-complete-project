//+------------------------------------------------------------------+
//|  BTraderFeed.mq5  v9                                              |
//|  Pushes an MT5 client terminal's bid/ask to the B-Trader ingest  |
//|  endpoint over HTTPS, and repairs chart holes from MT5 history.  |
//|  NO Manager API — runs on ANY MT5 terminal logged into a broker. |
//|                                                                    |
//|  ── Live prices: never late ──────────────────────────────────    |
//|   Every poll sends the ticks that arrived since the last poll.    |
//|   If more are waiting than fit, the OLDER ones are skipped; a     |
//|   tick older than InpMaxTickAgeMs is never sent; and a failed     |
//|   POST is dropped, not retried. There is no queue, so a slow     |
//|   network costs a short pause, never a backlog.                   |
//|   (v6 queued every tick on disk and replayed them oldest-first;   |
//|   one slow spell grew a 33-minute backlog that market-data had to |
//|   reject as stale, and the chart lost an hour of candles.)        |
//|                                                                    |
//|  ── Candle repair ────────────────────────────────────────────    |
//|   On start: the last InpBackfillHours of CLOSED M1…D1 bars. Then  |
//|   every InpRepairEverySec: the last InpRepairWindowMin. Sent to   |
//|   /ingest/candles with "authoritative": MT5's own bar replaces    |
//|   the stored one for every CLOSED bucket, so a hole is filled and |
//|   a bar the server only saw part of (feed down mid-bar) is made   |
//|   whole — the chart matches MT5. The forming bar stays live.      |
//|   Only for a terminal that is ALSO this feed's tick source.       |
//|                                                                    |
//|  ── Trading sessions (v8) ──────────────────────────────────    |
//|   Every InpSessionsEverySec, and at once when the broker's UTC    |
//|   offset changes (DST), each symbol's trade sessions              |
//|   (SymbolInfoSessionTrade, broker server time) are converted to   |
//|   UTC and sent to /ingest/sessions. B-Trader opens and closes     |
//|   trading by them (weekend, daily breaks, holiday edits the       |
//|   broker makes to its sessions). A symbol whose trading is        |
//|   disabled, or that has no session, is sent as closed all week.   |
//|                                                                    |
//|  ── Live prices first (v9) ──────────────────────────────────    |
//|   WebRequest blocks the EA until the server answers. Up to v8 a   |
//|   candle-repair batch (up to 6000 bars) or the sessions list was  |
//|   posted in the same timer pass as the ticks, so live prices      |
//|   waited behind it. Now ticks always go first, and at most ONE    |
//|   background POST (sessions or one repair job) runs per           |
//|   InpBgEveryMs, never right after a slow tick POST.               |
//|   For zero interference run TWO copies on two charts: one with    |
//|   InpRole="ticks", one with InpRole="history". Each EA has its   |
//|   own thread in MT5, so history never delays a price.             |
//|   The 60 s stats line now shows how long tick POSTs take.         |
//|                                                                    |
//|  ── Terminal setup (REQUIRED) ─────────────────────────────────   |
//|   Tools > Options > Expert Advisors > tick "Allow WebRequest for   |
//|   listed URL" and add the InpFeedHost value. Attach the EA to ONE  |
//|   chart; it streams ALL configured symbols via a timer. Run only   |
//|   ONE "ticks" (or "all") copy per feed host; a second copy with   |
//|   InpRole="history" next to it is fine.                           |
//+------------------------------------------------------------------+
#property copyright "B-Trader"
#property version   "9.0"
#property strict

input string InpFeedHost          = "https://feed.burjexprime.net"; // must be allow-listed in the terminal
input string InpFeedToken         = "";     // Liquidity Provider feed token (or legacy MT5_FEED_TOKEN)
input string InpSymbols           = "";     // comma list e.g. "EURUSD,XAUUSD"; empty = all Market Watch symbols
input int    InpPollMs            = 50;     // how often to sample and send ticks (ms, min 20)
input int    InpMaxTickAgeMs      = 5000;   // never send a tick older than this (market-data would reject it)
input int    InpMaxTicksPerSymbol = 50;     // per poll; when more are waiting only the newest are sent
input int    InpHttpTimeoutMs     = 3000;   // per POST
input bool   InpRepairCandles     = true;   // send MT5 history so chart holes are filled
input int    InpBackfillHours     = 72;     // history sent once on start
input int    InpRepairEverySec    = 300;    // how often the recent window is re-sent
input int    InpRepairWindowMin   = 360;    // recent window re-sent each time (restart the EA for older holes)
input string InpStripSuffix       = "";     // optional LOCAL suffix strip (usually leave empty; map in B-Trader)
input bool   InpVerbose           = false;  // log each POST result
input int    InpSessionsEverySec  = 600;    // how often trade sessions are re-sent (also sent at once on a UTC offset change)
input string InpRole              = "all";  // all | ticks (live prices only) | history (candle repair + sessions only)
input int    InpBgEveryMs         = 1000;   // role "all": at most one background POST (repair / sessions) per this many ms
input int    InpSlowTickPostMs    = 300;    // role "all": skip background work in a pass whose tick POST took longer

// Timeframes market-data stores (W1 / MN are rolled up from D1 there).
const string          TF_CODE[]   = {"1m", "5m", "15m", "30m", "1h", "4h", "1d"};
const ENUM_TIMEFRAMES TF_PERIOD[] = {PERIOD_M1, PERIOD_M5, PERIOD_M15, PERIOD_M30, PERIOD_H1, PERIOD_H4, PERIOD_D1};
const int             TF_SEC[]    = {60, 300, 900, 1800, 3600, 14400, 86400};

string g_symbols[];
long   g_cursor[];      // time_msc of the newest tick already handled, per symbol
string g_tickUrl;
string g_candleUrl;
string g_sessionsUrl;
ulong  g_lastSessions;
ulong  g_lastOffsetCheck;
int    g_offsetSec;     // broker server time minus UTC

// Candle repair jobs (symbol index, timeframe index, bar count, attempts).
int    g_jobSym[];
int    g_jobTf[];
int    g_jobBars[];
int    g_jobTry[];
int    g_jobHead;
ulong  g_lastRepair;

// Which jobs this copy runs (InpRole).
bool   g_doTicks;
bool   g_doHistory;
ulong  g_lastBg;          // last background POST (repair / sessions)
ulong  g_lastTickPostMs;  // duration of the last tick POST

// Stats, logged once a minute.
long   g_ticksSent, g_ticksTooOld, g_backlogSkips, g_postsOk, g_postsFailed, g_barsSent;
long   g_tickPosts, g_tickPostMsSum, g_tickPostMsMax;
ulong  g_lastStats, g_lastErrorLog;

//+------------------------------------------------------------------+
int OnInit()
{
   if(StringLen(InpFeedToken) == 0)
   {
      Print("BTraderFeed: InpFeedToken is empty — paste the provider feed token from B-Trader admin.");
      return(INIT_FAILED);
   }
   string host = InpFeedHost;
   while(StringLen(host) > 0 && StringSubstr(host, StringLen(host) - 1) == "/")
      host = StringSubstr(host, 0, StringLen(host) - 1);
   string role = InpRole;
   StringToLower(role);
   StringTrimLeft(role);
   StringTrimRight(role);
   if(role != "all" && role != "ticks" && role != "history")
   {
      Print("BTraderFeed: InpRole must be all, ticks or history.");
      return(INIT_FAILED);
   }
   g_doTicks   = (role != "history");
   g_doHistory = (role != "ticks");
   g_lastBg = 0;
   g_lastTickPostMs = 0;

   g_tickUrl   = host + "/ingest";
   g_candleUrl = host + "/ingest/candles";
   g_sessionsUrl = host + "/ingest/sessions";

   // Build the symbol set.
   if(StringLen(InpSymbols) > 0)
   {
      string parts[];
      int n = StringSplit(InpSymbols, ',', parts);
      for(int i = 0; i < n; i++)
      {
         string s = parts[i];
         StringTrimLeft(s);
         StringTrimRight(s);
         if(StringLen(s) == 0) continue;
         SymbolSelect(s, true);   // ensure it streams into Market Watch
         AddSymbol(s);
      }
   }
   else
   {
      int total = SymbolsTotal(true); // Market Watch only
      for(int i = 0; i < total; i++) AddSymbol(SymbolName(i, true));
   }

   if(ArraySize(g_symbols) == 0)
   {
      Print("BTraderFeed: no symbols to stream (add symbols to Market Watch or set InpSymbols).");
      return(INIT_FAILED);
   }

   g_offsetSec = ServerOffsetSec();
   g_jobHead = 0;
   g_lastRepair = GetTickCount64();
   g_lastStats = GetTickCount64();
   if(g_doHistory && InpRepairCandles) EnqueueRepair(InpBackfillHours * 60);
   g_lastOffsetCheck = GetTickCount64();
   g_lastSessions = 0;
   if(g_doHistory) SendSessions();

   EventSetMillisecondTimer(MathMax(20, InpPollMs));
   PrintFormat("BTraderFeed v9 [%s]: %d symbol(s) -> %s (poll %d ms, server UTC offset %ds, candle repair %s)",
               role, ArraySize(g_symbols), g_tickUrl, MathMax(20, InpPollMs), g_offsetSec,
               (g_doHistory && InpRepairCandles) ? "on" : "off");
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   PrintFormat("BTraderFeed v9 stopped (reason %d).", reason);
}

//+------------------------------------------------------------------+
//|  One timer pass: send fresh ticks, then at most one repair job.   |
//|  (OnTick only fires for the chart symbol, so it is not used.)     |
//+------------------------------------------------------------------+
void OnTimer()
{
   CheckOffset();
   if(g_doTicks) SendTicks();
   if(g_doHistory) RunBackground();

   if(GetTickCount64() - g_lastStats >= 60000)
   {
      long avg = g_tickPosts > 0 ? g_tickPostMsSum / g_tickPosts : 0;
      PrintFormat("BTraderFeed v9: last 60s ticks_sent=%I64d too_old=%I64d backlog_skips=%I64d posts_ok=%I64d posts_failed=%I64d repair_bars=%I64d tick_post_ms avg=%I64d max=%I64d",
                  g_ticksSent, g_ticksTooOld, g_backlogSkips, g_postsOk, g_postsFailed, g_barsSent, avg, g_tickPostMsMax);
      g_ticksSent = g_ticksTooOld = g_backlogSkips = g_postsOk = g_postsFailed = g_barsSent = 0;
      g_tickPosts = g_tickPostMsSum = g_tickPostMsMax = 0;
      g_lastStats = GetTickCount64();
   }
}

//+------------------------------------------------------------------+
//|  Broker UTC offset (DST): checked once a minute in every role -   |
//|  tick times use it. No POST here.                                 |
//+------------------------------------------------------------------+
void CheckOffset()
{
   ulong nowT = GetTickCount64();
   if(nowT - g_lastOffsetCheck < 60000) return;
   g_lastOffsetCheck = nowT;
   int off = ServerOffsetSec();
   if(off != g_offsetSec)
   {
      PrintFormat("BTraderFeed v9: server UTC offset changed %ds -> %ds; re-sending trade sessions", g_offsetSec, off);
      g_offsetSec = off;
      g_lastSessions = 0;
   }
}

//+------------------------------------------------------------------+
//|  Sessions + candle repair. With role "all" these share the timer  |
//|  with the ticks, so at most ONE background POST per InpBgEveryMs, |
//|  and none in a pass whose tick POST was slow: a big repair batch  |
//|  must never hold up a live price.                                 |
//+------------------------------------------------------------------+
void RunBackground()
{
   ulong nowT = GetTickCount64();
   if(g_doTicks)
   {
      if(g_lastTickPostMs > (ulong)MathMax(0, InpSlowTickPostMs)) return;
      if(g_lastBg != 0 && nowT - g_lastBg < (ulong)MathMax(0, InpBgEveryMs)) return;
   }

   // Trade sessions: on a schedule, and at once when the broker's UTC offset changes (see CheckOffset).
   if(g_lastSessions == 0 || nowT - g_lastSessions >= (ulong)MathMax(60, InpSessionsEverySec) * 1000)
   {
      g_lastBg = GetTickCount64();
      SendSessions();
      return; // one background POST per pass
   }

   if(InpRepairCandles)
   {
      ulong now = GetTickCount64();
      if(JobsLeft() == 0 && now - g_lastRepair >= (ulong)InpRepairEverySec * 1000)
      {
         g_offsetSec = ServerOffsetSec();
         EnqueueRepair(InpRepairWindowMin);
         g_lastRepair = now;
      }
      // Always called: with no job left it only empties the finished job list (no POST).
      if(JobsLeft() > 0) g_lastBg = GetTickCount64();
      RunRepairJob();
   }
}

//+------------------------------------------------------------------+
//|  Ticks since the last poll, newest kept, stale ones never sent.   |
//+------------------------------------------------------------------+
void SendTicks()
{
   long   nowMs = (long)TimeTradeServer() * 1000;
   string batch = "";
   int    count = 0;
   int    n = ArraySize(g_symbols);

   for(int i = 0; i < n; i++)
   {
      if(g_cursor[i] <= 0)
      {
         // Start from "now": history is not replayed as live ticks.
         MqlTick cur;
         if(SymbolInfoTick(g_symbols[i], cur)) g_cursor[i] = (long)cur.time_msc;
         continue;
      }

      MqlTick ticks[];
      int got = CopyTicks(g_symbols[i], ticks, COPY_TICKS_INFO, (ulong)g_cursor[i] + 1, InpMaxTicksPerSymbol);
      if(got == InpMaxTicksPerSymbol)
      {
         // More are waiting than one poll may send: take the newest instead, skip the backlog.
         int newest = CopyTicks(g_symbols[i], ticks, COPY_TICKS_INFO, 0, InpMaxTicksPerSymbol);
         if(newest > 0) got = newest;
         g_backlogSkips++;
      }
      if(got <= 0) continue;

      int    digits = (int)SymbolInfoInteger(g_symbols[i], SYMBOL_DIGITS);
      string name   = MapName(g_symbols[i]);
      for(int k = 0; k < got; k++)
      {
         long msc = (long)ticks[k].time_msc;
         if(msc <= g_cursor[i]) continue;
         g_cursor[i] = msc;
         if(ticks[k].bid <= 0 || ticks[k].ask <= 0) continue;
         if(nowMs - msc > InpMaxTickAgeMs) { g_ticksTooOld++; continue; }

         string obj = "{\"symbol\":\"" + name + "\",\"bid\":" + DoubleToString(ticks[k].bid, digits) +
                      ",\"ask\":" + DoubleToString(ticks[k].ask, digits) +
                      ",\"ts\":" + IntegerToString(msc - (long)g_offsetSec * 1000) + "}";
         if(count > 0) batch += ",";
         batch += obj;
         count++;
      }
   }

   if(count == 0)
   {
      g_lastTickPostMs = 0; // nothing posted: background work may run
      return;
   }
   // A failed batch is dropped on purpose: by the next attempt these prices are old.
   ulong t0 = GetTickCount64();
   bool ok = Post(g_tickUrl, "{\"ticks\":[" + batch + "]}");
   g_lastTickPostMs = GetTickCount64() - t0;
   g_tickPosts++;
   g_tickPostMsSum += (long)g_lastTickPostMs;
   if((long)g_lastTickPostMs > g_tickPostMsMax) g_tickPostMsMax = (long)g_lastTickPostMs;
   if(ok) g_ticksSent += count;
}

//+------------------------------------------------------------------+
//|  Candle repair: closed MT5 bars, MT5 is the reference.            |
//+------------------------------------------------------------------+
void EnqueueRepair(const int minutes)
{
   int n = ArraySize(g_symbols);
   for(int i = 0; i < n; i++)
      for(int tf = 0; tf < ArraySize(TF_SEC); tf++)
      {
         int bars = (int)MathMin(6000, MathMax(3, (long)minutes * 60 / TF_SEC[tf] + 1));
         AddJob(i, tf, bars, 0);
      }
}

void AddJob(const int sym, const int tf, const int bars, const int attempts)
{
   int j = ArraySize(g_jobSym);
   ArrayResize(g_jobSym, j + 1);
   ArrayResize(g_jobTf, j + 1);
   ArrayResize(g_jobBars, j + 1);
   ArrayResize(g_jobTry, j + 1);
   g_jobSym[j] = sym;
   g_jobTf[j] = tf;
   g_jobBars[j] = bars;
   g_jobTry[j] = attempts;
}

int JobsLeft()
{
   return ArraySize(g_jobSym) - g_jobHead;
}

void RunRepairJob()
{
   if(JobsLeft() <= 0)
   {
      if(g_jobHead > 0)
      {
         ArrayResize(g_jobSym, 0);
         ArrayResize(g_jobTf, 0);
         ArrayResize(g_jobBars, 0);
         ArrayResize(g_jobTry, 0);
         g_jobHead = 0;
      }
      return;
   }
   int sym = g_jobSym[g_jobHead], tf = g_jobTf[g_jobHead], bars = g_jobBars[g_jobHead], tries = g_jobTry[g_jobHead];
   g_jobHead++;

   MqlRates rates[];
   // Start at 1: the forming bar belongs to market-data's live engine.
   int got = CopyRates(g_symbols[sym], TF_PERIOD[tf], 1, bars, rates);
   if(got <= 0)
   {
      // History may still be downloading; try again later in this pass.
      if(tries < 3) AddJob(sym, tf, bars, tries + 1);
      return;
   }

   int    digits = (int)SymbolInfoInteger(g_symbols[sym], SYMBOL_DIGITS);
   string body = "";
   int    count = 0;
   for(int k = 0; k < got; k++)
   {
      long t = (long)rates[k].time - g_offsetSec;
      // A bar that does not sit on market-data's UTC grid (H4 / D1 of a non-UTC broker) is skipped.
      if(t % TF_SEC[tf] != 0) continue;
      if(count > 0) body += ",";
      body += "{\"t\":" + IntegerToString(t) +
              ",\"o\":" + DoubleToString(rates[k].open, digits) +
              ",\"h\":" + DoubleToString(rates[k].high, digits) +
              ",\"l\":" + DoubleToString(rates[k].low, digits) +
              ",\"c\":" + DoubleToString(rates[k].close, digits) +
              ",\"v\":" + IntegerToString((long)rates[k].tick_volume) + "}";
      count++;
   }
   if(count == 0) return;
   if(Post(g_candleUrl, "{\"symbol\":\"" + MapName(g_symbols[sym]) + "\",\"tf\":\"" + TF_CODE[tf] +
                        "\",\"authoritative\":true,\"bars\":[" + body + "]}"))
      g_barsSent += count;
}

//+------------------------------------------------------------------+
//|  Trade sessions in UTC: {day 0=Sun..6, open "HH:MM", close        |
//|  "HH:MM" or "24:00"}; a window crossing UTC midnight is split.     |
//+------------------------------------------------------------------+
string Hhmm(const int mins)
{
   return StringFormat("%02d:%02d", mins / 60, mins % 60);
}

string SymbolSessionsJson(const string sym)
{
   const int WEEK = 7 * 1440;
   string out = "";
   int count = 0;
   long mode = SymbolInfoInteger(sym, SYMBOL_TRADE_MODE);
   if(mode != SYMBOL_TRADE_MODE_DISABLED)
   {
      for(int d = 0; d < 7; d++)
      {
         for(uint k = 0; k < 16; k++)
         {
            datetime from, to;
            if(!SymbolInfoSessionTrade(sym, (ENUM_DAY_OF_WEEK)d, k, from, to)) break;
            int f = (int)((long)from / 60), t = (int)((long)to / 60);
            if(t < f) t += 1440; // a session that ends on the next day
            int len = t - f;
            if(len <= 0) continue;
            if(len > WEEK) len = WEEK;
            int start = ((d * 1440 + f - g_offsetSec / 60) % WEEK + WEEK) % WEEK;
            int end = start + len;
            while(start < end)
            {
               int day = start / 1440;
               int dayEnd = (day + 1) * 1440;
               int pieceEnd = MathMin(end, dayEnd);
               if(count > 0) out += ",";
               out += "{\"day\":" + IntegerToString(day % 7) + ",\"open\":\"" + Hhmm(start % 1440) +
                      "\",\"close\":\"" + (pieceEnd == dayEnd ? "24:00" : Hhmm(pieceEnd % 1440)) + "\"}";
               count++;
               start = pieceEnd;
            }
         }
      }
   }
   // Disabled, or no session at all: closed all week (a window that never matches).
   if(count == 0) out = "{\"day\":0,\"open\":\"00:00\",\"close\":\"00:00\"}";
   return "[" + out + "]";
}

void SendSessions()
{
   g_lastSessions = GetTickCount64();
   if(g_lastSessions == 0) g_lastSessions = 1;
   string body = "";
   int n = ArraySize(g_symbols);
   for(int i = 0; i < n; i++)
   {
      if(i > 0) body += ",";
      body += "{\"symbol\":\"" + MapName(g_symbols[i]) + "\",\"sessions\":" + SymbolSessionsJson(g_symbols[i]) + "}";
   }
   if(n == 0) return;
   if(Post(g_sessionsUrl, "{\"offsetSec\":" + IntegerToString(g_offsetSec) + ",\"symbols\":[" + body + "]}"))
   {
      if(InpVerbose) PrintFormat("BTraderFeed v9: trade sessions sent for %d symbol(s)", n);
   }
   else
      g_lastSessions = GetTickCount64() - (ulong)MathMax(60, InpSessionsEverySec) * 1000 + 60000; // retry in about a minute
}

//+------------------------------------------------------------------+
//|  POST JSON; errors are logged at most every 30 s.                 |
//+------------------------------------------------------------------+
bool Post(const string url, const string body)
{
   char   data[];
   char   result[];
   string rheaders;
   StringToCharArray(body, data, 0, StringLen(body), CP_UTF8); // ASCII JSON -> exact bytes, no null
   string headers = "X-Feed-Token: " + InpFeedToken + "\r\nContent-Type: application/json\r\n";

   ResetLastError();
   int code = WebRequest("POST", url, headers, InpHttpTimeoutMs, data, result, rheaders);
   if(code == 200)
   {
      g_postsOk++;
      if(InpVerbose) Print("BTraderFeed: posted -> ", CharArrayToString(result));
      return true;
   }

   g_postsFailed++;
   int err = GetLastError();
   if(GetTickCount64() - g_lastErrorLog >= 30000)
   {
      g_lastErrorLog = GetTickCount64();
      if(code == -1 && (err == 4014 || err == 4060)) // 4014 = MQL5 URL-not-allowed; 4060 = legacy MQL4 code
         Print("BTraderFeed: WebRequest blocked (err=", err, ") — add ", InpFeedHost,
               " under Tools>Options>Expert Advisors>\"Allow WebRequest for listed URL\" (tick the box).");
      else if(code == -1)
         PrintFormat("BTraderFeed: WebRequest failed err=%d (%s)", err, url);
      else
         PrintFormat("BTraderFeed: HTTP %d from %s: %s", code, url, ShortReply(CharArrayToString(result)));
   }
   return false;
}

//+------------------------------------------------------------------+
//|  One log line for an error reply: an HTML page (Cloudflare 502)  |
//|  becomes its <title>, anything else is cut to 200 characters.    |
//+------------------------------------------------------------------+
string ShortReply(string text)
{
   int t = StringFind(text, "<title>");
   if(t >= 0)
   {
      int e = StringFind(text, "</title>", t);
      if(e > t) text = StringSubstr(text, t + 7, e - t - 7);
   }
   StringReplace(text, "\r", " ");
   StringReplace(text, "\n", " ");
   StringTrimLeft(text);
   StringTrimRight(text);
   return StringLen(text) > 200 ? StringSubstr(text, 0, 200) + "..." : text;
}

//+------------------------------------------------------------------+
//|  Broker server time minus UTC, rounded to 30 minutes.             |
//+------------------------------------------------------------------+
int ServerOffsetSec()
{
   long diff = (long)(TimeTradeServer() - TimeGMT());
   return (int)(MathRound(diff / 1800.0) * 1800);
}

//+------------------------------------------------------------------+
void AddSymbol(string s)
{
   int i = ArraySize(g_symbols);
   ArrayResize(g_symbols, i + 1);
   ArrayResize(g_cursor, i + 1);
   g_symbols[i] = s;
   g_cursor[i] = 0;
}

//+------------------------------------------------------------------+
//|  Optional local suffix strip. Prefer leaving this empty and       |
//|  mapping on the B-Trader provider (handles suffix + rename).      |
//+------------------------------------------------------------------+
string MapName(string s)
{
   if(StringLen(InpStripSuffix) > 0)
   {
      int sl = StringLen(InpStripSuffix);
      int l  = StringLen(s);
      if(l > sl && StringSubstr(s, l - sl) == InpStripSuffix) return StringSubstr(s, 0, l - sl);
   }
   return s;
}
//+------------------------------------------------------------------+
