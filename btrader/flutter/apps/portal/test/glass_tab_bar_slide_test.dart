import 'package:burjex_portal/widgets/ios_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<int>> _bar(WidgetTester t, {int selected = 1}) async {
  final picked = <int>[];
  await t.pumpWidget(MaterialApp(
    home: Scaffold(
      bottomNavigationBar: GlassTabBar(
        items: const [
          (Icons.home_outlined, Icons.home, 'Home'),
          (Icons.show_chart, Icons.show_chart, 'Quotes'),
          (Icons.candlestick_chart_outlined, Icons.candlestick_chart, 'Chart'),
          (Icons.swap_horiz, Icons.swap_horiz, 'Trade'),
          (Icons.history, Icons.history, 'History'),
        ],
        selectedIndex: selected,
        onSelect: picked.add,
      ),
    ),
  ));
  return picked;
}

void main() {
  testWidgets('sliding a finger along the bar opens the tab it is lifted on, once', (t) async {
    final picked = await _bar(t);
    final from = t.getCenter(find.byKey(const ValueKey('glass-tab-1')));
    final to = t.getCenter(find.byKey(const ValueKey('glass-tab-3')));
    final g = await t.startGesture(from);
    await g.moveBy(const Offset(20, 0));
    await t.pump();
    await g.moveTo(to);
    await t.pump();
    expect(picked, isEmpty, reason: 'nothing opens while the finger is still down');
    // The highlight has followed the finger to Trade.
    await t.pump(const Duration(milliseconds: 300));
    final pill = t.getRect(find.byKey(const ValueKey('glass-tab-pill')));
    expect(pill.center.dx, closeTo(to.dx, 12));
    await g.up();
    await t.pump(const Duration(milliseconds: 300));
    expect(picked, [3]);
  });

  testWidgets('sliding back to the open tab opens nothing; a tap still opens a tab', (t) async {
    final picked = await _bar(t);
    final g = await t.startGesture(t.getCenter(find.byKey(const ValueKey('glass-tab-1'))));
    await g.moveTo(t.getCenter(find.byKey(const ValueKey('glass-tab-4'))));
    await t.pump();
    await g.moveTo(t.getCenter(find.byKey(const ValueKey('glass-tab-1'))));
    await t.pump();
    await g.up();
    await t.pump();
    expect(picked, isEmpty);
    await t.tap(find.byKey(const ValueKey('glass-tab-2')));
    await t.pump();
    expect(picked, [2]);
  });
}
