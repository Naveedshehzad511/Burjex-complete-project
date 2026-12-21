import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:burjex_portal/services/live_activity_service.dart';
import 'package:burjex_portal/widgets/live_activity_watcher.dart';

class _FakeApi extends ApiClient {
  _FakeApi() : super(AuthStore());
  final posts = <String>[];
  @override
  Future<dynamic> post(String path, [dynamic body]) async {
    posts.add('$path ${(body as Map)['accountId']} ${body['token']}');
    return {'ok': true};
  }
}

const _ch = MethodChannel('bx/live_activity');

LaInput _input(String login, List<LaTrade> trades, {bool loaded = true, String accountId = 'acc1'}) => LaInput(
      accountId: accountId,
      login: login,
      loaded: loaded,
      count: trades.length,
      state: liveActivityState(equity: 1000, currency: 'USD', trades: trades),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('state: totals, lines grouped by symbol and side, suffix dropped, largest P/L first, at most three', () {
    final s = liveActivityState(equity: 1033.1, currency: 'USD', trades: const [
      LaTrade(symbol: 'XAUUSD.p', side: 'BUY', volume: 0.1, pl: 40.104),
      LaTrade(symbol: 'XAUUSD.p', side: 'BUY', volume: 0.2, pl: 10),
      LaTrade(symbol: 'EURUSD', side: 'SELL', volume: 1, pl: -70),
      LaTrade(symbol: 'GBPUSD', side: 'BUY', volume: 0.5, pl: 1),
      LaTrade(symbol: 'USDJPY', side: 'SELL', volume: 0.5, pl: 2),
    ]);
    expect(s['pl'], closeTo(-16.9, 1e-9));
    expect(s['equity'], 1033.1);
    expect(s['count'], 5);
    expect(s['lines'], [
      {'s': 'EURUSD', 'd': 'SELL', 'v': 1.0, 'p': -70.0},
      {'s': 'XAUUSD', 'd': 'BUY', 'v': 0.3, 'p': 50.1},
      {'s': 'USDJPY', 'd': 'SELL', 'v': 0.5, 'p': 2.0},
    ]);
    // Same keys as the server's push and Swift's ContentState.
    expect(s.keys.toSet(), {'pl', 'equity', 'currency', 'count', 'lines'});
  });

  testWidgets('shown with a trade, updated at most every 2 s, ended when the last closes; token to the server',
      (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_ch, (call) async {
      final a = (call.arguments as Map?) ?? const {};
      final st = a['state'] as Map?;
      calls.add('${call.method}${a['login'] != null ? ' ${a['login']}' : ''}${st != null ? ' ${st['pl']}' : ''}');
      return call.method == 'supported' ? true : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_ch, null));

    final input = StateProvider<LaInput?>((_) => _input('5001', const [], loaded: false));
    final api = _FakeApi();
    final channel = LiveActivityChannel();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        laInputProvider.overrideWith((ref) => ref.watch(input)),
        apiClientProvider.overrideWithValue(api),
      ],
      child: Consumer(builder: (context, ref, _) {
        return LiveActivityWatcher(enabled: true, channel: channel, child: const SizedBox());
      }),
    ));
    await tester.pump();
    final container = ProviderScope.containerOf(tester.element(find.byType(SizedBox)));
    expect(calls, ['supported']);

    // Positions loaded, none open: nothing shown.
    container.read(input.notifier).state = _input('5001', const []);
    await tester.pump();
    expect(calls, ['supported']);

    // A trade opens: shown.
    container.read(input.notifier).state = _input('5001', const [LaTrade(symbol: 'XAUUSD', side: 'BUY', volume: 0.1, pl: 5)]);
    await tester.pump();
    expect(calls.last, 'start 5001 5.0');

    // iOS gives the push token: the server gets it for this account.
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'bx/live_activity',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('token', {'login': '5001', 'token': 'abcd'})),
        (_) {});
    await tester.pump();
    expect(api.posts, ['/live-activity acc1 abcd']);

    // A move within 2 s waits; the newest figure goes out when the time is up.
    container.read(input.notifier).state = _input('5001', const [LaTrade(symbol: 'XAUUSD', side: 'BUY', volume: 0.1, pl: 6)]);
    await tester.pump();
    container.read(input.notifier).state = _input('5001', const [LaTrade(symbol: 'XAUUSD', side: 'BUY', volume: 0.1, pl: 7)]);
    await tester.pump();
    expect(calls.where((c) => c.startsWith('update')), isEmpty);
    await tester.pump(const Duration(seconds: 2));
    expect(calls.last, 'update 7.0');

    // The last trade closes: ended, and the server forgets the token.
    container.read(input.notifier).state = _input('5001', const []);
    await tester.pump();
    expect(calls.last, 'end 0.0');
    expect(api.posts.last, '/live-activity/end acc1 abcd');

    // Another account with a trade: shown for that account.
    container.read(input.notifier).state =
        _input('7002', const [LaTrade(symbol: 'EURUSD', side: 'SELL', volume: 1, pl: -3)], accountId: 'acc2');
    await tester.pump();
    expect(calls.last, 'start 7002 -3.0');

    // Signed out (the shell goes away): ended.
    await tester.pumpWidget(const SizedBox());
    expect(calls.last, 'end');
  });

  testWidgets('does nothing where Live Activities are not available', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_ch, (call) async {
      calls.add(call.method);
      return call.method == 'supported' ? false : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_ch, null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        laInputProvider.overrideWith((ref) => _input('5001', const [LaTrade(symbol: 'XAUUSD', side: 'BUY', volume: 1, pl: 1)])),
        apiClientProvider.overrideWithValue(_FakeApi()),
      ],
      child: LiveActivityWatcher(enabled: true, channel: LiveActivityChannel(), child: const SizedBox()),
    ));
    await tester.pump();
    expect(calls, ['supported']);
  });

  testWidgets('off in builds without LIVE_ACTIVITY (the default)', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_ch, (call) async {
      calls.add(call.method);
      return true;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_ch, null));
    await tester.pumpWidget(const ProviderScope(child: LiveActivityWatcher(child: SizedBox())));
    await tester.pump();
    expect(kLiveActivityEnabled, isFalse);
    expect(calls, isEmpty);
  });
}
