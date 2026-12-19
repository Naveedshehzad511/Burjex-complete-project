import { describe, expect, it } from 'vitest';
import { validateNewAlert } from './alerts.logic';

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
