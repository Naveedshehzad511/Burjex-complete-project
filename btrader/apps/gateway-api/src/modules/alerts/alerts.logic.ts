/** Validation of a client's new price alert (pure, testable). */

export const MAX_ACTIVE_ALERTS_PER_ACCOUNT = 50;

export interface NewAlertInput {
  accountId?: unknown;
  symbol?: unknown;
  field?: unknown;
  op?: unknown;
  price?: unknown;
  note?: unknown;
}

export interface NewAlert {
  accountId: string;
  symbol: string;
  field: 'BID' | 'ASK';
  op: 'ABOVE' | 'BELOW';
  price: number;
  note: string | null;
}

/**
 * Returns the cleaned alert, or an error message. [current] is the watched side's last price when known:
 * an ABOVE alert must be over it and a BELOW alert under it, otherwise it would fire the moment it is saved.
 */
export function validateNewAlert(input: NewAlertInput, current?: number | null): NewAlert | string {
  const accountId = typeof input.accountId === 'string' ? input.accountId.trim() : '';
  if (!accountId) return 'accountId required';
  const symbol = typeof input.symbol === 'string' ? input.symbol.trim() : '';
  if (!symbol || symbol.length > 40) return 'symbol required';
  const field = String(input.field ?? 'BID').toUpperCase();
  if (field !== 'BID' && field !== 'ASK') return 'field must be BID or ASK';
  const op = String(input.op ?? '').toUpperCase();
  if (op !== 'ABOVE' && op !== 'BELOW') return 'op must be ABOVE or BELOW';
  const price = Number(input.price);
  if (!Number.isFinite(price) || price <= 0) return 'price must be a positive number';
  if (current != null && Number.isFinite(current) && current > 0) {
    if (op === 'ABOVE' && price <= current) return 'price is already at or below the current price';
    if (op === 'BELOW' && price >= current) return 'price is already at or above the current price';
  }
  const rawNote = typeof input.note === 'string' ? input.note.trim() : '';
  return {
    accountId,
    symbol,
    field: field as 'BID' | 'ASK',
    op: op as 'ABOVE' | 'BELOW',
    price,
    note: rawNote ? rawNote.slice(0, 120) : null,
  };
}

/** The account group's pricing of a symbol (from the symbols list), stored with the alert. */
export interface GroupPricing {
  digits: number;
  pricingMethod: string | null;
  markupPoints: number;
  minSpreadPoints: number;
  maxSpreadPoints: number;
}

export function groupPricingOf(row: any): GroupPricing {
  const n = (v: unknown) => (Number.isFinite(Number(v)) ? Number(v) : 0);
  return {
    digits: Number.isFinite(Number(row?.digits)) ? Math.trunc(Number(row.digits)) : 5,
    pricingMethod: row?.pricingMethod ? String(row.pricingMethod) : null,
    markupPoints: n(row?.markupPoints),
    minSpreadPoints: n(row?.minSpreadPoints),
    maxSpreadPoints: n(row?.maxSpreadPoints),
  };
}

/**
 * The Bid / Ask the client sees for a platform tick. Same rule as the app (TradeSymbol.applyGroupMarkup) and the
 * trading-engine alert worker (price-alerts.logic.ts clientTick): keep the three in step.
 */
export function clientPrice(bid: number, ask: number, p: GroupPricing | null): { bid: number; ask: number } {
  if (!p) return { bid, ask };
  const digits = Math.max(0, p.digits);
  if (p.pricingMethod === 'COMMISSION_ONLY') {
    const f = Math.pow(10, digits);
    const mid = Math.round(((bid + ask) / 2) * f) / f;
    return { bid: mid, ask: mid };
  }
  const point = 1 / Math.pow(10, digits);
  if (p.minSpreadPoints > 0 || p.maxSpreadPoints > 0) {
    const lp = (ask - bid) / point;
    let target = lp;
    if (p.minSpreadPoints > 0 && target < p.minSpreadPoints) target = p.minSpreadPoints;
    if (p.maxSpreadPoints > 0 && target > p.maxSpreadPoints) target = p.maxSpreadPoints;
    const delta = ((target - lp) / 2) * point;
    return { bid: bid - delta, ask: ask + delta };
  }
  return { bid: bid - p.markupPoints * point, ask: ask + p.markupPoints * point };
}
