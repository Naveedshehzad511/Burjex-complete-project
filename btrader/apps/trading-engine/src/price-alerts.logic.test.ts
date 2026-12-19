import { alertHit, clientTick, parseLastTick, watchedPrice } from './price-alerts.logic';

const now = 1_700_000_000_000;
const tick = { bid: 1.1, ask: 1.1002, ts: now - 1000 };

describe('price alert rules', () => {
  it('ABOVE fires at or over the price, on the Bid by default', () => {
    expect(alertHit({ field: 'BID', op: 'ABOVE', price: 1.1 }, tick, now)).toBe(true);
    expect(alertHit({ field: 'BID', op: 'ABOVE', price: 1.1001 }, tick, now)).toBe(false);
  });

  it('BELOW fires at or under the price', () => {
    expect(alertHit({ field: 'BID', op: 'BELOW', price: 1.1 }, tick, now)).toBe(true);
    expect(alertHit({ field: 'BID', op: 'BELOW', price: 1.0999 }, tick, now)).toBe(false);
  });

  it('an ASK alert watches the Ask', () => {
    expect(watchedPrice({ field: 'ask', op: 'ABOVE', price: 1 }, tick)).toBe(1.1002);
    expect(alertHit({ field: 'ASK', op: 'ABOVE', price: 1.1001 }, tick, now)).toBe(true);
  });

  it('a stale tick, a bad price or an unknown op never fires', () => {
    expect(alertHit({ field: 'BID', op: 'ABOVE', price: 1 }, { ...tick, ts: now - 6 * 60_000 }, now)).toBe(false);
    expect(alertHit({ field: 'BID', op: 'ABOVE', price: 0 }, tick, now)).toBe(false);
    expect(alertHit({ field: 'BID', op: 'CROSS', price: 1 }, tick, now)).toBe(false);
  });

  it('parses a last tick and refuses garbage', () => {
    expect(parseLastTick('{"symbol":"EURUSD","bid":1.1,"ask":1.2,"ts":5}')).toEqual({ bid: 1.1, ask: 1.2, ts: 5 });
    expect(parseLastTick('{"bid":0,"ask":1}')).toBeNull();
    expect(parseLastTick('nope')).toBeNull();
    expect(parseLastTick(null)).toBeNull();
  });

  it('applies the group pricing the way the app shows it', () => {
    const t = { bid: 1.1, ask: 1.1002, ts: now }; // 20 points of LP spread on 5 digits
    expect(clientTick(t, null)).toEqual(t);
    const fixed = clientTick(t, { digits: 5, markupPoints: 3 });
    expect(fixed.bid).toBeCloseTo(1.09997, 10);
    expect(fixed.ask).toBeCloseTo(1.10023, 10);
    const band = clientTick(t, { digits: 5, minSpreadPoints: 30 }); // 20 -> 30: 5 points each side
    expect(band.bid).toBeCloseTo(1.09995, 10);
    expect(band.ask).toBeCloseTo(1.10025, 10);
    const capped = clientTick(t, { digits: 5, maxSpreadPoints: 10 }); // 20 -> 10: 5 points off each side
    expect(capped.bid).toBeCloseTo(1.10005, 10);
    expect(capped.ask).toBeCloseTo(1.10015, 10);
    const mid = clientTick(t, { digits: 5, pricingMethod: 'COMMISSION_ONLY' });
    expect(mid.bid).toBe(1.1001);
    expect(mid.ask).toBe(1.1001);
  });
});
