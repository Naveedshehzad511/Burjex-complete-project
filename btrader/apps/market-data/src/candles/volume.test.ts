import { CandleEngine } from './engine';

const T0 = Date.UTC(2026, 0, 5, 12, 0, 0);

describe('bar volume', () => {
  it('counts ticks (MT5 tick volume) when the feed sends no volume', () => {
    const e = new CandleEngine({ timeframes: ['1m', '5m'] });
    let last: any[] = [];
    for (let i = 0; i < 4; i++) last = e.applyTick({ symbol: 'EURUSD', bid: 1.1 + i / 1e4, ask: 1.1002, timestamp: T0 + i * 1000 });
    const m1 = last.find((u) => u.candle.tf === '1m' && !u.closed)!.candle;
    const m5 = last.find((u) => u.candle.tf === '5m' && !u.closed)!.candle;
    expect(m1.v).toBe(4);
    expect(m5.v).toBe(4);
  });

  it('sums the provider volume when the feed sends one', () => {
    const e = new CandleEngine({ timeframes: ['1m'] });
    e.applyTick({ symbol: 'BTCUSD', bid: 100, ask: 101, timestamp: T0, volume: 2.5 });
    const u = e.applyTick({ symbol: 'BTCUSD', bid: 101, ask: 102, timestamp: T0 + 1000, volume: 0.5 });
    expect(u.find((x) => x.candle.tf === '1m' && !x.closed)!.candle.v).toBe(3);
  });
});
