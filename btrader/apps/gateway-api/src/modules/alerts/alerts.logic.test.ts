import { describe, expect, it } from 'vitest';
import { clientPrice, groupPricingOf, validateNewAlert } from './alerts.logic';

const base = { accountId: 'a1', symbol: 'EURUSD', op: 'ABOVE', price: 1.2 };

describe('validateNewAlert', () => {
  it('accepts a valid alert and defaults the field to BID', () => {
    expect(validateNewAlert(base, 1.1)).toEqual({
      accountId: 'a1', symbol: 'EURUSD', field: 'BID', op: 'ABOVE', price: 1.2, note: null,
    });
  });

  it('refuses an alert that would fire at once', () => {
    expect(validateNewAlert(base, 1.2)).toMatch(/already/);
    expect(validateNewAlert({ ...base, op: 'BELOW', price: 1.0 }, 0.9)).toMatch(/already/);
  });

  it('refuses missing or bad fields', () => {
    expect(validateNewAlert({ ...base, accountId: '' })).toMatch(/accountId/);
    expect(validateNewAlert({ ...base, symbol: '' })).toMatch(/symbol/);
    expect(validateNewAlert({ ...base, field: 'MID' })).toMatch(/field/);
    expect(validateNewAlert({ ...base, op: 'CROSS' })).toMatch(/op/);
    expect(validateNewAlert({ ...base, price: -1 })).toMatch(/price/);
    expect(validateNewAlert({ ...base, price: 'x' })).toMatch(/price/);
  });

  it('accepts without a known price, trims and caps the note', () => {
    const r = validateNewAlert({ ...base, op: 'below', field: 'ask', note: '  ' + 'n'.repeat(200) });
    expect(typeof r).toBe('object');
    expect((r as any).op).toBe('BELOW');
    expect((r as any).field).toBe('ASK');
    expect((r as any).note.length).toBe(120);
  });
});

describe('clientPrice', () => {
  it('matches the app: fixed markup, spread band, commission-only', () => {
    const fixed = clientPrice(1.1, 1.1002, groupPricingOf({ digits: 5, markupPoints: 3 }));
    expect(fixed.bid).toBeCloseTo(1.09997, 10);
    expect(fixed.ask).toBeCloseTo(1.10023, 10);
    const band = clientPrice(1.1, 1.1002, groupPricingOf({ digits: 5, minSpreadPoints: 30 }));
    expect(band.bid).toBeCloseTo(1.09995, 10);
    const mid = clientPrice(1.1, 1.1002, groupPricingOf({ digits: 5, pricingMethod: 'COMMISSION_ONLY' }));
    expect(mid).toEqual({ bid: 1.1001, ask: 1.1001 });
    expect(clientPrice(1, 2, null)).toEqual({ bid: 1, ask: 2 });
  });
});
