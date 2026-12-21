import 'dart:async';

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/live_activity_service.dart';
import '../state/live_figures.dart';
import 'account_panel.dart' show activeAccountProvider;

/// What the Live Activity shows for the active account, derived from the same figures as the Trade tab.
@immutable
class LaInput {
  const LaInput({required this.accountId, required this.login, required this.loaded, this.state = const {}, this.count = 0});
  final String accountId;
  final String login;

  /// False until the account's open positions are known (nothing is started or ended before that).
  final bool loaded;
  final Map<String, Object> state;
  final int count;

  /// Changes when a shown figure changes (cents).
  String get key => '$accountId|$count|${state['pl']}|${state['equity']}|${state['lines']}';
}

final laInputProvider = Provider.autoDispose<LaInput?>((ref) {
  final a = ref.watch(activeAccountProvider);
  if (a == null) return null;
  final open = ref.watch(accountPositionsProvider).valueOrNull;
  if (open == null) return LaInput(accountId: a.id, login: a.login, loaded: false);
  final id = ref.watch(activeAccountIdProvider);
  final livePl = ref.watch(livePositionProvider);
  final snap = ref.watch(livePositionNotifierProvider);
  final quotes = ref.watch(quotesProvider);
  final symbols = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
  final trades = <LaTrade>[
    for (final p in open)
      if (id == null || p.accountId.isEmpty || p.accountId == id)
        LaTrade(
          symbol: p.symbol,
          side: p.side,
          volume: p.volume,
          pl: resolvePositionPl(p, livePl: livePl, quotes: quotes, symbols: symbols, snap: snap, accountCurrency: a.currency),
        ),
  ];
  final figs = ref.watch(activeLiveFiguresProvider);
  final equity = figs?.equity ?? (a.balance + a.credit);
  return LaInput(
    accountId: a.id,
    login: a.login,
    loaded: true,
    count: trades.length,
    state: liveActivityState(equity: equity, currency: a.currency, trades: trades),
  );
});

/// Keeps the iPhone Live Activity in step with the active account while the app is open: shown when it has an open
/// trade, updated at most every 2 seconds, removed when the last one closes, when the account is left or on sign-out.
/// It also gives the server the activity's push token, so the figures keep moving while the app is closed (the
/// server then ends it when the trades close). Shows figures only; never places or changes a trade.
/// Outside iPhone builds made with LIVE_ACTIVITY=true it does nothing.
class LiveActivityWatcher extends ConsumerStatefulWidget {
  const LiveActivityWatcher({super.key, required this.child, this.channel, this.enabled, this.minInterval = const Duration(seconds: 2)});

  final Widget child;

  /// Tests only.
  final LiveActivityChannel? channel;
  final bool? enabled;
  final Duration minInterval;

  @override
  ConsumerState<LiveActivityWatcher> createState() => _LiveActivityWatcherState();
}

class _LiveActivityWatcherState extends ConsumerState<LiveActivityWatcher> with WidgetsBindingObserver {
  LiveActivityChannel? _ch;
  bool _supported = false;
  bool _foreground = true;

  /// The account whose activity is up (null: none).
  String? _shownLogin;
  String? _shownAccountId;
  String? _lastKey;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _trailing;

  /// The token the server was given, to take back when the activity ends.
  ({String accountId, String token})? _registered;
  ApiClient? _api;

  StreamSubscription<({String login, String token})>? _tokSub;
  ProviderSubscription<LaInput?>? _sub;

  @override
  void initState() {
    super.initState();
    if (!(widget.enabled ?? liveActivityPlatform)) return;
    final ch = _ch = widget.channel ?? LiveActivityChannel();
    WidgetsBinding.instance.addObserver(this);
    _tokSub = ch.tokens.listen(_onToken);
    _sub = ref.listenManual<LaInput?>(laInputProvider, (_, next) => _apply(next));
    unawaited(ch.supported().then((ok) {
      _supported = ok;
      if (ok && mounted) _apply(ref.read(laInputProvider));
    }));
  }

  @override
  void dispose() {
    _trailing?.cancel();
    _sub?.close();
    _tokSub?.cancel();
    if (_ch != null) {
      WidgetsBinding.instance.removeObserver(this);
      if (_shownLogin != null) _end(null); // signed out
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // In the background the server keeps the figures moving; back in the app they come from here again.
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && mounted) _apply(ref.read(laInputProvider));
  }

  void _apply(LaInput? input, {bool due = false}) {
    final ch = _ch;
    if (ch == null || !_supported || !_foreground || !mounted) return;
    _api = ref.read(apiClientProvider);
    if (input == null) {
      if (_shownLogin != null) _end(null);
      return;
    }
    if (!input.loaded) return;
    if (input.count == 0) {
      if (_shownLogin != null) _end(input.state);
      return;
    }
    if (_shownLogin != input.login) {
      if (_shownLogin != null) _forgetToken();
      _shownLogin = input.login;
      _shownAccountId = input.accountId;
      _lastKey = input.key;
      _lastAt = DateTime.now();
      unawaited(ch.start(input.login, input.state));
      return;
    }
    if (input.key == _lastKey) return;
    final wait = widget.minInterval - DateTime.now().difference(_lastAt);
    if (!due && wait > Duration.zero) {
      // Not more often than every 2 seconds; the newest figures are sent when the time is up.
      _trailing ??= Timer(wait, () {
        _trailing = null;
        if (mounted) _apply(ref.read(laInputProvider), due: true);
      });
      return;
    }
    _trailing?.cancel();
    _trailing = null;
    _lastKey = input.key;
    _lastAt = DateTime.now();
    unawaited(ch.update(input.state));
  }

  void _end(Map<String, Object>? state) {
    _trailing?.cancel();
    _trailing = null;
    _shownLogin = null;
    _shownAccountId = null;
    _lastKey = null;
    unawaited(_ch?.end(state));
    _forgetToken();
  }

  void _onToken(({String login, String token}) t) {
    final accountId = _shownAccountId;
    if (accountId == null || t.login != _shownLogin) return;
    final api = _api;
    if (api == null) return;
    _registered = (accountId: accountId, token: t.token);
    unawaited(_post(api, '/live-activity', accountId, t.token));
  }

  void _forgetToken() {
    final r = _registered;
    final api = _api;
    _registered = null;
    if (r == null || api == null) return;
    unawaited(_post(api, '/live-activity/end', r.accountId, r.token));
  }

  static Future<void> _post(ApiClient api, String path, String accountId, String token) async {
    try {
      await api.post(path, {'accountId': accountId, 'token': token});
    } catch (e) {
      debugPrint('[live-activity] $path: $e');
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
