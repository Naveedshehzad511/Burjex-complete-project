import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/close_position_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Position _pos(double vol) => Position.fromJson({
      'id': 'aaaabbbb-cccc',
      'accountId': 'A1',
      'side': 'BUY',
      'volume': vol,
      'openPrice': 3578.944,
      'profit': -3.41,
      'symbol': {'symbol': 'XAUUSD', 'digits': 3},
      'openedAt': DateTime(2026, 12, 22).toIso8601String(),
    });

final _orders = <(String, double)>[];

Future<List<double?>> _run(WidgetTester t, double vol, Future<void> Function() act, {bool market = false}) async {
  final calls = <double?>[];
  _orders.clear();
  final c = ProviderContainer(overrides: [
    symbolsProvider.overrideWith((_) async => [
          TradeSymbol.fromJson({'id': 'XAUUSD', 'symbol': 'XAUUSD', 'description': 'Gold vs US Dollar', 'class': 'METAL', 'digits': 3, 'minLot': 0.01, 'maxLot': 100, 'lotStep': 0.01}),
        ]),
  ]);
  addTearDown(c.dispose);
  c.read(quotesProvider.notifier).set(Tick(symbol: 'XAUUSD', bid: 3577.742, ask: 3577.762, ts: 0));
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<void>(builder: (_) => ClosePositionScreen(position: _pos(vol), onClose: calls.add, onMarketOrder: market ? (s, v) => _orders.add((s, v)) : null))),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  await act();
  return calls;
}

void main() {
  testWidgets('nothing is closed until the orange button is tapped; then the whole position, once', (t) async {
    final calls = await _run(t, 0.05, () async {
      expect(find.textContaining('Close #AAAABBBB buy 0.05 by Market with'), findsOneWidget);
      expect(find.text('Market Execution'), findsOneWidget);
    });
    expect(calls, isEmpty);
    await t.tap(find.byKey(const ValueKey('close-confirm')));
    await t.pumpAndSettle();
    expect(calls, [null]); // null = the whole position
    expect(find.byType(ClosePositionScreen), findsNothing);
  });

  testWidgets('back closes nothing', (t) async {
    final calls = await _run(t, 0.05, () async {
      await t.tap(find.byKey(const ValueKey('close-back')));
      await t.pumpAndSettle();
    });
    expect(calls, isEmpty);
    expect(find.byType(ClosePositionScreen), findsNothing);
  });

  testWidgets('a smaller volume is a partial close; it never goes above the open volume or below the minimum', (t) async {
    final calls = await _run(t, 0.5, () async {
      await t.tap(find.byKey(const ValueKey('close-vol-+0.5')));
      await t.pump();
      expect(find.text('0.5'), findsOneWidget); // capped at the open volume
      await t.tap(find.byKey(const ValueKey('close-vol--0.1')));
      await t.pump();
      expect(find.textContaining('buy 0.4 by Market'), findsOneWidget);
      for (var i = 0; i < 6; i++) {
        await t.tap(find.byKey(const ValueKey('close-vol--0.1')));
        await t.pump();
      }
      expect(find.byKey(const ValueKey('close-volume')), findsOneWidget);
      expect((t.widget<Text>(find.byKey(const ValueKey('close-volume')))).data, '0.01');
      await t.tap(find.byKey(const ValueKey('close-vol-+0.1')));
      await t.pump();
    });
    expect(calls, isEmpty);
    await t.tap(find.byKey(const ValueKey('close-confirm')));
    await t.pumpAndSettle();
    expect(calls, [closeTo(0.11, 1e-9)]);
  });

  testWidgets('Sell / Buy by Market send a new order of the chosen volume and close nothing; the close never exceeds the position', (t) async {
    final calls = await _run(t, 0.05, () async {
      await t.tap(find.byKey(const ValueKey('close-vol-+0.5')));
      await t.pump();
      expect((t.widget<Text>(find.byKey(const ValueKey('close-volume')))).data, '0.55');
      expect(find.textContaining('buy 0.05 by Market with'), findsOneWidget, reason: 'the close stays at the open volume');
      await t.tap(find.byKey(const ValueKey('close-market-BUY')));
      await t.pumpAndSettle();
    }, market: true);
    expect(calls, isEmpty);
    expect(_orders, [('BUY', 0.55)]);
    expect(find.byType(ClosePositionScreen), findsNothing);
  });

  testWidgets('without onMarketOrder there are no Sell / Buy buttons', (t) async {
    await _run(t, 0.05, () async {
      expect(find.byKey(const ValueKey('close-market-SELL')), findsNothing);
    });
  });
}
