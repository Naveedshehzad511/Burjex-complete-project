import { buildLaState, laApnsBody, laKey, laPriority, laShouldSend, parseLaKey, validLaToken } from './live-activity.logic';

describe('live activity', () => {
  it('keys round-trip', () => {
    const k = laKey('t1', 'acc-1', 'abcdef0123456789abcdef0123456789');
    expect(parseLaKey(k)).toEqual({ tenantId: 't1', accountId: 'acc-1', token: 'abcdef0123456789abcdef0123456789' });
    expect(parseLaKey('bt:la:t1:acc')).toBeNull();
    expect(parseLaKey('bt:other:x:y:z')).toBeNull();
  });

  it('accepts only hex push tokens', () => {
    expect(validLaToken('a'.repeat(64))).toBe(true);
    expect(validLaToken('xyz')).toBe(false);
    expect(validLaToken('a'.repeat(64) + ':x')).toBe(false);
    expect(validLaToken(12)).toBe(false);
  });

  it('adds up P/L and equity, groups by symbol and side, keeps the three largest', () => {
    const s = buildLaState(1000, 50, 'USD', [
      { symbol: 'XAUUSD', side: 'BUY', volume: 0.1, profit: 40.104 },
      { symbol: 'XAUUSD', side: 'BUY', volume: 0.2, profit: 10 },
      { symbol: 'EURUSD', side: 'SELL', volume: 1, profit: -70 },
      { symbol: 'GBPUSD', side: 'BUY', volume: 0.5, profit: 1 },
      { symbol: 'USDJPY', side: 'SELL', volume: 0.5, profit: 2 },
    ]);
    expect(s.pl).toBeCloseTo(-16.9, 2);
    expect(s.equity).toBeCloseTo(1033.1, 2);
    expect(s.count).toBe(5);
    expect(s.lines).toEqual([
      { s: 'EURUSD', d: 'SELL', v: 1, p: -70 },
      { s: 'XAUUSD', d: 'BUY', v: 0.3, p: 50.1 },
      { s: 'USDJPY', d: 'SELL', v: 0.5, p: 2 },
    ]);
  });

  it('no positions: zero P/L, equity = balance + credit', () => {
    const s = buildLaState(500, 0, '', []);
    expect(s).toEqual({ pl: 0, equity: 500, currency: 'USD', count: 0, lines: [] });
  });

  it('sends on a move after the interval, and once a minute anyway', () => {
    expect(laShouldSend(undefined, 1, 0, 5000)).toBe(true);
    expect(laShouldSend({ pl: 1, at: 0 }, 2, 4999, 5000)).toBe(false);
    expect(laShouldSend({ pl: 1, at: 0 }, 2, 5000, 5000)).toBe(true);
    expect(laShouldSend({ pl: 1, at: 0 }, 1.001, 10_000, 5000)).toBe(false);
    expect(laShouldSend({ pl: 1, at: 0 }, 1, 60_000, 5000)).toBe(true);
  });

  it('APNs body: update goes stale after 3 minutes, end dismisses after 2', () => {
    const s = buildLaState(100, 0, 'USD', []);
    expect(laApnsBody(s, 'update', 1000)).toEqual({
      aps: { timestamp: 1000, event: 'update', 'content-state': s, 'stale-date': 1180 },
    });
    expect(laApnsBody(s, 'end', 1000)).toEqual({
      aps: { timestamp: 1000, event: 'end', 'content-state': s, 'dismissal-date': 1120 },
    });
  });

  it('sends routine figures at priority 5, so Apple does not stop delivering them; 10 now and then and for the end', () => {
    expect(laPriority(undefined, 1000, false)).toBe(10); // the first push
    expect(laPriority(1000, 4000, false)).toBe(5);
    expect(laPriority(1000, 30_999, false)).toBe(5);
    expect(laPriority(1000, 31_000, false)).toBe(10);
    expect(laPriority(1000, 4000, true)).toBe(10); // the end always goes at once
  });
});
