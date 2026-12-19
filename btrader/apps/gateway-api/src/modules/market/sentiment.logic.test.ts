import { describe, expect, it } from 'vitest';
import { sentimentFrom, SENTIMENT_MIN_ACCOUNTS } from './sentiment.logic';

const rows = (symbol: string, n: number, side = 'BUY', volume = 1) =>
  Array.from({ length: n }, (_, i) => ({ symbol, side, accountId: `${symbol}-${side}-${i}`, volume }));

describe('client sentiment', () => {
  it('share of open volume that is long, per symbol', () => {
    const out = sentimentFrom([...rows('EURUSD', 3, 'BUY', 2), ...rows('EURUSD', 2, 'SELL', 1.5)]);
    // 6 long of 9 -> 67% / 33%
    expect(out).toEqual([{ symbol: 'EURUSD', buyPct: 67, sellPct: 33 }]);
  });

  it(`hidden until ${SENTIMENT_MIN_ACCOUNTS} different accounts hold the symbol (no single client can be read)`, () => {
    expect(sentimentFrom(rows('XAUUSD', SENTIMENT_MIN_ACCOUNTS - 1))).toEqual([]);
    // One account with many positions is still one account.
    const one = Array.from({ length: 20 }, () => ({ symbol: 'XAUUSD', side: 'BUY', accountId: 'same', volume: 1 }));
    expect(sentimentFrom(one)).toEqual([]);
    expect(sentimentFrom(rows('XAUUSD', SENTIMENT_MIN_ACCOUNTS))).toEqual([{ symbol: 'XAUUSD', buyPct: 100, sellPct: 0 }]);
  });

  it('ignores zero / bad volumes and unknown sides; Decimal strings count', () => {
    const out = sentimentFrom([
      ...rows('GBPUSD', 5, 'SELL'),
      { symbol: 'GBPUSD', side: 'BUY', accountId: 'x', volume: 0 },
      { symbol: 'GBPUSD', side: 'HOLD', accountId: 'y', volume: 9 },
      { symbol: 'GBPUSD', side: 'BUY', accountId: 'z', volume: '5' as unknown as number },
    ]);
    expect(out).toEqual([{ symbol: 'GBPUSD', buyPct: 50, sellPct: 50 }]);
  });
});
