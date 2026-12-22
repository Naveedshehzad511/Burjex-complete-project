import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/charts_screen.dart';
import 'package:burjex_portal/state/sentiment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends ApiClient {
  _Api(this.sentiment) : super(AuthStore());
  final Object? sentiment;
  int sentimentGets = 0;

  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async {
    if (path == '/market/sentiment') {
      sentimentGets++;
      if (sentiment is Exception) throw sentiment as Exception;
      return sentiment;
    }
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
}

Future<_Api> _pump(WidgetTester t, Object? sentiment) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final api = _Api(sentiment);
  final c = ProviderContainer(overrides: [
    apiClientProvider.overrideWithValue(api),
    marketSocketProvider.overrideWith((_) => null),
    feedSubscriptionProvider.overrideWith((_) {}),
    accountsProvider.overrideWith((_) async => const <Account>[]),
    activeAccountIdProvider.overrideWith((_) => 'A1'),
    openPositionsTickProvider.overrideWith((_) => const Stream<int>.empty()),
    symbolsProvider.overrideWith((_) async => [
          TradeSymbol.fromJson({'id': 'EURUSD', 'symbol': 'EURUSD', 'class': 'CRYPTO', 'digits': 5})
        ]),
  ]);
  addTearDown(c.dispose);
  c.read(quotesProvider.notifier).set(const Tick(symbol: 'EURUSD', bid: 1.1, ask: 1.1002, ts: 0));
  c.read(chartSymbolProvider.notifier).state = 'EURUSD';
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(theme: AppTheme.light(Branding.fallback), home: const ChartsScreen()),
  ));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  return api;
}

Future<void> _unmount(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 5));
}

void main() {
  test('parsing keeps only sane rows', () {
    expect(
        parseSentiment({
          'items': [
            {'symbol': 'EURUSD', 'buyPct': 68},
            {'symbol': 'XAUUSD', 'buyPct': 140},
            {'symbol': 5, 'buyPct': 10},
            'junk',
          ]
        }),
        {'EURUSD': 68});
    expect(parseSentiment([]), isEmpty);
    expect(parseSentiment(null), isEmpty);
  });

  testWidgets('the chart shows no clients buy / sell line, even when the server has the data', (t) async {
    final api = await _pump(t, {
      'asOf': 0,
      'items': [
        {'symbol': 'EURUSD', 'buyPct': 100, 'sellPct': 0}
      ]
    });
    expect(api.sentimentGets, 0);
    expect(find.byKey(const ValueKey('chart-sentiment')), findsNothing);
    expect(find.textContaining('% buy'), findsNothing);
    await _unmount(t);
  });
}
