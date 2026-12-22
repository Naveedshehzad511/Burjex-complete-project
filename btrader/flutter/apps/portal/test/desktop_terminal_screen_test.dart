import 'package:burjex_portal/screens/desktop_terminal_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(WidgetTester t, ({String windows, String mac}) links) async {
  t.view.physicalSize = const Size(1280, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(ProviderScope(
    overrides: [desktopDownloadsProvider.overrideWith((_) async => links)],
    child: const MaterialApp(home: DesktopTerminalScreen()),
  ));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('no links yet: Windows and macOS say Coming soon and cannot be pressed', (t) async {
    await _pump(t, (windows: '', mac: ''));
    expect(find.text('Burjex Prime Terminal'), findsOneWidget);
    expect(find.text('Coming soon'), findsNWidgets(2));
    expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('dl-windows'))).onPressed, isNull);
    expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('dl-mac'))).onPressed, isNull);
  });

  testWidgets('links set in the CRM: both download buttons are active', (t) async {
    await _pump(t, (windows: 'https://example.test/BurjexPrime-Setup.exe', mac: 'https://example.test/BurjexPrime.dmg'));
    expect(find.text('Coming soon'), findsNothing);
    expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('dl-windows'))).onPressed, isNotNull);
    expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('dl-mac'))).onPressed, isNotNull);
  });
}
