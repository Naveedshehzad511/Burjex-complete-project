import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config.dart';
import 'chart.dart';
import '../models/account.dart';
import '../models/candle.dart';
import '../models/position.dart';
import '../models/symbol.dart';
import '../models/tick.dart';
import '../ws/market_socket.dart';
import 'providers.dart';

/// The latest order event pushed by the server (created / modified / triggered /
/// filled / cancelled / rejected / expired). `seq` makes two identical payloads
/// distinguishable so listeners always fire. The order carries its own `accountId`.
class OrderEvent {
  const OrderEvent(this.seq, this.order);
  final int seq;
  final Map<String, dynamic> order;
}

final lastOrderEventProvider = StateProvider<OrderEvent?>((_) => null);

/// Bumped when something that changes trade history happened (an order filled, a
/// position closed) so history views refetch without a manual refresh.
final tradeEventEpochProvider = StateProvider<int>((_) => 0);

/// Bumped every time the trading socket (re)connects, so views holding server
/// state can reconcile anything they missed while it was down.
final socketEpochProvider = StateProvider<int>((_) => 0);

/// Since when every live bar has reached this device (this device's clock, epoch ms - compare it in server time through
/// [serverClockSkewMs]): set when the socket (re)connects and when the app comes back to the foreground or wakes. A bucket
/// that began after it and was never pushed really had no trades; one before it may just not have been received. Far in
/// the future while nothing is live.
final socketLiveSinceProvider = StateProvider<int>((_) => 1 << 52);

/// A trade event the ENGINE confirmed over the socket (not a button press or a REST reply).
enum TradeEventKind { opened, closed, modified }

class TradeEvent {
  const TradeEvent(this.seq, this.kind, this.positionId);
  final int seq;
  final TradeEventKind kind;
  final String positionId;
}

/// The latest confirmed trade event; the app turns it into sound + vibration. A trade closed by its
/// SL / TP, a pending order that filled, or a change made from another device arrives ONLY here -
/// no REST reply on this device ever mentions it.
final lastTradeEventProvider = StateProvider<TradeEvent?>((_) => null);

/// Reads position frames and says what actually happened to a position, once per real event.
///  * `opened`   - the engine's `opened` push (carries the full row), once per position id;
///  * `closed`   - the engine's close confirmation, which carries the REALIZED profit. Every real close
///                 counts, a PARTIAL one included (the engine sends the same event for it and the position
///                 id stays the same). The `closing` claim frame that precedes a delayed SL / TP close has
///                 no profit and is ignored, so the feedback comes when the trade really closed, and a
///                 repeat of the same confirmation (same id and profit) is not counted twice;
///  * `modified` - a live frame whose SL / TP differ from the last ones seen for that position (the
///                 first frame of a position only sets the baseline, so nothing fires on app start).
class TradeEventDetector {
  final _opened = <String>{};
  final _closed = <String>{};
  final _sltp = <String, (double?, double?)>{};

  static double? _num(dynamic v) => v == null ? null : double.tryParse('$v');
  static bool _same(double? a, double? b) => a == null || b == null ? a == b : (a - b).abs() < 1e-9;

  TradeEventKind? onPosition(Map<String, dynamic> data, {required String id, required bool closed}) {
    if (id.isEmpty) return null;
    if (closed) {
      final profit = _num(data['profit']);
      if (profit == null) return null; // a claim / "closing" frame, not the confirmed close
      if (_closed.length > 500) _closed.clear();
      if (_sltp.length > 1000) _sltp.clear();
      return _closed.add('$id|$profit') ? TradeEventKind.closed : null;
    }
    if (data['stale'] == true) return null;
    final hasLevels = data.containsKey('slPrice') || data.containsKey('tpPrice');
    final cur = (_num(data['slPrice']), _num(data['tpPrice']));
    if (data['opened'] == true) {
      _sltp[id] = cur;
      if (_opened.length > 500) _opened.clear();
      return _opened.add(id) ? TradeEventKind.opened : null;
    }
    if (!hasLevels) return null;
    final prev = _sltp[id];
    _sltp[id] = cur;
    if (prev == null) return null;
    return _same(prev.$1, cur.$1) && _same(prev.$2, cur.$2) ? null : TradeEventKind.modified;
  }
}

/// Owns the WebSocket for the session and routes frames into the live stores.
/// Auto-connects when authenticated; disposes on logout.
final marketSocketProvider = Provider<MarketSocket?>((ref) {
  final auth = ref.watch(authControllerProvider);
  ref.watch(sessionEpochProvider);
  if (!auth.authenticated) return null;
  final store = ref.watch(authStoreProvider);
  final api = ref.watch(apiClientProvider);
  final sock = MarketSocket(
    wsUrl: BtConfig.wsUrl,
    getToken: () => store.accessToken,
    onAuthExpired: () => api.refreshAccessToken(),
    onReconnected: () {
      ref.read(positionsRefreshProvider).request();
      ref.read(accountsRefreshProvider).request();
      // In a microtask (this runs inside the provider's build): still before any frame of the new connection is handled.
      Future.microtask(() {
        ref.read(socketLiveSinceProvider.notifier).state = DateTime.now().millisecondsSinceEpoch;
        ref.read(socketEpochProvider.notifier).state++;
      });
    },
  );
  sock.connect();

  // Coming back - the app resumed or the browser tab was shown again after being hidden (not a mere focus change) - or
  // waking from sleep (timers stopped, so the clock jumps): check the socket is alive and let the open charts fetch what
  // they missed, at once. Here in the core, so every app (portal, trader; Android, iOS, web) behaves the same.
  void cameBack() {
    sock.onAppResumed();
    ref.read(chartResumeEpochProvider.notifier).state++;
  }

  var away = false;
  AppLifecycleListener? lifecycle;
  try {
    lifecycle = AppLifecycleListener(
      onHide: () => away = true,
      onPause: () => away = true,
      onResume: () {
        if (!away) return;
        away = false;
        cameBack();
      },
    );
  } catch (_) {/* no widgets binding (plain unit tests) */}
  var beat = DateTime.now().millisecondsSinceEpoch;
  final wake = Timer.periodic(const Duration(seconds: 5), (_) {
    final now = DateTime.now().millisecondsSinceEpoch;
    // A hidden tab's timers are throttled, not asleep: it is handled when it is shown again.
    if (now - beat > 15000 && !away) cameBack();
    beat = now;
  });
  ref.onDispose(() {
    lifecycle?.dispose();
    wake.cancel();
  });

  final tradeEvents = TradeEventDetector();
  void announce(TradeEventKind? kind, String id) {
    if (kind == null) return;
    final prev = ref.read(lastTradeEventProvider);
    ref.read(lastTradeEventProvider.notifier).state = TradeEvent((prev?.seq ?? 0) + 1, kind, id);
  }

  final sub = sock.frames.listen((f) {
    switch (f) {
      case TickFrame(:final tick):
        ref.read(quotesProvider.notifier).set(tick);
        ref.read(dayStatsProvider.notifier).update(tick);
      case CandleFrame(:final candle, :final symbol, :final tf, :final kind):
        ref.read(serverCandlesProvider.notifier).upsert(symbol, tf, candle, closed: kind == 'closed');
      case AccountFrame(:final data):
        ref.read(liveAccountProvider.notifier).set(data);
      case PositionFrame(:final data):
        applyPositionFrame(ref, data, events: tradeEvents, announce: announce);
      case OrderFrame(:final data):
        Future.microtask(() {
          final status = '${data['status'] ?? ''}'.toUpperCase();
          final prev = ref.read(lastOrderEventProvider);
          ref.read(lastOrderEventProvider.notifier).state = OrderEvent((prev?.seq ?? 0) + 1, data);
          ref.read(positionsRefreshProvider).request();
          ref.read(accountsRefreshProvider).request();
          // A fill opens a position and adds history; other terminal states end a
          // working order. Either way history views should refetch.
          if (status == 'FILLED' || status == 'CANCELLED' || status == 'REJECTED' || status == 'EXPIRED') {
            ref.read(tradeEventEpochProvider.notifier).state++;
          }
        });
        break;
    }
  });

  ref.onDispose(() {
    sub.cancel();
    sock.dispose();
  });
  return sock;
});

/// One engine position update (opened / live P/L / SL-TP / partial close / close) applied to the live stores.
void applyPositionFrame(
  Ref ref,
  Map<String, dynamic> data, {
  required TradeEventDetector events,
  required void Function(TradeEventKind? kind, String id) announce,
}) {
  final id = '${data['id'] ?? data['positionId'] ?? ''}';
  final status = '${data['status'] ?? ''}'.toUpperCase();
  final book = '${data['book'] ?? ''}';
  final closed = status == 'CLOSED' || book == 'closed';
  if (closed && id.isNotEmpty) {
    announce(events.onPosition(data, id: id, closed: true), id);
    ref.read(positionClosesProvider).closed(id);
    return;
  }
  // A close is final: a later OPEN update for the same trade (the engine's live P/L loop can publish
  // one just after the close) must not bring its P/L back or trigger another reload.
  if (id.isNotEmpty && ref.read(closedPositionIdsProvider).contains(id)) return;
  // A partial close: the trade stays open with the volume that is left (the frame carries that size and
  // its P/L, which the live figure below picks up).
  if (data['partial'] == true && id.isNotEmpty) {
    final left = double.tryParse('${data['volume']}');
    if (left != null) ref.read(positionClosesProvider).partial(id, left);
  }
  if (data['stale'] == true) {
    Future.microtask(() {
      ref.read(positionsRefreshProvider).request();
      ref.read(accountsRefreshProvider).request();
    });
    return;
  }
  announce(events.onPosition(data, id: id, closed: false), id);
  // The engine's own confirmation of new SL / TP (this device, another device, or the platform): the
  // chart line follows it at once, like it follows this device's own confirmed change.
  if (data['opened'] != true && id.isNotEmpty && (data.containsKey('slPrice') || data.containsKey('tpPrice'))) {
    ref.read(openPositionsProvider.notifier).applyConfirmedLevels(
          id,
          sl: double.tryParse('${data['slPrice']}'),
          tp: double.tryParse('${data['tpPrice']}'),
          fromPush: true,
        );
  }
  final sym = '${data['symbol'] ?? ''}';
  final q = sym.isEmpty ? null : ref.read(quotesProvider)[sym];
  // A position this session has not seen yet is a NEW trade. When the engine's `opened`
  // push carries the confirmed row, show it right away (no refetch needed to see it);
  // either way reconcile the list against the server, coalesced across a burst.
  final isNew = id.isNotEmpty && !ref.read(livePositionNotifierProvider).pl.containsKey(id);
  final opened = Position.tryFromOpenedEvent(data);
  if (opened != null) {
    ref.read(openPositionsProvider.notifier).addConfirmed(opened);
  }
  // An `opened` push has no P/L yet: leave the figure to the live quote estimate until the
  // first live snapshot arrives, instead of pinning it at 0.00.
  if (data['opened'] != true || data['profit'] != null) {
    ref.read(livePositionNotifierProvider.notifier).set(data, fallbackQuote: q);
  }
  if (isNew) {
    Future.microtask(() {
      ref.read(positionsRefreshProvider).request();
      ref.read(accountsRefreshProvider).request();
    });
  }
}

/// Position ids the server has already closed. Overlay so the chart/portfolio
/// drop the row on the close event without waiting for a list refetch.
class ClosedPositionIds extends StateNotifier<Set<String>> {
  ClosedPositionIds() : super(const {});
  void add(String id) {
    if (id.isEmpty || state.contains(id)) return;
    state = {...state, id};
  }

  void clear() => state = const {};
}

final closedPositionIdsProvider =
    StateNotifierProvider<ClosedPositionIds, Set<String>>((_) => ClosedPositionIds());

/// What this device does once the SERVER has confirmed a close - from the close request's own answer or
/// from the engine's push, whichever arrives first. Nothing here runs on a guess: a request that fails or
/// is not accepted changes nothing.
class PositionCloses {
  PositionCloses(this._ref);
  final Ref _ref;

  /// Remaining volume last applied per partially closed trade, so the answer and the push for the same
  /// partial close reconcile once.
  final Map<String, double> _partials = {};

  /// A full close: the row leaves the open list at once, then the list, the account and History reconcile
  /// once. The second confirmation of the same close (the push after the answer, or the reverse) is a no-op.
  void closed(String id) {
    if (id.isEmpty || _ref.read(closedPositionIdsProvider).contains(id)) return;
    _partials.remove(id);
    _ref.read(livePositionNotifierProvider.notifier).forget(id);
    _ref.read(closedPositionIdsProvider.notifier).add(id);
    _reconcile();
  }

  /// A partial close: the trade stays, with [remaining] lots.
  void partial(String id, double remaining) {
    if (id.isEmpty || _ref.read(closedPositionIdsProvider).contains(id) || _partials[id] == remaining) return;
    _partials[id] = remaining;
    _ref.read(openPositionsProvider.notifier).applyConfirmedVolume(id, remaining);
    _reconcile();
  }

  /// The answer to `POST /positions/:id/close` for a trade of [openVolume] lots, [requestedVolume] null for
  /// a full close. Returns true when the server confirmed the close (and it has been applied), false when it
  /// did not, in which case nothing changed.
  bool applyCloseResponse(Object? res, {required String id, required double openVolume, double? requestedVolume}) {
    if (res is! Map || res['accepted'] != true) return false;
    // The account as of this close (balance with the realized P/L), so the figures change with the row.
    final account = res['account'];
    if (account is Map) _ref.read(liveAccountProvider.notifier).set(Map<String, dynamic>.from(account));
    final filled = double.tryParse('${res['filledVolume']}') ?? requestedVolume ?? openVolume;
    final left = double.parse((openVolume - filled).toStringAsFixed(8));
    if (requestedVolume == null || left <= 0) {
      closed(id);
    } else {
      partial(id, left);
    }
    return true;
  }

  void _reconcile() {
    Future.microtask(() {
      _ref.read(positionsRefreshProvider).request();
      _ref.read(accountsRefreshProvider).request();
      _ref.read(tradeEventEpochProvider.notifier).state++;
    });
  }
}

final positionClosesProvider = Provider<PositionCloses>((ref) => PositionCloses(ref));

/// Subscribes the WebSocket to every available symbol so ticks actually flow.
/// The WS gateway only forwards ticks for subscribed symbols — watch this
/// provider anywhere the live quotes are shown (Market Watch, Quotes screen).
/// Symbols the UI is actually showing, supplied by the app (its watchlist).
///
/// Left empty the whole book is streamed, which is the old behaviour and the
/// safe default for any caller that does not maintain a watchlist.
final feedSymbolsProvider = StateProvider<Set<String>>((_) => const <String>{});

final feedSubscriptionProvider = Provider<void>((ref) {
  final sock = ref.watch(marketSocketProvider);
  final symbols = ref.watch(symbolsProvider).valueOrNull;
  if (sock == null || symbols == null || symbols.isEmpty) return;
  final all = {for (final s in symbols) s.symbol};

  // Stream only what something on screen depends on.
  //
  // Subscribing to the entire book meant a phone received every tick for all
  // of them — the overwhelming majority for symbols the user was not looking
  // at. MT5 streams only its Market Watch for exactly this reason, so this was
  // one of the few places the platform did strictly more work than MT5 for no
  // benefit.
  //
  // The SET is decided by the app, not here: it must also cover open positions,
  // working orders and the current chart symbol, and those providers live in
  // layers this file cannot import without a cycle. Empty means "the app has
  // not told us yet", which falls back to the whole book so a cold start never
  // shows a dead price list.
  final want = ref.watch(feedSymbolsProvider);
  final target = want.intersection(all);
  sock.setSubscription(target.isEmpty ? all : target);
});

/// Live quote map keyed by symbol, fed by the socket.
class QuotesNotifier extends StateNotifier<Map<String, Tick>> {
  QuotesNotifier({int Function()? nowMs}) : super(const {}) {
    _nowMs = nowMs ?? (() => _clock.elapsedMilliseconds);
  }

  // A monotonic local clock: how long ago a quote ARRIVED must not depend on the server's
  // timestamps or on the device's wall clock being right.
  final Stopwatch _clock = Stopwatch()..start();
  late final int Function() _nowMs;

  /// Local time (ms, monotonic) of the last tick that carried a real update for each symbol: a
  /// tick newer than the one before it, or one that changed the price. A republished identical
  /// quote, a snapshot seed and anything that is not a quote do not count.
  final Map<String, int> _lastValidRx = {};

  int get nowMs => _nowMs();

  /// Local arrival time of the symbol's last valid update, or null when none arrived yet.
  int? lastValidRxMs(String symbol) => _lastValidRx[symbol];

  /// Local arrival time of the last valid update of ANY symbol. While other symbols keep updating, one silent
  /// symbol means the broker stopped it (a closed market); when nothing updates at all it is the connection.
  int? _lastAnyValidRx;
  int? get lastAnyValidRxMs => _lastAnyValidRx;

  /// Accept a tick unless it is strictly older than the one already held.
  ///
  /// The socket can deliver out of order after a reconnect, a batched bridge
  /// flush, or plain async scheduling. Unconditional assignment let a stale
  /// tick replace a newer one — and because the chart's forming bar and the
  /// SELL/BUY buttons both read the latest quote, a late tick could drag
  /// close/high/low back to a price the market had already left.
  ///
  /// Equal timestamps are ACCEPTED on purpose: feeds legitimately emit several
  /// updates within the same millisecond, and MT5 quotes often share a
  /// second-resolution stamp. Dropping those would discard real price moves.
  /// Only a strictly older stamp is rejected.
  ///
  /// A missing stamp (`ts <= 0`) carries no ordering information, so it is
  /// accepted rather than guessed at.
  /// Ticks are buffered and published at most once per frame.
  ///
  /// Every screen that shows a price watches this whole map — indexing it after
  /// `watch` does not narrow the dependency — and the client subscribes to the
  /// entire symbol book. At the observed feed rate that meant a full map copy
  /// and a rebuild of the Portfolio, chart and trade trees roughly two thousand
  /// times a second. A desktop browser absorbs that; a phone spends its whole
  /// frame budget on it and visibly stutters, which is exactly the difference
  /// between "web is perfect" and "the APK lags".
  ///
  /// Coalescing costs nothing visually: no display refreshes faster than about
  /// 60Hz, so publishing more often than that renders frames nobody can see.
  /// The newest tick per symbol still wins, and the ordering guard below still
  /// rejects genuinely stale ones — it just compares against whatever is
  /// pending as well as what is already published.
  void set(Tick t) {
    final prev = _pending[t.symbol] ?? state[t.symbol];
    if (prev != null && t.ts > 0 && prev.ts > 0 && t.ts < prev.ts) return;
    if (prev == null || t.ts > prev.ts || t.bid != prev.bid || t.ask != prev.ask) {
      _lastValidRx[t.symbol] = _nowMs();
      _lastAnyValidRx = _lastValidRx[t.symbol];
    }
    _pending[t.symbol] = t;
    _flush ??= Timer(const Duration(milliseconds: 16), _publish);
  }

  /// Ticks accepted since the last publish, newest per symbol.
  final Map<String, Tick> _pending = {};
  Timer? _flush;

  void _publish() {
    _flush = null;
    if (_pending.isEmpty) return;
    state = {...state, ..._pending};
    _pending.clear();
  }

  @override
  void dispose() {
    _flush?.cancel();
    super.dispose();
  }

  /// Seed last-known prices for symbols not yet live, so the watchlist is never
  /// blank. `putIfAbsent` means a live tick (already set) is never overwritten
  /// by a stale seed.
  void seedAll(List<Tick> ticks) {
    final m = {...state};
    for (final t in ticks) {
      m.putIfAbsent(t.symbol, () => t);
    }
    state = m;
  }
}

final quotesProvider = StateNotifierProvider<QuotesNotifier, Map<String, Tick>>((_) => QuotesNotifier());

/// How long a symbol's feed may stay silent before its SELL / BUY buttons are disabled.
/// Keep in step with the engine's MAX_PRICE_AGE_MS, so an enabled button is never refused for age.
const Duration kFeedGrace = Duration(seconds: 15);

/// Whether a symbol's market feed is live: true until [grace] has passed since its last valid
/// update, false after that, and true again the moment a valid update arrives.
///
/// This only drives the buttons' enabled / grey state. It never lets an order through on an old
/// price - the server still validates the price and the execution - it just stops the UI from
/// flipping to grey on a short hiccup. Before the first live tick of a session the clock starts at
/// creation, so a feed that never arrives also greys out after [grace].
///
/// The first state is computed, not assumed: a notifier recreated for a symbol that has already
/// been silent past [grace] (the chart reopened, a tab switched back) starts grey instead of
/// showing enabled for one poll interval and then flipping.
class FeedLiveNotifier extends StateNotifier<bool> {
  FeedLiveNotifier(this._quotes, this.symbol, {this.grace = kFeedGrace, Duration poll = const Duration(milliseconds: 500)})
      : _created = _quotes.nowMs,
        super(_isLive(_quotes, symbol, _quotes.nowMs, grace)) {
    _timer = Timer.periodic(poll, (_) => check());
  }

  static bool _isLive(QuotesNotifier quotes, String symbol, int since, Duration grace) =>
      quotes.nowMs - ((symbol == kAnyFeed ? quotes.lastAnyValidRxMs : quotes.lastValidRxMs(symbol)) ?? since) <=
      grace.inMilliseconds;

  final QuotesNotifier _quotes;
  final String symbol;
  final Duration grace;
  final int _created;
  Timer? _timer;

  /// Re-evaluate now. Called on every tick of this symbol and on a timer, so a resume turns the
  /// buttons back on at once and silence turns them off within the poll interval of the deadline.
  void check() {
    if (!mounted) return;
    final live = _isLive(_quotes, symbol, _created, grace);
    if (live != state) state = live;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// Live / silent state of one symbol's feed (see [FeedLiveNotifier]); a symbol is judged only by
/// its own updates, so a healthy symbol is never disabled because another one went quiet.
final symbolFeedLiveProvider = StateNotifierProvider.autoDispose.family<FeedLiveNotifier, bool, String>((ref, symbol) {
  final notifier = FeedLiveNotifier(ref.read(quotesProvider.notifier), symbol);
  ref.listen<Tick?>(quotesProvider.select((m) => m[symbol]), (_, __) => notifier.check());
  return notifier;
});

/// The [symbolFeedLiveProvider] key for "any symbol at all": live while the app receives prices for anything.
const String kAnyFeed = '*';

/// True while the app receives prices for any symbol (the connection and the broker feed are up). False when
/// nothing has updated for [kFeedGrace]: no internet, a dropped connection or a stopped feed - not a closed
/// market, so the app then does not say "Market closed".
final anyFeedLiveProvider = Provider.autoDispose<bool>((ref) => ref.watch(symbolFeedLiveProvider(kAnyFeed)));

/// The broker stopped this symbol's prices while others keep coming (daily break, weekend, holiday): a closed
/// market. A silent connection is not.
bool feedSaysClosed({required bool symbolLive, required bool anyLive}) => !symbolLive && anyLive;

/// Fetches the server's last-known-quote snapshot once and seeds [quotesProvider]
/// so symbols that aren't currently ticking still show their last real price
/// (MT5-style), instead of a blank. Live WS ticks then take over.
final quotesSeedProvider = FutureProvider<void>((ref) async {
  final auth = ref.watch(authControllerProvider);
  ref.watch(sessionEpochProvider);
  if (!auth.authenticated) return;
  final api = ref.watch(apiClientProvider);
  try {
    final data = await api.get('/market/quotes') as List;
    final ticks = data.map((e) => Tick.fromJson(e as Map<String, dynamic>)).toList();
    ref.read(quotesProvider.notifier).seedAll(ticks);
  } catch (_) {
    // No snapshot yet — the WS will fill quotes as ticks arrive.
  }
});

/// Per-symbol session reference: the first mid seen ("day open") plus running
/// high/low. Drives MT5-style % change, high/low, and the blue(up)/red(down)
/// coloring. NOTE: "open" resets when the app launches; once a real feed is in,
/// seed it from the daily (1d) candle's open for a true day-start reference.
class DayStat {
  final double open;
  final double high;
  final double low;
  const DayStat({required this.open, required this.high, required this.low});

  double changePct(double mid) => open == 0 ? 0 : (mid - open) / open * 100;
}

class DayStatsNotifier extends StateNotifier<Map<String, DayStat>> {
  DayStatsNotifier() : super(const {});

  /// Running high/low, updated on EVERY tick. Kept separate from [state] so a
  /// tick costs one map write instead of copying the whole book — the copy is
  /// what made a busy feed expensive on a phone.
  final Map<String, DayStat> _working = {};
  Timer? _flush;

  /// Accumulates every tick but publishes at most once per frame.
  ///
  /// The extremes must see all of them — a high set by a single tick between
  /// two frames is still the day's high — so accumulation stays per-tick and
  /// only the publish is throttled. Watchers cannot render faster than the
  /// display anyway.
  void update(Tick t) {
    final mid = (t.bid + t.ask) / 2;
    final cur = _working[t.symbol];
    _working[t.symbol] = cur == null
        ? DayStat(open: mid, high: mid, low: mid)
        : DayStat(
            open: cur.open,
            high: mid > cur.high ? mid : cur.high,
            low: mid < cur.low ? mid : cur.low,
          );
    _flush ??= Timer(const Duration(milliseconds: 16), _publish);
  }

  void _publish() {
    _flush = null;
    state = {..._working};
  }

  @override
  void dispose() {
    _flush?.cancel();
    super.dispose();
  }
}

final dayStatsProvider =
    StateNotifierProvider<DayStatsNotifier, Map<String, DayStat>>((_) => DayStatsNotifier());

/// Latest account snapshot per accountId (equity/margin/etc.) pushed live.
class LiveAccountNotifier extends StateNotifier<Map<String, Account>> {
  LiveAccountNotifier() : super(const {});

  /// When each account's snapshot last arrived over the WS. Used to ignore
  /// STALE entries in cross-account aggregates: a closed/idle account stops
  /// ticking, so its final snapshot would otherwise linger in the map forever
  /// and poison sums like the Overview's total floating P/L. Single-account
  /// views (a trader's own account) don't need this — they self-correct.
  final Map<String, DateTime> seenAt = {};

  /// The engine's own timestamp (ms) of the newest snapshot applied per account.
  final Map<String, num> _engineTs = {};

  void set(Map<String, dynamic> snap) {
    final id = snap['accountId'] as String? ?? snap['id'] as String?;
    if (id == null) return;
    // A snapshot that left the engine BEFORE one already applied (frames can arrive out of order across a reconnect
    // or a batched flush) must not put older balance / equity / margin back.
    final ts = snap['ts'];
    if (ts is num) {
      final last = _engineTs[id];
      if (last != null && ts < last) return;
      _engineTs[id] = ts;
    }
    seenAt[id] = DateTime.now();
    final prev = state[id];
    // Merge into the existing account when possible so login / group metadata
    // survive and floatingPL / equity update from the engine snapshot.
    if (prev != null) {
      state = {...state, id: prev.withSnapshot(snap)};
      return;
    }
    state = {
      ...state,
      id: Account.fromJson({
        ...snap,
        'id': id,
        'login': snap['login']?.toString() ?? id,
      }),
    };
  }

  /// True if this account pushed a live snapshot within [within]. Callers that
  /// aggregate across accounts should prefer the fresh HTTP value when false.
  bool isFresh(String id, {Duration within = const Duration(seconds: 6)}) {
    final ts = seenAt[id];
    return ts != null && DateTime.now().difference(ts) <= within;
  }
}

final liveAccountProvider =
    StateNotifierProvider<LiveAccountNotifier, Map<String, Account>>((_) => LiveAccountNotifier());

/// Live floating P/L by position id, with the price it was computed at.
///
/// The engine throttles these pushes to one per symbol per 500ms, so treating
/// the pushed number as the whole answer left P/L visibly trailing a fast
/// market: the price ticked several times a second while the figure beside it
/// sat still. Keeping the price the server priced against turns that number
/// into an ANCHOR the UI can carry forward on every tick, and each push
/// re-anchors it — so it tracks the market without drifting away from the
/// server's authoritative figure.
class LiveSnap {
  const LiveSnap(this.pl, this.price, this.vol);

  /// Floating P/L as last pushed, by position id.
  final Map<String, double> pl;

  /// The close price each [pl] was computed at, by position id.
  final Map<String, double> price;

  /// The VOLUME each [pl] was computed at, by position id.
  ///
  /// A partial close leaves the id unchanged but halves the size, so the last
  /// pushed figure describes a position that no longer exists. Without this the
  /// UI kept showing the whole trade's profit against the remainder until the
  /// server happened to push again — the number looked authoritative and was
  /// simply for the wrong quantity.
  final Map<String, double> vol;
}

class LivePositionNotifier extends StateNotifier<LiveSnap> {
  LivePositionNotifier() : super(const LiveSnap({}, {}, {}));
  void set(Map<String, dynamic> data, {Tick? fallbackQuote}) {
    final id = data['id'] as String?;
    if (id == null) return;
    final pl = double.tryParse('${data['profit']}') ?? 0;
    final isBuy = '${data['side']}'.toUpperCase() == 'BUY';
    final at = double.tryParse('${data['currentPrice']}') ??
        (isBuy ? fallbackQuote?.bid : fallbackQuote?.ask);
    final v = double.tryParse('${data['volume']}');
    state = LiveSnap(
      {...state.pl, id: pl},
      at == null ? state.price : {...state.price, id: at},
      v == null ? state.vol : {...state.vol, id: v},
    );
  }

  /// Forget a position's cached figure. Used the moment a close is confirmed,
  /// so a stale number cannot outlive the size it was computed for.
  void forget(String id) {
    state = LiveSnap(
      {...state.pl}..remove(id),
      {...state.price}..remove(id),
      {...state.vol}..remove(id),
    );
  }
}

final livePositionNotifierProvider =
    StateNotifierProvider<LivePositionNotifier, LiveSnap>((_) => LivePositionNotifier());

/// Floating P/L by position id. Unchanged shape for callers that only want the
/// last pushed figure (admin views, which are not tick-driven).
final livePositionProvider =
    Provider<Map<String, double>>((ref) => ref.watch(livePositionNotifierProvider).pl);

/// The price each pushed P/L was computed at. Pair with [livePositionProvider]
/// to move the figure between pushes.
final livePositionAnchorProvider =
    Provider<Map<String, double>>((ref) => ref.watch(livePositionNotifierProvider).price);

/// The volume each pushed P/L was computed at.
final livePositionVolumeProvider =
    Provider<Map<String, double>>((ref) => ref.watch(livePositionNotifierProvider).vol);

/// Client-side floating P/L from the live quote book when the engine WS push
/// is missing/stale. BUY closes at bid, SELL at ask (MT5 convention).
double estimatePositionProfit({
  required String side,
  required double volume,
  required double openPrice,
  required double closePrice,
  required double contractSize,
  double swap = 0,
}) {
  final diff = side.toUpperCase() == 'BUY' ? (closePrice - openPrice) : (openPrice - closePrice);
  return diff * volume * contractSize + swap;
}

/// Value of one quote-currency unit in the account currency, from the symbol's
/// own pair name (EURJPY -> JPY) and the live quote book; same rule as the
/// engine's resolve_fx_factor: equal currency 1, else mid of {quote}{account},
/// else 1/mid of {account}{quote}. Null when it cannot be resolved.
double? quoteToAccountFactor(String symbol, String? accountCurrency, Map<String, Tick> quotes) {
  final acct = accountCurrency?.toUpperCase();
  if (acct == null || acct.isEmpty) return null;
  final base = symbol.toUpperCase().split('.').first;
  if (!RegExp(r'^[A-Z]{6}$').hasMatch(base)) return null;
  final quote = base.substring(3);
  if (quote == acct) return 1.0;
  double? mid(String s) {
    final t = quotes[s];
    if (t == null) return null;
    final m = (t.bid + t.ask) / 2;
    return m.isFinite && m > 0 ? m : null;
  }
  final direct = mid('$quote$acct');
  if (direct != null) return direct;
  final inverse = mid('$acct$quote');
  return inverse == null ? null : 1 / inverse;
}

/// Resolve P/L for one open position: engine WS push first, else quote estimate
/// so Portfolio / Trade never stick at 0.00 while quotes are moving.
double resolvePositionPl(
  Position p, {
  required Map<String, double> livePl,
  required Map<String, Tick> quotes,
  required List<TradeSymbol> symbols,
  Map<String, double> anchors = const {},
  Map<String, double> volumes = const {},
  LiveSnap? snap,
  String? accountCurrency,
}) {
  // [snap] supplies the pushed price/size each figure was computed at, so every
  // screen carries the figure forward the same way.
  if (snap != null) {
    anchors = snap.price;
    volumes = snap.vol;
  }
  final fromWs = livePl[p.id];
  TradeSymbol? spec;
  for (final s in symbols) {
    if (s.symbol == p.symbol) {
      spec = s;
      break;
    }
  }
  // The quote book holds the raw market price. The engine values a position at the client's price (the group's
  // spread included), so the tick is put through the same group spread first - else the movement added on top of
  // the pushed figure gives back half the group's extra spread (a 20-point gold spread showed as about 11).
  // Without this account's spec for the symbol (its list not loaded yet, or another account's) the contract size,
  // the group's pricing and a live quote are all unknown: guessing them showed a 0.01 lot of gold at 1000 times its
  // real P/L (a forex 100000 contract on a 100-ounce symbol) against a stale price. The server's figure is right.
  if (spec == null) return livePl[p.id] ?? p.profit;
  final rawTick = quotes[p.symbol];
  final tick = rawTick == null ? rawTick : spec.applyGroupMarkup(rawTick);
  final cs = spec.contractSize;
  // A pushed figure is only usable while it still describes THIS position. A
  // partial close keeps the id and changes the size, so the last push becomes a
  // number for a quantity that is no longer held — showing the whole trade's
  // profit against what is left. Falling back to the tick-derived estimate is
  // both correct and immediate; the next push re-establishes the authoritative
  // base a moment later.
  // The pushed volume is fresher than the REST list, which only refetches on a
  // 30s reconcile. After a partial close the push carries the new size AND the
  // profit for it within 500ms, while the REST list still reports the old size
  // for seconds — so the push is what the figure should be measured against.
  final liveVol = volumes[p.id];
  final size = liveVol ?? p.volume;
  if (fromWs != null) {
    // Carry the server's figure forward to the current tick. The server value
    // is authoritative — it includes swap, commission and any conversion to
    // the account currency — so it stays the base, and only the movement since
    // it was priced is added on top.
    final anchor = anchors[p.id];
    if (tick == null || anchor == null) return fromWs;
    // Without a known conversion to the account currency the movement cannot be
    // priced correctly, so keep the server's figure rather than guess.
    final fx = quoteToAccountFactor(p.symbol, accountCurrency, quotes);
    if (fx == null) return fromWs;
    final now = p.side.toUpperCase() == 'BUY' ? tick.bid : tick.ask;
    if (!now.isFinite || now <= 0) return fromWs;
    final dir = p.side.toUpperCase() == 'BUY' ? 1.0 : -1.0;
    // Always base + (latest price - the price the base was computed at): the
    // base is replaced by every push, so nothing accumulates between pushes.
    return fromWs + (now - anchor) * dir * size * cs * fx;
  }
  if (tick == null) return p.profit;
  final close = p.side.toUpperCase() == 'BUY' ? tick.bid : tick.ask;
  return estimatePositionProfit(
    side: p.side,
    volume: size,
    openPrice: p.openPrice,
    closePrice: close,
    contractSize: cs,
    swap: p.swap,
  );
}

/// Live chart bars pushed by the server, keyed `symbol|tf` → bucket → bar.
///
/// Identity is `symbol + timeframe + bucket time`, never list position, so a
/// historical bar and a live update for the same bucket collapse into ONE bar
/// instead of appending a duplicate. Upserts are idempotent, which makes
/// reconnect replay harmless.
class ServerCandlesNotifier extends StateNotifier<Map<String, Map<int, Candle>>> {
  ServerCandlesNotifier() : super(const {});

  /// Keep memory bounded: a chart never renders more than a few thousand bars,
  /// and history beyond that comes from the REST endpoint on demand.
  static const _maxPerSeries = 3000;

  static String seriesKey(String symbol, String tf) => '$symbol|$tf';

  /// Per series, the bars whose last push was not their closing one: a snapshot taken while the bar was still forming.
  /// When the app was in the background (or the socket was down) as such a bar closed, its closing push never came and the
  /// snapshot is all this store holds - an unfinished bar that must not stand in for the finished one the server stored
  /// (see [dropSettledPartials]).
  final Map<String, Set<int>> _unfinished = {};

  /// Times of the bars of [key] last pushed unfinished.
  Set<int> unfinished(String key) => _unfinished[key] ?? const {};

  void upsert(String symbol, String tf, Candle candle, {bool closed = false}) {
    if (symbol.isEmpty || tf.isEmpty) return;
    final key = seriesKey(symbol, tf);
    final series = {...?state[key]};
    series[candle.t] = candle;
    final open = _unfinished.putIfAbsent(key, () => <int>{});
    if (closed) {
      open.remove(candle.t);
    } else {
      open.add(candle.t);
    }

    if (series.length > _maxPerSeries) {
      final cutoff = series.keys.toList()..sort();
      for (final t in cutoff.take(series.length - _maxPerSeries)) {
        series.remove(t);
        open.remove(t);
      }
    }
    state = {...state, key: series};
  }

  /// Bars for a series, oldest → newest.
  List<Candle> series(String symbol, String tf) {
    final m = state[seriesKey(symbol, tf)];
    if (m == null || m.isEmpty) return const [];
    final times = m.keys.toList()..sort();
    return [for (final t in times) m[t]!];
  }

  void clearSymbol(String symbol) {
    _unfinished.removeWhere((k, _) => k.startsWith('$symbol|'));
    state = {
      for (final e in state.entries)
        if (!e.key.startsWith('$symbol|')) e.key: e.value,
    };
  }
}

final serverCandlesProvider =
    StateNotifierProvider<ServerCandlesNotifier, Map<String, Map<int, Candle>>>(
  (_) => ServerCandlesNotifier(),
);
