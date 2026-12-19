import 'package:burjex_portal/widgets/margin_warning.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(WidgetTester t, double level, {double margin = 500}) => t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MarginWarningBanner(margin: margin, marginLevel: level, callLevel: 100, stopOutLevel: 50, accountLogin: '810100'),
      ),
    ));

void main() {
  test('risk follows the account\'s own levels', () {
    MarginRisk r(double lvl, {double margin = 500, int call = 100}) => marginRisk(margin: margin, marginLevel: lvl, callLevel: call);
    expect(r(1390), MarginRisk.none);
    expect(r(150.01), MarginRisk.none);
    expect(r(150), MarginRisk.near);
    expect(r(118), MarginRisk.near);
    expect(r(100), MarginRisk.call);
    expect(r(60), MarginRisk.call);
    expect(r(180, call: 120), MarginRisk.near, reason: 'a 120% call warns from 180%');
    expect(r(0, margin: 0), MarginRisk.none, reason: 'no positions');
    expect(r(50, margin: 0), MarginRisk.none);
  });

  testWidgets('nothing when the margin level is healthy', (t) async {
    await _pump(t, 1390);
    expect(find.byKey(const ValueKey('margin-warning')), findsNothing);
  });

  testWidgets('near the call: the levels and what to do', (t) async {
    await _pump(t, 118);
    expect(find.byKey(const ValueKey('margin-warning')), findsOneWidget);
    expect(find.text('Margin level 118.0% — close to margin call'), findsOneWidget);
    expect(find.textContaining('Margin call at 100%. At 50% positions are closed automatically'), findsOneWidget);
    expect(find.byKey(const ValueKey('margin-warning-deposit')), findsOneWidget);
  });

  testWidgets('at or below the call it says margin call', (t) async {
    await _pump(t, 96.4);
    expect(find.text('Margin call — margin level 96.4%'), findsOneWidget);
  });

  testWidgets('iPhone: no deposit button or wording (App Store 3.2.2)', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await _pump(t, 118);
      expect(find.byKey(const ValueKey('margin-warning')), findsOneWidget);
      expect(find.byKey(const ValueKey('margin-warning-deposit')), findsNothing);
      expect(find.textContaining(RegExp('deposit|funds', caseSensitive: false)), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the ✕ closes the warning; it comes back when the risk gets worse or after recovering', (t) async {
    final banner = find.byKey(const ValueKey('margin-warning'));
    await _pump(t, 120);
    expect(banner, findsOneWidget);
    await t.tap(find.byKey(const ValueKey('margin-warning-close')));
    await t.pump();
    expect(banner, findsNothing, reason: 'closed by the client');

    await _pump(t, 115);
    expect(banner, findsNothing, reason: 'still near: stays closed while the level moves');

    await _pump(t, 95);
    expect(banner, findsOneWidget, reason: 'margin call is worse than what was closed');
    await t.tap(find.byKey(const ValueKey('margin-warning-close')));
    await t.pump();
    expect(banner, findsNothing);

    await _pump(t, 400);
    await _pump(t, 140);
    expect(banner, findsOneWidget, reason: 'recovered and dropped again: a new warning');
  });
}
