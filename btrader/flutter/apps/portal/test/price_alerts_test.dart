import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/charts_screen.dart';
import 'package:burjex_portal/screens/markets_screen.dart';
import 'package:burjex_portal/screens/price_alerts_screen.dart';
import 'package:burjex_portal/state/price_alerts.dart';
import 'package:burjex_portal/widgets/account_panel.dart' show activeAccountProvider;
import 'package:burjex_portal/widgets/candle_chart.dart';
import 'package:burjex_portal/widgets/price_alert_sheet.dart';
import 'package:burjex_portal/widgets/state_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends ApiClient {
  _Api(this.alerts) : super(AuthStore());
  List<Map<String, dynamic>> alerts;
  final posts = <Map<String, dynamic>>[];
  final deletes = <String>[];

  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async {
    if (path == '/alerts') return alerts;
    if (path == '/market/candles') {
      final tf = '${query?['tf']}';
      final step = Timeframe.values.firstWhere((t) => t.api == tf).seconds;
      final end = (DateTime.now().millisecondsSinceEpoch ~/ 1000) ~/ step * step - step;
      return [
        for (var i = 199; i >= 0; i--) {'t': end - i * step, 'o': 1.1, 'h': 1.1004, 'l': 1.0996, 'c': 1.1, 'v': 1}
      ];
    }
    return <dynamic>[];
  }

  @override
  Future<dynamic> post(String path, [dynamic body]) async {
    if (path == '/alerts') {
      final b = Map<String, dynamic>.from(body as Map);
      posts.add(b);
      final row = {...b, 'id': 'n${posts.length}', 'status': 'ACTIVE'};
      alerts = [row, ...alerts];
      return row;
    }
    return <String, dynamic>{};
  }

  @override
  Future<dynamic> delete(String path) async {
    deletes.add(path);
    alerts = [for (final a in alerts) if ('/alerts/${a['id']}' != path) a];
    return {'ok': true};
  }
}

Map<String, dynamic> _alert(String id, {String status = 'ACTIVE', double price = 1.105, String op = 'ABOVE'}) => {
      'id': id,
      'symbol': 'EURUSD',
      'field': 'BID',
      'op': op,
      'price': price,
      'status': status,
      'createdAt': '2026-12-01T10:00:00Z',
      if (status == 'TRIGGERED') 'triggeredAt': '2026-12-02T10:00:00Z',
      if (status == 'TRIGGERED') 'triggeredPrice': 1.10512,
    };

final _eur = TradeSymbol.fromJson({'id': 'EURUSD', 'symbol': 'EURUSD', 'class': 'FOREX', 'digits': 5});

Future<(_Api, ProviderContainer)> _pump(WidgetTester t, Widget home,
    {List<Map<String, dynamic>> alerts = const [], double width = 390}) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = Size(width, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final api = _Api([...alerts]);
  final c = ProviderContainer(overrides: [
    apiClientProvider.overrideWithValue(api),
    marketSocketProvider.overrideWith((_) => null),
    feedSubscriptionProvider.overrideWith((_) {}),
    accountsProvider.overrideWith((_) async => const <Account>[]),
    activeAccountIdProvider.overrideWith((_) => 'A1'),
    activeAccountProvider.overrideWith((_) => Account.fromJson({'id': 'A1', 'login': '500145'})),
    tradingAccountStatusProvider.overrideWith((_) => TradingAccountStatus.available),
    openPositionsTickProvider.overrideWith((_) => const Stream<int>.empty()),
    symbolsProvider.overrideWith((_) async => [_eur]),
  ]);
  addTearDown(c.dispose);
  c.read(quotesProvider.notifier).set(const Tick(symbol: 'EURUSD', bid: 1.1, ask: 1.1002, ts: 0));
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(theme: AppTheme.light(Branding.fallback, fontFamily: kClientFontFamily), home: home),
  ));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  return (api, c);
}

Future<void> _unmount(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 5));
}

void main() {
  test('parsing, condition and the op from the price', () {
    final list = parsePriceAlerts([_alert('a'), _alert('b', status: 'TRIGGERED'), 'junk', {'id': 5}]);
    expect(list.map((a) => a.id), ['a', 'b']);
    expect(list.first.condition(5), 'Bid ≥ 1.10500');
    expect(list.last.triggeredPrice, 1.10512);
    expect(list.last.isActive, isFalse);
    expect(alertOpFor(1.2, 1.1), 'ABOVE');
    expect(alertOpFor(1.0, 1.1), 'BELOW');
    expect(alertOpFor(1.1, 1.1), isNull);
    expect(alertOpFor(0, 1.1), isNull);
    expect(alertOpFor(1.2, null), isNull);
  });

  testWidgets('the sheet starts at the current Bid and sets an ABOVE alert', (t) async {
    final (api, _) = await _pump(t, Scaffold(body: PriceAlertSheet(symbol: _eur)));
    expect(find.text('Bid 1.10000   Ask 1.10020'), findsOneWidget);
    // At the current price it would fire at once: no condition, no save.
    expect(find.textContaining('Move the price above or below'), findsOneWidget);
    expect(t.widget<FilledButton>(find.byKey(const Key('price-alert-save'))).onPressed, isNull);

    await t.tap(find.byKey(const Key('price-alert-plus')));
    await t.pump();
    expect(find.text('Notify me when Bid rises to 1.10010'), findsOneWidget);
    await t.enterText(find.byKey(const Key('price-alert-note')), 'breakout');
    await t.tap(find.byKey(const Key('price-alert-save')));
    await t.pump(const Duration(milliseconds: 100));
    expect(api.posts, [
      {'accountId': 'A1', 'symbol': 'EURUSD', 'field': 'BID', 'op': 'ABOVE', 'price': closeTo(1.1001, 1e-9), 'note': 'breakout'}
    ]);
    await _unmount(t);
  });

  testWidgets('Ask under the price is a BELOW alert', (t) async {
    final (api, _) = await _pump(t, Scaffold(body: PriceAlertSheet(symbol: _eur)));
    await t.tap(find.text('Ask'));
    await t.pump();
    await t.enterText(find.byKey(const Key('price-alert-price')), '1.09');
    await t.pump();
    expect(find.text('Notify me when Ask falls to 1.09000'), findsOneWidget);
    await t.tap(find.byKey(const Key('price-alert-save')));
    await t.pump(const Duration(milliseconds: 100));
    expect(api.posts.single['field'], 'ASK');
    expect(api.posts.single['op'], 'BELOW');
    expect(api.posts.single.containsKey('note'), isFalse);
    await _unmount(t);
  });

  testWidgets('alerts list: active with remove, triggered with the price it reached', (t) async {
    final (api, _) = await _pump(t, const PriceAlertsScreen(),
        alerts: [_alert('a1'), _alert('t1', status: 'TRIGGERED')]);
    expect(find.text('ACTIVE'), findsOneWidget);
    expect(find.text('TRIGGERED'), findsOneWidget);
    expect(find.text('EURUSD  Bid ≥ 1.10500'), findsNWidgets(2));
    expect(find.textContaining('Reached 1.10512'), findsOneWidget);
    expect(find.byKey(const Key('alert-remove-t1')), findsNothing);
    await t.tap(find.byKey(const Key('alert-remove-a1')));
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(api.deletes, ['/alerts/a1']);
    expect(find.byKey(const Key('alert-a1')), findsNothing);
    await _unmount(t);
  });

  testWidgets('empty alerts list', (t) async {
    await _pump(t, const PriceAlertsScreen());
    expect(find.byKey(const Key('alerts-empty')), findsOneWidget);
    await _unmount(t);
  });

  testWidgets('Quotes: bell on an alerted symbol, bell button and Price alert in the menu', (t) async {
    // Wider than a phone: the test font is wider than the real one and the row's time / spread line would not fit.
    await _pump(t, const MarketsScreen(), alerts: [_alert('a1')], width: 600);
    expect(find.byKey(const Key('quotes-alerts')), findsOneWidget);
    expect(find.byKey(const Key('quote-bell-EURUSD')), findsOneWidget);
    await t.tap(find.text('EURUSD').first);
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final chart = t.getTopLeft(find.text('Chart'));
    final alert = t.getTopLeft(find.byKey(const Key('quote-menu-alert')));
    expect(alert.dy, greaterThan(chart.dy)); // right after Chart
    await t.tap(find.byKey(const Key('quote-menu-alert')));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('price-alert-sheet')), findsOneWidget);
    await _unmount(t);
  });

  testWidgets('chart: an active alert is a dashed line with its condition', (t) async {
    await _pump(t, const ChartsScreen(), alerts: [_alert('a1', price: 1.1003), _alert('t1', status: 'TRIGGERED')]);
    final levels = t.widget<CandleChart>(find.byType(CandleChart).first).levels;
    final lines = levels.where((l) => (l.id ?? '').startsWith('alert:')).toList();
    expect(lines.length, 1);
    expect(lines.single.label, 'ALERT Bid ≥ 1.10030');
    expect(lines.single.price, 1.1003);
    expect(lines.single.tappable, isFalse);
    expect(lines.single.draggable, isFalse);
    await _unmount(t);
  });
}
