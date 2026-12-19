import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/state/trade_stats.dart';
import 'package:flutter_test/flutter_test.dart';

var _n = 0;
Deal _d(String type, double profit, {String sym = 'EURUSD', double swap = 0, double comm = 0, double openComm = 0, int day = 1, double amount = 0}) =>
    Deal(
      id: 'd${_n++}',
      type: type,
      profit: profit,
      swap: swap,
      commission: comm,
      openCommission: openComm,
      balanceAfter: 0,
      createdAt: DateTime.utc(2026, 12, day),
      symbol: type == 'DEPOSIT' ? null : sym,
      amount: amount,
    );

void main() {
  test('no closed trade: no stats', () {
    expect(computeTradeStats([]), isNull);
    expect(computeTradeStats([_d('DEPOSIT', 0, amount: 1000), _d('OPEN', 0)]), isNull);
  });

  test('win rate, profit factor, averages, net with swap and commission', () {
    final s = computeTradeStats([
      _d('CLOSE', 100, day: 1), // +100
      _d('CLOSE', -40, day: 2, swap: -2, comm: -3), // -45
      _d('CLOSE', 60, day: 3, sym: 'XAUUSD', openComm: -5), // +55 (execution commission on the final close)
      _d('PARTIAL_CLOSE', -10, day: 4, sym: 'XAUUSD', openComm: -99), // -10: a partial close never carries it
      _d('DEPOSIT', 0, amount: 5000, day: 2), // not trading
    ])!;
    expect(s.trades, 4);
    expect((s.wins, s.losses), (2, 2));
    expect(s.winRate, 0.5);
    expect(s.net, closeTo(100 - 45 + 55 - 10, 1e-9));
    expect(s.grossProfit, closeTo(155, 1e-9));
    expect(s.grossLoss, closeTo(55, 1e-9));
    expect(s.profitFactor, closeTo(155 / 55, 1e-9));
    expect(s.avgWin, closeTo(77.5, 1e-9));
    expect(s.avgLoss, closeTo(27.5, 1e-9));
    expect(s.largestWin, 100);
    expect(s.largestLoss, 45);
  });

  test('oldest first whatever order the server sends; curve and drawdown', () {
    final s = computeTradeStats([
      _d('CLOSE', 30, day: 5), // newest
      _d('CLOSE', -80, day: 4),
      _d('CLOSE', -20, day: 3),
      _d('CLOSE', 100, day: 2),
      _d('CLOSE', 10, day: 1), // oldest
    ])!;
    expect(s.curve, [0, 10, 110, 90, 10, 40]);
    expect(s.maxDrawdown, 100, reason: 'from the 110 high down to 10');
  });

  test('symbols best first; no loss means no profit factor', () {
    final s = computeTradeStats([
      _d('CLOSE', 5, sym: 'EURUSD'),
      _d('CLOSE', 50, sym: 'XAUUSD'),
      _d('CLOSE', 7, sym: 'EURUSD'),
    ])!;
    expect(s.bySymbol, [('XAUUSD', 50.0), ('EURUSD', 12.0)]);
    expect(s.profitFactor, isNull);
    expect(s.avgLoss, isNull);
    expect(s.maxDrawdown, 0);
  });

  test('a break-even trade is neither a win nor a loss', () {
    final s = computeTradeStats([_d('CLOSE', 0), _d('CLOSE', 10)])!;
    expect((s.trades, s.wins, s.losses), (2, 1, 0));
    expect(s.winRate, 0.5);
  });
}
