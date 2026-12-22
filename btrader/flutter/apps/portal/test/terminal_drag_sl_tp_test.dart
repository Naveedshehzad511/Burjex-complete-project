import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/nav.dart';
import 'package:burjex_portal/screens/charts_screen.dart';
import 'package:burjex_portal/widgets/candle_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Desktop terminal (Windows / Mac app, laptop browser): SL / TP are set by dragging with the mouse, like MT5
/// desktop. The SL / TP lines drag straight away (no tap first), a position's own line dragged away from it sets a
/// new SL (loss side) or TP (profit side), and nothing is sent before the client confirms. The phone keeps its
/// tap-first flow.

const _q = Tick(symbol: 'EURUSD', bid: 1.10000, ask: 1.10020, ts: 0);

/// What a Dio error looks like to the app's `_errMessage`: `response.data['message']`.
class _Resp {
  _Resp(this.data);
  final dynamic data;
}

class _Refused implements Exception {
  _Refused(String m) : response = _Resp({'message': m});
  final _Resp response;
}

class _FakeApi extends ApiClient {
  _FakeApi() : super(AuthStore());
  final patches = <(String, Map<String, dynamic>)>[];
  final posts = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> positions = [];
  List<Map<String, dynamic>> orders = [];

  /// When set, the next PATCH is refused with this message.
  String? refuseNext;

  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async {
    if (path == '/market/candles') {
      final tf = '${query?['tf']}';
      final step = Timeframe.values.firstWhere((t) => t.api == tf).seconds;
      final end = (DateTime.now().millisecondsSinceEpoch ~/ 1000) ~/ step * step - step;
      return [
        for (var i = 199; i >= 0; i--) {'t': end - i * step, 'o': 1.1, 'h': 1.1004, 'l': 1.0996, 'c': 1.1, 'v': 1}
      ];
    }
    if (path == '/positions') return [...positions];
    if (path == '/orders') return [...orders];
    return <dynamic>[];
  }

  @override
  Future<dynamic> post(String path, [dynamic body]) async {
    posts.add(Map<String, dynamic>.from(body as Map));
    return {'accepted': true, 'orderId': 'o-new', 'status': 'PENDING'};
  }

  @override
  Future<dynamic> patch(String path, [dynamic body]) async {
    if (refuseNext != null) {
      final m = refuseNext;
      refuseNext = null;
      throw _Refused(m!);
    }
    final b = Map<String, dynamic>.from(body as Map);
    patches.add((path, b));
    // The server applies exactly what it was sent (absent = keep, null = clear).
    for (final r in [...orders, ...positions]) {
      if (path.endsWith('/${r['id']}')) {
        for (final k in b.keys) {
          r[k] = b[k];
        }
      }
    }
    return <String, dynamic>{'ok': true};
  }
}

TradeSymbol _sym() => TradeSymbol.fromJson({
      'id': 'EURUSD',
      'symbol': 'EURUSD',
      'description': 'Euro',
      'class': 'CRYPTO',
      'digits': 5,
      'minLot': 0.01,
      'maxLot': 100,
      'lotStep': 0.01,
    });

late ProviderContainer _c;

Future<_FakeApi> _pump(WidgetTester t, Size size, {void Function(_FakeApi)? seed, bool terminal = true}) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final api = _FakeApi();
  seed?.call(api);
  _c = ProviderContainer(overrides: [
    apiClientProvider.overrideWithValue(api),
    marketSocketProvider.overrideWith((_) => null),
    feedSubscriptionProvider.overrideWith((_) {}),
    accountsProvider.overrideWith((_) async => const <Account>[]),
    activeAccountIdProvider.overrideWith((_) => 'A1'),
    openPositionsTickProvider.overrideWith((_) => const Stream<int>.empty()),
    symbolsProvider.overrideWith((_) async => [_sym()]),
  ]);
  _c.read(quotesProvider.notifier).set(_q);
  await t.pumpWidget(UncontrolledProviderScope(
    container: _c,
    child: MaterialApp(theme: AppTheme.light(Branding.fallback), home: Scaffold(body: terminal ? TerminalNav(openChart: (_) {}, openTrade: (_) {}, child: const ChartsScreen()) : const ChartsScreen())),
  ));
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  return api;
}

Future<void> _unmount(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  _c.dispose();
  await t.pump(const Duration(seconds: 6)); // toasts / timers
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

CandleChart _chart(WidgetTester t) => t.widget<CandleChart>(find.byType(CandleChart));
Iterable<ChartLevel> _levels(WidgetTester t, String id, LevelKind k) => _chart(t).levels.where((l) => l.id == id && l.kind == k);

void _seed(_FakeApi a) => a.positions = [
      {'id': 'p1', 'accountId': 'A1', 'side': 'BUY', 'volume': 0.5, 'openPrice': 1.0995, 'slPrice': 1.0900, 'symbol': {'symbol': 'EURUSD', 'digits': 5}, 'openedAt': DateTime.now().toIso8601String()},
    ];

Future<void> _drop(WidgetTester t, ChartLevel l, double price) async {
  _chart(t).onLevelDragEnd!(l, price);
  await _settle(t);
}

void main() {
  const desk = Size(1440, 900);

  testWidgets('terminal: the SL line drags at once; Modify saves only the SL, Cancel sends nothing', (t) async {
    final api = await _pump(t, desk, seed: _seed);
    final sl = _levels(t, 'p1', LevelKind.sl).single;
    expect(sl.draggable, isTrue);

    await _drop(t, sl, 1.09500);
    expect(find.byKey(const ValueKey('terminal-drag-confirm')), findsOneWidget);
    expect(find.textContaining('Stop Loss: 1.09500'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await _settle(t);
    expect(api.patches, isEmpty);

    await _drop(t, _levels(t, 'p1', LevelKind.sl).single, 1.09500);
    await t.tap(find.byKey(const ValueKey('terminal-drag-modify')));
    await _settle(t);
    expect(api.patches.single.$1, '/positions/p1');
    expect(api.patches.single.$2, {'slPrice': 1.095});
    await _unmount(t);
  });

  testWidgets('terminal: dragging a Buy position line down sets SL, up sets TP', (t) async {
    final api = await _pump(t, desk, seed: _seed);
    final entry = _levels(t, 'p1', LevelKind.entry).single;
    expect(entry.draggable, isTrue);
    // At rest the line keeps its own label (side and lots), not an SL / TP preview.
    expect(entry.labelFor!(entry.price), entry.label);
    expect(entry.label, startsWith('BUY 0.50'));
    expect(entry.labelFor!(1.0990), startsWith('SL'));
    expect(entry.labelFor!(1.1050), startsWith('TP'));

    await _drop(t, entry, 1.10500);
    expect(find.textContaining('Take Profit: 1.10500'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('terminal-drag-modify')));
    await _settle(t);
    expect(api.patches.single.$2, {'tpPrice': 1.105});
    await _unmount(t);
  });

  testWidgets('phone chart: lines are not dragged before the position is tapped (unchanged)', (t) async {
    await _pump(t, const Size(393, 852), seed: _seed, terminal: false);
    expect(_levels(t, 'p1', LevelKind.sl).single.draggable, isFalse);
    expect(_levels(t, 'p1', LevelKind.entry).single.draggable, isFalse);
    await _unmount(t);
  });
}
