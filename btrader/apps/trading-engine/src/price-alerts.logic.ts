/** Pure rules of the price-alert worker (no I/O), so they can be tested on their own. */

export type AlertField = 'BID' | 'ASK';
export type AlertOp = 'ABOVE' | 'BELOW';

export interface AlertRule {
  field: string;
  op: string;
  price: number;
}

export interface LastTick {
  bid: number;
  ask: number;
  ts: number;
}

/** A tick older than this is not used: a feed that stopped must not fire an alert on its last price. */
export const ALERT_MAX_TICK_AGE_MS = 5 * 60_000;

/** Parses one `bt:{tenant}:lastticks` value; null when it is not a usable quote. */
export function parseLastTick(raw: string | null | undefined): LastTick | null {
  if (!raw) return null;
  try {
    const t = JSON.parse(raw);
    const bid = Number(t?.bid);
    const ask = Number(t?.ask);
    const ts = Number(t?.ts);
    if (!Number.isFinite(bid) || !Number.isFinite(ask) || bid <= 0 || ask <= 0) return null;
    return { bid, ask, ts: Number.isFinite(ts) ? ts : 0 };
  } catch {
    return null;
  }
}

/** The price an alert watches: the Bid, or the Ask. */
export function watchedPrice(rule: AlertRule, tick: LastTick): number {
  return String(rule.field).toUpperCase() === 'ASK' ? tick.ask : tick.bid;
}

/**
 * True when the tick has reached the alert's price: ABOVE fires at or over it, BELOW at or under it.
 * A stale tick (older than [maxAgeMs]) never fires.
 */
export function alertHit(rule: AlertRule, tick: LastTick, nowMs: number, maxAgeMs = ALERT_MAX_TICK_AGE_MS): boolean {
  if (!(rule.price > 0)) return false;
  if (tick.ts > 0 && nowMs - tick.ts > maxAgeMs) return false;
  const p = watchedPrice(rule, tick);
  const op = String(rule.op).toUpperCase();
  if (op === 'ABOVE') return p >= rule.price;
  if (op === 'BELOW') return p <= rule.price;
  return false;
}
