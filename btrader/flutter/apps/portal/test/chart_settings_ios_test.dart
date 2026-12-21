import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/chart_settings_screen.dart';
import 'package:burjex_portal/state/chart_settings.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('iPhone: grouped cards, line type picked in place, switches change the same settings', (tester) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MaterialApp(home: ChartSettingsScreen())));
    await tester.pump();

    expect(find.text('Charts'), findsOneWidget);
    expect(find.byType(CupertinoSwitch), findsNWidgets(12));
    expect(find.text('Heikin Ashi'), findsNothing); // nothing new added

    await tester.tap(find.byKey(const ValueKey('cs-type-line')));
    await tester.pump();
    expect(c.read(chartSettingsProvider).lineType, ChartLineType.line);

    final before = c.read(chartSettingsProvider).askLine;
    await tester.tap(find.byKey(const ValueKey('cs-ask-line')));
    await tester.pump();
    expect(c.read(chartSettingsProvider).askLine, !before);

    await tester.ensureVisible(find.byKey(const ValueKey('cs-panel-bottom')));
    await tester.pumpAndSettle();
    final b2 = c.read(chartSettingsProvider).tradingPanelAtBottom;
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('cs-panel-bottom')), matching: find.byType(CupertinoSwitch)));
    await tester.pumpAndSettle();
    expect(c.read(chartSettingsProvider).tradingPanelAtBottom, !b2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
