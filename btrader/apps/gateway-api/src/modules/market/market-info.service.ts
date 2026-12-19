import { Injectable, Logger, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import {
  CalendarEventDto,
  FeedDto,
  NEWS_MARKETS,
  NewsItemDto,
  NewsMarket,
  parseCalendar,
  parseNews,
} from './market-info.logic';

/** How often the server reads TradingView again. Clients never trigger a fetch: they get the stored copy. */
const REFRESH_MS = 60 * 60 * 1000;
/** After a failed read, try again sooner than the hour (the last good copy is served meanwhile). */
const RETRY_MS = 5 * 60 * 1000;
const FETCH_TIMEOUT_MS = 15_000;

/** The Forex majors' countries, Medium and High impact - the same choice the app's calendar widget had. */
const CALENDAR_COUNTRIES = 'US,EU,JP,GB,AU,CA,CH,NZ';
const CALENDAR_MIN_IMPORTANCE = 0;

const HEADERS: Record<string, string> = {
  Accept: 'application/json',
  Origin: 'https://www.tradingview.com',
  Referer: 'https://www.tradingview.com/',
  'User-Agent': 'Mozilla/5.0 (compatible; market-info/1.0)',
};

function newsUrls(market: NewsMarket): string[] {
  const m = market === 'stocks' ? 'stock' : market;
  const mediator = new URL('https://news-mediator.tradingview.com/news-flow/v2/news');
  mediator.searchParams.append('filter', 'lang:en');
  if (m !== 'all') mediator.searchParams.append('filter', `market:${m}`);
  mediator.searchParams.set('client', 'landing');
  mediator.searchParams.set('streaming', 'false');
  const headlines = new URL('https://news-headlines.tradingview.com/v2/headlines');
  headlines.searchParams.set('client', 'web');
  headlines.searchParams.set('lang', 'en');
  if (m !== 'all') headlines.searchParams.set('category', m);
  return [mediator.toString(), headlines.toString()];
}

function calendarUrl(now: number): string {
  const day = 86_400_000;
  const from = new Date(Math.floor(now / day) * day - day); // yesterday 00:00 UTC
  const to = new Date(from.getTime() + 9 * day); // a week ahead
  const u = new URL('https://economic-calendar.tradingview.com/events');
  u.searchParams.set('from', from.toISOString());
  u.searchParams.set('to', to.toISOString());
  u.searchParams.set('countries', CALENDAR_COUNTRIES);
  u.searchParams.set('minImportance', String(CALENDAR_MIN_IMPORTANCE));
  return u.toString();
}

/**
 * Home -> "News & Events" served from the platform itself.
 *
 * The server reads TradingView's headlines and economic calendar once an hour and keeps the answer in memory;
 * every client is answered from that copy at once, so the app never waits on TradingView. A failed read keeps the
 * last good copy (and retries in 5 minutes). Set MARKET_INFO_DISABLED=1 to switch the reads off; the app then
 * falls back to TradingView's own widgets.
 */
@Injectable()
export class MarketInfoService implements OnModuleInit, OnModuleDestroy {
  private readonly log = new Logger('MarketInfo');
  private readonly news = new Map<NewsMarket, FeedDto<NewsItemDto>>();
  private calendar: FeedDto<CalendarEventDto> = { asOf: 0, source: 'TradingView', items: [] };
  private timer?: NodeJS.Timeout;
  private stopped = false;

  onModuleInit() {
    if (process.env.MARKET_INFO_DISABLED === '1') {
      this.log.log('disabled (MARKET_INFO_DISABLED=1)');
      return;
    }
    // Not awaited: the server starts at once; the first copy arrives a few seconds later.
    void this.refresh();
  }

  onModuleDestroy() {
    this.stopped = true;
    if (this.timer) clearTimeout(this.timer);
  }

  newsFor(market: NewsMarket): FeedDto<NewsItemDto> {
    return this.news.get(market) ?? { asOf: 0, source: 'TradingView', items: [] };
  }

  calendarFeed(): FeedDto<CalendarEventDto> {
    return this.calendar;
  }

  private schedule(ms: number) {
    if (this.stopped) return;
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.refresh(), ms);
    this.timer.unref?.();
  }

  private async getJson(url: string): Promise<unknown> {
    const res = await fetch(url, { headers: HEADERS, signal: AbortSignal.timeout(FETCH_TIMEOUT_MS) });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }

  private async refresh() {
    let allOk = true;
    for (const market of NEWS_MARKETS) {
      let items: NewsItemDto[] = [];
      for (const url of newsUrls(market)) {
        try {
          items = parseNews(await this.getJson(url));
          if (items.length) break;
        } catch (e) {
          this.log.warn(`news ${market}: ${(e as Error).message} (${new URL(url).host})`);
        }
      }
      if (items.length) this.news.set(market, { asOf: Date.now(), source: 'TradingView', items });
      else allOk = false;
    }
    try {
      const items = parseCalendar(await this.getJson(calendarUrl(Date.now())));
      if (items.length) this.calendar = { asOf: Date.now(), source: 'TradingView', items };
      else allOk = false;
    } catch (e) {
      allOk = false;
      this.log.warn(`calendar: ${(e as Error).message}`);
    }
    this.schedule(allOk ? REFRESH_MS : RETRY_MS);
  }
}
