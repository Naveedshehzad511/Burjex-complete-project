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

/** The account group's pricing of a symbol, as the app applies it to the feed (TradeSymbol.applyGroupMarkup). */
export interface GroupPricing {
  digits?: number;
  pricingMethod?: string | null;
  markupPoints?: number;
  minSpreadPoints?: number;
  maxSpreadPoints?: number;
}

const pow10 = (digits: number) => Math.pow(10, digits);

/**
 * The Bid / Ask the client sees: the platform tick with the group's pricing applied, exactly as the app does it.
 * COMMISSION_ONLY: both at the middle. A spread band (min/max points): widened or narrowed symmetrically to fit it.
 * Otherwise a fixed markup of points on each side. No pricing: the tick as it is.
 */
export function clientTick(tick: LastTick, pricing?: GroupPricing | null): LastTick {
  if (!pricing) return tick;
  const digits = Number.isFinite(Number(pricing.digits)) ? Math.max(0, Math.trunc(Number(pricing.digits))) : 5;
  if (pricing.pricingMethod === 'COMMISSION_ONLY') {
    const f = pow10(digits);
    const mid = Math.round(((tick.bid + tick.ask) / 2) * f) / f;
    return { ...tick, bid: mid, ask: mid };
  }
  const point = 1 / pow10(digits);
  const minS = Number(pricing.minSpreadPoints ?? 0) || 0;
  const maxS = Number(pricing.maxSpreadPoints ?? 0) || 0;
  if (minS > 0 || maxS > 0) {
    const lp = (tick.ask - tick.bid) / point;
    let target = lp;
    if (minS > 0 && target < minS) target = minS;
    if (maxS > 0 && target > maxS) target = maxS;
    const delta = ((target - lp) / 2) * point;
    return delta === 0 ? tick : { ...tick, bid: tick.bid - delta, ask: tick.ask + delta };
  }
  const markup = Number(pricing.markupPoints ?? 0) || 0;
  if (markup === 0) return tick;
  return { ...tick, bid: tick.bid - markup * point, ask: tick.ask + markup * point };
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
