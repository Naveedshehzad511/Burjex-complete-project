import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/state/order_calc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('margin (same as the engine calc.rs)', () {
    test('forex: notional x rate / leverage', () {
      // engine test margin_1_lot: 1 lot EURUSD at 1.1, 1:100 -> 1100
      expect(orderMargin(volume: 1, price: 1.1, contractSize: 100000, marginRate: 1, leverage: 100, fx: 1), closeTo(1100, 1e-9));
      expect(orderMargin(volume: 0.1, price: 1.1, contractSize: 100000, marginRate: 1, leverage: 500, fx: 1), closeTo(22, 1e-9));
    });
    test('margin percent ignores leverage (crypto / metals)', () {
      expect(orderMargin(volume: 1, price: 50000, contractSize: 1, marginRate: 1, marginPercent: 0.1, leverage: 500, fx: 1),
          closeTo(5000, 1e-9));
    });
    test('converted to the account currency', () {
      // USDJPY 1 lot at 150, 1:100: 150000 JPY margin -> x (1/150) = 1000 USD
      expect(orderMargin(volume: 1, price: 150, contractSize: 100000, marginRate: 1, leverage: 100, fx: 1 / 150), closeTo(1000, 1e-6));
    });
  });

  test('pip value', () {
    expect(pipValue(volume: 1, contractSize: 100000, pipSize: 0.0001, fx: 1), closeTo(10, 1e-9));
    expect(pipValue(volume: 0.5, contractSize: 100, pipSize: 0.1, fx: 1), closeTo(5, 1e-9));
  });

  test('money at a price, both sides', () {
    expect(moneyAt(side: 'BUY', volume: 1, entry: 1.1, price: 1.098, contractSize: 100000, fx: 1), closeTo(-200, 1e-6));
    expect(moneyAt(side: 'SELL', volume: 1, entry: 1.1, price: 1.098, contractSize: 100000, fx: 1), closeTo(200, 1e-6));
  });

  test('stop loss tells the side', () {
    expect(sideForStopLoss(sl: 1.09, bid: 1.1, ask: 1.1002), 'BUY');
    expect(sideForStopLoss(sl: 1.11, bid: 1.1, ask: 1.1002), 'SELL');
    expect(sideForStopLoss(sl: 1.1001, bid: 1.1, ask: 1.1002), isNull);
  });

  group('lots for a risk', () {
    RiskLots? lots(double risk, double entry, double sl, {double min = 0.01, double max = 100, double step = 0.01}) =>
        lotsForRisk(risk: risk, entry: entry, sl: sl, contractSize: 100000, fx: 1, minLot: min, maxLot: max, lotStep: step);

    test('20 pips with \$50 risk = 0.25 lots', () {
      final r = lots(50, 1.1, 1.098)!;
      expect(r.lots, 0.25);
      expect(r.belowMinimum, isFalse);
    });
    test('rounds DOWN so the loss never exceeds the risk', () {
      final r = lots(88, 1.08460, 1.08260)!; // 20 pips, $20 per lot-pip... 88/200 = 0.44
      expect(r.lots, 0.44);
      final r2 = lots(89.99, 1.08460, 1.08260)!;
      expect(r2.lots, 0.44);
      expect(r2.lots * 0.002 * 100000, lessThanOrEqualTo(89.99));
    });
    test('an exact multiple keeps its last step', () {
      expect(lots(60, 1.1, 1.098)!.lots, 0.3);
    });
    test('below the minimum lot is flagged', () {
      final r = lots(1, 1.1, 1.09)!;
      expect(r.lots, 0.01);
      expect(r.belowMinimum, isTrue);
    });
    test('capped at the maximum lot', () {
      expect(lots(1e9, 1.1, 1.098, max: 50)!.lots, 50);
    });
    test('no stop-loss distance or no risk: nothing', () {
      expect(lots(50, 1.1, 1.1), isNull);
      expect(lots(0, 1.1, 1.09), isNull);
    });
  });

  test('reward to risk', () {
    expect(rewardToRisk(entry: 1.1, sl: 1.098, tp: 1.104), closeTo(2, 1e-9));
    expect(rewardToRisk(entry: 1.1, sl: null, tp: 1.104), isNull);
  });

  group('symbol spec', () {
    TradeSymbol sym(Map<String, dynamic> extra) => TradeSymbol.fromJson({'id': '1', 'symbol': 'X', 'digits': 5, ...extra});
    test('pip size from the spec, else from the digits', () {
      expect(sym({'pipSize': '0.0001'}).pipSize, 0.0001);
      expect(sym({}).pipSize, closeTo(0.0001, 1e-12));
      expect(sym({'digits': 3}).pipSize, closeTo(0.01, 1e-12));
      expect(sym({'digits': 2}).pipSize, closeTo(0.01, 1e-12));
    });
    test('margin fields (Decimal strings from the server)', () {
      final s = sym({'marginRate': '0.5', 'marginPercent': '0.1'});
      expect(s.marginRate, 0.5);
      expect(s.marginPercent, 0.1);
      final d = sym({});
      expect(d.marginRate, 1);
      expect(d.marginPercent, isNull);
    });
  });

  test('account margin levels', () {
    final a = Account.fromJson({'id': 'a', 'marginCallLevel': 120, 'stopOutLevel': 30});
    expect((a.marginCallLevel, a.stopOutLevel), (120, 30));
    expect(a.withSnapshot({'balance': 1}).stopOutLevel, 30);
    final d = Account.fromJson({'id': 'b'});
    expect((d.marginCallLevel, d.stopOutLevel), (100, 50));
  });
}
