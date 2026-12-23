import 'dart:math' as math;
import 'dart:async';

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../nav.dart';
import '../state/price_alerts.dart';
import '../state/order_submit.dart';
import '../state/chart_colors.dart';
import '../state/chart_settings.dart';
import '../state/trade_history.dart';
import '../widgets/state_views.dart';
import '../services/sound_service.dart';
import '../session/sessions.dart';
import '../state/chart_trade.dart';
import '../state/pending_orders.dart';
import '../widgets/big_figure_price.dart';
import '../widgets/candle_chart.dart';
import '../widgets/drawing_style.dart';
import '../widgets/drawings_sheet.dart';
import '../widgets/ios_objects.dart' show placingHint;
import '../widgets/indicators_sheet.dart';
import '../widgets/manage_accounts.dart';
import '../widgets/ios_glass.dart';
import '../widgets/ios_ui.dart';
import '../widgets/mt5_toolbar_icons.dart';
import '../widgets/pending_panel.dart';
import '../widgets/portal_drawer.dart';
import '../widgets/trade_toast.dart';

/// Pull a human-readable message out of a Dio/API error (e.g. "market closed").
String _errMessage(Object e) {
  try {
    final d = (e as dynamic).response?.data;
    if (d is Map) {
      final m = d['message'] ??
          (d['error'] is Map ? d['error']['message'] : d['error']);
      if (m is String && m.trim().isNotEmpty) return m;
    }
  } catch (_) {/* fall through */}
  return 'Please try again';
}

/// Live, interactive candlestick chart.
///
/// * Pan in any direction, pinch to zoom, long-press crosshair, "Auto fit" to reset.
/// * Open positions and pending orders draw as thin lines with a large touch area;
///   SL / TP / pending lines are dragged directly, then confirmed with Apply.
/// * Picking Buy/Sell Limit/Stop puts the line on the chart at once; drag it, Apply.
/// * SELL / BUY panels show Bid / Ask only; the candle price line is separate.
class ChartsScreen extends ConsumerStatefulWidget {
  const ChartsScreen({super.key, this.symbol});
  final String? symbol;

  @override
  ConsumerState<ChartsScreen> createState() => _ChartsScreenState();
}

class _ChartsScreenState extends ConsumerState<ChartsScreen> {
  String get _symbol => ref.read(chartSymbolProvider);
  set _symbol(String v) => ref.read(chartSymbolProvider.notifier).set(v);
  ChartType _type = ChartType.candles;

  // Apps only: Settings → Line type picks the chart type (candles / line / MT5 bars).
  static ChartType _typeFor(ChartLineType t) => switch (t) {
        ChartLineType.candles => ChartType.candles,
        ChartLineType.line => ChartType.line,
        ChartLineType.bar => ChartType.bar,
      };

  DrawingType? _activeTool;
  List<DrawingAnchor> _pendingAnchors = [];

  // ── MT5-style chart-window management (Duplicate / Tile) ──────────────────
  // Window 0 is always the primary chart above (driven by the existing
  // chartSymbolProvider / chartTfProvider, with full trading). At most one
  // extra, view-only chart window is supported today — its own symbol,
  // timeframe, candles, zoom/pan/crosshair (via its own CandleChart instance)
  // and drawings, but it does not place trades itself.
  static const int _kMaxChartWindows = 2;
  final List<_ExtraChartWindow> _extraWindows = [];
  Axis? _tileAxis; // null while only one window is shown
  int _chartsMenuSelection = 0; // which window the Charts sheet's radio targets
  DrawingType? _activeTool2;
  List<DrawingAnchor> _pendingAnchors2 = [];
  // Volume lives in chartTradeProvider (one value for SELL / BUY and new orders).
  double get _volume => ref.read(chartTradeProvider).volume;
  late final TextEditingController _volCtrl = TextEditingController(
      text: lotText(ref.read(chartTradeProvider).volume));
  final _volFocus = FocusNode();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  // Chart interaction tools (header). Screen-local: they only steer the chart.
  bool _crosshair = false;
  bool _tfStripOpen = false;
  bool _applying = false;
  ChartEdit? _edit;

  /// Collapsed (default) vs expanded order panel — screen-local UI state, exactly
  /// like the flags above; the order data itself always lives in [_edit].
  bool _panelExpanded = false;
  String? _serverError; // last server rejection, shown inside the panel

  // Session-boundary clock: nothing here depends on the network, so this just
  // forces a rebuild often enough that "market closed → open" (or the
  // reverse) flips the BUY/SELL buttons on its own, with no refresh needed.
  Timer? _sessionClock;

  // Memoized indicator recompute — see `_computeIndicatorsMemoized`. Two slots
  // so the (view-only) second chart window's recompute never thrashes the
  // primary window's cache — each holds a different symbol/timeframe series.
  _IndicatorCacheEntry? _indicatorCache;
  _IndicatorCacheEntry? _indicatorCache2;

  @override
  void initState() {
    super.initState();
    _type = _typeFor(ref.read(chartSettingsProvider).lineType);
    final s = widget.symbol;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (s != null) ref.read(chartSymbolProvider.notifier).set(s);
      final sym = ref.read(chartSymbolProvider);
      prefetchChartHistory(sym, (req) => ref.read(candlesProvider(req).future));
    });
    _sessionClock = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() {});
    });
  }

  StateController<bool>? _editBarFlag;

  /// Tells the shell whether the SL / TP edit bar is open (iPhone: the tab bar steps aside meanwhile).
  void _syncEditBar() {
    if (!iosGlass) return;
    final open = _edit != null;
    _editBarFlag ??= ref.read(chartEditBarProvider.notifier);
    final flag = _editBarFlag!;
    if (flag.state == open) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (flag.mounted && flag.state != (mounted && _edit != null)) flag.state = mounted && _edit != null;
    });
  }

  @override
  void dispose() {
    final flag = _editBarFlag;
    if (flag != null && flag.state) {
      Future.microtask(() {
        if (flag.mounted) flag.state = false;
      });
    }
    _volCtrl.dispose();
    _volFocus.dispose();
    _sessionClock?.cancel();
    super.dispose();
  }

  /// Whether the current symbol's market is open right now, per its actual
  /// admin-configured session (or the CRYPTO/forex-week default) — never a
  /// hardcoded per-symbol assumption. `true` while the symbol spec hasn't
  /// loaded yet, so the buttons don't flash disabled before data arrives.
  bool _tradableNow(TradeSymbol? spec) {
    if (spec == null) return true;
    return isSymbolTradableNow(spec, DateTime.now().toUtc());
  }

  /// `computeIndicator` runs over the WHOLE candle series (up to thousands of
  /// bars) and this build method used to call it, for every enabled
  /// indicator, on every rebuild — including one triggered by nothing more
  /// than the still-forming candle's close ticking. Recomputed:
  ///  - immediately when the indicator set/params/enabled state changed
  ///    (the user just edited something — must reflect it at once),
  ///  - immediately when a new bar closed (`candles.length` grew — the
  ///    indicator needs a value for the new bar),
  ///  - otherwise at most once per [_kIndicatorThrottle] while only the live
  ///    tip's price is moving — indicator lines still track the forming bar,
  ///    just not on literally every one of several ticks a second.
  /// Never changes what value is computed, only how often — the indicator
  /// math itself is untouched.
  static const _kIndicatorThrottle = Duration(milliseconds: 200);

  _IndicatorBundle _computeIndicatorsMemoized(
          List<Candle> candles, List<IndicatorConfig> cfgs) =>
      _computeIndicatorsCached(
          candles, cfgs, _indicatorCache, (e) => _indicatorCache = e);

  /// Second window's variant of the memoized recompute above — same logic,
  /// its own cache slot (see [_indicatorCache2]).
  _IndicatorBundle _computeIndicatorsMemoized2(
          List<Candle> candles, List<IndicatorConfig> cfgs) =>
      _computeIndicatorsCached(
          candles, cfgs, _indicatorCache2, (e) => _indicatorCache2 = e);

  _IndicatorBundle _computeIndicatorsCached(
    List<Candle> candles,
    List<IndicatorConfig> cfgs,
    _IndicatorCacheEntry? cache,
    void Function(_IndicatorCacheEntry) store,
  ) {
    final enabled = cfgs.where((c) => c.enabled).toList();
    final sig = enabled
        .map((c) =>
            '${c.id}:${c.type.name}:${c.source.name}:${c.params}:${c.colors}')
        .join('|');
    final sameShape =
        cache != null && cache.sig == sig && cache.len == candles.length;
    final dueForTipRefresh = cache == null ||
        DateTime.now().difference(cache.at) >= _kIndicatorThrottle;
    if (cache != null && sameShape && !dueForTipRefresh) return cache.bundle;

    final overlays = <ComputedIndicator>[];
    final oscillators = <ComputedIndicator>[];
    for (final cfg in enabled) {
      // MT5 shows the Volumes pane as "Volumes 1850": the last bar's volume.
      final label = cfg.type == IndicatorType.volume && candles.isNotEmpty
          ? 'Volumes ${candles.last.v.round()}'
          : cfg.summary;
      final ind = computeIndicator(cfg, candles).withLabel(label);
      (ind.isOverlay ? overlays : oscillators).add(ind);
    }
    final bundle = _IndicatorBundle(overlays, oscillators);
    store(_IndicatorCacheEntry(
        sig: sig, len: candles.length, at: DateTime.now(), bundle: bundle));
    return bundle;
  }

  void _setVolume(double v, TradeSymbol? spec) {
    final mn = spec?.minLot ?? 0.01, mx = spec?.maxLot ?? 100;
    final clamped = double.parse(v.clamp(mn, mx).toStringAsFixed(2));
    ref.read(chartTradeProvider.notifier).setVolume(clamped);
    final e = _edit;
    if (e != null && e.isDraft)
      setState(() => e.volume = clamped); // same value everywhere
    _syncVolField(clamped, force: true);
  }

  void _syncVolField(double v, {bool force = false}) {
    if (_volFocus.hasFocus && !force) return;
    final t = lotText(v);
    if (_volCtrl.text == t) return;
    _volCtrl.text = t;
    _volCtrl.selection = TextSelection.collapsed(offset: t.length);
  }

  TradeSymbol? _spec() {
    final symbols =
        ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    for (final s in symbols) {
      if (s.symbol == _symbol) return s;
    }
    return null;
  }

  /// The prices the user sees on the SELL / BUY panels (group spread applied).
  Tick? _shownQuote() {
    final q = ref.read(quotesProvider)[_symbol];
    if (q == null) return null;
    return _spec()?.applyGroupMarkup(q) ?? q;
  }

  bool get _readonly => ref.read(tradingSessionProvider).readonly;

  void _toastReadonly() {
    final tc = Theme.of(context).extension<TradeColors>()!;
    ToastHost.show(iosText('Investor Account', 'Read-only account'),
        iosText('Connected with the investor password — trading is disabled.', 'Signed in with the investor password — trading is disabled.'),
        accent: tc.loss);
  }

  // ── Market order (one click) ──────────────────────────────────────────────

  Future<void> _placeMarket(String side) async {
    if (_readonly) return _toastReadonly();
    final accountId = ref.read(activeAccountIdProvider);
    final tc = Theme.of(context).extension<TradeColors>()!;
    if (accountId == null) {
      ToastHost.show('No account', 'Select a trading account first',
          accent: tc.loss);
      return;
    }
    if (!_tradableNow(_spec())) {
      ToastHost.show('Market closed', 'This symbol is not tradable right now.',
          accent: tc.loss);
      return;
    }
    if (!ref.read(symbolFeedLiveProvider(_symbol))) {
      ToastHost.show(iosText('Off Quotes', 'No live price'), iosText('Waiting for prices.', 'Trading is paused until the feed updates.'), accent: tc.loss);
      return;
    }
    final q = _shownQuote();
    if (q == null) return;
    final sym = _symbol;
    final vol = _volume;
    final px = side == 'BUY' ? q.ask : q.bid;
    // Market mode open in the order panel: its SL / TP go with the order.
    final m = _edit != null && _edit!.isMarket ? _edit : null;
    final sl = m?.sl, tp = m?.tp;
    if (m != null) {
      final err = _marketProtectiveError(side, q, sl, tp);
      if (err != null) {
        ToastHost.show(iosText('Invalid Stop Loss / Take Profit', 'Check SL / TP'), err, accent: tc.loss);
        return;
      }
    }
    // Taken now, not after the wait: the answer can arrive after this chart is closed, and a
    // placed order must still sound and show up then.
    final positions = ref.read(openPositionsProvider.notifier);
    final positionsRefresh = ref.read(positionsRefreshProvider);
    final accountsRefresh = ref.read(accountsRefreshProvider);
    final api = ref.read(apiClientProvider);
    final digits = _spec()?.digits ?? 5;
    // Not a lock: every click is its own request and the buttons stay usable, so a burst of
    // clicks becomes a burst of independent orders (each with its own clientOrderId).
    try {
      final req = PlaceOrderRequest(
        accountId: accountId,
        symbol: sym,
        side: side,
        type: OrderType.market,
        volume: vol,
        oneClick: m == null,
        price: px,
        slPrice: sl,
        tpPrice: tp,
      );
      final outcome = await submitOrder(
        (path, body) => api.post(path, body),
        req,
        onSlow: () => ToastHost.show(iosText('Checking order…', 'Checking your order…'), iosText('Waiting for the server to confirm the order.', 'No answer yet — confirming with the server.'),
            accent: side == 'BUY' ? tc.buy : tc.sell),
      );
      if (outcome is OrderUnconfirmed) {
        positionsRefresh.request();
        ToastHost.show('Order not confirmed', iosText('No connection — check your positions before trading again.', 'Connection problem — check your positions before trading again.'),
            accent: tc.loss);
        return;
      }
      if (outcome is OrderNotPlaced) {
        SoundService.instance.error();
        ToastHost.show(outcome.timedOut ? iosText('Order not placed', 'Order failed — not placed') : 'Order rejected', outcome.reason,
            accent: tc.loss);
        return;
      }
      final res = (outcome as OrderPlaced).res;
      {
        // Feedback first — the instant the server confirms — then refresh state.
        SoundService.instance.orderPlaced('${res['orderId'] ?? ''}', res['positionId']?.toString());
        // The backend has confirmed this fill: show it now, then reconcile with the server
        // (one coalesced refetch for a whole burst, not one restart per order).
        positions.addConfirmedFill(
              res,
              accountId: accountId,
              symbol: sym,
              digits: digits,
              side: side,
              volume: vol,
              slPrice: sl,
              tpPrice: tp,
            );
        accountsRefresh.request();
        positionsRefresh.request();
        // Chart BUY / SELL confirms by sound only (no popup) — the filled line and
        // P/L label on the chart are the visual confirmation. Errors below still toast.
        // Like MT5: the market order window closes once the trade is done.
        if (m != null && identical(_edit, m) && mounted)
          setState(() => _edit = null);
      }
    } catch (e) {
      // submitOrder never throws for the order itself (every server answer, timeout and lost
      // connection is an outcome above), so this is a local error - possibly AFTER the order was
      // placed. Never "Order failed" here: show what the server really has instead.
      debugPrint('chart order: $e');
      positionsRefresh.request();
    }
  }

  // ── Pending orders and SL / TP editing (one panel for all of it) ──────────

  ({double min, double max, double step}) _lots() {
    final sp = _spec();
    return (
      min: sp?.minLot ?? 0.01,
      max: sp?.maxLot ?? 100.0,
      step: sp?.lotStep ?? 0.01
    );
  }

  double _snapLot(double v) {
    final l = _lots();
    final steps = (v / l.step).round();
    return double.parse(
        (steps * l.step).clamp(l.min, l.max).toStringAsFixed(2));
  }

  double _defaultGap(double price, int digits) =>
      double.parse((price * 0.002).toStringAsFixed(digits));

  /// Market SL / TP are judged against the side's closing price, as the engine does:
  /// a buy closes at the Bid (SL below, TP above), a sell at the Ask.
  String? _marketProtectiveError(String side, Tick q, double? sl, double? tp) {
    final buy = side == 'BUY';
    final px = buy ? q.bid : q.ask;
    if (sl != null && (buy ? sl >= px : sl <= px))
      return 'Stop loss must be ${buy ? 'below the Bid' : 'above the Ask'} for a $side';
    if (tp != null && (buy ? tp <= px : tp >= px))
      return 'Take profit must be ${buy ? 'above the Bid' : 'below the Ask'} for a $side';
    return null;
  }

  /// Default prices for a new order: entry (the stop trigger for a Stop Limit) and,
  /// for a Stop Limit, the limit half a gap back towards the market.
  ({double entry, double? limit})? _defaultPrices(OrderMode m) {
    final q = _shownQuote();
    if (q == null) return null;
    final digits = _spec()?.digits ?? 5;
    final gap = _defaultGap(q.bid, digits);
    double r(double v) => double.parse(v.toStringAsFixed(digits));
    return switch (m) {
      OrderMode.buyLimit => (entry: r(q.ask - gap), limit: null),
      OrderMode.sellLimit => (entry: r(q.bid + gap), limit: null),
      OrderMode.buyStop => (entry: r(q.ask + gap), limit: null),
      OrderMode.sellStop => (entry: r(q.bid - gap), limit: null),
      OrderMode.buyStopLimit => (
          entry: r(q.ask + gap),
          limit: r(q.ask + gap / 2)
        ),
      OrderMode.sellStopLimit => (
          entry: r(q.bid - gap),
          limit: r(q.bid - gap / 2)
        ),
      OrderMode.market => (entry: 0.0, limit: null),
    };
  }

  /// Order-mode icon (MT5's order tool): opens the order panel on the last-used
  /// mode, or closes it when a new order is already open.
  void _toggleOrderPanel() {
    if (_readonly) return _toastReadonly();
    if (_edit?.isDraft == true) {
      setState(() {
        _edit = null;
        _serverError = null;
      });
      return;
    }
    // MT5: the order tool drops a pending line; here it is always a Limit (Buy Limit below the market). Dragging
    // it across the price turns it into a Sell Limit (see [_crossedMode]); the type can still be changed in the panel.
    final last = ref.read(chartTradeProvider).mode;
    _startDraft(last == OrderMode.sellLimit ? OrderMode.sellLimit : OrderMode.buyLimit);
  }

  /// The order a NEW pending line becomes when it is dropped at [price] (MT5): a Limit above the market is a
  /// Sell Limit and below it a Buy Limit; a Stop above is a Buy Stop and below a Sell Stop. Null while the line is
  /// inside the spread, for a Stop Limit, or when there is no live price: then the type stays as it is.
  OrderMode? _crossedMode(OrderType? type, double price) {
    final q = _shownQuote();
    if (q == null) return null;
    final above = price > q.ask, below = price < q.bid;
    if (!above && !below) return null;
    return switch (type) {
      OrderType.buyLimit || OrderType.sellLimit => above ? OrderMode.sellLimit : OrderMode.buyLimit,
      OrderType.buyStop || OrderType.sellStop => above ? OrderMode.buyStop : OrderMode.sellStop,
      _ => null,
    };
  }

  /// Choose (or switch) the order mode. A pending line (two for a Stop Limit)
  /// appears / moves on the chart immediately.
  void _startDraft(OrderMode mode) {
    final prices = _defaultPrices(mode);
    if (prices == null && !mode.isMarket) {
      final tc = Theme.of(context).extension<TradeColors>()!;
      ToastHost.show(iosText('Off Quotes', 'No live price'), 'Waiting for a price on this symbol.',
          accent: tc.loss);
      return;
    }
    ref.read(chartTradeProvider.notifier).setMode(mode);
    setState(() {
      _serverError = null;
      final e = _edit;
      if (e != null && e.isDraft) {
        // Keep the volume. SL / TP sit on opposite sides for buy vs sell, so reset them.
        e.draftType = mode.type;
        e.side = mode.side;
        e.entry = mode.isMarket ? null : prices!.entry;
        e.limit = prices?.limit;
        e.sl = null;
        e.tp = null;
      } else {
        _panelExpanded =
            false; // a brand-new order/target always starts collapsed
        _edit = ChartEdit.draft(
          type: mode.type,
          side: mode.side,
          entry: mode.isMarket ? null : prices!.entry,
          limit: prices?.limit,
          volume: _snapLot(_volume),
        );
      }
    });
  }

  void _beginPositionEdit(Position p) {
    if (_readonly) return _toastReadonly();
    setState(() {
      _serverError = null;
      _panelExpanded = false;
      _edit = ChartEdit.position(
          id: p.id,
          side: p.side,
          entry: p.openPrice,
          sl: p.slPrice,
          tp: p.tpPrice);
    });
  }

  void _beginOrderEdit(PendingOrder o) {
    if (_readonly) return _toastReadonly();
    setState(() {
      _serverError = null;
      _panelExpanded = false;
      _edit = ChartEdit.order(
        id: o.id,
        orderType: o.type,
        side: o.side,
        entry: o.entry,
        sl: o.sl,
        tp: o.tp,
        volume: o.volume,
        hasStopField: o.hasStopField,
        limit: o.limit,
      );
    });
  }

  void _onLevelTap(ChartLevel l) {
    final id = l.id;
    if (id == null || _edit?.isDraft == true) return;
    if (l.kind == LevelKind.entry) {
      final p =
          (ref.read(accountPositionsProvider).valueOrNull ?? const <Position>[])
              .where((x) => x.id == id);
      if (p.isNotEmpty) _beginPositionEdit(p.first);
    } else if (l.kind == LevelKind.sl || l.kind == LevelKind.tp) {
      // A protective line is plain until tapped; tapping opens its owner's editor,
      // which is what makes the drag handle appear (see `_levels`).
      final p = (ref.read(accountPositionsProvider).valueOrNull ?? const <Position>[]).where((x) => x.id == id);
      if (p.isNotEmpty) return _beginPositionEdit(p.first);
      final o = (ref.read(pendingOrdersProvider).valueOrNull ?? const <PendingOrder>[]).where((x) => x.id == id);
      if (o.isNotEmpty) _beginOrderEdit(o.first);
    } else if (l.kind == LevelKind.pending || l.kind == LevelKind.limit) {
      final o = (ref.read(pendingOrdersProvider).valueOrNull ??
              const <PendingOrder>[])
          .where((x) => x.id == id);
      if (o.isNotEmpty) _beginOrderEdit(o.first);
    }
  }

  /// A tap on empty chart while ANY order card is open - an SL / TP or pending-order edit card, or the
  /// new-order panel (collapsed or expanded) - is used up by the card: it closes (nothing is sent: Apply /
  /// Place is what saves). Returns true then, so the chart does NOT also open its round menu from the same
  /// tap; the next empty tap does, as it always does when no card is open.
  bool _tapClosesCard() {
    final e = _edit;
    if (e == null || _applying) return false;
    setState(() {
      _edit = null;
      _panelExpanded = false;
      _serverError = null;
    });
    return true;
  }

  /// A position's own line dragged to [px]: true = SL (the loss side: below a Buy, above a Sell), false = TP.
  static bool _entryDragIsSl(String side, double open, double px) => side == 'BUY' ? px < open : px > open;

  /// Desktop terminal: an SL / TP line (or a position's own line) dropped with the mouse on an existing position /
  /// order that is not open in the edit card. Asks once, then saves only that SL or TP, through the same call as
  /// the card's SL / TP ([_setProtective]); the engine checks the price, and a refusal puts the line back.
  Future<bool> _terminalDrop(ChartLevel l, double v) async {
    if (TerminalNav.maybeOf(context) == null) return false;
    final id = l.id ?? '';
    if (_edit != null && _edit!.targetId == id) return false; // the edit card is open: its own flow
    if (l.kind != LevelKind.sl && l.kind != LevelKind.tp && l.kind != LevelKind.entry) return false;
    final pos = (ref.read(accountPositionsProvider).valueOrNull ?? const <Position>[]).where((x) => x.id == id).firstOrNull;
    final ord = pos != null ? null : (ref.read(pendingOrdersProvider).valueOrNull ?? const <PendingOrder>[]).where((x) => x.id == id).firstOrNull;
    if (pos == null && ord == null) return true;
    if (l.kind == LevelKind.entry && pos == null) return true;
    if (_edit != null && _edit!.isDraft) return true; // a new order is being set up: leave it alone
    final side = pos?.side ?? ord!.side;
    final sl = l.kind == LevelKind.entry ? _entryDragIsSl(side, pos!.openPrice, v) : l.kind == LevelKind.sl;
    final digits = _spec()?.digits ?? 5;
    final what = sl ? 'Stop Loss' : 'Take Profit';
    final name = pos != null ? '${pos.side} ${lotText(pos.volume)} ${pos.symbol}' : '${ord!.label} ${ord.symbol}';
    final ok = iosGlass
        // iPhone: Apple's alert, same question, same answer.
        ? await showIosConfirm(context, title: 'Modify $what', message: '$name\n$what: ${v.toStringAsFixed(digits)}', confirm: 'Modify')
        : await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('terminal-drag-confirm'),
        title: Text('Modify $what'),
        content: Text('$name\n$what: ${v.toStringAsFixed(digits)}'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('terminal-drag-modify'), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Modify')),
        ],
      ),
    );
    if (ok != true || !mounted) return true;
    final e = pos != null
        ? ChartEdit.position(id: pos.id, side: pos.side, entry: pos.openPrice, sl: pos.slPrice, tp: pos.tpPrice)
        : ChartEdit.order(
            id: ord!.id, orderType: ord.type, side: ord.side, entry: ord.entry, sl: ord.sl, tp: ord.tp,
            volume: ord.volume, hasStopField: ord.hasStopField, limit: ord.limit);
    final keep = _edit;
    _edit = e; // [_setProtective] saves for the edit target; the card itself is not opened
    try {
      await _setProtective(sl: sl, value: v);
    } finally {
      if (mounted && identical(_edit, e)) setState(() => _edit = keep);
    }
    return true;
  }

  void _onLevelDragEnd(ChartLevel l, double price) {
    if (_readonly) return _toastReadonly();
    final digits0 = _spec()?.digits ?? 5;
    if (TerminalNav.maybeOf(context) != null && !(_edit != null && _edit!.targetId == (l.id ?? '')) &&
        (l.kind == LevelKind.sl || l.kind == LevelKind.tp || l.kind == LevelKind.entry)) {
      unawaited(_terminalDrop(l, double.parse(price.toStringAsFixed(digits0))));
      return;
    }
    FocusManager.instance.primaryFocus
        ?.unfocus(); // let the panel fields show the dragged value
    final digits = _spec()?.digits ?? 5;
    final v = double.parse(price.toStringAsFixed(digits));
    final id = l.id ?? '';
    // A draft in progress is the main flow — never silently swap it for another target.
    if (_edit != null && _edit!.isDraft && _edit!.targetId != id) return;
    if (_edit == null || _edit!.targetId != id) {
      final pos =
          (ref.read(accountPositionsProvider).valueOrNull ?? const <Position>[])
              .where((x) => x.id == id);
      final ord = (ref.read(pendingOrdersProvider).valueOrNull ??
              const <PendingOrder>[])
          .where((x) => x.id == id);
      if (pos.isNotEmpty) {
        final p = pos.first;
        _panelExpanded = false;
        _edit = ChartEdit.position(
            id: p.id,
            side: p.side,
            entry: p.openPrice,
            sl: p.slPrice,
            tp: p.tpPrice);
      } else if (ord.isNotEmpty) {
        final o = ord.first;
        _panelExpanded = false;
        _edit = ChartEdit.order(
            id: o.id,
            orderType: o.type,
            side: o.side,
            entry: o.entry,
            sl: o.sl,
            tp: o.tp,
            volume: o.volume,
            hasStopField: o.hasStopField,
            limit: o.limit);
      }
    }
    final e = _edit;
    if (e == null || e.targetId != id) return;
    setState(() {
      _serverError = null;
      switch (l.kind) {
        case LevelKind.sl:
          e.sl = v;
        case LevelKind.tp:
          e.tp = v;
        case LevelKind.pending:
          e.entry = v;
        case LevelKind.draft:
          e.entry = v;
          final m = e.isDraft ? _crossedMode(e.draftType, v) : null;
          if (m != null && m.type != e.draftType) {
            // Crossed the market: same family, other side. SL / TP belong on the other side now, so they go.
            e.draftType = m.type;
            e.side = m.side;
            e.sl = null;
            e.tp = null;
            ref.read(chartTradeProvider.notifier).setMode(m);
          }
        case LevelKind.limit:
          e.limit = v;
        case LevelKind.entry:
          break;
      }
    });
  }

  /// "+" on the SL / TP field: drop a line at a sensible distance so it can be dragged.
  void _addProtective({required bool sl}) {
    final e = _edit;
    final q = _shownQuote();
    if (e == null) return;
    final digits = _spec()?.digits ?? 5;
    // A market order has no entry yet: start from the Bid (lines default to the buy side).
    // An OPEN position starts from the market, on the side the engine requires (Buy: SL below the
    // Bid, TP above the Ask; Sell: SL above the Ask, TP below the Bid), so the new line is valid
    // however far the price has moved from the open price. Without a quote it falls back to the entry.
    final base = e.isPosition && q != null
        ? (sl ? (e.isBuy ? q.bid : q.ask) : (e.isBuy ? q.ask : q.bid))
        : (e.protectiveRef ??
            (q == null ? null : (e.isMarket ? q.bid : (e.isBuy ? q.ask : q.bid))));
    if (base == null) return;
    final gap = _defaultGap(base, digits);
    final buy = e.isBuy;
    final v =
        sl ? (buy ? base - gap : base + gap) : (buy ? base + gap : base - gap);
    _setProtective(sl: sl, value: double.parse(v.toStringAsFixed(digits)));
  }

  /// SL / TP toggle, "set" half is [_addProtective]; this is the "remove" half.
  void _removeProtective({required bool sl}) => _setProtective(sl: sl, value: null);

  /// True while an SL / TP change on an existing order / position is being saved.
  bool _protectiveSaving = false;

  /// Set ([value]) or remove (null) the SL or TP of the order panel's target.
  ///
  /// The panel and chart line update at once. A NEW order has nothing on the server yet, so the
  /// level simply goes with the placement. For an EXISTING order / position the change is saved
  /// right away (only that field is sent, the other level and the price are untouched); if the
  /// backend rejects it, the previous value is restored and the reason is shown, so the panel
  /// never claims a level the server does not have.
  Future<void> _setProtective({required bool sl, required double? value}) async {
    final e = _edit;
    if (e == null || _protectiveSaving) return;
    final before = sl ? e.sl : e.tp;
    void put(double? v) {
      if (sl) {
        e.sl = v;
      } else {
        e.tp = v;
      }
    }

    setState(() {
      put(value);
      _serverError = null;
    });
    if (e.isDraft) return;
    final tc = Theme.of(context).extension<TradeColors>()!;
    if (_readonly) {
      setState(() => put(before));
      return _toastReadonly();
    }
    // Market closed / no live price: put the line back and say why; nothing is sent.
    final block = orderBlockFor(ref.read, _symbol);
    if (block != null) {
      setState(() => put(before));
      SoundService.instance.error();
      ToastHost.show(value == null ? 'Could not remove ${sl ? 'SL' : 'TP'}' : 'Could not set ${sl ? 'SL' : 'TP'}', block, accent: tc.loss);
      return;
    }
    final key = sl ? 'slPrice' : 'tpPrice';
    _protectiveSaving = true;
    try {
      final api = ref.read(apiClientProvider);
      await (e.isPosition
          ? api.patch('/positions/${e.id}', {key: value})
          : api.patch('/orders/${e.id}', {key: value}));
      // No sound here: this is only the SL / TP "+" / toggle on the open editing card. The
      // confirmation sound belongs to Apply (see _apply), not to opening or toggling the controls.
      if (e.isPosition) SoundService.instance.expectPositionChange(); // the engine's confirmation stays silent too
      ref.invalidate(openPositionsProvider);
      ref.read(pendingOrdersProvider.notifier).reload();
    } catch (err) {
      SoundService.instance.error();
      final msg = _errMessage(err);
      if (mounted && identical(_edit, e)) {
        setState(() {
          put(before);
          _serverError = msg;
        });
      }
      ToastHost.show(value == null ? 'Could not remove ${sl ? 'SL' : 'TP'}' : 'Could not set ${sl ? 'SL' : 'TP'}', msg, accent: tc.loss);
    } finally {
      _protectiveSaving = false;
    }
  }

  Future<void> _apply() async {
    final e = _edit;
    if (e == null || _applying) return;
    if (_readonly) return _toastReadonly();
    final tc = Theme.of(context).extension<TradeColors>()!;
    // Placing a pending order, or changing a position / pending order, needs an open market and a live price.
    final block = orderBlockFor(ref.read, _symbol);
    if (block != null) {
      SoundService.instance.error();
      ToastHost.show(e.isDraft ? 'Order not placed' : 'Update failed', block, accent: tc.loss);
      return;
    }
    final l = _lots();
    final errs =
        e.errors(_shownQuote(), minLot: l.min, maxLot: l.max, lotStep: l.step);
    if (errs.isNotEmpty) {
      ToastHost.show('Check the values', errs.values.first, accent: tc.loss);
      return;
    }
    setState(() {
      _applying = true;
      _serverError = null;
    });
    final api = ref.read(apiClientProvider);
    try {
      if (e.isDraft) {
        final accountId = ref.read(activeAccountIdProvider);
        if (accountId == null) throw Exception('No account');
        final isStop = e.draftType == OrderType.buyStop ||
            e.draftType == OrderType.sellStop;
        // Stop Limit: stopPrice = trigger, price = limit (fill); the engine checks both.
        final req = PlaceOrderRequest(
          accountId: accountId,
          symbol: _symbol,
          side: e.side,
          type: e.draftType!,
          volume: e.volume!,
          price: e.isStopLimit ? e.limit : e.entry,
          stopPrice: isStop || e.isStopLimit ? e.entry : null,
          slPrice: e.sl,
          tpPrice: e.tp,
          timeInForce: e.timeInForce,
          expiresAt: e.expiresAt,
        );
        final outcome = await submitOrder((path, body) => api.post(path, body), req);
        if (outcome is OrderUnconfirmed) {
          ref.read(pendingOrdersProvider.notifier).reload();
          if (mounted)
            setState(() => _serverError = iosText('No connection — the order could not be confirmed. Check your orders before placing it again.', 'Connection problem — the order could not be confirmed. Check your orders before placing it again.'));
          return;
        }
        if (outcome is OrderNotPlaced) {
          SoundService.instance.error();
          if (mounted) setState(() => _serverError = outcome.reason);
          return;
        }
        final res = (outcome as OrderPlaced).res;
        SoundService.instance.orderPlaced('${res['orderId'] ?? ''}', res['positionId']?.toString());
        if (ref.read(chartSettingsProvider).tradeNotifications) ToastHost.show('${e.typeLabel} placed',
            '${e.volume!.toStringAsFixed(2)} @ ${e.entry}',
            accent: e.isBuy ? tc.buy : tc.sell);
      } else if (e.isPosition) {
        // null clears the value on the server (it is not "keep the old one").
        await api
            .patch('/positions/${e.id}', {'slPrice': e.sl, 'tpPrice': e.tp});
        SoundService.instance.orderModified(position: true);
        // Confirmed by the server: the line moves to exactly this price now, not after a refetch.
        ref.read(openPositionsProvider.notifier).applyConfirmedLevels(e.id!, sl: e.sl, tp: e.tp);
        if (ref.read(chartSettingsProvider).tradeNotifications) ToastHost.show(
            'Position updated', 'SL ${e.sl ?? '—'}  ·  TP ${e.tp ?? '—'}',
            accent: tc.profit);
      } else {
        await api.patch('/orders/${e.id}', {
          if (e.isStopLimit) ...{'stopPrice': e.entry, 'price': e.limit} else
            e.hasStopField ? 'stopPrice' : 'price': e.entry,
          'slPrice': e.sl,
          'tpPrice': e.tp,
          if (e.volume != null && e.volume != e.originalVolume)
            'volume': e.volume,
        });
        SoundService.instance.orderModified();
        if (ref.read(chartSettingsProvider).tradeNotifications) ToastHost.show('Order updated',
            '@ ${e.entry}  ·  ${e.volume?.toStringAsFixed(2)} lots',
            accent: tc.profit);
      }
      ref.invalidate(openPositionsProvider);
      ref.invalidate(accountsProvider);
      ref.read(pendingOrdersProvider.notifier).reload();
      if (mounted) setState(() => _edit = null);
    } catch (err) {
      SoundService.instance.error();
      final msg = _errMessage(err);
      if (mounted) setState(() => _serverError = msg);
      ToastHost.show('Update failed', msg, accent: tc.loss);
      // The server is authoritative: reload so the chart shows what really exists.
      ref.invalidate(openPositionsProvider);
      ref.read(pendingOrdersProvider.notifier).reload();
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// MT5 iOS, while SL / TP are being modified: where they are now stays on the chart as a grey dashed line marked
  /// "SL" / "TP", until the change is applied. Display only: it can be neither tapped nor dragged.
  static void _addWasLevels(List<ChartLevel> out, String id, double? slWas, double? slNow, double? tpWas, double? tpNow) {
    if (!iosGlass) return;
    if (slWas != null && slWas > 0 && slWas != slNow) {
      out.add(ChartLevel(slWas, kWasLevelColor, 'SL', id: 'was:$id', kind: LevelKind.sl, textColor: kWasLevelColor));
    }
    if (tpWas != null && tpWas > 0 && tpWas != tpNow) {
      out.add(ChartLevel(tpWas, kWasLevelColor, 'TP', id: 'was:$id', kind: LevelKind.tp, textColor: kWasLevelColor));
    }
  }

  /// The open position selected on the chart, from the live list (null when it is gone).
  Position? _selectedPosition() {
    final e = _edit;
    if (e == null || !e.isPosition) return null;
    for (final p in ref.read(accountPositionsProvider).valueOrNull ?? const <Position>[]) {
      if (p.id == e.id) return p;
    }
    return null;
  }

  /// MT5 "Close position" for the position selected on the chart: the same request and bookkeeping as the
  /// Trade screen's close. The panel closes only when the server confirms; a refusal leaves everything as is.
  Future<void> _closeSelectedPosition() async {
    final e = _edit;
    if (e == null || !e.isPosition || _applying) return;
    if (_readonly) return _toastReadonly();
    final tc = Theme.of(context).extension<TradeColors>()!;
    final p = _selectedPosition();
    if (p == null) {
      setState(() => _edit = null);
      return;
    }
    final block = orderBlockFor(ref.read, p.symbol);
    if (block != null) {
      SoundService.instance.error();
      ToastHost.show(iosText('Position not closed', 'Could not close'), block, accent: tc.loss);
      return;
    }
    setState(() {
      _applying = true;
      _serverError = null;
    });
    final closes = ref.read(positionClosesProvider);
    Object? res;
    var failure = iosText('Close position failed', 'Close failed');
    try {
      res = await ref.read(apiClientProvider).post('/positions/${p.id}/close', {});
    } catch (err) {
      res = null;
      failure = apiErrorMessage(err, fallback: iosText('Close position failed', 'Close failed'));
    }
    if (!mounted) return;
    if (closes.applyCloseResponse(res, id: p.id, openVolume: p.volume, requestedVolume: null)) {
      SoundService.instance.tradeClose();
      setState(() {
        _applying = false;
        if (identical(_edit, e)) _edit = null;
      });
    } else {
      SoundService.instance.error();
      ToastHost.show(iosText('Close position failed', 'Close failed'), failure, accent: tc.loss);
      setState(() {
        _applying = false;
        _serverError = failure;
      });
    }
  }

  Future<void> _cancelPendingOrder() async {
    final e = _edit;
    if (e == null || !e.isOrder || _applying) return;
    final tc = Theme.of(context).extension<TradeColors>()!;
    final block = orderBlockFor(ref.read, _symbol);
    if (block != null) {
      SoundService.instance.error();
      ToastHost.show(iosText('Order not deleted', 'Could not cancel'), block, accent: tc.loss);
      return;
    }
    setState(() {
      _applying = true;
      _serverError = null;
    });
    try {
      await ref.read(apiClientProvider).delete('/orders/${e.id}');
      SoundService.instance.orderCancelled();
      ref.read(pendingOrdersProvider.notifier).removeLocal(e.id!);
      if (ref.read(chartSettingsProvider).tradeNotifications) ToastHost.show(iosText('Order deleted', 'Order cancelled'), e.typeLabel, accent: tc.profit);
      if (mounted) setState(() => _edit = null);
    } catch (err) {
      final msg = _errMessage(err);
      if (mounted) setState(() => _serverError = msg);
      ref.read(pendingOrdersProvider.notifier).reload();
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// MT5's protective-level label: `SL, -1 477.20 USD, -4924 points` — the profit or
  /// loss the trade would book if price reaches [px], and the distance from [ref]
  /// (entry / open price) in points. Computed from the real symbol spec (contract
  /// size, digits) and account currency; nothing is fixed.
  // SL / TP labels are a pure function of the inputs below, and they are asked for on every tick
  // for every line. Keyed by ALL of them, so a changed SL / TP, size, entry, contract size or
  // currency is a different key and recomputes at once.
  final Map<(String, String, double, double, double, double, String, int), String> _protLabels = {};

  String _protLabel(String tag, String side, double vol, double ref, double px, String sym, List<TradeSymbol> symbols) {
    TradeSymbol? spec;
    for (final s in symbols) {
      if (s.symbol == sym) spec = s;
    }
    // No spec for this symbol yet: no money figure rather than a guessed contract size.
    if (spec == null) return tag;
    final cs = spec.contractSize;
    final cur = _lvCur ?? _accountCurrency() ?? 'USD';
    final key = (tag, side, vol, ref, px, cs, cur, spec.digits);
    final hit = _protLabels[key];
    if (hit != null) return hit;
    if (_protLabels.length > 600) _protLabels.clear();
    final dir = side.toUpperCase() == 'BUY' ? 1.0 : -1.0;
    final pl = (px - ref) * dir * vol * cs;
    if (iosGlass) {
      // MT5 iOS: "TP, 771.84 USD, 38592 points" / "SL, -146.18 USD, -7309 points" (no plus sign; the points
      // are the distance from the entry in the symbol's smallest price step, signed like the money).
      final pts = ((px - ref).abs() * math.pow(10, spec.digits)).round();
      final neg = pl < 0 && pts != 0;
      return _protLabels[key] = '$tag, ${neg ? '-' : ''}${money(pl.abs())} $cur, ${neg ? '-' : ''}$pts points';
    }
    // Points are hidden off iPhone; restore by appending `, ${pts >= 0 ? '+' : ''}$pts points`.
    return _protLabels[key] = '$tag, ${pl >= 0 ? '+' : '-'}${money(pl.abs())} $cur';
  }

  /// Currency of the active trading account, when known.
  String? _accountCurrency() {
    final id = ref.read(activeAccountIdProvider);
    for (final a in ref.read(accountsProvider).valueOrNull ?? const <Account>[]) {
      if (a.id == id) return a.currency;
    }
    return null;
  }

  // Looked up once per _levels() call instead of once per position / SL / TP line.
  String? _lvCur;
  Color? _lvNeutral;

  (String, Color) _entryLabel(Position p, Map<String, double> livePl, Map<String, Tick> quotes, List<TradeSymbol> symbols, TradeColors tc,
      {bool showPl = true}) {
    // Chart Settings > Profit/loss off: the label is just "BUY 0.10" (the position itself is untouched).
    if (!showPl) return ('${p.side} ${lotText(p.volume)}', Theme.of(context).colorScheme.onSurface);
    final pl = resolvePositionPl(p,
        livePl: livePl,
        quotes: quotes,
        symbols: symbols,
        snap: ref.read(livePositionNotifierProvider),
        accountCurrency: _lvCur ?? _accountCurrency());
    // Profit blue, loss red, exactly zero the neutral text colour (judged on the 2 decimals shown).
    final plShown = double.parse(pl.toStringAsFixed(2));
    final color = plShown > 0
        ? tc.profit
        : plShown < 0
            ? tc.loss
            : (_lvNeutral ?? Theme.of(context).colorScheme.onSurface);
    return ('${p.side} ${lotText(p.volume)}, ${pl >= 0 ? '+' : '-'}${pl.abs().toStringAsFixed(2)} ${_lvCur ?? _accountCurrency() ?? 'USD'}', color);
  }

  /// [symbol] defaults to the primary chart's symbol; [includeDraft] is false
  /// for the second (view-only) window, since a draft order belongs only to
  /// the primary chart it was started from.
  List<ChartLevel> _levels(List<Position> positions,
      List<PendingOrder> pendings, TradeColors tc, bool readonly,
      {String? symbol,
      bool includeDraft = true,
      Map<String, double> livePl = const {},
      Map<String, Tick> quotes = const {},
      List<TradeSymbol> symbols = const []}) {
    final sym = symbol ?? _symbol;
    _lvCur = _accountCurrency() ?? 'USD';
    _lvNeutral = Theme.of(context).colorScheme.onSurface;
    final out = <ChartLevel>[];
    final edit = _edit;
    // Chart Settings: what the chart shows. A line being edited is always shown, so SL / TP editing and the
    // order card keep working whatever the switches say; the trades themselves are never affected.
    final cfg = ref.read(chartSettingsProvider);
    final showPositions = cfg.tradePositions;
    final showOrders = cfg.tradeOrders;
    final showSlTp = cfg.slTpLevels;
    final showPl = cfg.profitLoss;
    // Chart Settings > Colors: a colour the user chose for a line / its text; unset keeps the theme's (today's) colour.
    final pal = ref.read(chartColorsProvider).palette;
    Color lineOf(bool buy, ChartColorKey buyK, ChartColorKey sellK) => pal[buy ? buyK : sellK] ?? (buy ? tc.buy : tc.sell);
    Color? textOf(bool buy) => pal[buy ? ChartColorKey.buyText : ChartColorKey.sellText];
    final slColor = pal[ChartColorKey.slLine] ?? chartDefault(ChartColorKey.slLine, Theme.of(context).brightness),
        tpColor = pal[ChartColorKey.tpLine] ?? chartDefault(ChartColorKey.tpLine, Theme.of(context).brightness);
    final slText = pal[ChartColorKey.slText], tpText = pal[ChartColorKey.tpText];
    // Desktop terminal (MT5 desktop): SL / TP lines are dragged with the mouse straight away (no tap first), and
    // dragging a position's own line away from it sets a new SL (towards the loss side) or TP (profit side).
    final mouseDrag = !readonly && TerminalNav.maybeOf(context) != null;
    for (final p in positions.where((p) => p.symbol == sym)) {
      final editing = edit != null && edit.isPosition && edit.id == p.id;
      if (showPositions || editing) {
        // MT5 inline label: "BUY 0.68, +1.50 USD" — P/L from the same live source
        // as the Trade tab (engine push first, else the live quote).
        final (entryLabel, plColor) = _entryLabel(p, livePl, quotes, symbols, tc, showPl: showPl);
        out.add(ChartLevel(p.openPrice, lineOf(p.side == 'BUY', ChartColorKey.buyLine, ChartColorKey.sellLine), entryLabel,
            id: p.id, kind: LevelKind.entry, tappable: !readonly, boxed: false, plColor: showPl ? plColor : null, textColor: textOf(p.side == 'BUY'),
            draggable: mouseDrag && !editing,
            labelFor: mouseDrag && !editing
                // Only while the line is being dragged away (the painter asks with the line's own price otherwise):
                // at rest it keeps its own label, "BUY 0.10, +1.50 USD".
                ? (px) => px == p.openPrice
                    ? entryLabel
                    : _protLabel(_entryDragIsSl(p.side, p.openPrice, px) ? 'SL' : 'TP', p.side, p.volume, p.openPrice, px, sym, symbols)
                : null));
      }
      final sl = (showSlTp || editing) ? (editing ? edit.sl : p.slPrice) : null;
      final tp = (showSlTp || editing) ? (editing ? edit.tp : p.tpPrice) : null;
      if (editing) _addWasLevels(out, p.id, p.slPrice, sl, p.tpPrice, tp);
      if (sl != null)
        out.add(ChartLevel(sl, slColor,
            _protLabel('SL', p.side, p.volume, p.openPrice, sl, sym, symbols),
            id: p.id,
            kind: LevelKind.sl,
            textColor: slText,
            draggable: !readonly && editing || mouseDrag,
            tappable: !readonly,
            labelFor: (px) => _protLabel('SL', p.side, p.volume, p.openPrice, px, sym, symbols)));
      if (tp != null)
        out.add(ChartLevel(tp, tpColor,
            _protLabel('TP', p.side, p.volume, p.openPrice, tp, sym, symbols),
            id: p.id,
            kind: LevelKind.tp,
            textColor: tpText,
            draggable: !readonly && editing || mouseDrag,
            tappable: !readonly,
            labelFor: (px) => _protLabel('TP', p.side, p.volume, p.openPrice, px, sym, symbols)));
    }
    for (final o in pendings.where((o) => o.symbol == sym)) {
      // MT5: a resting order is a plain line + label until tapped; only then does it
      // get the drag handle (draggable) and the edit panel.
      final editing = edit != null && edit.isOrder && edit.id == o.id;
      final entry = editing ? (edit.entry ?? o.entry) : o.entry;
      final sl = (showSlTp || editing) ? (editing ? edit.sl : o.sl) : null;
      final tp = (showSlTp || editing) ? (editing ? edit.tp : o.tp) : null;
      final label = (editing
              ? '${edit.typeLabel} ${lotText(edit.volume ?? o.volume)}'
              : o.label)
          .toUpperCase();
      // Chart Settings > Trade orders off hides the order's own lines (not its SL / TP, which follow SL/TP levels).
      if (showOrders || editing) {
        out.add(ChartLevel(entry, lineOf(o.side == 'BUY', ChartColorKey.buyLine, ChartColorKey.sellLine),
            o.isStopLimit ? '$label · Stop' : label,
            id: o.id,
            kind: LevelKind.pending,
            textColor: textOf(o.side == 'BUY'),
            draggable: !readonly && editing,
            tappable: !readonly));
        final limit = editing ? edit.limit : o.limit;
        if (o.isStopLimit && limit != null) {
          out.add(ChartLevel(limit, pal[ChartColorKey.stopLimitLine] ?? (o.side == 'BUY' ? tc.buy : tc.sell), 'Limit',
              id: o.id,
              kind: LevelKind.limit,
              textColor: pal[ChartColorKey.stopLimitText],
              draggable: !readonly && editing,
              tappable: !readonly));
        }
      }
      // SL / TP are judged from where the order would fill: the limit for a Stop
      // Limit, otherwise its entry price.
      if (editing) _addWasLevels(out, o.id, o.sl, sl, o.tp, tp);
      final fillRef = (o.isStopLimit ? (editing ? edit.limit : o.limit) : null) ?? entry;
      final oVol = editing ? (edit.volume ?? o.volume) : o.volume;
      if (sl != null)
        out.add(ChartLevel(sl, slColor,
            _protLabel('SL', o.side, oVol, fillRef, sl, sym, symbols),
            id: o.id,
            kind: LevelKind.sl,
            textColor: slText,
            draggable: !readonly && editing || mouseDrag,
            tappable: !readonly,
            labelFor: (px) => _protLabel('SL', o.side, oVol, fillRef, px, sym, symbols)));
      if (tp != null)
        out.add(ChartLevel(tp, tpColor,
            _protLabel('TP', o.side, oVol, fillRef, tp, sym, symbols),
            id: o.id,
            kind: LevelKind.tp,
            textColor: tpText,
            draggable: !readonly && editing || mouseDrag,
            tappable: !readonly,
            labelFor: (px) => _protLabel('TP', o.side, oVol, fillRef, px, sym, symbols)));
    }
    // Price alerts of this symbol: a dashed amber line with its condition. Display only (never tappable or
    // draggable, and never a trade).
    final symDigits = symbols.where((x) => x.symbol == sym).map((x) => x.digits).firstOrNull ?? 5;
    for (final a in ref.read(symbolAlertsProvider(sym))) {
      out.add(ChartLevel(a.price, kAlertLineColor, 'ALERT ${a.condition(symDigits)}', id: 'alert:${a.id}', dashed: true));
    }
    if (includeDraft && edit != null && edit.isDraft) {
      if (!edit.isMarket) {
        out.add(ChartLevel(edit.entry ?? 0, lineOf(edit.isBuy, ChartColorKey.buyLine, ChartColorKey.sellLine),
            '${edit.typeLabel} ${lotText(edit.volume ?? _volume)}${edit.isStopLimit ? ' · Stop' : ''}'.toUpperCase(),
            id: 'draft',
            kind: LevelKind.draft,
            textColor: textOf(edit.isBuy),
            draggable: true,
            dashed: false,
            // While dragging, the label already says what the line becomes on release (Buy Limit / Sell Limit).
            labelFor: (px) {
              final m = _crossedMode(edit.draftType, px);
              final name = m == null ? edit.typeLabel : m.label;
              return '$name ${lotText(edit.volume ?? _volume)}${edit.isStopLimit ? ' · Stop' : ''}'.toUpperCase();
            }));
      }
      if (edit.isStopLimit && edit.limit != null) {
        out.add(ChartLevel(edit.limit!, pal[ChartColorKey.stopLimitLine] ?? (edit.isBuy ? tc.buy : tc.sell), 'Limit',
            id: 'draft', kind: LevelKind.limit, draggable: true, textColor: pal[ChartColorKey.stopLimitText]));
      }
      final dRef = edit.protectiveRef;
      final dVol = edit.volume ?? _volume;
      if (edit.sl != null)
        out.add(ChartLevel(edit.sl!, slColor,
            dRef == null ? 'SL' : _protLabel('SL', edit.side, dVol, dRef, edit.sl!, sym, symbols),
            id: 'draft',
            kind: LevelKind.sl,
            textColor: slText,
            draggable: true,
            labelFor: dRef == null ? null : (px) => _protLabel('SL', edit.side, dVol, dRef, px, sym, symbols)));
      if (edit.tp != null)
        out.add(ChartLevel(edit.tp!, tpColor,
            dRef == null ? 'TP' : _protLabel('TP', edit.side, dVol, dRef, edit.tp!, sym, symbols),
            id: 'draft',
            kind: LevelKind.tp,
            textColor: tpText,
            draggable: true,
            labelFor: dRef == null ? null : (px) => _protLabel('TP', edit.side, dVol, dRef, px, sym, symbols)));
    }
    return out;
  }

  void _onAnchor(DrawingAnchor a) {
    final tool = _activeTool;
    if (tool == null) return;
    if (tool == DrawingType.text) {
      _placeText(a, _symbol, () => setState(() => _activeTool = null));
      return;
    }
    final next = [..._pendingAnchors, a];
    if (next.length >= tool.anchorCount) {
      ref.read(chartDrawingsProvider.notifier).add(DrawingObject(
            id: '${tool.name}-${DateTime.now().microsecondsSinceEpoch}',
            symbol: _symbol,
            type: tool,
            anchors: next,
            colorArgb: tool.defaultColor,
          ));
      setState(() {
        _activeTool = null;
        _pendingAnchors = [];
      });
    } else {
      setState(() => _pendingAnchors = next);
    }
  }

  /// A multi-point tool finished its touch-drag-release on the chart: add the drawing (start, end
  /// anchors) and disarm the tool, so the next plain tap opens the round menu again.
  void _onCreateDrawing(DrawingType tool, List<DrawingAnchor> anchors) {
    ref.read(chartDrawingsProvider.notifier).add(DrawingObject(
          id: '${tool.name}-${DateTime.now().microsecondsSinceEpoch}',
          symbol: _symbol,
          type: tool,
          anchors: anchors,
          colorArgb: tool.defaultColor,
        ));
    setState(() {
      _activeTool = null;
      _pendingAnchors = [];
    });
  }

  /// MT5 Text object: ask for the words, then place them at [a]. An empty answer places nothing.
  Future<void> _placeText(DrawingAnchor a, String symbol, VoidCallback disarm) async {
    final ctl = TextEditingController();
    final txt = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Text'),
        content: TextField(
          key: const ValueKey('drawing-text-input'),
          controller: ctl,
          autofocus: true,
          maxLength: 60,
          decoration: const InputDecoration(hintText: 'Type the text'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('drawing-text-ok'), onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('OK')),
        ],
      ),
    );
    ctl.dispose();
    if (!mounted) return;
    disarm();
    final t = txt?.trim() ?? '';
    if (t.isEmpty) return;
    ref.read(chartDrawingsProvider.notifier).add(DrawingObject(
          id: 'text-${DateTime.now().microsecondsSinceEpoch}',
          symbol: symbol,
          type: DrawingType.text,
          anchors: [a],
          colorArgb: DrawingType.text.defaultColor,
          text: t,
        ));
  }

  void _cancelDrawing() => setState(() {
        _activeTool = null;
        _pendingAnchors = [];
      });

  /// Same as [_onAnchor]/[_cancelDrawing] above but for the second (view-only)
  /// chart window — its own tool state, own symbol.
  void _onAnchor2(DrawingAnchor a) {
    final tool = _activeTool2;
    final win = _extraWindows.isEmpty ? null : _extraWindows.first;
    if (tool == null || win == null) return;
    if (tool == DrawingType.text) {
      _placeText(a, win.symbol, () => setState(() => _activeTool2 = null));
      return;
    }
    final next = [..._pendingAnchors2, a];
    if (next.length >= tool.anchorCount) {
      ref.read(chartDrawingsProvider.notifier).add(DrawingObject(
            id: '${tool.name}-${DateTime.now().microsecondsSinceEpoch}',
            symbol: win.symbol,
            type: tool,
            anchors: next,
            colorArgb: tool.defaultColor,
          ));
      setState(() {
        _activeTool2 = null;
        _pendingAnchors2 = [];
      });
    } else {
      setState(() => _pendingAnchors2 = next);
    }
  }

  void _onCreateDrawing2(DrawingType tool, List<DrawingAnchor> anchors) {
    final win = _extraWindows.isEmpty ? null : _extraWindows.first;
    if (win == null) return;
    ref.read(chartDrawingsProvider.notifier).add(DrawingObject(
          id: '${tool.name}-${DateTime.now().microsecondsSinceEpoch}',
          symbol: win.symbol,
          type: tool,
          anchors: anchors,
          colorArgb: tool.defaultColor,
        ));
    setState(() {
      _activeTool2 = null;
      _pendingAnchors2 = [];
    });
  }

  void _cancelDrawing2() => setState(() {
        _activeTool2 = null;
        _pendingAnchors2 = [];
      });

  /// MT5-style "Charts" management sheet, opened from either chart window's
  /// round menu (Duplicate wedge): add/select/remove chart windows and tile
  /// them once a second one exists.
  void _showChartsMenu(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheetState) {
        final windowCount = 1 + _extraWindows.length;
        final canAddMore = windowCount < _kMaxChartWindows;
        final tc = Theme.of(ctx).extension<TradeColors>()!;
        void refresh(VoidCallback f) {
          setState(f);
          setSheetState(() {});
        }

        // On a short phone screen the list of windows + tile options + Remove
        // can be taller than the sheet's default cap — scroll it instead of
        // letting the bottom (Remove) get clipped off-screen.
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.85),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Charts',
                          style: TextStyle(
                              fontSize: 18, fontWeight: appW800))),
                ),
                ListTile(
                  enabled: canAddMore,
                  leading: Icon(Icons.add,
                      color: canAddMore ? null : Theme.of(ctx).disabledColor),
                  title: Text('New Window',
                      style: canAddMore
                          ? null
                          : TextStyle(color: Theme.of(ctx).disabledColor)),
                  onTap: canAddMore
                      ? () => refresh(() {
                            _extraWindows.add(_ExtraChartWindow(
                                _symbol, ref.read(chartTfProvider)));
                            _tileAxis ??= Axis.horizontal;
                            _chartsMenuSelection = 1;
                          })
                      : null,
                ),
                for (var i = 0; i < windowCount; i++)
                  RadioListTile<int>(
                    value: i,
                    groupValue: _chartsMenuSelection,
                    onChanged: (v) =>
                        refresh(() => _chartsMenuSelection = v ?? 0),
                    title: Text(i == 0 ? _symbol : _extraWindows[i - 1].symbol),
                    secondary: const Icon(Icons.drag_handle),
                  ),
                if (windowCount > 1) ...[
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.table_rows_outlined),
                    title: const Text('Tile Horizontally'),
                    trailing: _tileAxis == Axis.horizontal
                        ? Icon(Icons.check,
                            color: Theme.of(ctx).colorScheme.primary)
                        : null,
                    onTap: () => refresh(() => _tileAxis = Axis.horizontal),
                  ),
                  ListTile(
                    leading: const Icon(Icons.view_column_outlined),
                    title: const Text('Tile Vertically'),
                    trailing: _tileAxis == Axis.vertical
                        ? Icon(Icons.check,
                            color: Theme.of(ctx).colorScheme.primary)
                        : null,
                    onTap: () => refresh(() => _tileAxis = Axis.vertical),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: windowCount > 1 ? tc.loss : null),
                      onPressed: windowCount > 1
                          ? () {
                              setState(() {
                                if (_chartsMenuSelection == 0) {
                                  // Removing the primary: promote the extra window into its place
                                  // so trading (positions/orders/SL-TP) keeps working uninterrupted.
                                  final promoted = _extraWindows.removeAt(0);
                                  _symbol = promoted.symbol;
                                  ref
                                      .read(chartTfProvider.notifier)
                                      .set(promoted.tf);
                                } else {
                                  _extraWindows
                                      .removeAt(_chartsMenuSelection - 1);
                                }
                                _chartsMenuSelection = 0;
                                if (_extraWindows.isEmpty) {
                                  _tileAxis = null;
                                  _activeTool2 = null;
                                  _pendingAnchors2 = [];
                                }
                              });
                              Navigator.pop(ctx);
                            }
                          : null,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Remove'),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        );
      }),
    );
  }

  /// Builds [build] with [symbol]'s live quote. Only this subtree rebuilds on a tick - not the whole
  /// screen (a tick used to rebuild ~350 widgets: toolbar buttons, panels, text fields...). Only THIS
  /// symbol's tick matters: the app streams every subscribed symbol.
  Widget _tickQuote(String symbol, TradeSymbol? spec, Widget Function(Tick? raw, Tick? quote) build) =>
      Consumer(builder: (context, ref, _) {
        final raw = ref.watch(quotesProvider.select((m) => m[symbol]));
        final q = raw == null ? null : (spec == null ? raw : spec.applyGroupMarkup(raw));
        return build(raw, q);
      });

  @override
  Widget build(BuildContext context) {
    _syncEditBar();
    ref.watch(marketSocketProvider);
    ref.watch(feedSubscriptionProvider);
    ref.watch(chartSymbolProvider);
    if (ref.watch(tradingAccountStatusProvider) == TradingAccountStatus.none) {
      return const Scaffold(body: SafeArea(child: NoTradingAccountView()));
    }
    ref.listen<String>(chartSymbolProvider, (prev, next) {
      if (prev == next || next.isEmpty) return;
      setState(() => _edit = null); // an edit belongs to one symbol
      prefetchChartHistory(
          next, (req) => ref.read(candlesProvider(req).future));
    });
    // The order / position being edited was filled, cancelled or closed elsewhere:
    // close the panel instead of letting Apply fail against something that is gone.
    ref.listen<AsyncValue<List<PendingOrder>>>(pendingOrdersProvider,
        (_, next) {
      final e = _edit;
      final list = next.valueOrNull;
      if (e != null &&
          e.isOrder &&
          list != null &&
          !list.any((o) => o.id == e.id)) {
        setState(() => _edit = null);
        ToastHost.show(iosText('Order is no longer pending', 'Order no longer pending'), e.typeLabel,
            accent: Theme.of(context).extension<TradeColors>()!.profit);
      }
    });
    ref.listen<AsyncValue<List<Position>>>(openPositionsProvider, (_, next) {
      final e = _edit;
      final list = next.valueOrNull;
      if (e != null &&
          e.isPosition &&
          list != null &&
          !list.any((p) => p.id == e.id)) {
        setState(() => _edit = null);
      }
    });
    final readonly =
        ref.watch(tradingSessionProvider.select((s) => s.readonly));
    final selectedTf = ref.watch(chartTfProvider);
    final symbols =
        ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    final spec = symbols.where((s) => s.symbol == _symbol);
    final digits = spec.isEmpty ? 5 : spec.first.digits;
    final lotStep = spec.isEmpty ? 0.01 : spec.first.lotStep;
    final req = ChartReq(_symbol, selectedTf);
    final indicatorCfgs = ref.watch(chartIndicatorsProvider);
    final activeIndicators = indicatorCfgs.where((c) => c.enabled).length;
    final drawings = ref
        .watch(chartDrawingsProvider)
        .where((d) => d.symbol == _symbol && d.visibleOn(selectedTf.name))
        .toList();
    // Select the list itself: the loading-only transitions of a refetch (value unchanged) must not
    // rebuild the whole chart screen.
    final positions =
        ref.watch(accountPositionsProvider.select((a) => a.valueOrNull)) ?? const <Position>[];
    final pendings =
        ref.watch(pendingOrdersProvider).valueOrNull ?? const <PendingOrder>[];
    final tc = Theme.of(context).extension<TradeColors>()!;
    void stepLot(double by) =>
        _setVolume(_volume + by, spec.isEmpty ? null : spec.first);
    final trade = ref.watch(chartTradeProvider);
    // Keep the lot field in step with the shared volume (e.g. restored from disk,
    // or changed from the order panel) — never while the user is typing in it.
    ref.listen<double>(
        chartTradeProvider.select((s) => s.volume), (_, v) => _syncVolField(v));
    // The two Chart Settings options that act on this screen.
    final periodSeparators = ref.watch(chartSettingsProvider.select((s) => s.periodSeparators));
    final showGrid = ref.watch(chartSettingsProvider.select((s) => s.showGrid));
    final askLine = ref.watch(chartSettingsProvider.select((s) => s.askLine));
    final countdown = ref.watch(chartSettingsProvider.select((s) => s.countdown));
    // Chart Settings > Trading panel at the bottom: the SELL / BUY panel goes under the chart, directly above the
    // bottom navigation, instead of under the toolbar. Whether the panel shows at all is the toolbar's Buy / Sell
    // toggle, as ever.
    final bottomPanel = ref.watch(chartSettingsProvider.select((s) => s.tradingPanelAtBottom));
    // Free chart movement and the chart colours.
    final freeMove = ref.watch(chartSettingsProvider.select((s) => s.freeChartMovement));
    final palette = ref.watch(chartColorsProvider.select((s) => s.palette));
    // The chart's show/hide switches: only their change needs a rebuild here (the values are read in _levels()).
    ref.watch(chartSettingsProvider.select((s) => (s.tradePositions, s.tradeOrders, s.slTpLevels, s.profitLoss, s.tradeHistory)));
    // Price alerts (read in _levels()): a new / removed / fired alert redraws its line.
    ref.watch(priceAlertsProvider.select((v) => v.valueOrNull));
    // Trade history: fetch again when a trade is opened / closed, and when the option is switched on.
    ref.listen<int>(tradeEventEpochProvider, (_, __) {
      if (ref.read(chartSettingsProvider).tradeHistory) ref.read(tradeHistoryProvider.notifier).refresh();
    });
    ref.listen<bool>(chartSettingsProvider.select((s) => s.tradeHistory), (_, on) {
      if (on) ref.read(tradeHistoryProvider.notifier).refresh();
    });
    ref.listen<ChartLineType>(chartSettingsProvider.select((s) => s.lineType), (_, t) {
      final next = _typeFor(t);
      if (next != _type) setState(() => _type = next);
    });
    final cs = Theme.of(context).colorScheme;
    final tradable = _tradableNow(spec.isEmpty ? null : spec.first);
    // SELL / BUY also grey out once THIS symbol's feed has been silent for kFeedGrace.
    final feedLive = ref.watch(symbolFeedLiveProvider(_symbol));
    final dealsOn = tradable && feedLive;
    final draftOpen = _edit?.isDraft == true;

    // MT5-compact sizing: scales gently with screen width (clamped so phones,
    // tablets and desktop all keep the same tight proportions).
    final uiK = (MediaQuery.sizeOf(context).width / 420).clamp(0.9, 1.15);
    // Icon scale (iPhone keeps Android's size: MT5 iOS's icons are the same, thin and small).
    const iosK = 1.0;
    final toolIcon = 20.0 * uiK * iosK;
    // iPhone toolbar height (MT5 iOS); Android / web keep 40.
    final barH = (iosGlass ? 44.0 : 40.0) * uiK;
    Widget tool(IconData i, String tip, VoidCallback onTap,
            {bool active = false, Widget? child}) =>
        IconButton(
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          iconSize: toolIcon,
          padding: EdgeInsets.zero,
          constraints: BoxConstraints.tightFor(width: 36 * uiK * iosK, height: 36 * uiK * iosK),
          isSelected: active,
          style: active
              ? IconButton.styleFrom(
                  backgroundColor: cs.primary.withValues(alpha: 0.14))
              : null,
          icon: child ??
              Icon(i, size: toolIcon, color: active ? cs.primary : null),
          onPressed: onTap,
        );

    void pickTf(Timeframe tf) {
      ref.read(chartTfProvider.notifier).set(tf);
      setState(() => _tfStripOpen = false);
    }

    final tfStrip = TimeframeStrip(
      selected: selectedTf,
      onPick: pickTf,
      onSettings: () => _showChartSettings(context),
    );

    // MT5 chart toolbar: ☰ ✛ ƒ ✎  M1  ◔ ▭ — the order-mode and Buy/Sell toggles on the
    // right. Tapping the timeframe swaps the row for the full timeframe strip.
    // iPhone: the crosshair "+" and the Buy / Sell panel switch a little bigger (client's request).
    final iosBig = iosGlass ? 1.15 : 1.0;
    // iPhone (MT5 iOS): thin dark-grey glyphs - crosshair, an italic ƒ and the objects mark.
    const iosInk = Color(0xFF383838);
    final Widget crosshairBtn = tool(Icons.add, 'Crosshair', () => setState(() => _crosshair = !_crosshair), active: _crosshair,
        child: iosGlass
            ? Mt5CrosshairIcon(size: 19, color: _crosshair ? cs.primary : iosInk)
            : Icon(Icons.add, size: toolIcon * iosBig, color: _crosshair ? cs.primary : null));
    final Widget indicatorsBtn = tool(Icons.functions, 'Indicators', () => showIndicatorsSheet(context),
        child: Badge(
            isLabelVisible: activeIndicators > 0,
            label: Text('$activeIndicators'),
            child: iosGlass
                ? const Text('ƒ', style: TextStyle(fontSize: 22, height: 1, fontStyle: FontStyle.italic, fontWeight: FontWeight.w400, color: iosInk))
                : Icon(Icons.functions, size: toolIcon)));
    // iPhone: MT5 iOS has Objects here (chart type stays in Settings on the chart's menu); Android / web keep chart type.
    final Widget chartTypeBtn = iosGlass
        ? tool(Icons.category_outlined, 'Objects', () => showDrawingsSheet(
              context,
              symbol: _symbol,
              digits: digits,
              onSelectTool: (t) => setState(() {
                _activeTool = t;
                _pendingAnchors = [];
              }),
            ),
            child: const Mt5ObjectsIcon(key: ValueKey('mt5-objects-icon'), size: 19, color: iosInk))
        : tool(Icons.timeline, iosText('Chart Type', 'Chart type'), () => _showChartSettings(context), active: _type != ChartType.candles);
    final Widget tfBtn = TextButton(
      key: const ValueKey('tf-current'),
      onPressed: () => setState(() => _tfStripOpen = true),
      style: TextButton.styleFrom(
          minimumSize: Size(40, 36 * uiK),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 6)),
      child: Text(selectedTf.mt5Label,
          style: iosGlass
              ? const TextStyle(fontSize: 16, fontWeight: FontWeight.w500, letterSpacing: 0, color: Color(0xFF555557)) // MT5 iOS: a softer grey
              : TextStyle(fontSize: 15 * uiK, fontWeight: appW800, color: cs.onSurface)),
    );
    // iPhone: the same MT5 red / blue order mark and Buy / Sell panel switch as Android / web (no highlight).
    final Widget orderBtn = tool(Icons.pending_actions_outlined, draftOpen ? iosText('Close Order Panel', 'Close order panel') : iosText('New Order', 'New order'), _toggleOrderPanel,
        child: Mt5OrderIcon(key: const ValueKey('mt5-order-icon'), size: toolIcon * 0.82, sell: tc.sell, buy: tc.buy));
    final Widget panelBtn = tool(trade.panelVisible ? Icons.toggle_on : Icons.toggle_off_outlined,
        trade.panelVisible ? iosText('Hide One Click Trading', 'Hide Buy / Sell') : iosText('One Click Trading', 'Show Buy / Sell'), () => ref.read(chartTradeProvider.notifier).togglePanel(),
        child: Mt5TradePanelIcon(
            key: const ValueKey('mt5-panel-icon'), size: toolIcon * 0.92 * iosBig, sell: tc.sell, buy: tc.buy, on: trade.panelVisible));

    // iPhone: MT5 iOS arrangement on a glass bar - timeframe left, chart tools centred, order
    // controls right. Same buttons and actions as below; Android and web keep their row.
    // MT5 iOS look: a flat, solid, full-width bar (square corners, no margin) with a thin line and a soft
    // shadow under it; not see-through, so the chart and the SELL / BUY panel never bleed into it.
    final iosHeader = Padding(
      padding: EdgeInsets.zero,
      child: DecoratedBox(
        key: const ValueKey('ios-chart-toolbar-bg'),
        decoration: BoxDecoration(
          // Plain white (client's request): no grey tint and no shadow, just the thin line under it.
          color: cs.surface,
          // The thin line under it only above the SELL / BUY panel. Straight above the chart the chart's own frame
          // is the line, and it stops at the price scale (MT5's ┐), so the bar adds none.
          border: trade.panelVisible && !bottomPanel
              ? Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6), width: 0.8))
              : null,
        ),
        child: SizedBox(
          key: const ValueKey('ios-chart-toolbar'),
          height: barH,
          child: _tfStripOpen
              ? tfStrip
              : Row(children: [
                  const SizedBox(width: 4),
                  tfBtn,
                  const Spacer(),
                  crosshairBtn,
                  indicatorsBtn,
                  chartTypeBtn,
                  const Spacer(),
                  orderBtn,
                  panelBtn,
                  const SizedBox(width: 4),
                ]),
        ),
      ),
    );

    // Web Trading Terminal: MT5 Web Terminal's toolbar (chart types, every timeframe, New Order, zoom,
    // crosshair, indicators, objects, Buy / Sell panel, settings). Same actions as the buttons above.
    final inTerminal = TerminalNav.maybeOf(context) != null;
    final lineType = ref.watch(chartSettingsProvider.select((s) => s.lineType));
    Widget deskBtn(String key, String tip, Widget icon, VoidCallback onTap, {bool on = false}) => Tooltip(
          message: tip,
          child: InkWell(
            key: ValueKey(key),
            onTap: onTap,
            borderRadius: BorderRadius.circular(4),
            child: Container(
              height: 32,
              constraints: const BoxConstraints(minWidth: 32),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: on ? cs.primary.withValues(alpha: 0.12) : null,
                borderRadius: BorderRadius.circular(4),
              ),
              child: IconTheme(data: IconThemeData(size: 20, color: on ? cs.primary : cs.onSurface.withValues(alpha: 0.8)), child: icon),
            ),
          ),
        );
    Widget deskSep() => Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 6), color: cs.outlineVariant);
    final desktopHeader = Container(
      key: const ValueKey('terminal-toolbar'),
      height: 40,
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)))),
      // The tools spread evenly over the whole width; on a narrow window the bar scrolls instead.
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: box.maxWidth),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          deskBtn('tt-bars', 'Bar chart', const Icon(Icons.bar_chart), () => ref.read(chartSettingsProvider.notifier).setLineType(ChartLineType.bar),
              on: lineType == ChartLineType.bar),
          deskBtn('tt-candles', 'Candlesticks', const Icon(Icons.candlestick_chart), () => ref.read(chartSettingsProvider.notifier).setLineType(ChartLineType.candles),
              on: lineType == ChartLineType.candles),
          deskBtn('tt-line', 'Line chart', const Icon(Icons.show_chart), () => ref.read(chartSettingsProvider.notifier).setLineType(ChartLineType.line),
              on: lineType == ChartLineType.line),
          deskSep(),
          for (final tf in Timeframe.values)
            deskBtn(
              'tt-tf-${tf.name}',
              tf.mt5Label,
              Text(tf.mt5Label,
                  style: TextStyle(fontSize: 13, fontWeight: tf == selectedTf ? appW800 : FontWeight.w500, color: tf == selectedTf ? cs.primary : cs.onSurface)),
              () => pickTf(tf),
            ),
          deskSep(),
          deskBtn(
            'tt-new-order',
            'New Order (F9)',
            Row(mainAxisSize: MainAxisSize.min, children: [
              Mt5OrderIcon(size: 18, sell: tc.sell, buy: tc.buy),
              const SizedBox(width: 6),
              Text('New Order', style: TextStyle(fontSize: 13, color: cs.onSurface)),
            ]),
            () => TraderNav.openTrade(context, _symbol),
          ),
          deskSep(),
          deskBtn('tt-zoom-in', 'Zoom in', const Icon(Icons.add), () => requestChartZoom(0.8)),
          deskBtn('tt-zoom-out', 'Zoom out', const Icon(Icons.remove), () => requestChartZoom(1.25)),
          deskSep(),
          deskBtn('tt-crosshair', 'Crosshair', const Icon(Icons.control_camera), () => setState(() => _crosshair = !_crosshair), on: _crosshair),
          deskBtn(
            'tt-indicators',
            'Indicators',
            Badge(isLabelVisible: activeIndicators > 0, label: Text('$activeIndicators'), child: const Icon(Icons.functions)),
            () => showIndicatorsSheet(context),
          ),
          deskBtn(
            'tt-objects',
            'Objects (drawings)',
            const Icon(Icons.edit_outlined),
            () => showDrawingsSheet(
              context,
              symbol: _symbol,
              digits: digits,
              onSelectTool: (t) => setState(() {
                _activeTool = t;
                _pendingAnchors = [];
              }),
            ),
          ),
          deskBtn(
            'tt-trade-panel',
            trade.panelVisible ? 'Hide One-Click Trading' : 'One-Click Trading',
            Mt5TradePanelIcon(size: 20, sell: tc.sell, buy: tc.buy, on: trade.panelVisible),
            () => ref.read(chartTradeProvider.notifier).togglePanel(),
            on: trade.panelVisible,
          ),
          deskBtn('tt-settings', 'Chart settings', const Icon(Icons.tune), () => _showChartSettings(context)),
          deskBtn(
            'tt-fullscreen',
            ref.watch(terminalMaximizedProvider) ? 'Exit full screen (Esc)' : 'Full screen chart',
            Icon(ref.watch(terminalMaximizedProvider) ? Icons.fullscreen_exit : Icons.fullscreen),
            () => ref.read(terminalMaximizedProvider.notifier).state = !ref.read(terminalMaximizedProvider),
            on: ref.watch(terminalMaximizedProvider),
          ),
            ]),
          ),
        ),
      ),
    );

    final header = inTerminal ? desktopHeader : iosGlass ? iosHeader : SizedBox(
      height: 40 * uiK,
      child: _tfStripOpen
          ? tfStrip
          : Row(children: [
              Expanded(
                child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      tool(Icons.add, 'Crosshair',
                          () => setState(() => _crosshair = !_crosshair),
                          active: _crosshair),
                      tool(Icons.functions, 'Indicators',
                          () => showIndicatorsSheet(context),
                          child: Badge(
                              isLabelVisible: activeIndicators > 0,
                              label: Text('$activeIndicators'),
                              child: const Icon(Icons.functions))),
                      // Chart type (Candlesticks / Line chart). The drawing tools live on the round menu
                      // (tap the chart), so they are no longer offered from here.
                      tool(Icons.timeline, iosText('Chart Type', 'Chart type'), () => _showChartSettings(context),
                          active: _type != ChartType.candles),
                      TextButton(
                        key: const ValueKey('tf-current'),
                        onPressed: () => setState(() => _tfStripOpen = true),
                        style: TextButton.styleFrom(
                            minimumSize: Size(40, 36 * uiK),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(horizontal: 6)),
                        child: Text(selectedTf.mt5Label,
                            style: TextStyle(
                                fontSize: 15 * uiK,
                                fontWeight: appW800,
                                color: cs.onSurface)),
                      ),
                      // MT5's red / blue order mark (Android / web). Same action as before.
                      tool(
                          Icons.pending_actions_outlined,
                          draftOpen ? iosText('Close Order Panel', 'Close order panel') : iosText('New Order', 'New order'),
                          _toggleOrderPanel,
                          // No highlight behind it, as on MT5.
                          child: Mt5OrderIcon(key: const ValueKey('mt5-order-icon'), size: toolIcon * 0.82, sell: tc.sell, buy: tc.buy)),
                      tool(
                          trade.panelVisible
                              ? Icons.toggle_on
                              : Icons.toggle_off_outlined,
                          trade.panelVisible
                              ? iosText('Hide One Click Trading', 'Hide Buy / Sell')
                              : iosText('One Click Trading', 'Show Buy / Sell'),
                          () => ref
                              .read(chartTradeProvider.notifier)
                              .togglePanel(),
                          // MT5's red | blue Buy / Sell panel switch (Android / web): no highlight, the icon
                          // is dimmed while the panel is hidden.
                          child: Mt5TradePanelIcon(
                              key: const ValueKey('mt5-panel-icon'),
                              // Android: a little bigger, as on iPhone (client's request); the website is unchanged.
                              size: toolIcon * 0.92 * (!kIsWeb && defaultTargetPlatform == TargetPlatform.android ? 1.15 : 1.0),
                              sell: tc.sell,
                              buy: tc.buy,
                              on: trade.panelVisible)),
                    ]),
              ),
            ]),
    );

    // MT5 one-click bar: SELL | ˅ volume ˄ | BUY, edge to edge. Bid and Ask are shown
    // here (and only here). One instance, present only while enabled, so hiding it
    // hands its height to the chart.
    // Proportions follow MT5 (≈ 5 : 7 : 5), so the bar scales with the screen width.
    // A little taller than before with a bigger price, as in MT5 (client's request), on Android and iPhone alike.
    final tradePanel = SizedBox(
      key: const ValueKey('trade-panel'),
      height: 40.0 * uiK,
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          flex: 5,
          child: _tickQuote(
            _symbol,
            spec.isEmpty ? null : spec.first,
            (rawQuote, quote) => _DealCard(
              label: 'SELL',
              price: quote?.bid,
              digits: digits,
              base: tc.sell,
              up: tc.up,
              down: tc.down,
              enabled: quote != null,
              locked: readonly,
              tradable: dealsOn,
              large: true,
              onTap: () => _placeMarket('SELL'),
            ),
          ),
        ),
        Expanded(
          flex: 7,
          child: ColoredBox(
            color: cs.surface,
            child: Row(children: [
              _StepIcon(
                  icon: Icons.expand_more,
                  tooltip: iosText('Decrease Volume', 'Decrease volume'),
                  onTap: () => stepLot(-lotStep)),
              Expanded(
                child: TextField(
                  key: const ValueKey('trade-volume'),
                  controller: _volCtrl,
                  focusNode: _volFocus,
                  textAlign: TextAlign.center,
                  textAlignVertical: TextAlignVertical.center,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  style: TextStyle(
                      fontWeight: iosGlass ? FontWeight.w500 : FontWeight.w500,
                      fontSize: iosGlass ? 15 : 14 * uiK,
                      letterSpacing: iosGlass ? 0 : null,
                      color: iosGlass && cs.brightness == Brightness.light ? Colors.black : cs.onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()]),
                  decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      filled: false),
                  onChanged: (v) {
                    final d = double.tryParse(v.replaceAll(',', '.'));
                    if (d != null && d > 0) {
                      ref.read(chartTradeProvider.notifier).setVolume(d);
                      final e = _edit;
                      if (e != null && e.isDraft) setState(() => e.volume = d);
                    }
                  },
                  onEditingComplete: () {
                    _setVolume(_volume, spec.isEmpty ? null : spec.first);
                    FocusScope.of(context).unfocus();
                  },
                  // The number pad has no Done key, and on a phone a tap elsewhere does not close the keyboard by
                  // itself: a tap anywhere else commits the lot size (as Done does) and closes it.
                  onTapOutside: (_) {
                    if (!_volFocus.hasFocus) return;
                    _setVolume(_volume, spec.isEmpty ? null : spec.first);
                    _volFocus.unfocus();
                  },
                ),
              ),
              _StepIcon(
                  icon: Icons.expand_less,
                  tooltip: iosText('Increase Volume', 'Increase volume'),
                  onTap: () => stepLot(lotStep)),
            ]),
          ),
        ),
        Expanded(
          flex: 5,
          child: _tickQuote(
            _symbol,
            spec.isEmpty ? null : spec.first,
            (rawQuote, quote) => _DealCard(
              label: 'BUY',
              price: quote?.ask,
              digits: digits,
              base: tc.buy,
              up: tc.up,
              down: tc.down,
              enabled: quote != null,
              locked: readonly,
              tradable: dealsOn,
              large: true,
              onTap: () => _placeMarket('BUY'),
            ),
          ),
        ),
      ]),
    );

    // Primary chart (MT5's tradable window): unchanged from before, just
    // extracted into a closure so it can sit either alone or tiled beside a
    // second, view-only window (see `_showChartsMenu` / `_extraWindows`).
    Widget primaryChartPane() => Consumer(builder: (context, ref, _) {
      final series = ref.watch(liveCandlesProvider(req));
      final rawQuote = ref.watch(quotesProvider.select((m) => m[_symbol]));
      final quote = rawQuote == null
          ? null
          : (spec.isEmpty ? rawQuote : spec.first.applyGroupMarkup(rawQuote));
      final forming = ref.watch(formingCandleProvider(req));
      final livePrice = forming?.c ?? rawQuote?.bid;
      final levels = _levels(positions, pendings, tc, readonly,
          // read, not watch: the label refreshes with every quote tick this pane already
          // rebuilds on; subscribing to the P/L push too would double the rebuilds (and
          // janks panning while a position is open).
          livePl: ref.read(livePositionProvider),
          // _levels only prices this symbol's positions, so this symbol's quote is all it can read.
          quotes: {if (rawQuote != null) _symbol: rawQuote},
          symbols: ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[]);
      return series.when(
          loading: () =>
              const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          error: (e, _) => LoadErrorView(e, title: iosText('Chart Unavailable', 'Chart unavailable'), onRetry: () => ref.invalidate(candlesProvider(req))),
          data: (candles) {
            if (candles.isEmpty)
              return const Center(child: Text('No data for this symbol yet.'));
            final indicators =
                _computeIndicatorsMemoized(candles, indicatorCfgs);
            final overlays = indicators.overlays;
            final oscillators = indicators.oscillators;
            final trades = _tradesFor(ref, candles);
            return Padding(
              // Edge to edge like MT5: the frame lines run right to the screen edges.
              padding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Stack(children: [
                  CandleChart(
                    candles: candles,
                    digits: digits,
                    tf: selectedTf,
                    viewKey: _symbol,
                    crosshairMode: _crosshair,
                    livePrice: livePrice,
                    liveBucket: forming?.bucket,
                    askPrice: askLine ? quote?.ask : null,
                    type: _type,
                    periodSeparators: periodSeparators,
                    showGrid: showGrid,
                    countdown: countdown,
                    closedFrame: bottomPanel || !trade.panelVisible,
                    palette: palette,
                    freeMovement: freeMove,
                    trades: trades,
                    onTradeTap: trades.isEmpty ? null : _showTradeDetails,
                    levels: levels,
                    overlays: overlays,
                    oscillators: oscillators,
                    drawings: drawings,
                    activeTool: _activeTool,
                    pendingAnchors: _pendingAnchors,
                    onAnchor: _onAnchor,
                    onCreateDrawing: _onCreateDrawing,
                    onMoveDrawing: (id, a) => ref.read(chartDrawingsProvider.notifier).updateAnchors(id, a),
                    onMoveAnchor: (id, i, a) => ref
                        .read(chartDrawingsProvider.notifier)
                        .updateAnchor(id, i, a),
                    onDeleteDrawing: (id) =>
                        ref.read(chartDrawingsProvider.notifier).remove(id),
                    onDrawingActions: (d, copy, openStyle) => _drawingActions(context, d, copy, openStyle, digits: digits, iosGlass: iosGlass),
                    onUpdateDrawing: (d) => ref.read(chartDrawingsProvider.notifier).replace(d),
                    onLevelDragEnd: _onLevelDragEnd,
                    onLevelTap: _onLevelTap,
                    onEmptyTap: _tapClosesCard,
                    onNeedOlder: (n, urgent) => ref
                        .read(chartHistoryLoaderProvider(req))
                        .loadOlder(visibleBars: n, urgent: urgent),
                    olderPending: () => ref.read(chartHistoryStateProvider(req)).loadingOlder,
                    olderExhausted: () => ref.read(chartHistoryStateProvider(req)).exhausted,
                    onSelectTool: (t) => setState(() {
                      _activeTool = t;
                      _pendingAnchors = [];
                    }),
                    onContextMenu: inTerminal ? (pos) => _deskChartMenu(context, pos, digits) : null,
                    onOpenIndicators: () => showIndicatorsSheet(context),
                    onOpenObjects: () => showDrawingsSheet(
                      context,
                      symbol: _symbol,
                      digits: digits,
                      onSelectTool: (t) => setState(() {
                        _activeTool = t;
                        _pendingAnchors = [];
                      }),
                    ),
                    onDuplicate: () => _showChartsMenu(context),
                    // Android / web: Settings on the round menu (MT5). The gear keeps opening it too.
                    onOpenSettings: () => _showChartSettings(context),
                    // iPhone: MT5's Indicators / Objects / Settings / Cancel popup instead of the round menu.
                    onOpenChartMenu: iosGlass
                        ? () => _iosChartMenu(
                              context,
                              title: _menuTitle(spec.isEmpty ? _symbol : spec.first.displaySymbol, spec.isEmpty ? null : spec.first.description),
                              // MT5 iOS: Trade opens the chart's own order panel (the same as the order button).
                              onTrade: () {
                                if (_edit?.isDraft != true) _toggleOrderPanel();
                              },
                              onObjects: () => showDrawingsSheet(
                                context,
                                symbol: _symbol,
                                digits: digits,
                                onSelectTool: (t) => setState(() {
                                  _activeTool = t;
                                  _pendingAnchors = [];
                                }),
                              ),
                            )
                        : null,
                  ),
                  // Shown only while the chart catches up after the app was away.
                  Positioned(left: 0, right: 0, bottom: 30, child: Center(child: ChartUpdatingBadge(req))),
                  // MT5's chart caption: symbol ▾ timeframe / description / market state.
                  Positioned(
                    top: 4,
                    left: 4,
                    child: _SymbolCaption(
                      symbol: spec.isEmpty ? _symbol : spec.first.displaySymbol,
                      tf: selectedTf.mt5Label,
                      description: spec.isEmpty ? null : spec.first.description,
                      // Closed session, or the broker stopped this symbol while others tick; never for a lost connection.
                      closed: !tradable || feedSaysClosed(symbolLive: feedLive, anyLive: ref.watch(anyFeedLiveProvider)),
                      onTap: () => _pickSymbol(context, symbols),
                      canonical: _symbol,
                    ),
                  ),
                  Positioned(
                      top: 6, right: 70, child: _BarCountdown(selectedTf)),
                  // iPhone: MT5-style capsule centred over the chart, saying how to place the armed object.
                  if (_activeTool != null && iosGlass)
                    Positioned(
                      top: 64,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: Material(
                          key: const ValueKey('ios-placing-hint'),
                          color: Colors.black.withValues(alpha: 0.78),
                          shape: const StadiumBorder(),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Text(placingHint(_activeTool!), style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w500)),
                              const SizedBox(width: 8),
                              Material(
                                color: Colors.white.withValues(alpha: 0.18),
                                shape: const StadiumBorder(),
                                child: InkWell(
                                  key: const ValueKey('ios-placing-cancel'),
                                  customBorder: const StadiumBorder(),
                                  onTap: _cancelDrawing,
                                  child: const Padding(
                                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                                    child: Text('Cancel', style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w600)),
                                  ),
                                ),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    ),
                  if (_activeTool != null && !iosGlass)
                    Positioned(
                      top: 64,
                      left: 6,
                      child: Material(
                        color: cs.primary,
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(
                                '${_activeTool!.shortLabel}: ${_activeTool!.anchorCount >= 2 ? 'drag on the chart' : 'tap the chart'}',
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600)),
                            InkWell(
                                onTap: _cancelDrawing,
                                child: const Padding(
                                    padding: EdgeInsets.all(4),
                                    child: Icon(Icons.close,
                                        size: 15, color: Colors.white))),
                          ]),
                        ),
                      ),
                    ),
                ]),
              ),
            );
          },
        );
    });

    // Second, view-only chart window (MT5's Duplicate / Tile): its own symbol,
    // timeframe, candles, zoom/pan/crosshair (own CandleChart instance) and
    // drawings — it does not place trades (see the class doc on
    // [_ExtraChartWindow] for the scope of what "independent" means here).
    Widget secondaryChartPane(_ExtraChartWindow win) => Consumer(builder: (context, ref, _) {
      final spec2 = symbols.where((s) => s.symbol == win.symbol);
      final digits2 = spec2.isEmpty ? 5 : spec2.first.digits;
      final req2 = ChartReq(win.symbol, win.tf);
      final series2 = ref.watch(liveCandlesProvider(req2));
      final drawings2 = ref
          .watch(chartDrawingsProvider)
          .where((d) => d.symbol == win.symbol && d.visibleOn(win.tf.name))
          .toList();
      final rawQuote2 = ref.watch(quotesProvider.select((m) => m[win.symbol]));
      final quote2 = rawQuote2 == null
          ? null
          : (spec2.isEmpty
              ? rawQuote2
              : spec2.first.applyGroupMarkup(rawQuote2));
      final forming2 = ref.watch(formingCandleProvider(req2));
      final livePrice2 = forming2?.c ?? rawQuote2?.bid;
      final positions2 =
          ref.watch(accountPositionsProvider.select((a) => a.valueOrNull)) ?? const <Position>[];
      final pendings2 = ref.watch(pendingOrdersProvider).valueOrNull ??
          const <PendingOrder>[];
      final levels2 = _levels(positions2, pendings2, tc, readonly,
          symbol: win.symbol,
          includeDraft: false,
          // read, not watch: the label refreshes with every quote tick this screen already
          // rebuilds on; subscribing to the P/L push too would double the rebuilds (and
          // janks panning while a position is open).
          livePl: ref.read(livePositionProvider),
          quotes: {if (rawQuote2 != null) win.symbol: rawQuote2},
          symbols: ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[]);
      final tradable2 = _tradableNow(spec2.isEmpty ? null : spec2.first) &&
          !feedSaysClosed(symbolLive: ref.watch(symbolFeedLiveProvider(win.symbol)), anyLive: ref.watch(anyFeedLiveProvider));

      return series2.when(
        loading: () =>
            const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Center(
            child: Text('Chart unavailable\n$e', textAlign: TextAlign.center)),
        data: (candles) {
          if (candles.isEmpty)
            return const Center(child: Text('No data for this symbol yet.'));
          final indicators =
              _computeIndicatorsMemoized2(candles, indicatorCfgs);
          final overlays2 = indicators.overlays;
          final oscillators2 = indicators.oscillators;
          return Padding(
            // Edge to edge like MT5: the frame lines run right to the screen edges.
              padding: EdgeInsets.zero,
            child: SizedBox(
              width: double.infinity,
              height: double.infinity,
              child: Stack(children: [
                CandleChart(
                  candles: candles,
                  digits: digits2,
                  tf: win.tf,
                  viewKey: win.symbol,
                  livePrice: livePrice2,
                  liveBucket: forming2?.bucket,
                  askPrice: askLine ? quote2?.ask : null,
                  type: _type,
                    periodSeparators: periodSeparators,
                    showGrid: showGrid,
                    countdown: countdown,
                    closedFrame: bottomPanel || !trade.panelVisible,
                    palette: palette,
                    freeMovement: freeMove,
                  levels: levels2,
                  overlays: overlays2,
                  oscillators: oscillators2,
                  drawings: drawings2,
                  activeTool: _activeTool2,
                  pendingAnchors: _pendingAnchors2,
                  onAnchor: _onAnchor2,
                  onCreateDrawing: _onCreateDrawing2,
                  onMoveDrawing: (id, a) => ref.read(chartDrawingsProvider.notifier).updateAnchors(id, a),
                  onMoveAnchor: (id, i, a) => ref
                      .read(chartDrawingsProvider.notifier)
                      .updateAnchor(id, i, a),
                  onDeleteDrawing: (id) =>
                      ref.read(chartDrawingsProvider.notifier).remove(id),
                  onDrawingActions: (d, copy, openStyle) => _drawingActions(context, d, copy, openStyle, digits: digits2, iosGlass: iosGlass),
                  onUpdateDrawing: (d) => ref.read(chartDrawingsProvider.notifier).replace(d),
                  onNeedOlder: (n, urgent) => ref
                      .read(chartHistoryLoaderProvider(req2))
                      .loadOlder(visibleBars: n, urgent: urgent),
                  olderPending: () => ref.read(chartHistoryStateProvider(req2)).loadingOlder,
                  olderExhausted: () => ref.read(chartHistoryStateProvider(req2)).exhausted,
                  onSelectTool: (t) => setState(() {
                    _activeTool2 = t;
                    _pendingAnchors2 = [];
                  }),
                  onOpenIndicators: () => showIndicatorsSheet(context),
                  onOpenObjects: () => showDrawingsSheet(
                    context,
                    symbol: win.symbol,
                    digits: digits2,
                    onSelectTool: (t) => setState(() {
                      _activeTool2 = t;
                      _pendingAnchors2 = [];
                    }),
                  ),
                  onDuplicate: () => _showChartsMenu(context),
                  onOpenSettings: () => _showChartSettings(context),
                  onOpenChartMenu: iosGlass
                      ? () => _iosChartMenu(
                            context,
                            title: _menuTitle(spec2.isEmpty ? win.symbol : spec2.first.displaySymbol, spec2.isEmpty ? null : spec2.first.description),
                            onObjects: () => showDrawingsSheet(
                              context,
                              symbol: win.symbol,
                              digits: digits2,
                              onSelectTool: (t) => setState(() {
                                _activeTool2 = t;
                                _pendingAnchors2 = [];
                              }),
                            ),
                          )
                      : null,
                ),
                Positioned(left: 0, right: 0, bottom: 30, child: Center(child: ChartUpdatingBadge(req2))),
                Positioned(
                  top: 4,
                  left: 4,
                  child: _SymbolCaption(
                    symbol:
                        spec2.isEmpty ? win.symbol : spec2.first.displaySymbol,
                    tf: win.tf.mt5Label,
                    description: spec2.isEmpty ? null : spec2.first.description,
                    closed: !tradable2,
                    onTap: () => _pickSymbol2(context, symbols, win),
                    canonical: win.symbol,
                  ),
                ),
                Positioned(top: 6, right: 70, child: _BarCountdown(win.tf)),
                if (_activeTool2 != null)
                  Positioned(
                    top: 64,
                    left: 6,
                    child: Material(
                      color: cs.primary,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Text(
                              '${_activeTool2!.shortLabel}: ${_activeTool2!.anchorCount >= 2 ? 'drag on the chart' : 'tap the chart'}',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600)),
                          InkWell(
                              onTap: _cancelDrawing2,
                              child: const Padding(
                                  padding: EdgeInsets.all(4),
                                  child: Icon(Icons.close,
                                      size: 15, color: Colors.white))),
                        ]),
                      ),
                    ),
                  ),
              ]),
            ),
          );
        },
      );
    });

    return Scaffold(
      key: _scaffoldKey,
      drawer: const PortalDrawer(),
      // The rest of the screen stays visible, just dimmed enough to give the menu focus.
      drawerScrimColor: Colors.black.withValues(alpha: 0.45),
      body: Padding(
        // iPhone: the chart (and its time scale) ends above the glass tab bar.
        // With the SL / TP edit bar open the tab bar is hidden (see shell.dart) and the bar keeps only its own
        // home-indicator space, so it sits at the bottom of the screen.
        padding: EdgeInsets.only(bottom: iosGlass && _edit == null ? MediaQuery.paddingOf(context).bottom : 0),
        // That bottom space is taken here once: nothing inside must add it again.
        child: MediaQuery.removePadding(
        context: context,
        removeBottom: iosGlass && _edit == null,
        child: SafeArea(
        bottom: false,
        // The toolbar floats above the page (a Stack, not the first Column item) so its
        // drop shadow paints over the SELL / BUY panel and chart below it.
        child: Stack(children: [
          Column(children: [
          // Space reserved for the floating toolbar (40 * uiK) + its 1 px rule; the iPhone glass bar also has its
          // 4 + 2 px margin (see iosHeader), so the SELL / BUY panel below is never covered.
          SizedBox(height: barH + 1),
          const ActiveAccountBar(compact: true, onlyWhenSpecial: true),
          if (trade.panelVisible && !bottomPanel && !inTerminal) tradePanel,
          Expanded(
            child: _withDeskTradePanel(inTerminal, trade.panelVisible, () => ref.read(chartTradeProvider.notifier).togglePanel(), tradePanel, _extraWindows.isEmpty
                ? primaryChartPane()
                : (_tileAxis == Axis.vertical
                    ? Row(children: [
                        Expanded(child: primaryChartPane()),
                        VerticalDivider(
                            width: 1, color: Theme.of(context).dividerColor),
                        Expanded(
                            child: secondaryChartPane(_extraWindows.first)),
                      ])
                    : Column(children: [
                        Expanded(child: primaryChartPane()),
                        Divider(
                            height: 1, color: Theme.of(context).dividerColor),
                        Expanded(
                            child: secondaryChartPane(_extraWindows.first)),
                      ]))),
          ),
          if (_edit != null)
            SafeArea(
              top: false,
              child: _tickQuote(
                _symbol,
                spec.isEmpty ? null : spec.first,
                (rawQuote, quote) => PendingPanel(
                edit: _edit!,
                symbolLabel: spec.isEmpty ? _symbol : spec.first.displaySymbol,
                symbolDescription: spec.isEmpty ? null : spec.first.description,
                digits: digits,
                quote: quote,
                minLot: _lots().min,
                maxLot: _lots().max,
                lotStep: _lots().step,
                busy: _applying,
                serverError: _serverError,
                expanded: _panelExpanded,
                onExpandedChanged: (v) => setState(() => _panelExpanded = v),
                onChanged: () {
                  setState(() => _serverError = null);
                  // A new order's volume is the shared volume.
                  final e = _edit;
                  final v = e?.volume;
                  if (e != null && e.isDraft && v != null && v > 0)
                    ref.read(chartTradeProvider.notifier).setVolume(v);
                },
                onPickType: _startDraft,
                onAddSl: () => _addProtective(sl: true),
                onAddTp: () => _addProtective(sl: false),
                onRemoveSl: () => _removeProtective(sl: true),
                onRemoveTp: () => _removeProtective(sl: false),
                onApply: _apply,
                onMarket: _placeMarket,
                marketEnabled: quote != null && dealsOn && !readonly,
                onClose: () => setState(() {
                  _edit = null;
                  _panelExpanded = false;
                  _serverError = null;
                }),
                onCancelOrder: _cancelPendingOrder,
                // MT5's selected-trade panel (Delete / Close first, Modify on any change): phone apps and website.
                mt5Actions: true,
                // iPhone only: MT5 iOS's swipe-to-confirm action bar (Android keeps its tabs).
                iosSwipe: iosGlass,
                onClosePosition: _closeSelectedPosition,
                closePositionLabel: () {
                  final p = _selectedPosition();
                  return p == null ? null : 'Close ${p.side} ${p.volume.toStringAsFixed(2)}';
                }(),
              )),
            ),
          // "Trading panel at the bottom": the same panel, directly above the bottom navigation.
          if (trade.panelVisible && bottomPanel && !inTerminal) tradePanel,
          ]),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Material(
              color: Theme.of(context).scaffoldBackgroundColor,
              elevation: 0,
              surfaceTintColor: Colors.transparent,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                header,
                // MT5 rule under the toolbar. The rule under the SELL / BUY panel is the
                // chart's own top frame line (see the painter), so none is added here.
                // Panel at the bottom: the chart's own top frame line is the only rule (it stops at the price axis,
                // MT5's closed box), so the toolbar's full-width one is dropped; same 1 px of height.
                // Same when the panel is hidden (toolbar straight above the chart).
                if (bottomPanel || !trade.panelVisible)
                  const SizedBox(height: 1)
                else
                  Divider(height: 1, thickness: 1, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.25)),
              ]),
            ),
          ),
        ]),
      ),
      ),
      ),
    );
  }

  // ── Trade history on the chart (Chart Settings > Trade history) ──

  List<ChartTrade>? _tradesSrc;
  String? _tradesSym;
  List<ChartTrade> _tradesOut = const [];

  /// The closed trades of the selected symbol and account to mark on [candles]. Asks for the history from the oldest
  /// loaded candle (in whole weeks, so swiping back refetches only now and then); the filtered list is reused while
  /// nothing changed, so the chart's repaint check stays an identity comparison.
  List<ChartTrade> _tradesFor(WidgetRef r, List<Candle> candles) {
    if (!r.read(chartSettingsProvider).tradeHistory || candles.isEmpty) return const [];
    final acct = r.read(activeAccountIdProvider);
    final h = r.watch(tradeHistoryProvider);
    final ctl = r.read(tradeHistoryProvider.notifier);
    final first = candles.first.t;
    final from = first - first % 604800;
    if (ctl.needs(acct, from)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ctl.ensure(acct, from);
      });
    }
    if (h.account != acct) return const [];
    if (identical(h.trades, _tradesSrc) && _tradesSym == _symbol) return _tradesOut;
    _tradesSrc = h.trades;
    _tradesSym = _symbol;
    return _tradesOut = [for (final t in h.trades) if (t.symbol == _symbol) t];
  }

  void _showTradeDetails(ChartTrade t, bool exit) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    final cur = _accountCurrency() ?? 'USD';
    String when(int sec) => dateTime(DateTime.fromMillisecondsSinceEpoch(sec * 1000, isUtc: true));
    final plColor = t.profit > 0 ? tc.profit : (t.profit < 0 ? tc.loss : null);
    Widget row(String k, String v, {Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            SizedBox(width: 110, child: Text(k, style: TextStyle(color: Theme.of(context).hintColor))),
            Expanded(child: Text(v, style: TextStyle(fontWeight: FontWeight.w600, color: color))),
          ]),
        );
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          key: const ValueKey('trade-details'),
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${exit ? 'Exit' : 'Entry'} · ${t.isBuy ? 'Buy' : 'Sell'} ${t.volume.toStringAsFixed(2)} ${t.symbol}',
                style: TextStyle(fontSize: 17, fontWeight: appW800)),
            const SizedBox(height: 8),
            row('Direction', t.isBuy ? 'Buy' : 'Sell', color: t.isBuy ? tc.buy : tc.sell),
            row('Symbol', t.symbol),
            row('Volume', t.volume.toStringAsFixed(2)),
            row(iosText('Open Price', 'Entry price'), price(t.openPrice, t.digits)),
            row(iosText('Open Time', 'Entry time'), when(t.openTime)),
            row(iosText('Close Price', 'Exit price'), price(t.closePrice, t.digits)),
            row(iosText('Close Time', 'Exit time'), when(t.closeTime)),
            row(iosText('Profit', 'Profit / loss'), '${t.profit >= 0 ? '+' : '-'}${t.profit.abs().toStringAsFixed(2)} $cur', color: plColor),
            if (t.ticket != null) row('Ticket', '#${t.ticket!.length > 8 ? t.ticket!.substring(0, 8) : t.ticket}'),
          ]),
        ),
      ),
    );
  }

  void _showChartSettings(BuildContext context) => GoRouter.of(context).push('/chart-settings');

  /// Desktop terminal: MT5 desktop's right-click menu on the chart.
  Future<void> _deskChartMenu(BuildContext context, Offset at, int digits) async {
    final size = MediaQuery.sizeOf(context);
    final maximized = ref.read(terminalMaximizedProvider);
    PopupMenuItem<String> item(String v, IconData icon, String label, [String? keys]) => PopupMenuItem<String>(
          value: v,
          height: 36,
          child: Row(children: [
            Icon(icon, size: 18),
            const SizedBox(width: 12),
            Expanded(child: Text(label)),
            if (keys != null) Text(keys, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          ]),
        );
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, size.width - at.dx, size.height - at.dy),
      items: [
        item('order', Icons.add_circle_outline, 'New Order', 'F9'),
        const PopupMenuDivider(),
        item('zoom-in', Icons.zoom_in, 'Zoom In', '+'),
        item('zoom-out', Icons.zoom_out, 'Zoom Out', '−'),
        item('indicators', Icons.functions, 'Indicators'),
        item('objects', Icons.edit_outlined, 'Objects'),
        item('one-click', Icons.touch_app_outlined, ref.read(chartTradeProvider).panelVisible ? 'Hide One Click Trading' : 'One Click Trading', 'Alt+T'),
        const PopupMenuDivider(),
        item('full', maximized ? Icons.fullscreen_exit : Icons.fullscreen, maximized ? 'Exit Full Screen' : 'Full Screen', maximized ? 'Esc' : null),
        item('settings', Icons.tune, 'Properties'),
      ],
    );
    if (!mounted || v == null || !context.mounted) return;
    switch (v) {
      case 'order':
        TerminalNav.maybeOf(context)?.openTrade(_symbol);
      case 'zoom-in':
        requestChartZoom(0.8);
      case 'zoom-out':
        requestChartZoom(1.25);
      case 'indicators':
        showIndicatorsSheet(context);
      case 'objects':
        showDrawingsSheet(context, symbol: _symbol, digits: digits, onSelectTool: (t) => setState(() {
              _activeTool = t;
              _pendingAnchors = [];
            }));
      case 'one-click':
        ref.read(chartTradeProvider.notifier).togglePanel();
      case 'full':
        ref.read(terminalMaximizedProvider.notifier).state = !maximized;
      case 'settings':
        _showChartSettings(context);
    }
  }

  static String _menuTitle(String symbol, String? description) =>
      description == null || description.trim().isEmpty ? symbol : '$symbol: $description';

  /// iPhone only ([iosGlass]): MT5's chart popup. Each choice opens the same sheet / screen the
  /// round menu and the gear open everywhere else - nothing new behind it.
  void _iosChartMenu(BuildContext context, {required String title, required VoidCallback onObjects, VoidCallback? onTrade}) =>
      showGlassMenu(
        context,
        title: title,
        actions: [
          if (onTrade != null)
            GlassMenuAction('Trade', onTrade, destructive: true, key: const ValueKey('chart-menu-trade')),
          GlassMenuAction('Indicators', () => showIndicatorsSheet(context), key: const ValueKey('chart-menu-indicators')),
          GlassMenuAction('Objects', onObjects, key: const ValueKey('chart-menu-objects')),
          GlassMenuAction('Settings', () => _showChartSettings(context), key: const ValueKey('chart-menu-settings')),
        ],
      );

  /// MT5: long-press on a drawing - Delete / Copy / Style / Properties / Cancel. Style opens the bottom style bar. iPhone gets the glass popup,
  /// Android and web the normal dialog.
  void _drawingActions(BuildContext context, DrawingObject d, List<DrawingAnchor> copyAnchors, VoidCallback openStyle,
      {required int digits, required bool iosGlass}) {
    final ctrl = ref.read(chartDrawingsProvider.notifier);
    Future<void> properties() async {
      final edited = await showDrawingProperties(context, d, digits: digits);
      if (edited != null) ctrl.replace(edited);
    }

    final actions = <(String, VoidCallback, bool, Key)>[
      ('Delete', () => ctrl.remove(d.id), true, const ValueKey('drawing-delete')),
      ('Copy', () => ctrl.duplicate(d.id, copyAnchors), false, const ValueKey('drawing-copy')),
      ('Style', openStyle, false, const ValueKey('drawing-style')),
      ('Properties', properties, false, const ValueKey('drawing-properties')),
    ];
    if (iosGlass) {
      // iPhone: Apple's action sheet; Delete asks once more in an alert.
      Future<void> confirmDelete() async {
        final ok = await showIosConfirm(context,
            title: 'Delete ${d.displayName}?', message: 'This object will be removed from the chart.', confirm: 'Delete', destructive: true);
        if (ok) ctrl.remove(d.id);
      }

      showIosActionSheet(context, title: d.displayName, actions: [
        for (final a in actions) IosSheetAction(a.$1, a.$1 == 'Delete' ? confirmDelete : a.$2, destructive: a.$3, key: a.$4),
      ]);
      return;
    }
    final loss = Theme.of(context).extension<TradeColors>()!.loss;
    showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(d.displayName, textAlign: TextAlign.center),
        children: [
          for (final a in actions)
            SimpleDialogOption(
              key: a.$4,
              onPressed: () {
                Navigator.pop(ctx);
                a.$2();
              },
              child: Center(
                child: Text(a.$1,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: a.$3 ? loss : null)),
              ),
            ),
          SimpleDialogOption(
            key: const ValueKey('drawing-cancel'),
            onPressed: () => Navigator.pop(ctx),
            child: const Center(child: Text('Cancel', style: TextStyle(fontSize: 16))),
          ),
        ],
      ),
    );
  }

  void _pickSymbol(BuildContext context, List<TradeSymbol> symbols) {
    if (symbols.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _SymbolPicker(
        symbols: symbols,
        current: _symbol,
        onPick: (s) {
          Navigator.pop(ctx);
          if (s != _symbol) _symbol = s;
        },
      ),
    );
  }

  /// Same as [_pickSymbol] but for the second (view-only) chart window — sets
  /// that window's own symbol instead of the shared [chartSymbolProvider].
  void _pickSymbol2(
      BuildContext context, List<TradeSymbol> symbols, _ExtraChartWindow win) {
    if (symbols.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _SymbolPicker(
        symbols: symbols,
        current: win.symbol,
        onPick: (s) {
          Navigator.pop(ctx);
          if (s != win.symbol) setState(() => win.symbol = s);
        },
      ),
    );
  }
}

/// MT5 timeframe strip: M1 M5 M15 M30 H1 H4 D1 W1 MN ⚙. The active timeframe is
/// highlighted.
///
/// The GAPS between labels are equal, not the slots: nine equal slots left "M15 M30" nearly touching
/// next to the wide gaps around "H1 H4", because the labels differ in length. Each label is sized
/// to its text and the free width is shared out evenly around them. The font shrinks (never the
/// gap below [minGap]) when the screen or the system text size leaves too little room, so all nine
/// always show in full and never scroll out of sight.
class TimeframeStrip extends StatelessWidget {
  const TimeframeStrip({super.key, required this.selected, required this.onPick, required this.onSettings});
  final Timeframe selected;
  final void Function(Timeframe) onPick;
  final VoidCallback onSettings;

  static const double _maxFont = 15.5;
  static const double _minFont = 9.0;
  static const double minGap = 8.0;
  static const double _gearWidth = 40.0;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    const tfs = Timeframe.values;
    return LayoutBuilder(builder: (context, box) {
      final avail = box.maxWidth - _gearWidth;
      // Measured in the heaviest weight, so picking another timeframe never moves the others.
      double textWidth(Timeframe tf, double fs) {
        final tp = TextPainter(
          text: TextSpan(text: tf.mt5Label, style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, fontSize: fs, fontWeight: appW800)),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout();
        return tp.width;
      }

      double total(double fs) => tfs.fold<double>(0, (sum, tf) => sum + textWidth(tf, fs));

      var fs = _maxFont;
      while (fs > _minFont && (avail - total(fs)) / tfs.length < minGap) {
        fs -= 0.5;
      }
      final used = total(fs);
      // Even at the smallest font the labels cannot keep [minGap] between them (extreme text size
      // on a tiny screen): keep the gap and scale the whole strip down instead of letting labels touch.
      final fits = avail - used >= tfs.length * minGap;
      // Half of the shared-out gap on each side of every label: equal gaps between neighbours.
      final pad = fits ? (avail - used) / tfs.length / 2 - 0.01 : minGap / 2;

      final items = <Widget>[
        for (final tf in tfs)
          InkWell(
            key: ValueKey('tf-${tf.name}'),
            borderRadius: BorderRadius.circular(8),
            onTap: () => onPick(tf),
            child: SizedBox(
              height: 44,
              width: textWidth(tf, fs) + 2 * pad,
              child: Center(
                child: Text(
                  tf.mt5Label,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: fs,
                    fontWeight: tf == selected ? appW800 : FontWeight.w600,
                    color: tf == selected ? cs.primary : cs.onSurface.withValues(alpha: 0.8),
                  ),
                ),
              ),
            ),
          ),
      ];
      final gear = SizedBox(
        width: _gearWidth,
        child: IconButton(
            tooltip: 'Chart settings',
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.settings_outlined),
            onPressed: onSettings),
      );
      final row = Row(mainAxisSize: MainAxisSize.min, children: [...items, gear]);
      return fits ? row : FittedBox(fit: BoxFit.scaleDown, child: row);
    });
  }
}

/// MT5 iOS symbol blue (chart caption).
const kMt5IosSymbol = Color(0xFF0068FE);

/// Chart caption, top-left over the chart (MT5): "EURUSD ▾ M1", the description
/// and "Market closed" when the session is shut. Only the first line is tappable
/// (it opens the symbol list); the rest lets gestures through to the chart.
class _SymbolCaption extends StatelessWidget {
  const _SymbolCaption(
      {required this.symbol,
      required this.tf,
      required this.description,
      required this.closed,
      required this.onTap,
      this.canonical});
  final String symbol;

  /// Canonical symbol, for the client-sentiment line (none when null).
  final String? canonical;
  final String tf;
  final String? description;
  final bool closed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Consumer(builder: (context, ref, _) {
        // Chart Settings > Colors > Foreground: the caption sits on the chart, so it must stay readable on
        // whatever background the user picked.
        final fg = ref.watch(chartColorsProvider.select((s) => s.palette[ChartColorKey.foreground]));
        // The "Clients x% buy / y% sell" line is switched off (owner's decision): nothing is fetched or shown.
        return _build(context, fg);
      });

  Widget _build(BuildContext context, Color? fg) {
    final cs = Theme.of(context).colorScheme;
    // iPhone (MT5 iOS): "BTCUSD ▾ M5" in regular weight - the symbol and arrow in blue - over a dark grey description.
    final ios = iosGlass;
    final light = cs.brightness == Brightness.light;
    // MT5 iOS (light): the whole caption in soft greys - "XAUUSD ▾ M30" dark grey, the description lighter.
    final capColor = ios && light ? (fg ?? const Color(0xFF404042)) : null;
    final symColor = capColor ?? cs.primary;
    final sub = ios
        ? TextStyle(fontSize: 13, height: 1.3, letterSpacing: 0, color: ios && light ? (fg ?? const Color(0xFF5E5E60)) : (fg ?? cs.onSurface))
        : TextStyle(fontSize: 11.5, height: 1.2, color: (fg ?? cs.onSurface).withValues(alpha: 0.85));
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: const ValueKey('symbol-caption'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 1, 6, 1),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(symbol,
                    style: TextStyle(
                        fontSize: ios ? 13.5 : 13,
                        // iPhone: semi-bold symbol name, as MT5 ("XAUUSD ▾ M1"); the timeframe stays regular.
                        fontWeight: ios ? FontWeight.w600 : appW800,
                        letterSpacing: ios ? 0 : null,
                        color: symColor)),
                Icon(Icons.arrow_drop_down, size: ios ? 15 : 16, color: symColor),
                Text(tf,
                    style: TextStyle(
                        fontSize: ios ? 13.5 : 12,
                        fontWeight: ios ? FontWeight.w400 : FontWeight.w600,
                        letterSpacing: ios ? 0 : null,
                        color: capColor ?? fg ?? cs.onSurface)),
              ]),
            ),
          ),
          IgnorePointer(
            child: Padding(
              padding: const EdgeInsets.only(left: 2),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (description != null && description!.trim().isNotEmpty)
                      Text(description!, style: sub),
                    if (closed) Text('Market closed', style: sub),
                  ]),
            ),
          ),
        ]);
  }
}

/// Searchable symbol list for the chart caption.
class _SymbolPicker extends StatefulWidget {
  const _SymbolPicker(
      {required this.symbols, required this.current, required this.onPick});
  final List<TradeSymbol> symbols;
  final String current;
  final void Function(String symbol) onPick;
  @override
  State<_SymbolPicker> createState() => _SymbolPickerState();
}

class _SymbolPickerState extends State<_SymbolPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final list = widget.symbols
        .where((s) =>
            q.isEmpty ||
            s.displaySymbol.toLowerCase().contains(q) ||
            s.symbol.toLowerCase().contains(q) ||
            (s.description ?? '').toLowerCase().contains(q))
        .toList();
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.7,
      child: Column(children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
              16, 0, 16, 8 + MediaQuery.of(context).viewInsets.bottom * 0),
          child: TextField(
            autofocus: false,
            decoration: InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search),
                hintText: iosText('Search Symbol', 'Search symbol')),
            onChanged: (v) => setState(() => _q = v),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: list.length,
            itemBuilder: (_, i) {
              final s = list[i];
              final sel = s.symbol == widget.current;
              return ListTile(
                dense: true,
                title: Text(s.displaySymbol,
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: sel
                            ? Theme.of(context).colorScheme.primary
                            : null)),
                subtitle:
                    (s.description ?? '').isEmpty ? null : Text(s.description!),
                trailing: sel
                    ? Icon(Icons.check,
                        color: Theme.of(context).colorScheme.primary)
                    : null,
                onTap: () => widget.onPick(s.symbol),
              );
            },
          ),
        ),
      ]),
    );
  }
}

/// Counts down the time remaining on the current forming bar.
class _BarCountdown extends ConsumerStatefulWidget {
  const _BarCountdown(this.tf);
  final Timeframe tf;
  @override
  ConsumerState<_BarCountdown> createState() => _BarCountdownState();
}

class _BarCountdownState extends ConsumerState<_BarCountdown> {
  Timer? _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  String _fmt(int s) {
    if (s >= 86400)
      return '${s ~/ 86400}d${((s % 86400) ~/ 3600).toString().padLeft(2, '0')}h';
    if (s >= 3600)
      return '${s ~/ 3600}h${((s % 3600) ~/ 60).toString().padLeft(2, '0')}';
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final remaining = widget.tf.nextBucketStart(now, brokerOffsetSec: ref.watch(brokerOffsetSecProvider).valueOrNull ?? 0) - now;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.timer_outlined,
            size: 12, color: Theme.of(context).hintColor),
        const SizedBox(width: 4),
        Text(_fmt(remaining),
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurface,
                fontFeatures: const [FontFeature.tabularFigures()])),
      ]),
    );
  }
}

/// Result of one indicator recompute pass — see `_computeIndicatorsMemoized`.
class _IndicatorBundle {
  const _IndicatorBundle(this.overlays, this.oscillators);
  final List<ComputedIndicator> overlays;
  final List<ComputedIndicator> oscillators;
}

/// A second, view-only chart window opened via the round menu's Duplicate
/// wedge (MT5-style). Its symbol/timeframe are independent of the primary
/// chart's; candles, zoom, pan and crosshair come for free per-instance from
/// [CandleChart] and [candlesProvider]/[liveCandlesProvider]'s per-request cache.
class _ExtraChartWindow {
  _ExtraChartWindow(this.symbol, this.tf);
  String symbol;
  Timeframe tf;
}

class _IndicatorCacheEntry {
  const _IndicatorCacheEntry(
      {required this.sig,
      required this.len,
      required this.at,
      required this.bundle});
  final String
      sig; // enabled indicator set + params + colors, as a comparable string
  final int len; // candles.length at the time this was computed
  final DateTime at;
  final _IndicatorBundle bundle;
}

/// SELL / BUY panel. The whole panel takes its colour from the direction of the
/// latest tick on that side — blue when it moved up, red when it moved down — and
/// settles back to its normal colour shortly after (MT5-style).
class _DealCard extends StatefulWidget {
  const _DealCard({
    required this.label,
    required this.price,
    required this.digits,
    required this.base,
    required this.up,
    required this.down,
    required this.enabled,
    required this.locked,
    this.tradable = true,
    this.large = false,
    required this.onTap,
  });
  final String label;

  /// The MT5-size panel (Android and iPhone): slightly bigger label and price.
  final bool large;
  final double? price;
  final int digits;
  final Color base; // side identity (red SELL / blue BUY) for label + border
  final Color up; // price moved up
  final Color down; // price moved down
  final bool enabled;
  final bool locked; // investor / read-only

  /// The symbol's market is open right now. When false the panel is fully
  /// disabled/grey regardless of tick movement or [enabled] — this is
  /// resolved dynamically per symbol (see `_tradableNow`), never hardcoded.
  final bool tradable;
  final VoidCallback onTap;

  @override
  State<_DealCard> createState() => _DealCardState();
}

/// Flat grey used only for the market-closed state — deliberately not derived
/// from [TradeColors] so it can never be mistaken for a real up/down tick.
const _kMarketClosedGrey = Color(0xFF6B7280);

/// MT5 iOS one-click panel colours: an up tick paints both buttons blue, a down tick red.
/// The red (the SELL / BUY blink on a down tick) is Apple's system red on iPhone, #EF5350 elsewhere.
const kMt5IosUp = Color(0xFF006DFF);
Color get kMt5IosDown => iosGlass ? kIosSystemRed : const Color(0xFFEF5350);

class _DealCardState extends State<_DealCard> {
  Color? _flash;
  Color? _last;
  Timer? _revert;

  @override
  void didUpdateWidget(covariant _DealCard old) {
    super.didUpdateWidget(old);
    if (!widget.tradable) {
      // Market closed (or just closed): never compute or show a movement
      // colour, and drop one that was mid-fade when it closed.
      if (_flash != null || _revert != null) {
        _revert?.cancel();
        _revert = null;
        setState(() => _flash = null);
      }
      return;
    }
    final o = old.price, n = widget.price;
    if (o == null || n == null || n == o) return;
    // Ignore symbol switches / feed restarts (a jump that big is not a tick).
    if (o > 0 && (n - o).abs() / o >= 0.05) return;
    _flash = n > o ? widget.up : kMt5IosDown;
    // MT5 iOS: both buttons take the colour of the last tick and keep it (blue up, red down).
    _last = n > o ? kMt5IosUp : kMt5IosDown;
    _revert?.cancel();
    _revert = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  @override
  void dispose() {
    _revert?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && !widget.locked && widget.tradable;
    // White text — "SELL" / "BUY" small top-left, the price bottom-right with the pip
    // digits enlarged. The panel flashes blue / red on an up / down tick and settles
    // back to its side colour (red SELL / blue BUY), never to grey: grey means only
    // "not tradable" (market closed or no live feed for kFeedGrace), so a pause
    // between ticks can no longer look like the buttons were disabled.
    final fill = !widget.tradable
        ? _kMarketClosedGrey
        : iosGlass
            ? (_last ?? kMt5IosUp)
            : (_flash ?? widget.base);
    return Opacity(
      opacity: active || widget.locked ? 1 : 0.6,
      child: Material(
        color: fill,
        child: InkWell(
          onTap: active ? widget.onTap : (widget.locked ? widget.onTap : null),
          child: Padding(
            padding: widget.large ? const EdgeInsets.fromLTRB(6, 3, 7, 2) : const EdgeInsets.fromLTRB(5, 2, 6, 2),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.label,
                  style: TextStyle(
                      fontSize: widget.large ? (iosGlass ? 9.5 : 10) : 9,
                      height: 1.1,
                      letterSpacing: iosGlass ? 0 : null,
                      fontWeight: widget.large ? (iosGlass ? FontWeight.w400 : FontWeight.w500) : null,
                      color: Colors.white)),
              Expanded(
                child: Align(
                  alignment: Alignment.center,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: widget.price == null
                        ? Text('—',
                            style: TextStyle(fontSize: widget.large ? 17 : 15, color: Colors.white))
                        : BigFigurePrice(
                            value: widget.price!,
                            digits: widget.digits,
                            color: Colors.white,
                            baseSize: widget.large ? (iosGlass ? 14 : 13) : 12,
                            // MT5 iOS: the leading figures regular, the big pips semibold.
                            weight: iosGlass ? FontWeight.w400 : FontWeight.w600,
                            bigWeight: iosGlass ? FontWeight.w600 : FontWeight.w700,
                            // The app's font, like the rest of the chart's figures.
                            fontFamily: widget.large ? DefaultTextStyle.of(context).style.fontFamily : null),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _StepIcon extends StatelessWidget {
  const _StepIcon({required this.icon, required this.onTap, this.tooltip});
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  @override
  Widget build(BuildContext context) {
    final btn = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          // iPhone (MT5 iOS): black chevrons, a touch bigger.
          child: Icon(icon,
              size: iosGlass ? 21 : 18,
              color: iosGlass && Theme.of(context).brightness == Brightness.light ? Colors.black : Theme.of(context).hintColor)),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}


/// Desktop terminal: MT5 desktop's one-click panel, a small box floating over the chart's top-left corner
/// (under the symbol name), instead of the phone's full-width bar above the chart. A small tab with an arrow sits
/// on top of it: arrow down opens the Buy / Sell box, arrow up closes it so the whole chart shows (also Alt+T, the
/// toolbar button and the right-click menu).
Widget _withDeskTradePanel(bool inTerminal, bool visible, VoidCallback toggle, Widget panel, Widget chart) {
  if (!inTerminal) return chart;
  return Builder(builder: (context) {
    final cs = Theme.of(context).colorScheme;
    final handle = Tooltip(
      message: visible ? 'Close Buy / Sell (Alt+T)' : 'Open Buy / Sell (Alt+T)',
      child: Material(
        color: cs.surface.withValues(alpha: 0.95),
        elevation: 2,
        borderRadius: visible ? const BorderRadius.vertical(top: Radius.circular(6)) : BorderRadius.circular(6),
        child: InkWell(
          key: ValueKey(visible ? 'desk-trade-panel-hide' : 'desk-trade-panel-show'),
          canRequestFocus: false,
          onTap: toggle,
          borderRadius: visible ? const BorderRadius.vertical(top: Radius.circular(6)) : BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 6, 2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('BUY / SELL', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: cs.onSurface.withValues(alpha: 0.75))),
              const SizedBox(width: 2),
              Icon(visible ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down, size: 18, color: cs.onSurface.withValues(alpha: 0.75)),
            ]),
          ),
        ),
      ),
    );
    return Stack(children: [
      Positioned.fill(child: chart),
      Positioned(
        key: const ValueKey('desk-trade-panel-area'),
        top: 46,
        left: 8,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          handle,
          if (visible)
            DecoratedBox(
              key: const ValueKey('desk-trade-panel'),
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.only(topRight: Radius.circular(6), bottomLeft: Radius.circular(6), bottomRight: Radius.circular(6)),
                boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 8, offset: Offset(0, 2))],
              ),
              child: ClipRRect(
                borderRadius: const BorderRadius.only(topRight: Radius.circular(6), bottomLeft: Radius.circular(6), bottomRight: Radius.circular(6)),
                child: SizedBox(width: 320, child: panel),
              ),
            ),
        ]),
      ),
    ]);
  });
}

/// MT5 iOS: the grey of an SL / TP's old place while it is being modified.
const kWasLevelColor = Color(0xFF808080);
