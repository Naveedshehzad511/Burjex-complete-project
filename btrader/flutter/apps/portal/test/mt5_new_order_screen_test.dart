import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/mt5_new_order_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _Sent = (String, double, double?, double?);

Future<(List<_Sent>, List<String>)> _open(WidgetTester t, {bool accept = true}) async {
  final sent = <_Sent>[];
  final pending = <String>[];
  final c = ProviderContainer(overrides: [
    symbolsProvider.overrideWith((_) async => [
          TradeSymbol.fromJson({'id': 'XAUUSD', 'symbol': 'XAUUSD', 'description': 'Gold vs US Dollar', 'class': 'METAL', 'digits': 3, 'minLot': 0.01, 'maxLot': 100, 'lotStep': 0.01}),
        ]),
  ]);
  addTearDown(c.dispose);
  c.read(quotesProvider.notifier).set(Tick(symbol: 'XAUUSD', bid: 3610.973, ask: 3610.993, ts: 0));
  await c.read(symbolsProvider.future);
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<void>(
              builder: (_) => Mt5NewOrderScreen(
                    symbol: 'XAUUSD',
                    onPendingOrder: pending.add,
                    placeOrder: (side, v, sl, tp) async {
                      sent.add((side, v, sl, tp));
                      return accept;
                    },
                  ))),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return (sent, pending);
}

void main() {
  testWidgets('nothing is sent until Sell / Buy by Market; then one order with the volume, and the window goes', (t) async {
    final (sent, _) = await _open(t);
    expect(find.text('Market Execution'), findsOneWidget);
    expect(find.text('0.1'), findsOneWidget);
    expect(sent, isEmpty);
    await t.tap(find.byKey(const ValueKey('new-order-vol-+0.5')));
    await t.tap(find.byKey(const ValueKey('new-order-vol--0.1')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('new-order-BUY')));
    await t.pumpAndSettle();
    expect(sent, [('BUY', 0.5, null, null)]);
    expect(find.byType(Mt5NewOrderScreen), findsNothing);
  });

  testWidgets('SL / TP from − / + go with the order; a refusal keeps the window open', (t) async {
    final (sent, _) = await _open(t, accept: false);
    await t.tap(find.byKey(const ValueKey('new-order-sl-plus'))); // starts at Bid
    await t.tap(find.byKey(const ValueKey('new-order-sl-minus')));
    await t.tap(find.byKey(const ValueKey('new-order-tp-plus')));
    await t.tap(find.byKey(const ValueKey('new-order-tp-plus')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('new-order-SELL')));
    await t.pumpAndSettle();
    expect(sent, [('SELL', 0.1, 3610.972, 3610.974)]);
    expect(find.byType(Mt5NewOrderScreen), findsOneWidget);
  });

  testWidgets('volume never goes below the minimum lot', (t) async {
    final (sent, _) = await _open(t);
    await t.tap(find.byKey(const ValueKey('new-order-vol--0.5')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('new-order-SELL')));
    await t.pumpAndSettle();
    expect(sent, [('SELL', 0.01, null, null)]);
  });

  testWidgets('Pending Order opens the full order screen; back sends nothing', (t) async {
    final (sent, pending) = await _open(t);
    await t.tap(find.byKey(const ValueKey('new-order-type')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('new-order-pending')));
    await t.pumpAndSettle();
    expect(pending, ['XAUUSD']);
    expect(sent, isEmpty);
  });
}
