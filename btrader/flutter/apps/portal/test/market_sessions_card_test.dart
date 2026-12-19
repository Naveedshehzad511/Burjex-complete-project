import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/widgets/market_sessions_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends ApiClient {
  _Api(this.events) : super(AuthStore());
  final List<Map<String, dynamic>> events;
  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async =>
      path == '/market/calendar' ? {'items': events} : <dynamic>[];
}

Map<String, dynamic> _ev(String id, String title, DateTime at, int importance, {String cur = 'USD'}) =>
    {'id': id, 'title': title, 'country': 'US', 'currency': cur, 'date': at.toIso8601String(), 'importance': importance};

Future<void> _pump(WidgetTester t, DateTime now, List<Map<String, dynamic>> events) async {
  SharedPreferences.setMockInitialValues({});
  final c = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(_Api(events))]);
  addTearDown(c.dispose);
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(home: Scaffold(body: ListView(children: [MarketSessionsCard(now: () => now)]))),
  ));
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
}

String _text(String key) => (find.byKey(ValueKey(key)).evaluate().single.widget as Text).data!;

void main() {
  testWidgets('London + New York overlap, and the next high-impact event', (t) async {
    final now = DateTime.utc(2026, 12, 15, 14); // Tue: London 08-17 UTC, New York 13-22 UTC
    await _pump(t, now, [
      _ev('1', 'Retail Sales', now.add(const Duration(minutes: 20)), 0), // medium: not shown
      _ev('2', 'Non-Farm Payrolls', now.add(const Duration(minutes: 42)), 1),
      _ev('3', 'CPI', now.add(const Duration(hours: 5)), 1),
      _ev('4', 'Old', now.subtract(const Duration(hours: 1)), 1),
    ]);
    expect(_text('sessions-badge'), 'London + New York open');
    expect(_text('session-London'), '3h left');
    expect(_text('session-New York'), '8h left');
    expect(_text('session-Tokyo'), startsWith('in '));
    expect(find.text('Non-Farm Payrolls'), findsOneWidget);
    expect(_text('next-event-in'), 'in 42 min');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('weekend: everything closed, no event row without an event', (t) async {
    await _pump(t, DateTime.utc(2026, 12, 19, 12), const []);
    expect(_text('sessions-badge'), 'Weekend — closed');
    expect(_text('session-London'), 'Closed');
    expect(find.byKey(const ValueKey('next-event')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
