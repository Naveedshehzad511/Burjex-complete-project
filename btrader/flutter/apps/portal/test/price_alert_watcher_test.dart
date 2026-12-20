import 'package:burjex_portal/state/price_alerts.dart';
import 'package:burjex_portal/widgets/price_alert_watcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

PriceAlert _a(String status, {double? hit}) => PriceAlert(
      id: 'a1',
      symbol: 'BTCUSD',
      field: 'BID',
      op: 'BELOW',
      price: 46585,
      status: status,
      triggeredPrice: hit,
    );

void main() {
  testWidgets('an ACTIVE alert that comes back TRIGGERED pops up once', (t) async {
    var server = [_a('ACTIVE')];
    var calls = 0;
    await t.pumpWidget(ProviderScope(
      overrides: [
        priceAlertsProvider.overrideWith((ref) async {
          calls++;
          return server;
        }),
      ],
      child: const MaterialApp(
        home: PriceAlertWatcher(interval: Duration(seconds: 1), child: Scaffold(body: Text('app'))),
      ),
    ));
    await t.pump();
    expect(find.byKey(const ValueKey('price-alert-hit')), findsNothing, reason: 'first list: nothing just fired');

    // The server fires it; the next poll sees it.
    server = [_a('TRIGGERED', hit: 46580.12)];
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(calls, greaterThanOrEqualTo(2), reason: 're-read while an alert is active');
    expect(find.byKey(const ValueKey('price-alert-hit')), findsOneWidget);
    expect(find.text('Price alert: BTCUSD'), findsOneWidget);
    expect(find.textContaining('Bid fell to 46585 (now 46580.12)'), findsOneWidget);

    // No active alert left: no more requests, no second popup.
    await t.tap(find.text('OK'));
    await t.pump(const Duration(milliseconds: 300));
    final after = calls;
    await t.pump(const Duration(seconds: 3));
    expect(calls, after, reason: 'nothing to watch, nothing asked');
    expect(find.byKey(const ValueKey('price-alert-hit')), findsNothing);
  });

  test('hit text', () {
    final a = PriceAlert(id: 'x', symbol: 'EURUSD', field: 'ASK', op: 'ABOVE', price: 1.09, status: 'TRIGGERED', triggeredPrice: 1.09012, note: 'take profit');
    expect(alertHitText(a), 'EURUSD Ask rose to 1.09 (now 1.09012)\ntake profit');
  });
}
