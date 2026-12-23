import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/widgets/ios_indicators.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _open(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(1179, 2556);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  final c = ProviderContainer();
  addTearDown(c.dispose);
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      home: Builder(builder: (ctx) => TextButton(onPressed: () => showIosIndicators(ctx), child: const Text('open'))),
    ),
  ));
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return c;
}

Future<void> _tapAdd(WidgetTester t, String type) async {
  await t.tap(find.byKey(const ValueKey('ios-ind-main-window')));
  await t.pumpAndSettle();
  final row = find.byKey(ValueKey('ios-add-ind-$type'));
  await t.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).last);
  await t.ensureVisible(row);
  await t.pumpAndSettle();
  await t.tap(row);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('Add Indicator lists MT5 groups; Moving Average with Exponential method and period 23 is added', (t) async {
    final c = await _open(t);
    expect(find.text('Main window'), findsOneWidget);
    expect(find.text('To add an indicator tap window title'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('ios-ind-main-window')));
    await t.pumpAndSettle();
    expect(find.text('Trend'), findsOneWidget);
    expect(find.text('Moving Average'), findsOneWidget); // one entry for all four methods
    await t.tap(find.byKey(const ValueKey('ios-add-ind-sma')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('ios-ind-method')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('ios-ind-method-ema')));
    await t.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await t.tap(find.byKey(const ValueKey('ios-ind-period-plus')));
    }
    await t.pump();
    expect(find.text('23'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('ios-ind-save')));
    await t.pumpAndSettle();
    final list = c.read(chartIndicatorsProvider);
    expect(list, hasLength(1));
    expect(list.single.type, IndicatorType.ema);
    expect(list.single.paramInt('period'), 23);
    // Back on the Indicators page, under Main window.
    expect(find.byType(IosIndicatorsScreen), findsOneWidget);
    expect(find.text('23, Exponential, Close'), findsOneWidget);
  });

  testWidgets('an oscillator gets its own Indicator window; editing and Delete work', (t) async {
    final c = await _open(t);
    await _tapAdd(t, 'rsi');
    expect(find.text('Relative Strength Index'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('ios-ind-save')));
    await t.pumpAndSettle();
    expect(find.text('Indicator window 1'), findsOneWidget);
    final id = c.read(chartIndicatorsProvider).single.id;
    await t.tap(find.byKey(ValueKey('ios-ind-row-$id')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('ios-ind-period-minus')));
    await t.tap(find.byKey(const ValueKey('ios-ind-enabled')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('ios-ind-save')));
    await t.pumpAndSettle();
    final cfg = c.read(chartIndicatorsProvider).single;
    expect(cfg.paramInt('period'), 13);
    expect(cfg.enabled, isFalse);
    await t.tap(find.byKey(ValueKey('ios-ind-row-$id')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('ios-ind-delete')));
    await t.pumpAndSettle();
    expect(c.read(chartIndicatorsProvider), isEmpty);
  });

  testWidgets('back from a new indicator adds nothing', (t) async {
    final c = await _open(t);
    await _tapAdd(t, 'macd');
    await t.tap(find.byKey(const ValueKey('ios-page-back')));
    await t.pumpAndSettle();
    expect(c.read(chartIndicatorsProvider), isEmpty);
  });
}
