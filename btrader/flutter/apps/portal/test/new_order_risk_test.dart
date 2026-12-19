import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/new_order_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The New Order risk calculator: figures for the order as typed, and lots from a chosen risk.

const _q = Tick(symbol: 'EURUSD', bid: 1.10000, ask: 1.10020, ts: 0);

final _acct = Account.fromJson({
  'id': 'A1',
  'login': '100',
  'currency': 'USD',
  'leverage': 100,
  'balance': 5000,
  'equity': 5000,
  'freeMargin': 5000,
});

TradeSymbol _eurusd() => TradeSymbol.fromJson({
      'id': 'EURUSD',
      'symbol': 'EURUSD',
      'class': 'CRYPTO', // 24/7 session: never "market closed" in a test
      'digits': 5,
      'minLot': 0.01,
      'maxLot': 100,
      'lotStep': 0.01,
      'contractSize': 100000,
      'quoteCurrency': 'USD',
      'pipSize': '0.0001',
    });

Future<void> _pump(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(390, 1400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final c = ProviderContainer(overrides: [
    marketSocketProvider.overrideWith((_) => null),
    feedSubscriptionProvider.overrideWith((_) {}),
    accountsProvider.overrideWith((_) async => [_acct]),
    activeAccountIdProvider.overrideWith((_) => 'A1'),
    symbolsProvider.overrideWith((_) async => [_eurusd()]),
    openPositionsTickProvider.overrideWith((_) => const Stream<int>.empty()),
    apiClientProvider.overrideWithValue(_Api()),
  ]);
  addTearDown(c.dispose);
  c.read(quotesProvider.notifier).set(_q);
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(theme: AppTheme.light(Branding.fallback, fontFamily: kClientFontFamily), home: const NewOrderScreen(symbol: 'EURUSD')),
  ));
  for (var i = 0; i < 5; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

class _Api extends ApiClient {
  _Api() : super(AuthStore());
  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async => <dynamic>[];
}

String _text(Key k) => (find.byKey(k).evaluate().single.widget as Text).data!;

Future<void> _type(WidgetTester t, String label, String v) async {
  await t.enterText(find.widgetWithText(TextField, label), v);
  await t.pump();
  await t.pump();
}

void main() {
  testWidgets('lots mode: margin and pip value for the typed volume', (t) async {
    await _pump(t);
    expect(find.byKey(const ValueKey('risk-panel')), findsOneWidget);
    // 0.10 lot EURUSD at the ask 1.1002, 1:100 -> 110.02 USD; one pip = 1.00 USD.
    expect(_text(const ValueKey('risk-volume')), '0.10');
    expect(_text(const ValueKey('risk-margin')), contains('110.02'));
    expect(_text(const ValueKey('risk-pip')), contains('1.00'));
  });

  testWidgets('a stop loss shows the money at risk, take profit the reward and R:R', (t) async {
    await _pump(t);
    await _type(t, 'Stop loss', '1.09820'); // BUY at 1.10020, 20 pips -> -20.00 on 0.10 lot
    await _type(t, 'Take profit', '1.10420'); // +40 pips -> +40.00
    expect(_text(const ValueKey('risk-at-sl')), '-20.00');
    expect(_text(const ValueKey('risk-at-tp')), '+40.00');
    expect(find.text('1 : 2.0'), findsOneWidget);
  });

  testWidgets('risk % mode sets the lots from the balance and the stop loss', (t) async {
    await _pump(t);
    await t.tap(find.byKey(const ValueKey('size-riskPct')));
    await t.pump();
    // Without a stop loss it says what it needs.
    expect(find.byKey(const ValueKey('risk-note')), findsOneWidget);
    await _type(t, 'Stop loss', '1.09820'); // 20 pips
    await t.pump();
    // 1% of 5000 = 50 USD over 20 pips -> 0.25 lot (rounded down), and the volume field follows.
    expect(_text(const ValueKey('risk-volume')), '0.25');
    expect(_text(const ValueKey('risk-at-sl')), '-50.00');
    expect(find.text('BUY 0.25'), findsOneWidget);
  });

  testWidgets('amount mode and a SELL stop loss', (t) async {
    await _pump(t);
    await t.tap(find.byKey(const ValueKey('size-amount')));
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('risk-input')), '30');
    await t.pump();
    await _type(t, 'Stop loss', '1.10300'); // SELL at the bid 1.10000, 30 pips -> 30 USD per 0.10 lot
    await t.pump();
    expect(_text(const ValueKey('risk-volume')), '0.10');
    expect(_text(const ValueKey('risk-at-sl')), '-30.00');
  });

  testWidgets('back to lots: the volume is left as it is and no longer follows the risk', (t) async {
    await _pump(t);
    await t.tap(find.byKey(const ValueKey('size-riskPct')));
    await t.pump();
    await _type(t, 'Stop loss', '1.09820');
    await t.pump();
    expect(find.text('BUY 0.25'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('size-lots')));
    await t.pump();
    await _type(t, 'Stop loss', '1.09920');
    await t.pump();
    expect(find.text('BUY 0.25'), findsOneWidget);
    expect(find.byKey(const ValueKey('risk-input')), findsNothing);
  });
}
