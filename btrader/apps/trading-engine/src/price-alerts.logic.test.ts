import { alertHit, parseLastTick, watchedPrice } from './price-alerts.logic';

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
});
