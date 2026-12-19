/**
 * Home -> "News & Events": the shapes the app receives, and the parsing of TradingView's answers into them.
 *
 * Pure functions only (no network), so they can be checked on saved answers. Anything that does not look like a
 * story or an event is dropped rather than guessed at.
 */

/** News categories the app offers. */
export const NEWS_MARKETS = ['all', 'forex', 'crypto', 'stocks'] as const;
export type NewsMarket = (typeof NEWS_MARKETS)[number];

export function isNewsMarket(v: unknown): v is NewsMarket {
  return typeof v === 'string' && (NEWS_MARKETS as readonly string[]).includes(v);
}

export interface NewsItemDto {
  id: string;
  title: string;
  /** Epoch seconds. */
  published: number;
  /** e.g. "Reuters". */
  source: string;
  /** The article on TradingView (opened in the browser). */
  url: string;
  /** Up to 3 symbols, e.g. ["EURUSD", "XAUUSD"]. */
  symbols: string[];
}

export interface CalendarEventDto {
  id: string;
  title: string;
  /** Two-letter country code, upper case ("US", "EU"). */
  country: string;
  currency: string;
  /** ISO time (UTC). */
  date: string;
  /** -1 low, 0 medium, 1 high. */
  importance: number;
  actual: string | null;
  forecast: string | null;
  previous: string | null;
  period: string | null;
}

export interface FeedDto<T> {
  /** When the server last fetched this from TradingView (epoch ms); 0 = never. */
  asOf: number;
  source: 'TradingView';
  items: T[];
}

const TV_ORIGIN = 'https://www.tradingview.com';

function str(v: unknown): string | null {
  if (typeof v === 'string') {
    const t = v.trim();
    return t.length ? t : null;
  }
  if (typeof v === 'number' && Number.isFinite(v)) return String(v);
  return null;
}

/** "FX:EURUSD" -> "EURUSD". */
function bareSymbol(v: unknown): string | null {
  const s = str(typeof v === 'object' && v != null ? (v as any).symbol : v);
  if (!s) return null;
  const i = s.lastIndexOf(':');
  return (i >= 0 ? s.slice(i + 1) : s).toUpperCase() || null;
}

/** A story's address on TradingView; only https addresses on tradingview.com are kept. */
function storyUrl(raw: any): string | null {
  const path = str(raw?.storyPath);
  if (path && path.startsWith('/')) return TV_ORIGIN + path;
  const link = str(raw?.link) ?? str(raw?.url);
  if (link) {
    try {
      const u = new URL(link, TV_ORIGIN);
      if (u.protocol === 'https:') return u.toString();
    } catch {
      /* not an address */
    }
  }
  return null;
}

/**
 * TradingView's headlines answer -> stories, newest first. Accepts `{items: [...]}`, `{data: [...]}` or a bare list.
 */
export function parseNews(body: unknown, limit = 20): NewsItemDto[] {
  const list: unknown[] = Array.isArray(body)
    ? body
    : Array.isArray((body as any)?.items)
      ? (body as any).items
      : Array.isArray((body as any)?.data)
        ? (body as any).data
        : [];
  const seen = new Set<string>();
  const out: NewsItemDto[] = [];
  for (const r of list as any[]) {
    const id = str(r?.id);
    const title = str(r?.title);
    const url = storyUrl(r);
    let published = Number(r?.published);
    if (published > 1e12) published = Math.floor(published / 1000); // milliseconds -> seconds
    if (!id || !title || !url || !Number.isFinite(published) || published <= 0 || seen.has(id)) continue;
    seen.add(id);
    const source = str(r?.provider?.name) ?? str(r?.source) ?? str(r?.provider) ?? 'TradingView';
    const symbols = (Array.isArray(r?.relatedSymbols) ? r.relatedSymbols : [])
      .map(bareSymbol)
      .filter((s: string | null): s is string => !!s)
      .slice(0, 3);
    out.push({ id, title, published, source, url, symbols });
  }
  out.sort((a, b) => b.published - a.published);
  return out.slice(0, limit);
}

/**
 * A value with its unit, as the calendar shows it: 3.2 + "%" -> "3.2%", 220 + "K" -> "220K",
 * 2.6 + "€" + "B" -> "€2.6B", -1.2 + "A$" + "B" -> "-A$1.2B" (a currency goes before the number).
 */
function figure(v: unknown, unit: string | null, scale: string | null): string | null {
  const s = str(v);
  if (s == null) return null;
  const sc = scale ?? '';
  if (unit && unit !== '%') {
    const neg = s.startsWith('-');
    return `${neg ? '-' : ''}${unit}${neg ? s.slice(1) : s}${sc}`;
  }
  return `${s}${sc}${unit ?? ''}`;
}

/**
 * TradingView's economic-calendar answer -> events, earliest first. Accepts `{result: [...]}` or a bare list.
 * Only events with a real time, a title and a country are kept.
 */
export function parseCalendar(body: unknown, limit = 200): CalendarEventDto[] {
  const list: unknown[] = Array.isArray(body) ? body : Array.isArray((body as any)?.result) ? (body as any).result : [];
  const seen = new Set<string>();
  const out: CalendarEventDto[] = [];
  for (const r of list as any[]) {
    const id = str(r?.id);
    const title = str(r?.title);
    const country = str(r?.country)?.toUpperCase() ?? null;
    const t = Date.parse(str(r?.date) ?? '');
    const importance = Number(r?.importance);
    if (!id || !title || !country || !Number.isFinite(t) || seen.has(id)) continue;
    seen.add(id);
    const unit = str(r?.unit);
    const scale = str(r?.scale);
    out.push({
      id,
      title,
      country,
      currency: str(r?.currency)?.toUpperCase() ?? '',
      date: new Date(t).toISOString(),
      importance: Number.isFinite(importance) ? Math.max(-1, Math.min(1, Math.round(importance))) : 0,
      actual: figure(r?.actual, unit, scale),
      forecast: figure(r?.forecast, unit, scale),
      previous: figure(r?.previous, unit, scale),
      period: str(r?.period),
    });
  }
  out.sort((a, b) => Date.parse(a.date) - Date.parse(b.date));
  return out.slice(0, limit);
}
