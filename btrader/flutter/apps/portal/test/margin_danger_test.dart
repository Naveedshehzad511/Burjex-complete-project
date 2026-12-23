import 'package:burjex_portal/widgets/margin_warning.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Margin rows turn red in the last 5 points before the stop-out', () {
    // Stop-out at 0 (equity 0): red from 5% margin level down.
    expect(marginInDanger(margin: 100, marginLevel: 5, stopOutLevel: 0), isTrue);
    expect(marginInDanger(margin: 100, marginLevel: 0.4, stopOutLevel: 0), isTrue);
    expect(marginInDanger(margin: 100, marginLevel: -3, stopOutLevel: 0), isTrue);
    expect(marginInDanger(margin: 100, marginLevel: 5.01, stopOutLevel: 0), isFalse);
    expect(marginInDanger(margin: 100, marginLevel: 30, stopOutLevel: 0), isFalse);
    // Nothing open: never red.
    expect(marginInDanger(margin: 0, marginLevel: 0, stopOutLevel: 0), isFalse);
    // Another stop-out level: 5 points above it.
    expect(marginInDanger(margin: 100, marginLevel: 54, stopOutLevel: 50), isTrue);
    expect(marginInDanger(margin: 100, marginLevel: 56, stopOutLevel: 50), isFalse);
  });

  test('margin call at 30% warns from 45% (1.5x) and calls at 30%', () {
    expect(marginRisk(margin: 100, marginLevel: 44, callLevel: 30), MarginRisk.near);
    expect(marginRisk(margin: 100, marginLevel: 30, callLevel: 30), MarginRisk.call);
    expect(marginRisk(margin: 100, marginLevel: 46, callLevel: 30), MarginRisk.none);
  });
}
