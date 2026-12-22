// ============================================================================
//  iPhone Live Activity (Dynamic Island / Lock Screen P/L): the pure parts.
//  Only reads figures and builds what the phone shows; never touches a balance,
//  position or order. The sweep (live-activity.ts) does the reading and sending.
// ============================================================================

/** Redis key of one registered Live Activity: bt:la:{tenantId}:{accountId}:{pushToken}. Lives 8 hours, as long as
 *  iOS keeps an activity running. */
export const LA_PREFIX = 'bt:la:';
export const LA_TTL_SEC = 8 * 3600;

export function laKey(tenantId: string, accountId: string, token: string): string {
  return `${LA_PREFIX}${tenantId}:${accountId}:${token}`;
}

export function parseLaKey(key: string): { tenantId: string; accountId: string; token: string } | null {
  if (!key.startsWith(LA_PREFIX)) return null;
  const parts = key.slice(LA_PREFIX.length).split(':');
  if (parts.length !== 3 || parts.some((p) => !p)) return null;
  return { tenantId: parts[0], accountId: parts[1], token: parts[2] };
}

/** An ActivityKit push token: hex, as the app sends it. */
export function validLaToken(token: unknown): token is string {
  return typeof token === 'string' && /^[0-9a-fA-F]{32,256}$/.test(token);
}

export interface LaPosition {
  symbol: string;
  side: string;
  volume: number;
  profit: number;
}

/** One line of the expanded view: symbol, "BUY"/"SELL", lots, P/L. Short keys: it travels in every push. */
export interface LaLine {
  s: string;
  d: string;
  v: number;
  p: number;
}

/** The activity's content-state. The names and types must match ContentState in the app's Swift
 *  (ios/LiveActivity/BxTradeAttributes.swift), or iOS drops the update. */
export interface LaState {
  pl: number;
  equity: number;
  currency: string;
  count: number;
  lines: LaLine[];
}

const round2 = (n: number) => Math.round(n * 100) / 100;

/** P/L of the open positions (swap and commission included, as the engine keeps them), equity, and the three
 *  positions with the largest P/L either way, one line per symbol and side. */
export function buildLaState(balance: number, credit: number, currency: string, positions: LaPosition[]): LaState {
  let pl = 0;
  const bySym = new Map<string, LaLine>();
  for (const p of positions) {
    const profit = Number.isFinite(p.profit) ? p.profit : 0;
    pl += profit;
    const side = p.side.toUpperCase() === 'SELL' ? 'SELL' : 'BUY';
    const k = `${p.symbol}|${side}`;
    const line = bySym.get(k) ?? { s: p.symbol, d: side, v: 0, p: 0 };
    line.v += Number.isFinite(p.volume) ? p.volume : 0;
    line.p += profit;
    bySym.set(k, line);
  }
  const lines = [...bySym.values()]
    .sort((a, b) => Math.abs(b.p) - Math.abs(a.p))
    .slice(0, 3)
    .map((l) => ({ s: l.s, d: l.d, v: Math.round(l.v * 100) / 100, p: round2(l.p) }));
  return {
    pl: round2(pl),
    equity: round2(balance + credit + pl),
    currency: currency || 'USD',
    count: positions.length,
    lines,
  };
}

/** Send now? When the P/L moved by a cent or more and the last push is at least [intervalMs] old; and at least
 *  once a minute anyway, so the activity is never marked stale while trades are open. */
export function laShouldSend(
  last: { pl: number; at: number } | undefined,
  pl: number,
  now: number,
  intervalMs: number,
): boolean {
  if (!last) return true;
  const age = now - last.at;
  if (age >= 60_000) return true;
  return age >= intervalMs && Math.abs(pl - last.pl) >= 0.01;
}

/** Apple gives each Live Activity a budget of HIGH-priority (10) pushes and stops delivering them once it is used up,
 *  which froze the figures after a while. So routine figures go at priority 5 (delivered without counting against
 *  that budget), and priority 10 only for the end, and for an update when none went at 10 for [highEveryMs]. */
export const LA_HIGH_EVERY_MS = 30_000;

export function laPriority(lastHighAt: number | undefined, now: number, ending: boolean, highEveryMs = LA_HIGH_EVERY_MS): 5 | 10 {
  if (ending) return 10;
  if (lastHighAt === undefined) return 10;
  return now - lastHighAt >= highEveryMs ? 10 : 5;
}

/** The APNs body. An update is marked stale after 3 minutes without another (server down: the phone shows it
 *  dimmed instead of an old figure as if live). The end keeps the last figures on the Lock Screen for 2 minutes. */
export function laApnsBody(state: LaState, event: 'update' | 'end', nowSec: number): Record<string, unknown> {
  const aps: Record<string, unknown> = {
    timestamp: nowSec,
    event,
    'content-state': state,
  };
  if (event === 'update') aps['stale-date'] = nowSec + 180;
  else aps['dismissal-date'] = nowSec + 120;
  return { aps };
}
