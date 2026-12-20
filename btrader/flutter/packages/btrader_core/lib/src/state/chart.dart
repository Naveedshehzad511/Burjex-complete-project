import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/candle.dart';
import '../models/position.dart';
import '../models/tick.dart';
import '../util/format.dart';
import 'providers.dart';
import 'live.dart';

/// Open positions for the active account — used to overlay entry/SL/TP lines on
/// the chart (MT5-style). Refreshed on demand.
/// Safety-net reconcile of the open positions (the socket is the fast path). Overridable so a
/// test can run without a live periodic timer.
final openPositionsTickProvider = StreamProvider.autoDispose<int>(
  (ref) => Stream<int>.periodic(const Duration(seconds: 30), (i) => i + 1),
);

final openPositionsProvider =
    AsyncNotifierProvider.autoDispose<OpenPositionsNotifier, List<Position>>(OpenPositionsNotifier.new);

/// After this device confirmed an SL / TP change, engine frames that disagree are ignored for this long.
const Duration _kPushIgnoreAfterConfirm = Duration(seconds: 4);

/// The open positions of the ACTIVE account, and only those.
///
/// [openPositionsProvider] reloads when the account changes and, while it does, Riverpod hands the previous
/// account's list on as the loading value; a screen reading it would show account A's trades under account B
/// until B's answer (or a microtask) replaced them. This view never does: rows that belong to another account
/// are dropped, and a list that is entirely another account's is reported as loading, not as data.
///
/// A trade the server has confirmed closed is never in it, even while a refetch is running: the list kept on
/// screen during a reload is the one from before the close, and the row used to stay until the reload landed.
final accountPositionsProvider = Provider.autoDispose<AsyncValue<List<Position>>>((ref) {
  final id = ref.watch(activeAccountIdProvider);
  final raw = ref.watch(openPositionsProvider);
  final closed = ref.watch(closedPositionIdsProvider);
  final list = raw.valueOrNull;
  if (list == null) return raw;
  // A row without an account id (older API) is taken as the active account's.
  bool mine(Position p) => p.accountId.isEmpty || p.accountId == id;
  final own = list.where(mine).toList();
  if (own.isEmpty && list.isNotEmpty) return const AsyncLoading(); // still the previous account's list
  final open = closed.isEmpty ? own : own.where((p) => !closed.contains(p.id)).toList();
  return AsyncData(open.length == list.length ? list : open);
});

/// How long a backend-confirmed trade is kept while the server's positions list has not listed it yet.
const Duration _kConfirmedGrace = Duration(seconds: 10);

/// A position the engine confirmed as opened, and when this client learned of it.
class _ConfirmedOpen {
  _ConfirmedOpen(this.position) : at = DateTime.now();
  final Position position;
  final DateTime at;
}

/// Trades the engine has CONFIRMED as opened (from the order response or the `opened` push),
/// kept outside the autoDispose provider so a refetch that started before the trade
/// committed cannot make it vanish and reappear.
final _confirmedOpensProvider = Provider<Map<String, _ConfirmedOpen>>((_) => <String, _ConfirmedOpen>{});

/// SL / TP the server has CONFIRMED for an open position (a successful PATCH, or the engine's own push),
/// and when. A positions refetch that started before the change committed can still return the OLD
/// levels; they are laid over such a list so the chart line never goes back to a stale price.
class _ConfirmedLevels {
  _ConfirmedLevels(this.sl, this.tp) : at = DateTime.now();
  final double? sl;
  final double? tp;
  final DateTime at;
}

final _confirmedLevelsProvider = Provider<Map<String, _ConfirmedLevels>>((_) => <String, _ConfirmedLevels>{});

/// The last list shown for each account, kept outside the autoDispose provider. Leaving the chart
/// drops the provider's listeners, and a rebuild with nobody listening (the 30 s reconcile tick)
/// loses its previous value - the chart then reopened with no trade lines until the refetch landed.
/// Keyed by account id, so it is only ever replayed for the account it was recorded for.
final _lastPositionsProvider = Provider<Map<String, List<Position>>>((_) => <String, List<Position>>{});

/// Open positions for the active account: the server list, plus any trade the engine has
/// already confirmed that the list has not caught up with yet.
///
/// Nothing is shown on a guess: a position enters via [addConfirmed] / [addConfirmedFill], which
/// are called only from a backend-confirmed fill (`accepted` response with a position id, or the
/// engine's `opened` push). The refetch then reconciles the list against the server.
class OpenPositionsNotifier extends AutoDisposeAsyncNotifier<List<Position>> {
  /// The account the current value belongs to.
  String? _shownFor;

  @override
  Future<List<Position>> build() async {
    // Survive leaving the screen: Trade <-> History <-> Chart must reopen on the last known
    // list (refreshing quietly behind it), never on an empty loader. Still rebuilds when the
    // account changes (watched below) and keeps reconciling on the 30 s tick.
    ref.keepAlive();
    ref.watch(openPositionsTickProvider);
    final id = ref.watch(activeAccountIdProvider);
    if (id == null) return const <Position>[];
    final api = ref.watch(apiClientProvider);
    // A trade the server reports as closed is dropped from the CURRENT list in place. It must
    // not rebuild (refetch) this provider: a Close All reports one closed id per trade, and a
    // rebuild per id both hammers /positions and, overlapping a refresh, blanked the list.
    ref.listen<Set<String>>(closedPositionIdsProvider, (_, closedNow) {
      final cur = state.valueOrNull;
      if (state.isLoading || cur == null || !cur.any((p) => closedNow.contains(p.id))) return;
      state = AsyncData([for (final p in cur) if (!closedNow.contains(p.id)) p]);
    });
    // Remember every settled list for this account, and reopen on it (minus anything the server has
    // since reported closed) while the refetch runs behind it. A different account has no entry, so
    // another account's trades are never shown as current.
    final last = ref.read(_lastPositionsProvider);
    listenSelf((_, next) {
      final v = next.valueOrNull;
      if (v != null && !next.isLoading) last[id] = v;
    });
    // A reload for a DIFFERENT account must not keep showing the previous account's trades as its
    // own: Riverpod hands the previous account's list on as the "previous value" of the reload, and
    // that is applied after build() returns, so it is replaced just after (before any frame paints).
    final switched = _shownFor != null && _shownFor != id;
    _shownFor = id;
    final remembered = last[id];
    List<Position>? replay() {
      if (remembered == null) return null;
      final closedNow = ref.read(closedPositionIdsProvider);
      return [for (final p in remembered) if (!closedNow.contains(p.id)) p];
    }

    if (switched) {
      Future.microtask(() {
        if (_shownFor != id || !state.isLoading) return;
        final r = replay();
        // No remembered list for this account: show none rather than the other account's trades.
        state = AsyncData(r ?? const <Position>[]);
      });
    } else if (remembered != null && state.valueOrNull == null) {
      state = AsyncData(replay()!);
    }
    final startedAt = DateTime.now();
    final data = await api.get('/positions', query: {'accountId': id, 'status': 'OPEN', 'fresh': '1'}) as List;
    final closed = ref.read(closedPositionIdsProvider);
    final fetched = data
        .map((e) => Position.fromJson(e as Map<String, dynamic>))
        .where((p) => !closed.contains(p.id))
        .toList();
    return _withLevels(_withConfirmed(id, fetched, closed, startedAt), startedAt);
  }

  /// Confirmed SL / TP laid over a fetched list. A fetch that began before the change was confirmed may
  /// carry the old levels, so the confirmed ones win; once the server list agrees (or the entry is old
  /// enough that a later fetch must have seen it) the entry is dropped.
  List<Position> _withLevels(List<Position> list, DateTime startedAt) {
    final levels = ref.read(_confirmedLevelsProvider);
    if (levels.isEmpty) return list;
    return [
      for (final p in list)
        () {
          final c = levels[p.id];
          if (c == null) return p;
          final agrees = p.slPrice == c.sl && p.tpPrice == c.tp;
          if (agrees || (c.at.isBefore(startedAt) && DateTime.now().difference(c.at) > _kConfirmedGrace)) {
            levels.remove(p.id);
            return p;
          }
          return p.copyWith(slPrice: c.sl, tpPrice: c.tp);
        }(),
    ];
  }

  /// The server confirmed new SL / TP for an open position (null clears one): show them now, exactly as
  /// confirmed, without waiting for a refetch or a later push.
  ///
  /// [fromPush] marks the engine's own periodic frames: those repeat the current levels all the time (no
  /// change, nothing to do), and one that was already on its way when this device's change committed
  /// still carries the OLD levels, so it never overrides a change confirmed in the last few seconds.
  void applyConfirmedLevels(String id, {required double? sl, required double? tp, bool fromPush = false}) {
    final levels = ref.read(_confirmedLevelsProvider);
    final cur = state.valueOrNull;
    final shown = cur?.where((p) => p.id == id).firstOrNull;
    if (fromPush) {
      final recent = levels[id];
      if (recent != null && DateTime.now().difference(recent.at) < _kPushIgnoreAfterConfirm && (recent.sl != sl || recent.tp != tp)) return;
      if (shown == null || (shown.slPrice == sl && shown.tpPrice == tp)) return;
    }
    levels[id] = _ConfirmedLevels(sl, tp);
    if (cur == null) return;
    state = AsyncData([for (final p in cur) p.id == id ? p.copyWith(slPrice: sl, tpPrice: tp) : p]);
  }

  /// The server confirmed a partial close: the position stays, with the volume that is left. The refetch
  /// that follows the close reconciles everything else on the row.
  void applyConfirmedVolume(String id, double volume) {
    final cur = state.valueOrNull;
    if (cur == null || !cur.any((p) => p.id == id && p.volume != volume)) return;
    final next = [for (final p in cur) p.id == id ? p.copyWith(volume: volume) : p];
    state = state.isLoading ? AsyncLoading<List<Position>>().copyWithPrevious(AsyncData(next)) : AsyncData(next);
  }

  /// Fetched rows plus confirmed opens the server list does not carry yet. A confirmed trade
  /// the list is still missing is kept only if it was confirmed AFTER this fetch began (the
  /// query may simply predate the commit); one the server omitted from a later fetch is gone.
  List<Position> _withConfirmed(String accountId, List<Position> fetched, Set<String> closed, DateTime startedAt) {
    final confirmed = ref.read(_confirmedOpensProvider);
    final have = {for (final p in fetched) p.id};
    final extra = <Position>[];
    confirmed.removeWhere((pid, c) {
      if (closed.contains(pid) || c.position.accountId != accountId) return true;
      if (have.contains(pid)) return true; // the list caught up
      // A fetch that began after the confirmation can still miss the trade: the position row is
      // committed a moment after the order response, so a refetch in that window returns the OLD
      // list. Dropping the trade then made it blink out and back (a "refresh") - more often the
      // more trades are open, as each fill triggers its own refetch. Keep it for a short grace; only
      // a trade the server still omits after that is gone.
      if (c.at.isBefore(startedAt) && DateTime.now().difference(c.at) > _kConfirmedGrace) return true;
      extra.add(c.position);
      return false;
    });
    if (extra.isEmpty) return fetched;
    return [...extra, ...fetched];
  }

  /// Show a trade the engine has confirmed as opened, without waiting for a refetch.
  void addConfirmed(Position p) {
    final accountId = ref.read(activeAccountIdProvider);
    if (accountId == null || p.accountId != accountId) return;
    if (ref.read(closedPositionIdsProvider).contains(p.id)) return;
    ref.read(_confirmedOpensProvider).putIfAbsent(p.id, () => _ConfirmedOpen(p));
    final cur = state.valueOrNull;
    if (cur == null || cur.any((x) => x.id == p.id)) return;
    state = AsyncData([p, ...cur]);
  }

  /// Confirmed fill from `POST /orders` (`accepted` with a `positionId`): the response carries
  /// the id and the real fill price; the rest is what was submitted. Returns false (and adds
  /// nothing) unless the backend actually returned a position.
  bool addConfirmedFill(
    Map<dynamic, dynamic> res, {
    required String accountId,
    required String symbol,
    required int digits,
    required String side,
    required double volume,
    double? slPrice,
    double? tpPrice,
  }) {
    final pid = res['positionId'];
    final fill = double.tryParse('${res['fillPrice']}');
    if (res['accepted'] != true || pid is! String || pid.isEmpty || fill == null) return false;
    final filled = double.tryParse('${res['filledVolume']}') ?? volume;
    addConfirmed(Position(
      id: pid,
      accountId: accountId,
      side: side,
      status: 'OPEN',
      volume: filled,
      openPrice: fill,
      slPrice: slPrice,
      tpPrice: tpPrice,
      profit: 0,
      swap: 0,
      symbol: symbol,
      digits: digits,
      openedAt: DateTime.now(),
    ));
    return true;
  }
}

/// Runs [run] now, and at most ONE more time if more requests arrived while it was running.
/// No timer and no wait: the first request starts immediately and a burst of N collapses into
/// the in-flight fetch plus a single trailing one, instead of N restarted fetches that each
/// discard the previous result.
class SingleFlight {
  SingleFlight(this._run);
  final Future<void> Function() _run;
  bool _busy = false;
  bool _again = false;

  void request() {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    _loop();
  }

  Future<void> _loop() async {
    try {
      do {
        _again = false;
        try {
          await _run().timeout(const Duration(seconds: 30));
        } catch (_) {/* the next request retries; never wedge the loop */}
      } while (_again);
    } finally {
      _busy = false;
    }
  }
}

/// Refetch the open positions (coalesced). Prefer this to `ref.invalidate(openPositionsProvider)`
/// on hot paths such as a burst of fills.
final positionsRefreshProvider = Provider<SingleFlight>((ref) {
  return SingleFlight(() async {
    // Wait for the reload to land by listening to the provider (reading `.future` here
    // dropped the list's previous value, which put a loader on the Positions list).
    final done = Completer<void>();
    final sub = ref.listen<AsyncValue<List<Position>>>(openPositionsProvider, (_, next) {
      if (!next.isLoading && !done.isCompleted) done.complete();
    });
    try {
      ref.invalidate(openPositionsProvider);
      await done.future;
    } finally {
      sub.close();
    }
  });
});

/// Refetch the account list (coalesced).
final accountsRefreshProvider = Provider<SingleFlight>((ref) {
  return SingleFlight(() async {
    ref.invalidate(accountsProvider);
    await ref.read(accountsProvider.future);
  });
});

/// The user's selected chart timeframe. Persisted to disk (SharedPreferences)
/// so it survives not just navigating away and back, but a full app restart /
/// web page refresh — instead of snapping back to the 5m default. Call
/// `.notifier.set(tf)` to change it.
class ChartTfController extends StateNotifier<Timeframe> {
  ChartTfController() : super(Timeframe.m5) {
    _restore();
  }
  static const _key = 'bt_chart_tf';

  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    final name = p.getString(_key);
    if (name == null) return;
    final match = Timeframe.values.where((t) => t.name == name);
    if (match.isNotEmpty) state = match.first;
  }

  Future<void> set(Timeframe tf) async {
    state = tf;
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, tf.name);
  }
}

final chartTfProvider =
    StateNotifierProvider<ChartTfController, Timeframe>((_) => ChartTfController());

/// The user's selected chart symbol. Persisted to disk (SharedPreferences) so
/// it survives navigating away (e.g. to place a trade) AND a full app restart /
/// web page refresh — instead of falling back to the EURUSD default. Call
/// `.notifier.set(symbol)` to change it.
class ChartSymbolController extends StateNotifier<String> {
  ChartSymbolController() : super('EURUSD') {
    _restore();
  }
  static const _key = 'bt_chart_symbol';

  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    final s = p.getString(_key);
    if (s != null && s.isNotEmpty) state = s;
  }

  Future<void> set(String symbol) async {
    state = symbol;
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, symbol);
  }
}

final chartSymbolProvider =
    StateNotifierProvider<ChartSymbolController, String>((_) => ChartSymbolController());

/// Request key for a chart series.
class ChartReq {
  final String symbol;
  final Timeframe tf;
  const ChartReq(this.symbol, this.tf);

  @override
  bool operator ==(Object o) => o is ChartReq && o.symbol == symbol && o.tf == tf;
  @override
  int get hashCode => Object.hash(symbol, tf);
}

/// Fires periodically so the cached candle history is refetched and stays in
/// step with the server's freshly-pushed completed bars. The *forming* (current)
/// bar is owned client-side (see formingCandleProvider), so this only reconciles
/// finished history — it never resets the live bar.
final _chartTicker = StreamProvider.autoDispose<int>(
  (ref) => Stream<int>.periodic(const Duration(seconds: 30), (i) => i + 1),
);

/// In-memory candle history by [ChartReq]. Survives timeframe switches so the
/// first open downloads history, then TF / revisit is instant from cache.
final _candleCacheProvider =
    StateProvider<Map<ChartReq, List<Candle>>>((_) => const {});

/// Historical-scrollback paging state per series: whether an older-history
/// fetch is in flight (never queue two), and whether the feed confirmed there
/// is nothing further back (stop asking). Read by [CandleChart] to decide
/// whether it is worth calling [loadOlderCandles] again.
class ChartHistoryState {
  const ChartHistoryState({this.loadingOlder = false, this.exhausted = false, this.retryAtMs = 0});
  final bool loadingOlder;
  final bool exhausted;

  /// After a failed page request, don't ask again before this epoch-ms — the
  /// chart re-asks on every rebuild while parked at the edge.
  final int retryAtMs;
  ChartHistoryState copyWith({bool? loadingOlder, bool? exhausted, int? retryAtMs}) => ChartHistoryState(
        loadingOlder: loadingOlder ?? this.loadingOlder,
        exhausted: exhausted ?? this.exhausted,
        retryAtMs: retryAtMs ?? this.retryAtMs,
      );
}

final chartHistoryStateProvider =
    StateProvider.family<ChartHistoryState, ChartReq>((_, __) => const ChartHistoryState());

/// Smallest / largest batch fetched per background request (the gateway caps `limit` at 5000).
/// The batch is sized from the visible range (see [olderBatchFor]) and is never shown to the
/// user as a page - it is just how the one continuous series is filled in.
const int kOlderMinBatch = 500;

/// Bars fetched when a chart series is opened for the first time.
const int kFirstLoadBars = 800;
const int kOlderMaxBatch = 5000;

/// Bars kept in memory per series (MT5's "max bars in chart" idea). Older history beyond this
/// is simply not requested.
const int kMaxLoadedBars = 100000;

/// How many bars to ask for when [visibleBars] are on screen: about four screens' worth, so a
/// zoomed-out chart gets a deep batch and a zoomed-in one stays light.
int olderBatchFor(int visibleBars, {bool urgent = false}) => urgent
    // Less than a screen of history left to the left of the viewport: a small batch comes back fast
    // (little JSON over a slow link); the next, larger batch is chained straight after it.
    ? (visibleBars * 2).clamp(300, kOlderMaxBatch)
    : (visibleBars * 4).clamp(kOlderMinBatch, kOlderMaxBatch);

/// The broker's UTC offset in seconds (the gateway's `BROKER_UTC_OFFSET_SEC`), which decides where
/// H4 and D1 bars begin. Fetched once per session from `/market/clock`; 0 when unavailable, which
/// is the plain UTC grid and exactly what the client did before this existed.
///
/// The last value is saved: the next start has it at once (no round trip in front of the chart) and the clock is
/// asked again behind it, replacing it only if it changed.
const _kOffsetKey = 'bt_broker_offset_sec';

Future<int?> _fetchBrokerOffset(Ref ref) async {
  try {
    final t0 = DateTime.now().millisecondsSinceEpoch;
    final d = await ref.read(apiClientProvider).get('/market/clock');
    final t1 = DateTime.now().millisecondsSinceEpoch;
    // The server's own clock, taken at the middle of the round trip: how far this device's clock is off.
    final server = d is Map ? d['serverEpochMs'] : null;
    if (server is num) serverClockSkewMs = server.toInt() - (t0 + t1) ~/ 2;
    final v = d is Map ? d['brokerUtcOffsetSec'] : null;
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? 0}') ?? 0;
  } catch (_) {
    return null;
  }
}

final brokerOffsetSecProvider = FutureProvider<int>((ref) async {
  ref.watch(sessionEpochProvider);
  ref.watch(apiClientProvider);
  ref.listen(chartResumeEpochProvider, (_, __) => unawaited(_fetchBrokerOffset(ref)));
  int? saved;
  SharedPreferences? prefs;
  try {
    prefs = await SharedPreferences.getInstance();
    saved = prefs.getInt(_kOffsetKey);
  } catch (_) {}
  if (saved != null) {
    serverUtcOffsetSec = saved;
    unawaited(_fetchBrokerOffset(ref).then((fresh) async {
      if (fresh == null || fresh == saved) return;
      try {
        await prefs?.setInt(_kOffsetKey, fresh);
        ref.invalidateSelf();
      } catch (_) {}
    }));
    return saved;
  }
  final fresh = await _fetchBrokerOffset(ref);
  if (fresh != null) unawaited(prefs?.setInt(_kOffsetKey, fresh) ?? Future<void>.value());
  serverUtcOffsetSec = fresh ?? 0;
  return fresh ?? 0;
});

// ── Candles kept on disk ─────────────────────────────────────────────────────────────────────────────
// The newest bars of the series the user has opened are saved, so the next app start opens the chart on them at
// once - no loader - while the current bars are fetched behind them and replace them. They are history only: the
// live price, the forming bar and the buttons all come from the live feed, and the series hides any stored bar at or
// after the bucket that is forming until the server has pushed it ([serverAuthoritativeSeries]).
const _kDiskPrefix = 'bt_candles_v1|';
const _kDiskIndex = 'bt_candles_index_v1';
const _kDiskBars = 300;
const _kDiskSeries = 24;

String _diskKey(ChartReq r) => '$_kDiskPrefix${r.symbol}|${r.tf.api}';

Future<List<Candle>?> _readDiskCandles(ChartReq req) async {
  try {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_diskKey(req));
    if (raw == null) return null;
    final rows = jsonDecode(raw) as List;
    final out = [
      for (final r in rows)
        Candle(t: (r[0] as num).toInt(), o: (r[1] as num).toDouble(), h: (r[2] as num).toDouble(), l: (r[3] as num).toDouble(), c: (r[4] as num).toDouble(), v: (r[5] as num).toDouble()),
    ];
    return out.isEmpty ? null : out;
  } catch (_) {
    return null; // missing, corrupt or no storage: just load from the network
  }
}

Future<void> _writeDiskCandles(ChartReq req, List<Candle> candles) async {
  try {
    if (candles.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    final tail = candles.length > _kDiskBars ? candles.sublist(candles.length - _kDiskBars) : candles;
    await p.setString(_diskKey(req), jsonEncode([for (final c in tail) [c.t, c.o, c.h, c.l, c.c, c.v]]));
    // Keep the most recently used series only, so the storage stays small.
    final key = _diskKey(req);
    final index = (p.getStringList(_kDiskIndex) ?? <String>[])..remove(key);
    index.add(key);
    while (index.length > _kDiskSeries) {
      await p.remove(index.removeAt(0));
    }
    await p.setStringList(_kDiskIndex, index);
  } catch (_) {/* best effort */}
}

/// Historical (completed) candles from the gateway. Cached per symbol+TF so
/// changing timeframe after the first load does not wait on the network again.
final candlesProvider = FutureProvider.autoDispose.family<List<Candle>, ChartReq>((ref, req) async {
  // The offset decides where H4 / D1 bars begin. It is watched (a change rebuilds the series) but not waited for
  // first: it loads alongside the bars, not in front of them.
  final offsetLoaded = ref.watch(brokerOffsetSecProvider.future);
  // Kept but not on screen (another timeframe, a prefetched one, another page): nothing watches it, and it does not fetch in
  // the background. What it missed is fetched when something watches it again. The count lives in the registry so it
  // survives this series being rebuilt (its watchers stay). Registered before the first await: the first watcher is
  // added as soon as the build starts.
  final syncReg = ref.read(_syncRegistryProvider);
  ref.onAddListener(() {
    final n = (syncReg.watchers[req] ?? 0) + 1;
    syncReg.watchers[req] = n;
    if (n == 1 && syncReg.behind.remove(req)) unawaited(_refreshCandles(ref.container, req, queue: true));
  });
  ref.onRemoveListener(() {
    final n = (syncReg.watchers[req] ?? 1) - 1;
    syncReg.watchers[req] = n < 0 ? 0 : n;
  });
  final cache = ref.read(_candleCacheProvider);
  var cached = cache[req];
  var fromDisk = false;
  if (cached == null || cached.isEmpty) {
    final disk = await _readDiskCandles(req);
    if (disk != null) {
      cached = disk;
      fromDisk = true;
      ref.read(_candleCacheProvider.notifier).state = {...ref.read(_candleCacheProvider), req: disk};
      // Saved by an earlier run, it can end long before the market's now: not in step with the server until a
      // synchronisation has succeeded (see [chartSyncedProvider]).
      ref.read(chartSyncedProvider(req).notifier).state = false;
    }
  }
  // KeepAlive while this chart series is in use; cache outlives the provider.
  final link = ref.keepAlive();
  Timer? disposeTimer;
  ref.onCancel(() {
    disposeTimer?.cancel();
    disposeTimer = Timer(const Duration(minutes: 15), link.close);
  });
  ref.onResume(() => disposeTimer?.cancel());
  ref.onDispose(() => disposeTimer?.cancel());

  // Catching up after a reconnect (the app came back from the background, the network returned) is set up whatever way the
  // series was first opened - from memory, from the saved copy or by a first download. It used to be set up only when bars
  // were already held, so a chart opened with nothing cached never re-synchronised on a reconnect until something else
  // happened to rebuild it. Bars that closed while the socket was down were never pushed; the stored (final) ones are what
  // the chart shows for them. A refresh with nothing held yet is skipped: the first download is the one in flight.
  ref.listen(socketEpochProvider, (_, __) => _catchUp(ref.container, req));
  // Back in the foreground (app resumed, browser tab shown again): catch up at once, whether or not the socket noticed it was
  // away - a socket that kept talking does not reconnect, and the bars that closed meanwhile were never pushed to it.
  // (Waking from sleep bumps the same epoch: see marketSocketProvider.)
  ref.listen(chartResumeEpochProvider, (_, __) => _catchUp(ref.container, req));

  // A live bar arrived that does not sit next to the stored ones: fetch what is between.
  ref.listen(serverCandlesProvider.select((m) => _newestPushed(m[ServerCandlesNotifier.seriesKey(req.symbol, req.tf.api)])), (_, __) {
    _checkLiveHole(ref.container, req);
  });
  // Soft background refresh only when we already have data (don't blank UI).
  if (cached != null && cached.isNotEmpty) {
    ref.listen(_chartTicker, (_, __) {
      if (syncReg.isIdle(req)) {
        syncReg.behind.add(req);
      } else {
        _refreshCandles(ref.container, req);
      }
    });
    // Shown from disk, or reopened from memory after a while (the series is rebuilt when the chart comes back after more
    // than its keep-alive): the current bars are fetched right away. Not keyed on [chartSyncedProvider]: a synchronisation
    // that is still trailing rebuilds this series itself and retries on its own backoff.
    final stale = DateTime.now().millisecondsSinceEpoch - (syncReg.lastOkMs[req] ?? 0) > 20000;
    if (fromDisk || stale) Future.microtask(() => _refreshCandles(ref.container, req, queue: true));
    return cached;
  }

  final askedAt = _serverNowSec(ref.container, req);
  final both = await Future.wait<Object>([_fetchCandlesRetrying(ref.container, req), offsetLoaded]);
  final candles = both[0] as List<Candle>;
  ref.read(_candleCacheProvider.notifier).state = {...ref.read(_candleCacheProvider), req: candles};
  ref.read(chartSyncedProvider(req).notifier).state = true;
  _markVerified(ref.container, req, atSec: _vouchedUntil(askedAt, candles, req.tf));
  if (candles.isEmpty) {
    // An empty first answer is not "loaded": for a series that has history it means the provider failed quietly.
    // Ask again a few times before believing it; the chart stays on its empty state meanwhile and recovers by itself.
    _retryEmptyLoad(ref, req);
  } else {
    ref.container.read(_syncRegistryProvider).emptyLoads.remove(req);
    unawaited(_writeDiskCandles(req, candles));
  }
  return candles;
});

/// Whether this series' stored bars are known to reach what the server has stored. False from the moment the series is
/// shown from the saved copy, the socket reconnected or the app came back, until a synchronisation has succeeded. While
/// it is false the chart shows "Updating chart" ([chartUpdatingProvider]). Whatever its value, a live bar after a missing
/// bucket is only drawn once the server has confirmed the bucket is really empty ([liveCandlesProvider]).
final chartSyncedProvider = StateProvider.family<bool, ChartReq>((_, __) => true);

/// Bumped by the app when it returns to the foreground (app resumed, browser tab visible again): every open chart catches
/// up at once.
final chartResumeEpochProvider = StateProvider<int>((_) => 0);

/// Server time (epoch s) at which this series' history was last fetched successfully. A missing bucket that ended before it
/// is a real one (a market break): the server was asked after it and had nothing. Missing buckets after it are not drawn
/// over - the live bars after them wait until a synchronisation has fetched what is between.
final chartVerifiedAtProvider = StateProvider.family<int, ChartReq>((_, __) => 0);

/// A closed bar reaches the server's store a few seconds after it closes; a bucket is only taken as empty when the server
/// was asked this long after it ended.
const int _kStoreLagSec = 10;

/// The chart is catching up and some bars are not drawn yet: show "Updating chart".
final chartUpdatingProvider = Provider.autoDispose.family<bool, ChartReq>((ref, req) {
  final history = ref.watch(candlesProvider(req)).valueOrNull;
  if (history == null || history.isEmpty) return false;
  if (!ref.watch(chartSyncedProvider(req))) return true;
  final pushed = ref.watch(serverCandlesProvider.select((m) => m[ServerCandlesNotifier.seriesKey(req.symbol, req.tf.api)]));
  final offset = ref.watch(brokerOffsetSecProvider).valueOrNull ?? 0;
  final verified = ref.watch(chartVerifiedAtProvider(req));
  final liveSince = _inServerSec(ref.watch(socketLiveSinceProvider));
  return !identical(_pushedInStep(history, pushed, req.tf, offset, verified, liveSinceSec: liveSince), pushed);
});

/// Server time now: the gateway's clock when it has been measured ([serverClockSkewMs]), else a fresh quote's own timestamp
/// (the clock the bars are bucketed by), else this device's clock.
int _serverNowSec(ProviderContainer c, ChartReq req) {
  if (serverClockSkewMs != null) return serverNowMs() ~/ 1000;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  var ts = c.read(quotesProvider)[req.symbol]?.ts ?? 0;
  if (ts > 1000000000000) ts = ts ~/ 1000;
  return ts > 0 && (now - ts).abs() <= _kFreshQuoteSec ? ts : now;
}

/// A time on this device's clock (epoch ms) as server time (epoch s).
int _inServerSec(int deviceMs) => (deviceMs + (serverClockSkewMs ?? 0)) ~/ 1000;

/// Up to when an answer requested at [askedAt] vouches that the server had no more bars. With the server clock not measured
/// yet, a device clock that runs ahead must not vouch for time the server has not reached: it is capped at the end of the
/// newest bar the server returned.
int _vouchedUntil(int askedAt, List<Candle> got, Timeframe tf) {
  if (serverClockSkewMs != null || got.isEmpty) return askedAt;
  final cap = got.last.t + tf.seconds;
  return askedAt < cap ? askedAt : cap;
}

void _markVerified(ProviderContainer c, ChartReq req, {int? atSec}) {
  try {
    c.read(chartVerifiedAtProvider(req).notifier).state = atSec ?? _serverNowSec(c, req);
    c.read(_syncRegistryProvider).lastOkMs[req] = DateTime.now().millisecondsSinceEpoch;
  } catch (_) {/* container gone */}
}

/// The app came back, the socket reconnected or the device woke: not in step until a synchronisation has succeeded.
void _catchUp(ProviderContainer c, ChartReq req) {
  try {
    // Live bars from before now may not have been received (frozen app, sleeping device): only a fetch vouches for them.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (c.read(socketLiveSinceProvider) < now) c.read(socketLiveSinceProvider.notifier).state = now;
    c.read(chartSyncedProvider(req).notifier).state = false;
    final reg = c.read(_syncRegistryProvider);
    if (reg.isIdle(req)) {
      reg.behind.add(req); // not on screen: fetched when it is shown again
      return;
    }
  } catch (_) {
    return;
  }
  unawaited(_refreshCandles(c, req, queue: true));
}

/// Waits (ms) before each further attempt to bring the stored bars in step, after a failed or still-trailing
/// synchronisation. After the last one the regular 30 s ticker keeps trying. Mutable for tests only.
@visibleForTesting
List<int> debugSyncRetryMs = const [1500, 3000, 6000, 12000];

/// Waits (ms) between the attempts of the very first download of a series. Mutable for tests only.
@visibleForTesting
List<int> debugFirstLoadRetryMs = const [800, 2000];

/// How long to wait before believing an empty page of history (ms). Mutable for tests only.
@visibleForTesting
int debugEmptyRecheckMs = 600;

/// One history request of a synchronisation may take this long; past it the attempt counts as failed and is retried
/// (a request sent while the network was still waking up can otherwise hang for the client's full timeout).
const Duration _kSyncRequestTimeout = Duration(seconds: 10);

/// Per-container bookkeeping of the synchronisation, so timers die with the container and nothing leaks between
/// containers (tests, a sign-out).
class _SyncRegistry {
  final refreshing = <ChartReq>{};
  // Triggers that arrived while a synchronisation of the same series was running: it runs once more afterwards instead of
  // the trigger being dropped (the running one may have been sent before the network came back).
  final again = <ChartReq>{};
  final lastOkMs = <ChartReq, int>{};
  // How many watch each series (none: kept but not on screen), and those not on screen that missed a catch-up meanwhile.
  final watchers = <ChartReq, int>{};
  final behind = <ChartReq>{};
  bool isIdle(ChartReq req) => (watchers[req] ?? 0) == 0;
  final timers = <ChartReq, Timer>{};
  final attempts = <ChartReq, int>{};
  final emptyLoads = <ChartReq, int>{};
  bool disposed = false;

  void dispose() {
    disposed = true;
    for (final t in timers.values) {
      t.cancel();
    }
    timers.clear();
  }
}

final _syncRegistryProvider = Provider<_SyncRegistry>((ref) {
  final r = _SyncRegistry();
  ref.onDispose(r.dispose);
  return r;
});

int _newestPushed(Map<int, Candle>? m) {
  if (m == null || m.isEmpty) return 0;
  var t = 0;
  for (final k in m.keys) {
    if (k > t) t = k;
  }
  return t;
}

/// True when the first live bar after [history] is not the very next bucket: some bucket between them is missing.
bool historyHasHoleBeforeLive(List<Candle> history, Map<int, Candle>? pushed, Timeframe tf, int brokerOffsetSec) {
  if (history.isEmpty || pushed == null || pushed.isEmpty) return false;
  final last = history.last.t;
  int? first;
  for (final t in pushed.keys) {
    if (t > last && (first == null || t < first)) first = t;
  }
  return first != null && first > tf.nextBucketStart(last, brokerOffsetSec: brokerOffsetSec);
}

/// The live bars that may be drawn after [history]: the ones that replace a stored bar, and after the stored ones only an
/// unbroken run - each the very next bucket of the one before. A missing bucket stops the run unless the server was asked
/// after it ended ([verifiedAtSec], see [chartVerifiedAtProvider]) and had nothing, or it began while every live bar was
/// reaching this device ([liveSinceSec], see [socketLiveSinceProvider]): then it is a real break (a closed market, a
/// minute without trades) and the run continues. So a live bar is never drawn after bars that are merely not fetched yet, and the chart
/// shows its last complete stretch until they are.
///
/// Returns [pushed] itself (the same instance) when every bar may be drawn.
Map<int, Candle>? _pushedInStep(List<Candle> history, Map<int, Candle>? pushed, Timeframe tf, int offset, int verifiedAtSec,
    {required int liveSinceSec}) {
  if (pushed == null || pushed.isEmpty || history.isEmpty) return pushed;
  final last = history.last.t;
  final after = [for (final t in pushed.keys) if (t > last) t];
  if (after.isEmpty) return pushed;
  after.sort();
  var prev = last;
  for (var i = 0; i < after.length; i++) {
    final t = after[i];
    final expected = tf.nextBucketStart(prev, brokerOffsetSec: offset);
    // Missing buckets: real when the server was asked after them, or when they began while the live stream was
    // reaching this device (it would have pushed them).
    if (t > expected && t + _kStoreLagSec > verifiedAtSec && expected < liveSinceSec) {
      final cut = after.sublist(i).toSet();
      return {for (final e in pushed.entries) if (!cut.contains(e.key)) e.key: e.value};
    }
    prev = t;
  }
  return pushed;
}

bool _hasUnverifiedHole(ProviderContainer c, ChartReq req, List<Candle> history) {
  final pushed = c.read(serverCandlesProvider)[ServerCandlesNotifier.seriesKey(req.symbol, req.tf.api)];
  final offset = c.read(brokerOffsetSecProvider).valueOrNull ?? 0;
  final verified = c.read(chartVerifiedAtProvider(req));
  return !identical(_pushedInStep(history, pushed, req.tf, offset, verified, liveSinceSec: _inServerSec(c.read(socketLiveSinceProvider))), pushed);
}

/// A live bar arrived that is not drawn because bars before it are missing: fetch them. Each new live bar asks again, so
/// a catch-up that ran out of retries is picked up again on the next bar.
void _checkLiveHole(ProviderContainer c, ChartReq req) {
  try {
    final reg = c.read(_syncRegistryProvider);
    if (reg.disposed) return;
    final held = c.read(_candleCacheProvider)[req];
    if (held == null || held.isEmpty) return;
    if (_hasUnverifiedHole(c, req, held)) unawaited(_refreshCandles(c, req));
  } catch (_) {/* container gone */}
}

/// The first download, with a couple of quick retries for a slow or briefly unavailable network: only a failure that
/// persists reaches the chart as an error.
Future<List<Candle>> _fetchCandlesRetrying(ProviderContainer c, ChartReq req) async {
  final waits = debugFirstLoadRetryMs;
  for (var i = 0;; i++) {
    try {
      return await _fetchCandles(c, req);
    } catch (_) {
      if (i >= waits.length) rethrow;
      await Future<void>.delayed(Duration(milliseconds: waits[i]));
    }
  }
}

void _retryEmptyLoad(Ref ref, ChartReq req) {
  final reg = ref.container.read(_syncRegistryProvider);
  final n = reg.emptyLoads[req] ?? 0;
  final waits = debugSyncRetryMs;
  if (n >= waits.length) return; // asked enough times: this series really is empty
  reg.emptyLoads[req] = n + 1;
  final t = Timer(Duration(milliseconds: waits[n]), ref.invalidateSelf);
  ref.onDispose(t.cancel);
}

Future<List<Candle>> _fetchCandles(ProviderContainer c, ChartReq req, {int? before, int? limit}) async {
  final api = c.read(apiClientProvider);
  final data = await api.get('/market/candles', query: {
    'symbol': req.symbol,
    'tf': req.tf.api,
    // The first load is only the newest bars (enough for the first screen and the indicators): a deep 5000-bar
    // answer was ~490 KB on M1 and the chart waited for all of it. Older bars follow in the background as the
    // viewport nears the oldest loaded one (see [ChartHistoryLoader]), so nothing is lost - it just arrives later.
    'limit': '${limit ?? (before == null ? kFirstLoadBars : kOlderMinBatch)}',
    if (before != null) 'before': '$before',
  }) as List;
  return data.map((e) => Candle.fromJson(e)).toList();
}

/// Merge a freshly-fetched (always latest-tail) series over the cached one by
/// timestamp: the fresh fetch wins where they overlap (it reflects the latest
/// close/high/low), but anything older that the fresh fetch doesn't cover
/// (i.e. history already paged in via [loadOlderCandles]) is kept rather than
/// dropped. A plain overwrite here would silently undo every "scroll back"
/// page the next time the 30s soft-refresh ticks.
List<Candle> _mergeKeepingOlder(List<Candle>? existing, List<Candle> fresh) {
  if (existing == null || existing.isEmpty) return fresh;
  if (fresh.isEmpty) return existing;
  final byT = <int, Candle>{for (final c in existing) c.t: c};
  for (final c in fresh) {
    byT[c.t] = c;
  }
  final times = byT.keys.toList()..sort();
  return [for (final t in times) byT[t]!];
}

/// Latest-tail size for the 30s soft refresh: enough to overlap what is cached when the app was only briefly away.
const int _kRefreshTail = 600;

/// Bars to ask for so the answer reaches back to the newest held bar ([lastHeldT]) in one request: the whole stretch
/// that was missed (plus a small overlap), at least the usual tail, at most the gateway's cap. Longer stretches are
/// bridged page by page ([_bridgeGap]).
int _refreshLimit(Timeframe tf, int lastHeldT, int nowSec) {
  final missed = (nowSec - lastHeldT) ~/ tf.seconds + 10;
  return missed.clamp(_kRefreshTail, kOlderMaxBatch);
}

/// How many pages (each [kFirstLoadBars] bars) a gap behind the newest bars may be filled with before the stale bars
/// are dropped instead. Past that the missing stretch is longer than it is worth fetching in one go: the chart keeps
/// the contiguous recent bars and the older ones load as the user scrolls back (the server decides how far).
const int _kGapMaxPages = 12;

/// Fresh bars that do not reach back to [haveLastT] leave a hole between what is held and what just arrived (the app was
/// closed or in the background for a while). Fetch the missing stretch backwards from the fresh bars with the same `before`
/// cursor the scroll-back uses, one small page at a time, until it meets the held bars or the budget is spent.
///
/// An empty page is NOT taken as "there is nothing earlier": the held bars are older than these, so the server did have
/// earlier bars once, and an empty answer can be a provider failure (an older gateway answered [] on one). It is asked
/// again after a moment; if it is still empty the stretch cannot be filled now, and the held bars are cut off like when the
/// budget is spent: the contiguous recent bars stay, the stale ones go (older history is asked for again as the user
/// scrolls back), and no hole is kept as if it were loaded.
///
/// Returns the bars to merge and whether the held bars are still cut off from them ([cutOff]).
Future<({List<Candle> bars, bool cutOff})> _bridgeGap(ProviderContainer c, ChartReq req, List<Candle> fresh, int haveLastT) async {
  var bars = fresh;
  for (var page = 0; page < _kGapMaxPages && bars.isNotEmpty && bars.first.t > haveLastT; page++) {
    var older = await _fetchCandles(c, req, before: bars.first.t, limit: kFirstLoadBars);
    var prior = older.where((x) => x.t < bars.first.t).toList()..sort((x, y) => x.t.compareTo(y.t));
    if (prior.isEmpty) {
      await Future<void>.delayed(Duration(milliseconds: debugEmptyRecheckMs));
      older = await _fetchCandles(c, req, before: bars.first.t, limit: kFirstLoadBars);
      prior = older.where((x) => x.t < bars.first.t).toList()..sort((x, y) => x.t.compareTo(y.t));
    }
    if (prior.isEmpty) return (bars: bars, cutOff: true);
    bars = [...prior, ...bars];
  }
  return (bars: bars, cutOff: bars.isNotEmpty && bars.first.t > haveLastT);
}

/// One synchronisation of the held bars with the server. True when the stored bars are now known to be in step with the live
/// ones; false when it has to be tried again: the request failed, or the live bar still sits after a short hole (the server
/// has not stored the bars in between yet).
Future<bool> _syncOnce(ProviderContainer c, ChartReq req) async {
  try {
    final have = c.read(_candleCacheProvider)[req];
    final holding = have != null && have.isNotEmpty;
    final askedAt = _serverNowSec(c, req);
    var fresh = await _fetchCandles(c, req, limit: holding ? _refreshLimit(req.tf, have.last.t, askedAt) : null)
        .timeout(_kSyncRequestTimeout);
    // Holding bars, the newest of the server cannot be an empty list: that is a provider failure, not an answer.
    if (holding && fresh.isEmpty) return false;
    var dropHeld = false;
    if (holding && fresh.isNotEmpty && fresh.first.t > have.last.t) {
      final bridged = await _bridgeGap(c, req, fresh, have.last.t).timeout(_kSyncRequestTimeout * 2);
      fresh = bridged.bars;
      dropHeld = bridged.cutOff; // too long to fill now: do not leave a hole, keep the contiguous recent bars
    }
    final cache = c.read(_candleCacheProvider);
    final merged = dropHeld ? fresh : _mergeKeepingOlder(cache[req], fresh);
    c.read(_candleCacheProvider.notifier).state = {...cache, req: merged};
    if (dropHeld) {
      // The bars before the kept ones were dropped: older history may be asked for again.
      c.read(chartHistoryStateProvider(req).notifier).state = const ChartHistoryState();
    }
    unawaited(_writeDiskCandles(req, merged));
    _markVerified(c, req, atSec: _vouchedUntil(askedAt, merged, req.tf));
    // Live bars still sit after a missing bucket the server was not asked about late enough (bars still landing in its
    // store): not in step yet, try again shortly.
    final trailing = merged.isNotEmpty && _hasUnverifiedHole(c, req, merged);
    c.read(chartSyncedProvider(req).notifier).state = !trailing;
    // Through the container: the series asks itself to be rebuilt, which the provider's own ref does not allow.
    c.invalidate(candlesProvider(req));
    return !trailing;
  } catch (_) {
    return false; // keep serving what is held; the caller retries
  }
}

/// [queue]: a trigger that must not be lost (the app came back, the socket reconnected) - if a synchronisation is already
/// running it runs once more afterwards. The ticker and the live-bar check do not queue: the running one covers them and
/// retries on its own.
Future<void> _refreshCandles(ProviderContainer c, ChartReq req, {bool retry = false, bool queue = false}) async {
  final _SyncRegistry reg;
  try {
    reg = c.read(_syncRegistryProvider);
  } catch (_) {
    return; // the container is gone (teardown)
  }
  if (reg.disposed) return;
  final held = c.read(_candleCacheProvider)[req];
  if (held == null || held.isEmpty) return; // the first download is still the one in flight
  if (!retry) {
    // A fresh trigger (ticker, resume, reconnect, a new live bar) supersedes a retry that is still waiting and starts the
    // backoff afresh.
    reg.timers.remove(req)?.cancel();
    reg.attempts.remove(req);
  }
  if (!reg.refreshing.add(req)) {
    // One synchronisation per series at a time (ticker, resume and reconnect can overlap) - but a trigger is never lost:
    // the running one may have been sent before the network came back, so it runs once more when that one ends.
    if (queue) reg.again.add(req);
    return;
  }
  bool inStep;
  try {
    inStep = await _syncOnce(c, req);
  } finally {
    reg.refreshing.remove(req);
  }
  if (reg.disposed) return;
  if (reg.again.remove(req)) {
    unawaited(_refreshCandles(c, req, queue: true));
    return;
  }
  if (inStep) {
    reg.attempts.remove(req);
    return;
  }
  final n = reg.attempts[req] ?? 0;
  final waits = debugSyncRetryMs;
  if (n >= waits.length) {
    reg.attempts.remove(req);
    // Out of attempts. Stop holding the live bar back: what is between is real as far as this device can tell (a closed
    // market, a slow server), and the ticker keeps trying.
    try {
      c.read(chartSyncedProvider(req).notifier).state = true;
    } catch (_) {}
    return;
  }
  reg.attempts[req] = n + 1;
  reg.timers[req] = Timer(Duration(milliseconds: waits[n]), () {
    reg.timers.remove(req);
    unawaited(_refreshCandles(c, req, retry: true));
  });
}

/// Fetch and prepend one page of history older than what is currently loaded
/// for a [ChartReq]. Guards against a duplicate in-flight request and against
/// re-asking once the feed has confirmed there is nothing further back, and
/// never touches the already-loaded tail (no full reload, no jump — the
/// existing bars keep the same distance-from-newest, so the viewport the user
/// is looking at does not move).
///
/// A plain top-level `Future<void> Function(Ref, ChartReq)` cannot be called
/// with a widget's `WidgetRef` (Riverpod keeps `Ref` and `WidgetRef` as
/// separate types on purpose — a widget may not `ref.watch` outside build).
/// Wrapping the body in a provider sidesteps that cleanly: `ref.read(...)` on
/// either kind of ref is always valid and returns this loader, built with the
/// real provider-side [Ref] it then uses internally.
final chartHistoryLoaderProvider =
    Provider.autoDispose.family<ChartHistoryLoader, ChartReq>((ref, req) => ChartHistoryLoader(ref, req));

class ChartHistoryLoader {
  ChartHistoryLoader(this._ref, this._req);
  final Ref _ref;
  final ChartReq _req;

  /// Called by [CandleChart] as the viewport nears the oldest loaded bar. Runs silently in the
  /// background: the bars already on screen are never replaced or moved (the chart's scroll offset
  /// is measured from the newest bar, so older bars appended on the left do not shift it).
  /// [visibleBars] is what is currently on screen and sizes the batch (see [olderBatchFor]).
  Future<void> loadOlder({int visibleBars = 0, bool urgent = false}) async {
    final ref = _ref;
    final req = _req;
    final st = ref.read(chartHistoryStateProvider(req));
    if (st.loadingOlder || st.exhausted || DateTime.now().millisecondsSinceEpoch < st.retryAtMs) return;
    final have = ref.read(_candleCacheProvider)[req];
    if (have == null || have.isEmpty) return;
    if (have.length >= kMaxLoadedBars) return;
    ref.read(chartHistoryStateProvider(req).notifier).state = st.copyWith(loadingOlder: true);
    try {
      // Timestamp cursor: ask for bars strictly older than the oldest one we hold.
      final oldestT = have.first.t;
      final batch = olderBatchFor(visibleBars, urgent: urgent);
      var older = await _fetchCandles(ref.container, req, before: oldestT, limit: batch);
      // An empty page is believed only when a second asking confirms it: one can be a provider hiccup (an older gateway
      // answered [] on a failure), and "exhausted" would stop the chart asking for older bars for good. A failure of the
      // second asking is a failure like any other (retried later), never "the start of history".
      if (!older.any((x) => x.t < oldestT)) {
        await Future<void>.delayed(Duration(milliseconds: debugEmptyRecheckMs));
        older = await _fetchCandles(ref.container, req, before: oldestT, limit: batch);
      }
      // Re-read the cache AFTER the await: a soft refresh may have merged newer bars meanwhile,
      // and writing back the pre-request snapshot would silently undo it.
      final current = ref.read(_candleCacheProvider)[req] ?? have;
      final cursor = current.first.t;
      final distinct = older.where((c) => c.t < cursor).toList()..sort((a, b) => a.t.compareTo(b.t));
      if (distinct.isEmpty) {
        ref.read(chartHistoryStateProvider(req).notifier).state =
            const ChartHistoryState(loadingOlder: false, exhausted: true);
        return;
      }
      final cache = ref.read(_candleCacheProvider);
      ref.read(_candleCacheProvider.notifier).state = {
        ...cache,
        req: [...distinct, ...current],
      };
      // Only an empty batch proves the start of history: a rolled-up batch can legitimately
      // hold fewer bars than asked for and still have more behind it.
      ref.read(chartHistoryStateProvider(req).notifier).state = const ChartHistoryState();
      // The value is already in the cache; this just re-publishes it (the old list stays on
      // screen meanwhile - see liveCandlesProvider - so there is no loading state).
      ref.invalidate(candlesProvider(req));
    } catch (_) {
      // The chart may have been closed while the (now longer) request or its confirmation was under way.
      try {
        ref.read(chartHistoryStateProvider(req).notifier).state =
            st.copyWith(loadingOlder: false, retryAtMs: DateTime.now().millisecondsSinceEpoch + 5000);
      } catch (_) {}
    }
  }
}

/// Start loading [symbol]'s newest bars on the timeframe the chart will open on, without waiting for the chart:
/// called when the user taps a symbol in Quotes and when the app starts, so by the time the Chart is on screen
/// the request is already done (or well under way) and there is no loader. Safe to call repeatedly - the series
/// is kept once loaded - and a failure is ignored, the chart then simply loads it itself.
final chartWarmerProvider = Provider<void Function(String symbol)>((ref) => (String symbol) => unawaited(_warmChart(ref, symbol)));

/// [symbol] empty = the symbol the chart was last on. The saved symbol and timeframe are read from storage rather
/// than from the controllers, which restore them a moment after start - warming the default series instead of the
/// one the chart will open on would be wasted work.
Future<void> _warmChart(Ref ref, String symbol) async {
  try {
    String sym = symbol;
    var tf = ref.read(chartTfProvider);
    try {
      final p = await SharedPreferences.getInstance();
      if (sym.isEmpty) sym = p.getString('bt_chart_symbol') ?? '';
      final saved = p.getString('bt_chart_tf');
      final hit = Timeframe.values.where((t) => t.name == saved);
      if (hit.isNotEmpty) tf = hit.first;
    } catch (_) {}
    if (sym.isEmpty) return;
    final req = candlesProvider(ChartReq(sym, tf));
    // Listened to while it loads, so a failure is a plain error state here and not an unhandled one.
    final sub = ref.container.listen<AsyncValue<List<Candle>>>(req, (_, __) {});
    // A failed warm-up must not leave its error cached for the chart: drop it, the chart then loads afresh.
    await ref.read(req.future).then((_) {}, onError: (_) => ref.invalidate(req)).whenComplete(sub.close);
  } catch (_) {}
}

/// Warm every timeframe for [symbol] so TF chips switch instantly after first open.
Future<void> prefetchChartHistory(
  String symbol,
  Future<List<Candle>> Function(ChartReq req) load,
) async {
  for (final tf in Timeframe.values) {
    try {
      await load(ChartReq(symbol, tf));
    } catch (_) {
      // Ignore individual TF failures; chart still works for loaded TFs.
    }
  }
}

/// The latest accepted price of the current bucket, tracked from this device's tick stream.
///
/// It drives the live price line only. It is NOT drawn as a candle and never feeds one: the bar
/// that is forming is the server's (see [serverAuthoritativeSeries]), so a tick this device saw
/// but the server did not can never become a high or low.
class FormingCandle {
  final int bucket; // bar open time, epoch seconds, aligned to tf
  final double o, h, l, c;
  const FormingCandle(this.bucket, this.o, this.h, this.l, this.c);
  Candle toCandle() => Candle(t: bucket, o: o, h: h, l: l, c: c, v: 0);
}

class FormingCandleNotifier extends StateNotifier<FormingCandle?> {
  FormingCandleNotifier(this._ref, this._req) : super(null) {
    // React to every live tick for this symbol. Chart bars are BID-based (MT5
    // convention, and the bridge pushes MT5 bid bars), so the forming bar tracks
    // the bid — this keeps it flush with the completed history (no half-spread
    // step when a bar closes).
    _ref.listen<Tick?>(
      quotesProvider.select((m) => m[_req.symbol]),
      (_, t) {
        if (t != null) _onPrice(t);
      },
      fireImmediately: true,
    );
    // Roll the bar on the clock so it completes on time even on a quiet market.
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _roll());
  }

  final Ref _ref;
  final ChartReq _req;
  Timer? _timer;

  /// Prefer the tick's market timestamp so the forming bar stays locked to the
  /// same clock as the server candle buckets (avoids price-line / candle drift
  /// when the device clock is skewed).
  int _bucketFor(Tick? t) {
    var ts = t?.ts ?? 0;
    if (ts > 1000000000000) ts = ts ~/ 1000; // ms → sec
    if (ts <= 0) ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return _req.tf.bucketStart(ts, brokerOffsetSec: _ref.read(brokerOffsetSecProvider).valueOrNull ?? 0);
  }

  /// A single tick further than this fraction from the bar's last close is held back until
  /// a second tick agrees with it (see [_onPrice]).
  static const double _jumpFrac = 0.002;
  double? _pendingJump;

  /// Reject ticks that cannot be a real quote: a non-positive bid, or a bid / ask so far
  /// apart (> 1 % of price) that one side is clearly stale or wrong.
  bool _plausible(Tick t) {
    if (!(t.bid > 0)) return false;
    if (t.ask > 0 && (t.ask - t.bid).abs() > t.bid * 0.01) return false;
    return true;
  }

  void _onPrice(Tick tick) {
    if (!_plausible(tick)) return;
    final mid = tick.bid;
    final cur = state;
    final b = _bucketFor(tick);
    // Spike guard. The forming bar is built here from raw ticks, and one bad bid (a
    // stale or mis-quoted tick) used to stretch its high / low into a long wick that
    // vanished when the server's finished bar replaced it at close. A tick that jumps
    // more than [_jumpFrac] from the current close is therefore NOT drawn on its own; it
    // is drawn only once a following tick lands near it too (a real move / gap), and a
    // lone spike that the next tick abandons is dropped.
    if (cur != null && b >= cur.bucket && cur.c > 0 && (mid - cur.c).abs() / cur.c > _jumpFrac) {
      final p = _pendingJump;
      if (p == null || (mid - p).abs() / p > _jumpFrac) {
        _pendingJump = mid;
        return;
      }
    }
    _pendingJump = null;
    if (cur == null) {
      // First tick after opening the chart / changing timeframe. Seed from the
      // server's own current-bucket bar (market-data flushes the partial bar) so
      // the forming candle continues where history left off instead of gapping
      // to the current price.
      state = _seed(b, mid);
    } else if (b > cur.bucket) {
      // New bar: open at the FIRST tick of the new bucket — the same rule the
      // server's candle engine uses (open is written once, from the first tick).
      // Any difference from the previous close is the real tick-to-tick move in
      // the feed, never something this app manufactures or hides.
      state = FormingCandle(b, mid, mid, mid, mid);
    } else if (b == cur.bucket) {
      // Same bar: close follows price; wicks extend to new extremes.
      state = FormingCandle(cur.bucket, cur.o, mid > cur.h ? mid : cur.h, mid < cur.l ? mid : cur.l, mid);
    }
  }

  /// Build the initial forming bar: the server's bar for the current bucket when history has one
  /// (real open + high/low so far), else open at the first live price - the same rule the server
  /// engine and [_onPrice] use for a new bar. It must NOT open at the last history bar's close:
  /// that bar is only the previous bucket's when history is current, and the cached series of a
  /// timeframe visited earlier can end hours back, which made the "open" (and with it the low or
  /// high) a stale price and drew a long false wick up to the live price.
  FormingCandle _seed(int b, double mid) {
    final hist = _ref.read(candlesProvider(_req)).valueOrNull;
    if (hist != null && hist.isNotEmpty) {
      final c = _candleAt(hist, b);
      if (c != null) {
        return FormingCandle(b, c.o, mid > c.h ? mid : c.h, mid < c.l ? mid : c.l, mid);
      }
    }
    return FormingCandle(b, mid, mid, mid, mid);
  }

  void _roll() {
    final cur = state;
    if (cur == null) return;
    final tick = _ref.read(quotesProvider)[_req.symbol];
    final b = _bucketFor(tick);
    if (b > cur.bucket) {
      // Time advanced without a tick → open a flat bar at the last close (MT5
      // shows a doji until the next tick moves it).
      state = FormingCandle(b, cur.c, cur.c, cur.c, cur.c);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

final formingCandleProvider =
    StateNotifierProvider.autoDispose.family<FormingCandleNotifier, FormingCandle?, ChartReq>(
  (ref, req) => FormingCandleNotifier(ref, req),
);

/// Market ticks older than this are not a live feed (market closed, dead feed).
const int _kFreshQuoteSec = 120;

/// Open time of the bucket that is forming NOW for [tf], or null when nothing is.
///
/// A fresh quote's own market timestamp decides it (the same clock the server buckets by, so a
/// skewed device clock cannot move it). With no quote yet the feed is assumed live and the device
/// clock decides: the quote is a round trip away and the server's bar will follow. A quote that is
/// STALE means the market is closed or the feed is down: nothing is forming, so null - the stored
/// bars, last bar included, are final and must stay visible (a weekly or monthly bar of a closed
/// market is never pushed again).
int? currentBucketFor(Timeframe tf, Tick? quote, {int brokerOffsetSec = 0, int? nowSec}) {
  final now = nowSec ?? serverNowMs() ~/ 1000; // server time: a phone clock that is off must not move the forming bar
  var ts = quote?.ts ?? 0;
  if (ts > 1000000000000) ts = ts ~/ 1000; // ms -> sec
  if (quote != null && ts > 0 && (now - ts).abs() > _kFreshQuoteSec) return null;
  return tf.bucketStart(ts > 0 ? ts : now, brokerOffsetSec: brokerOffsetSec);
}

/// The series the chart draws: finished history with the SERVER's bars on top, and nothing the
/// device derived.
///
/// One authority per bar, for every timeframe. The bar that is forming now is drawn only from the
/// server's pushed bar (the candle engine's, re-pushed on every tick; its closing push is the same
/// bar), so the live bar and the finalized bar cannot disagree. Neither this device's ticks nor
/// the REST tip take part: the device's ticks are a different price path (routed, marked up,
/// coalesced), and the stored tip can be up to 20 s old or the bridge's raw bar. While a bucket is
/// forming ([currentBucket] not null) the history bars at or after it that the server has not
/// pushed are therefore left out until it does - the gateway hands the current bars over on
/// subscribe, so that gap is the time of one round trip. With [currentBucket] null (feed not live)
/// nothing is forming and the stored bars are shown as they are.
///
/// [history] is oldest -> newest; [pushed] is keyed by bar open time.
List<Candle> serverAuthoritativeSeries(List<Candle> history, Map<int, Candle>? pushed, {required int? currentBucket}) {
  var end = history.length;
  while (currentBucket != null &&
      end > 0 &&
      history[end - 1].t >= currentBucket &&
      !(pushed?.containsKey(history[end - 1].t) ?? false)) {
    end--;
  }
  final base = end == history.length ? history : history.sublist(0, end);
  if (pushed == null || pushed.isEmpty) return base;
  // Identity is the bucket time: a bar present in both sources collapses into one (the pushed one).
  // Only the newest bars can differ from [history], so overlay them instead of re-keying and
  // re-sorting the whole (possibly 10^5-bar) series on every tick.
  return overlayCandles(base, pushed);
}

/// Live series = REST history with the server's pushed bars on top (see
/// [serverAuthoritativeSeries]).
final liveCandlesProvider = Provider.autoDispose.family<AsyncValue<List<Candle>>, ChartReq>((ref, req) {
  final base = ref.watch(candlesProvider(req));
  final history = base.valueOrNull;
  if (history == null) return base; // first load / error
  if (history.isEmpty) return const AsyncValue.data(<Candle>[]);

  final pushed = ref.watch(serverCandlesProvider.select((m) => m[ServerCandlesNotifier.seriesKey(req.symbol, req.tf.api)]));
  final offset = ref.watch(brokerOffsetSecProvider).valueOrNull ?? 0;
  // Live bars after a missing bucket are drawn only once the server has confirmed the bucket is empty, so there is never a
  // jump over bars that are still on their way (see [_pushedInStep]).
  final verifiedAt = ref.watch(chartVerifiedAtProvider(req));
  // Rebuilds only when the bucket changes, not on every tick.
  final current = ref.watch(quotesProvider.select((m) => currentBucketFor(req.tf, m[req.symbol], brokerOffsetSec: offset)));

  // On a quiet market nothing else moves the clock: re-evaluate when the bucket rolls (and at least
  // once a minute, since the freshness of the quote is also time-based).
  final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final wait = (req.tf.nextBucketStart(nowSec, brokerOffsetSec: offset) - nowSec + 1).clamp(1, 60);
  final timer = Timer(Duration(seconds: wait), ref.invalidateSelf);
  ref.onDispose(timer.cancel);

  final liveSince = _inServerSec(ref.watch(socketLiveSinceProvider));
  final key = ServerCandlesNotifier.seriesKey(req.symbol, req.tf.api);
  final settled = dropSettledPartials(history, pushed, ref.read(serverCandlesProvider.notifier).unfinished(key), req.tf, verifiedAt);
  final usable = _pushedInStep(history, settled, req.tf, offset, verifiedAt, liveSinceSec: liveSince);
  // The forming bar of a history fetched during this very bucket is the server's own (its store, seconds old): it stays
  // until the live one arrives, so a page refresh / reopened app shows the current candle as soon as the history is in,
  // not only once the socket has reconnected. A saved copy's forming bar (not fetched this bucket) is still left out.
  final storedFormingIsFresh = current != null && verifiedAt >= current;
  return AsyncValue.data(serverAuthoritativeSeries(history, usable, currentBucket: storedFormingIsFresh ? null : current));
});

/// [pushed] without the bars that are only a snapshot of a bar still forming ([unfinished]: their closing push never came,
/// e.g. the app was in the background as they closed) once [history] holds the finished bar: fetched at [verifiedAtSec],
/// after the bar ended and reached the server's store. Such a snapshot used to win over the stored bar, so the bar on screen
/// stopped where the app went away and the next bar opened at the real price - a step ("gap") at every reopen.
///
/// The bar forming now, and any bar the history was fetched too early to hold finished, keep their pushed values. Returns
/// [pushed] itself (the same instance) when nothing is dropped.
Map<int, Candle>? dropSettledPartials(
    List<Candle> history, Map<int, Candle>? pushed, Set<int> unfinished, Timeframe tf, int verifiedAtSec) {
  if (pushed == null || pushed.isEmpty || unfinished.isEmpty || history.isEmpty) return pushed;
  List<int>? drop;
  for (final t in unfinished) {
    if (!pushed.containsKey(t)) continue;
    if (t + tf.seconds + _kStoreLagSec > verifiedAtSec) continue; // fetched before it was final in the store
    if (_indexOfTime(history, t) < 0) continue; // nothing better to show yet
    (drop ??= []).add(t);
  }
  if (drop == null) return pushed;
  return {for (final e in pushed.entries) if (!drop.contains(e.key)) e.key: e.value};
}

Candle? _candleAt(List<Candle> sorted, int t) {
  final i = _indexOfTime(sorted, t);
  return i < 0 ? null : sorted[i];
}

/// Index of the bar opened at [t] in an oldest-first list, or -1.
int _indexOfTime(List<Candle> sorted, int t) {
  var lo = 0, hi = sorted.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final v = sorted[mid].t;
    if (v == t) return mid;
    if (v < t) {
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return -1;
}

/// [base] (oldest -> newest, unique times) with [over] laid on top by bar time: a bar in both
/// takes the overlay's values, an overlay-only bar is inserted in order. Same result as keying
/// everything by time and sorting, but O(n) copy + O(k log n) for the k overlay bars.
List<Candle> overlayCandles(List<Candle> base, Map<int, Candle> over) {
  if (over.isEmpty) return base;
  final keys = over.keys.toList()..sort();
  final out = List<Candle>.of(base);
  final appended = <Candle>[];
  var needsSort = false;
  for (final t in keys) {
    final i = _indexOfTime(out, t);
    if (i >= 0) {
      out[i] = over[t]!;
    } else if (out.isEmpty || t > out.last.t) {
      appended.add(over[t]!);
    } else {
      out.add(over[t]!); // a bar inside the range that history lacks: rare, sort afterwards
      needsSort = true;
    }
  }
  out.addAll(appended);
  if (needsSort) out.sort((a, b) => a.t.compareTo(b.t));
  return out;
}
