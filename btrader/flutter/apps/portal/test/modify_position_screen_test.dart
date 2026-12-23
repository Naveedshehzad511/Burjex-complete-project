import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/modify_position_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Position _pos({double? sl, double? tp}) => Position.fromJson({
      'id': '2490030210-cccc',
      'accountId': 'A1',
      'side': 'BUY',
      'volume': 0.05,
      'openPrice': 3606.61,
      'profit': 20,
      if (sl != null) 'slPrice': sl,
      if (tp != null) 'tpPrice': tp,
      'symbol': {'symbol': 'XAUUSD', 'digits': 3},
      'openedAt': DateTime(2026, 12, 23).toIso8601String(),
    });

Future<List<(double?, double?)>> _open(WidgetTester t, Position p, {bool accept = true}) async {
  final saves = <(double?, double?)>[];
  final c = ProviderContainer(overrides: [
    symbolsProvider.overrideWith((_) async => [
          TradeSymbol.fromJson({'id': 'XAUUSD', 'symbol': 'XAUUSD', 'description': 'Gold vs US Dollar', 'class': 'METAL', 'digits': 3, 'minLot': 0.01, 'maxLot': 100, 'lotStep': 0.01}),
        ]),
  ]);
  addTearDown(c.dispose);
  c.read(quotesProvider.notifier).set(Tick(symbol: 'XAUUSD', bid: 3610.349, ask: 3610.369, ts: 0));
  await c.read(symbolsProvider.future);
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<void>(
              builder: (_) => ModifyPositionScreen(
                  position: p,
                  onSave: (sl, tp) async {
                    saves.add((sl, tp));
                    return accept;
                  }))),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return saves;
}

void main() {
  testWidgets('shows the position and its levels; Modify does nothing until a level changes', (t) async {
    final saves = await _open(t, _pos(sl: 3605.54));
    expect(find.text('#24900302 buy 0.05 XAUUSD'), findsOneWidget);
    expect(find.text('3605.540'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('modify-confirm')));
    await t.pumpAndSettle();
    expect(saves, isEmpty);
    expect(find.byType(ModifyPositionScreen), findsOneWidget);
  });

  testWidgets('− / + move SL one point; an empty TP starts at the close price; Modify sends both once', (t) async {
    final saves = await _open(t, _pos(sl: 3605.54));
    await t.tap(find.byKey(const ValueKey('modify-sl-plus')));
    await t.tap(find.byKey(const ValueKey('modify-sl-plus')));
    await t.tap(find.byKey(const ValueKey('modify-sl-minus')));
    await t.pump();
    expect(find.text('3605.541'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('modify-tp-plus')));
    await t.pump();
    expect(find.text('3610.349'), findsOneWidget); // BUY closes at Bid
    await t.tap(find.byKey(const ValueKey('modify-confirm')));
    await t.pumpAndSettle();
    expect(saves, [(3605.541, 3610.349)]);
    expect(find.byType(ModifyPositionScreen), findsNothing);
  });

  testWidgets('clearing a level removes it (null); a refused save keeps the window open', (t) async {
    final saves = await _open(t, _pos(sl: 3605.54, tp: 3620), accept: false);
    await t.enterText(find.byKey(const ValueKey('modify-sl')), '');
    await t.pump();
    await t.tap(find.byKey(const ValueKey('modify-confirm')));
    await t.pumpAndSettle();
    expect(saves, [(null, 3620.0)]);
    expect(find.byType(ModifyPositionScreen), findsOneWidget);
  });

  testWidgets('back sends nothing', (t) async {
    final saves = await _open(t, _pos());
    await t.tap(find.byKey(const ValueKey('modify-tp-plus')));
    await t.tap(find.byKey(const ValueKey('modify-back')));
    await t.pumpAndSettle();
    expect(saves, isEmpty);
  });
}
