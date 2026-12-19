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
