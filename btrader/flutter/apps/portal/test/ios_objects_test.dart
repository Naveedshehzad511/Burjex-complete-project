import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/widgets/ios_objects.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

DrawingObject _rect(String id, {bool hidden = false}) => DrawingObject(
      id: id,
      symbol: 'XAUUSD',
      type: DrawingType.rectangle,
      anchors: const [DrawingAnchor(1766456400, 3608.994), DrawingAnchor(1766457360, 3607.938)],
      colorArgb: DrawingType.rectangle.defaultColor,
      hidden: hidden,
    );

Future<(ProviderContainer, List<DrawingType>)> _open(WidgetTester t, {List<DrawingObject> drawings = const []}) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(1179, 2556);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  final armed = <DrawingType>[];
  final c = ProviderContainer();
  addTearDown(c.dispose);
  for (final d in drawings) {
    c.read(chartDrawingsProvider.notifier).add(d);
  }
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () => showIosObjects(ctx, symbol: 'XAUUSD', digits: 3, onSelectTool: armed.add),
          child: const Text('chart'),
        ),
      ),
    ),
  ));
  await t.tap(find.text('chart'));
  await t.pumpAndSettle();
  return (c, armed);
}

void main() {
  testWidgets('a quick icon arms its tool and goes back to the chart', (t) async {
    final (_, armed) = await _open(t);
    expect(find.text('Add Object'), findsOneWidget);
    expect(find.text('Long tap the object on the chart to edit or delete it'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('ios-objects-quick-trendline')));
    await t.pumpAndSettle();
    expect(armed, [DrawingType.trendline]);
    expect(find.byType(IosObjectsScreen), findsNothing);
    expect(find.text('chart'), findsOneWidget);
  });

  testWidgets('Add Object lists MT5 groups; picking Fibonacci Retracement arms it and closes both pages', (t) async {
    final (_, armed) = await _open(t);
    await t.tap(find.byKey(const ValueKey('ios-objects-add')));
    await t.pumpAndSettle();
    expect(find.text('Lines'), findsOneWidget);
    expect(find.text('Vertical Line'), findsOneWidget);
    final row = find.byKey(const ValueKey('ios-add-obj-fibRetracement'));
    await t.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(row);
    await t.pumpAndSettle();
    await t.tap(row);
    await t.pumpAndSettle();
    expect(armed, [DrawingType.fibRetracement]);
    expect(find.byType(IosAddObjectScreen), findsNothing);
    expect(find.byType(IosObjectsScreen), findsNothing);
  });

  testWidgets('Current symbol: hide, Hide all / Show all, Properties save and Delete', (t) async {
    final (c, _) = await _open(t, drawings: [_rect('rectangle-13959'), _rect('rectangle-20001')]);
    expect(find.text('Current symbol'), findsOneWidget);
    expect(find.text('Rectangle 13959'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('ios-obj-eye-rectangle-13959')));
    await t.pump();
    expect(c.read(chartDrawingsProvider).firstWhere((d) => d.id == 'rectangle-13959').hidden, isTrue);
    await t.tap(find.byKey(const ValueKey('ios-objects-hide-all')));
    await t.pump();
    expect(c.read(chartDrawingsProvider).every((d) => d.hidden), isTrue);
    expect(find.text('Show all'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('ios-objects-hide-all')));
    await t.pump();
    expect(c.read(chartDrawingsProvider).any((d) => d.hidden), isFalse);

    await t.tap(find.byKey(const ValueKey('ios-obj-row-rectangle-13959')));
    await t.pumpAndSettle();
    expect(find.text('Properties'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('drawing-props-fill')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('drawing-props-save')));
    await t.pumpAndSettle();
    expect(c.read(chartDrawingsProvider).firstWhere((d) => d.id == 'rectangle-13959').fill, isFalse);

    await t.tap(find.byKey(const ValueKey('ios-obj-row-rectangle-20001')));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.byKey(const ValueKey('drawing-props-delete')), 200, scrollable: find.byType(Scrollable).last);
    await t.tap(find.byKey(const ValueKey('drawing-props-delete')));
    await t.pumpAndSettle();
    expect(c.read(chartDrawingsProvider).map((d) => d.id), ['rectangle-13959']);
    expect(find.byType(IosObjectsScreen), findsOneWidget);
  });

  test('placing hints say how each kind is drawn', () {
    expect(placingHint(DrawingType.horizontalLine), 'Horizontal Line: tap the chart');
    expect(placingHint(DrawingType.trendline), 'Trendline: touch and drag on the chart');
    expect(placingHint(DrawingType.pitchfork), 'Andrews Pitchfork: touch and drag, then move its points');
  });
}
