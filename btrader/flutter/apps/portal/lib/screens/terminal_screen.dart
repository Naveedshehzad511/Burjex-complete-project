import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../crm/crm.dart';
import '../nav.dart';
import '../services/pwa_install.dart';
import '../services/sound_service.dart';
import '../session/sessions.dart';
import '../state/chart_trade.dart';
import '../state/start_route.dart';
import '../state/pending_orders.dart';
import '../state/watchlist.dart';
import '../widgets/account_panel.dart';
import '../widgets/candle_chart.dart' show requestChartZoom;
import '../widgets/state_views.dart';
import 'charts_screen.dart';
import 'history_screen.dart' show historyProvider;
import 'new_order_screen.dart';

/// Web Trading Terminal (desktop browsers): an MT5 Web Terminal style layout on one screen.
///
///  * centre: the existing chart (toolbar, timeframes, indicators, drawings, one-click trading, SL / TP lines);
///  * right: Market Watch (Bid / Ask / Daily change, right-click menu);
///  * bottom: Toolbox with Trade (positions + pending orders), History and Journal, and the live
///    Balance / Equity / Margin / Free margin / Level line.
///
/// Everything reads the same providers and calls the same endpoints as the phone screens, so numbers and trading
/// behaviour are identical. Panel sizes are kept for the browser session.
class TerminalScreen extends ConsumerStatefulWidget {
  const TerminalScreen({super.key});

  @override
  ConsumerState<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends ConsumerState<TerminalScreen> {
  static double _watchWidth = 340;
  /// Height of the trades / history list under the account bar: 0 = closed (the chart gets the whole window);
  /// dragging the account bar up opens it.
  static double _toolboxHeight = 0;
  static double _toolboxLast = 220;
  static bool _watchOpen = true;

  void _toggleToolbox() => setState(() {
        if (_toolboxHeight > 0) {
          _toolboxLast = _toolboxHeight;
          _toolboxHeight = 0;
        } else {
          _toolboxHeight = _toolboxLast;
        }
      });
  final _focus = FocusNode(debugLabel: 'terminal');

  @override
  void initState() {
    super.initState();
    // The browser's own right-click menu would open on top of the terminal's (chart, Market Watch, trades).
    if (kIsWeb) BrowserContextMenu.disableContextMenu();
  }

  @override
  void dispose() {
    if (kIsWeb) BrowserContextMenu.enableContextMenu();
    _focus.dispose();
    super.dispose();
  }

  void _openChart(String symbol) {
    if (symbol.isEmpty) return;
    ref.read(chartWarmerProvider)(symbol);
    ref.read(chartSymbolProvider.notifier).set(symbol);
  }

  void _openTrade(String symbol) => showTerminalOrder(context, symbol.isEmpty ? ref.read(chartSymbolProvider) : symbol);

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.escape && ref.read(terminalMaximizedProvider)) {
      ref.read(terminalMaximizedProvider.notifier).state = false;
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.f9) {
      _openTrade(ref.read(chartSymbolProvider));
      return KeyEventResult.handled;
    }
    // MT5: Alt+T shows / hides One Click Trading (the Buy / Sell box on the chart).
    if (HardwareKeyboard.instance.isAltPressed && e.logicalKey == LogicalKeyboardKey.keyT) {
      ref.read(chartTradeProvider.notifier).togglePanel();
      return KeyEventResult.handled;
    }
    final ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    if (ctrl && e.logicalKey == LogicalKeyboardKey.keyM) {
      setState(() => _watchOpen = !_watchOpen);
      return KeyEventResult.handled;
    }
    if (ctrl && e.logicalKey == LogicalKeyboardKey.keyT) {
      _toggleToolbox();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(marketSocketProvider);
    ref.watch(feedSubscriptionProvider);
    if (ref.watch(tradingAccountStatusProvider) == TradingAccountStatus.none) {
      return const Scaffold(body: SafeArea(child: NoTradingAccountView(what: 'trade')));
    }
    final divider = Theme.of(context).dividerColor;
    final maximized = ref.watch(terminalMaximizedProvider);
    final watchOpen = _watchOpen && !maximized;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: TerminalNav(
        openChart: _openChart,
        openTrade: _openTrade,
        child: Scaffold(
          body: LayoutBuilder(builder: (context, box) {
            final maxToolbox = math.max(140.0, box.maxHeight - 260);
            final maxWatch = math.max(240.0, box.maxWidth - 520);
            final toolboxH = math.min(_toolboxHeight, maxToolbox);
            final watchW = _watchWidth.clamp(240.0, maxWatch);
            return Column(children: [
              Expanded(
                child: Row(children: [
                  Expanded(
                    // MT5: the mouse wheel zooms the chart.
                    child: Listener(
                      onPointerSignal: (e) {
                        if (e is PointerScrollEvent && e.scrollDelta.dy != 0) requestChartZoom(e.scrollDelta.dy > 0 ? 1.1 : 0.9);
                      },
                      child: const ChartsScreen(key: ValueKey('terminal-chart')),
                    ),
                  ),
                  if (watchOpen) ...[
                    _Splitter(
                      axis: Axis.horizontal,
                      color: divider,
                      onDrag: (d) => setState(() => _watchWidth = (watchW - d).clamp(240.0, maxWatch)),
                    ),
                    SizedBox(
                      width: watchW,
                      child: MarketWatchPanel(
                        onClose: () => setState(() => _watchOpen = false),
                        onChart: _openChart,
                        onTrade: _openTrade,
                      ),
                    ),
                  ],
                ]),
              ),
              // The account bar (Balance / Equity / Margin ...) is the window's bottom edge while the list is
              // closed. Drag it up and the Trade / History / Journal list opens under it; drag it back down to close.
              if (!maximized)
                MouseRegion(
                  cursor: SystemMouseCursors.resizeRow,
                  child: GestureDetector(
                    key: const ValueKey('terminal-account-bar'),
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragUpdate: (d) => setState(() => _toolboxHeight = (toolboxH - d.delta.dy).clamp(0.0, maxToolbox)),
                    onVerticalDragEnd: (_) {
                      if (_toolboxHeight < 60) {
                        setState(() => _toolboxHeight = 0); // a small pull does not leave a sliver: it closes
                      } else {
                        _toolboxLast = _toolboxHeight;
                      }
                    },
                    child: _AccountLine(
                      trailing: _StatusButtons(
                        watchOpen: _watchOpen,
                        toolboxOpen: toolboxH > 0,
                        onToggleWatch: () => setState(() => _watchOpen = !_watchOpen),
                        onToggleToolbox: _toggleToolbox,
                        onNewOrder: () => _openTrade(ref.read(chartSymbolProvider)),
                      ),
                    ),
                  ),
                ),
              if (!maximized && toolboxH > 0) SizedBox(height: toolboxH, child: ToolboxPanel(onChart: _openChart)),
            ]);
          }),
        ),
      ),
    );
  }
}

/// New Order as a desktop window over the terminal (same screen and order code as the app).
Future<void> showTerminalOrder(BuildContext context, String symbol) => showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        key: const ValueKey('terminal-order-dialog'),
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
          width: 440,
          height: math.min(720, MediaQuery.sizeOf(ctx).height - 48),
          child: Stack(children: [
            NewOrderScreen(symbol: symbol.isEmpty ? null : symbol),
            Positioned(
              top: 6,
              right: 6,
              child: IconButton(
                key: const ValueKey('terminal-order-close'),
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
          ]),
        ),
      ),
    );

/// A draggable divider between panels.
class _Splitter extends StatelessWidget {
  const _Splitter({required this.axis, required this.onDrag, required this.color});

  /// [Axis.horizontal]: a vertical bar dragged left / right. [Axis.vertical]: a horizontal bar dragged up / down.
  final Axis axis;
  final void Function(double delta) onDrag;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final h = axis == Axis.horizontal;
    return MouseRegion(
      cursor: h ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: h ? (d) => onDrag(d.delta.dx) : null,
        onVerticalDragUpdate: h ? null : (d) => onDrag(d.delta.dy),
        child: SizedBox(
          width: h ? 6 : double.infinity,
          height: h ? double.infinity : 6,
          child: Center(
            child: Container(width: h ? 1 : double.infinity, height: h ? double.infinity : 1, color: color),
          ),
        ),
      ),
    );
  }
}

class _StatusButtons extends StatelessWidget {
  const _StatusButtons({
    required this.watchOpen,
    required this.toolboxOpen,
    required this.onToggleWatch,
    required this.onToggleToolbox,
    required this.onNewOrder,
  });
  final bool watchOpen;
  final bool toolboxOpen;
  final VoidCallback onToggleWatch;
  final VoidCallback onToggleToolbox;
  final VoidCallback onNewOrder;

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    Widget btn(String key, IconData icon, String label, bool on, VoidCallback onTap) => TextButton.icon(
          key: ValueKey(key),
          onPressed: onTap,
          style: TextButton.styleFrom(
            foregroundColor: on ? Theme.of(context).colorScheme.primary : hint,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          icon: Icon(icon, size: 16),
          label: Text(label, style: const TextStyle(fontSize: 12)),
        );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      btn('terminal-new-order', Icons.add_circle_outline, 'New Order', true, onNewOrder),
      // In a browser tab: offer the installed terminal (own window, desktop icon) / the Windows and macOS app.
      if (kIsWeb && pwaInstallState() != PwaInstall.installed)
        btn('terminal-desktop-app', Icons.install_desktop, 'Download Terminal', true, () => context.push('/desktop-terminal')),
      const _ConnectionStatus(),
      if (isDesktopApp) const _DesktopAccountMenu(),
      Tooltip(
        message: toolboxOpen ? 'Hide trades (Ctrl+T)' : 'Show trades and history (Ctrl+T)',
        child: btn('terminal-toggle-toolbox', toolboxOpen ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up, 'Trades', toolboxOpen, onToggleToolbox),
      ),
      Tooltip(message: 'Market Watch (Ctrl+M)', child: btn('terminal-toggle-watch', Icons.view_list_outlined, 'Market Watch', watchOpen, onToggleWatch)),
    ]);
  }
}

/// MT5's connection indicator (bottom right of the terminal): is the trading account open, and are prices coming
/// in? Says what is wrong in words when it is not (the tooltip names the server), so a problem can be told apart:
/// account not opened, server not reached, or no prices.
class _ConnectionStatus extends ConsumerWidget {
  const _ConnectionStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(tradingSessionProvider);
    final live = ref.watch(anyFeedLiveProvider);
    final (Color color, String label, String detail) = switch (s) {
      ActiveTrading(error: final e?) => (const Color(0xFFE53935), 'Not connected', e),
      ActiveTrading(loading: true) || ActiveTrading(login: null) => (const Color(0xFFFFA000), 'Connecting…', 'Opening the trading account'),
      _ when live => (const Color(0xFF2E7D32), 'Connected', 'Account ${s.login}: prices are coming in'),
      _ => (const Color(0xFFFFA000), 'Waiting for prices', 'Account ${s.login} is open; no price has arrived yet'),
    };
    return Tooltip(
      message: '$detail\nServer: ${Uri.tryParse(BtConfig.apiBase)?.host ?? BtConfig.apiBase}',
      child: Padding(
        key: const ValueKey('terminal-connection'),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Text(
              s.error == null ? label : '$label: ${s.error}',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: s.error == null ? Theme.of(context).hintColor : color),
            ),
          ),
        ]),
      ),
    );
  }
}

/// MT5's account line (Balance, Credit, Equity, Margin, Free margin, Level, floating P/L), at the bottom of the
/// window. The same figures as before, when the line sat in the toolbox between positions and orders (display
/// only: nothing here changes an amount).
class _AccountLine extends ConsumerWidget {
  const _AccountLine({this.trailing});

  /// The terminal's buttons (New Order, connection, Trades, Market Watch), on the right of the same bar.
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    final accounts = ref.watch(accountsProvider).valueOrNull ?? const <Account>[];
    final liveAcc = ref.watch(liveAccountProvider);
    final id = ref.watch(activeAccountIdProvider);
    final switching = ref.watch(tradingSessionProvider.select((s) => s.loading));
    final positions = switching ? const AsyncLoading<List<Position>>() : ref.watch(accountPositionsProvider);
    final livePL = ref.watch(livePositionProvider);
    final liveSnap = ref.watch(livePositionNotifierProvider);
    final acctCcy = ref.watch(activeAccountCurrencyProvider);
    final quotes = ref.watch(quotesProvider);
    final symbols = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];

    Account? base;
    for (final a in accounts) {
      if (a.id == id) base = a;
    }
    final acc = (id != null ? liveAcc[id] : null) ?? base;
    final posList = positions.valueOrNull ?? const <Position>[];
    // The same figures as the Trade screen's summary.
    double pl(Position p) => resolvePositionPl(p, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy);
    final balanceV = acc?.balance ?? 0;
    final creditV = acc?.credit ?? 0;
    var floatingV = 0.0;
    for (final p in posList) {
      floatingV += pl(p);
    }
    final marginV = posList.isEmpty ? 0.0 : (acc?.margin ?? 0);
    final reservedV = acc?.reservedWithdraw ?? 0;
    final equityV = balanceV + creditV + floatingV;
    final freeMarginV = equityV - marginV - reservedV;
    final levelV = marginV > 0 ? equityV / marginV * 100 : 0.0;
    final List<Widget> rows = [];
    // MT5's balance line, between positions and orders.
    final level = marginV > 0 ? '${levelV.toStringAsFixed(2)}%' : '0.00%';
    final ccy = acctCcy ?? '';
    rows.add(Container(
      key: const ValueKey('tb-account-line'),
      height: 32,
      padding: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.06),
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Row(children: [
        Expanded(
          child: Text(
            [
              'Balance: ${mt5Money(balanceV)} $ccy',
              if (creditV != 0) 'Credit: ${mt5Money(creditV)}',
              'Equity: ${mt5Money(equityV)}',
              'Margin: ${mt5Money(marginV)}',
              'Free margin: ${mt5Money(freeMarginV)}',
              'Level: $level',
            ].join('    '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
        Text(mt5Money(floatingV),
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: floatingV >= 0 ? tc.profit : tc.loss, fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(width: 12),
        if (trailing != null) trailing!,
      ]),
    ));

    return rows.single;
  }
}

/// The Windows / Mac app (the terminal only): the account it is signed in to, and Log out.
class _DesktopAccountMenu extends ConsumerWidget {
  const _DesktopAccountMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final login = ref.watch(tradingSessionProvider.select((s) => s.login));
    return PopupMenuButton<String>(
      key: const ValueKey('terminal-account-menu'),
      tooltip: 'Account',
      position: PopupMenuPosition.over,
      onSelected: (v) async {
        if (v != 'logout') return;
        ref.read(tradingSessionProvider.notifier).reset();
        await ref.read(managedAccountsProvider.notifier).clear();
        await ref.read(crmSessionProvider.notifier).logout();
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'logout', child: Row(children: [Icon(Icons.logout, size: 18), SizedBox(width: 10), Text('Log out')])),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.account_circle_outlined, size: 16, color: Theme.of(context).hintColor),
          const SizedBox(width: 6),
          Text(login == null ? 'Account' : '#$login', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          Icon(Icons.arrow_drop_up, size: 16, color: Theme.of(context).hintColor),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------------------------
// Market Watch
// ---------------------------------------------------------------------------------------------------------------

/// MT5 Market Watch: symbol search, Bid / Ask / Daily change with live up / down colours, double-click opens the
/// chart, right-click for New Order / Chart / Hide. The list is the account group's symbols (same as Quotes).
class MarketWatchPanel extends ConsumerStatefulWidget {
  const MarketWatchPanel({super.key, required this.onChart, required this.onTrade, this.onClose});
  final void Function(String symbol) onChart;
  final void Function(String symbol) onTrade;
  final VoidCallback? onClose;

  @override
  ConsumerState<MarketWatchPanel> createState() => _MarketWatchPanelState();
}

class _MarketWatchPanelState extends ConsumerState<MarketWatchPanel> {
  final _search = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _menu(Offset at, TradeSymbol s, List<String> all, bool inWatch) async {
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        const PopupMenuItem(value: 'order', child: Text('New Order')),
        const PopupMenuItem(value: 'chart', child: Text('Chart Window')),
        if (inWatch) const PopupMenuItem(value: 'hide', child: Text('Hide')) else const PopupMenuItem(value: 'show', child: Text('Show')),
      ],
    );
    switch (v) {
      case 'order':
        widget.onTrade(s.symbol);
      case 'chart':
        widget.onChart(s.symbol);
      case 'hide':
        ref.read(watchlistProvider.notifier).remove(s.symbol, all);
      case 'show':
        ref.read(watchlistProvider.notifier).add(s.symbol, all);
    }
  }

  @override
  Widget build(BuildContext context) {
    final symbols = ref.watch(symbolsProvider);
    final list = symbols.valueOrNull;
    final hint = Theme.of(context).hintColor;
    final symbolName = ref.watch(symbolNameProvider);
    final current = ref.watch(chartSymbolProvider);

    Widget body;
    if (list == null) {
      body = symbols.hasError
          ? LoadErrorView(symbols.error!, title: 'Could not load the symbols', onRetry: () => ref.invalidate(symbolsProvider))
          : const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else {
      final byCode = {for (final s in list) s.symbol: s};
      final all = list.map((s) => s.symbol).toList();
      final watch = (ref.watch(watchlistProvider) ?? all).where(byCode.containsKey).toList();
      final shown = watch.isEmpty ? all : watch;
      final q = _q.trim().toLowerCase();
      // Searching looks through every symbol of the group, so a hidden one can be found and shown again.
      final rows = q.isEmpty
          ? [for (final c in shown) byCode[c]!]
          : [
              for (final s in list)
                if (s.symbol.toLowerCase().contains(q) || (s.description ?? '').toLowerCase().contains(q)) s,
            ];
      body = rows.isEmpty
          ? Center(child: Text('No symbols', style: TextStyle(color: hint)))
          : ListView.builder(
              itemCount: rows.length,
              itemExtent: 30,
              itemBuilder: (_, i) {
                final s = rows[i];
                return _WatchRow(
                  key: ValueKey('mw-${s.symbol}'),
                  symbol: s,
                  display: symbolName(s.symbol),
                  selected: s.symbol == current,
                  onTap: () => widget.onChart(s.symbol),
                  onDoubleTap: () => widget.onTrade(s.symbol),
                  onMenu: (at) => _menu(at, s, all, shown.contains(s.symbol)),
                );
              },
            );
    }

    const head = TextStyle(fontSize: 11, fontWeight: FontWeight.w600);
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 4, 4),
        child: Row(children: [
          Expanded(
            child: SizedBox(
              height: 32,
              child: TextField(
                key: const ValueKey('mw-search'),
                controller: _search,
                onChanged: (v) => setState(() => _q = v),
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Search symbol',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  suffixIcon: _q.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear, size: 16),
                          onPressed: () => setState(() {
                            _search.clear();
                            _q = '';
                          }),
                        ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 6),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
          ),
          if (widget.onClose != null)
            IconButton(tooltip: 'Hide Market Watch', visualDensity: VisualDensity.compact, icon: const Icon(Icons.close, size: 18), onPressed: widget.onClose),
        ]),
      ),
      Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.05),
        child: const Row(children: [
          Expanded(flex: 5, child: Text('Symbol', style: head)),
          Expanded(flex: 4, child: Text('Bid', style: head, textAlign: TextAlign.end)),
          Expanded(flex: 4, child: Text('Ask', style: head, textAlign: TextAlign.end)),
          Expanded(flex: 3, child: Text('Daily', style: head, textAlign: TextAlign.end)),
        ]),
      ),
      Expanded(child: body),
    ]);
  }
}

/// One Market Watch row; watches only its own symbol's tick so a tick does not rebuild the whole list.
class _WatchRow extends ConsumerStatefulWidget {
  const _WatchRow({
    super.key,
    required this.symbol,
    required this.display,
    required this.selected,
    required this.onTap,
    required this.onDoubleTap,
    required this.onMenu,
  });
  final TradeSymbol symbol;
  final String display;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final void Function(Offset globalPosition) onMenu;

  @override
  ConsumerState<_WatchRow> createState() => _WatchRowState();
}

class _WatchRowState extends ConsumerState<_WatchRow> {
  double? _lastBid;
  bool _up = true;

  @override
  Widget build(BuildContext context) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    final hint = Theme.of(context).hintColor;
    final s = widget.symbol;
    final tick = ref.watch(quotesProvider.select((m) => m[s.symbol]));
    final stat = ref.watch(dayStatsProvider.select((m) => m[s.symbol]));
    if (tick != null) {
      final prev = _lastBid;
      if (prev != null && tick.bid != prev) _up = tick.bid > prev;
      _lastBid = tick.bid;
    }
    final dir = _up ? tc.up : tc.down;
    final mid = tick == null ? null : (tick.bid + tick.ask) / 2;
    final change = (mid != null && stat != null) ? stat.changePct(mid) : null;
    const tab = [FontFeature.tabularFigures()];
    final num = TextStyle(fontSize: 13, color: tick == null ? hint : dir, fontFeatures: tab, fontWeight: FontWeight.w500);
    return Listener(
      onPointerDown: (e) {
        if (e.kind == PointerDeviceKind.mouse && e.buttons == kSecondaryMouseButton) widget.onMenu(e.position);
      },
      child: InkWell(
        onTap: widget.onTap,
        onDoubleTap: widget.onDoubleTap,
        onLongPress: () {
          final box = context.findRenderObject() as RenderBox?;
          if (box != null) widget.onMenu(box.localToGlobal(Offset(box.size.width / 2, box.size.height)));
        },
        child: Container(
          color: widget.selected ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.10) : null,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(children: [
            Icon(_up ? Icons.arrow_drop_up : Icons.arrow_drop_down, size: 18, color: tick == null ? hint : dir),
            Expanded(
              flex: 5,
              child: Text(widget.display, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ),
            Expanded(flex: 4, child: Text(tick == null ? '—' : price(tick.bid, s.digits), textAlign: TextAlign.end, style: num)),
            Expanded(flex: 4, child: Text(tick == null ? '—' : price(tick.ask, s.digits), textAlign: TextAlign.end, style: num)),
            Expanded(
              flex: 3,
              child: Text(
                change == null ? '' : pct(change),
                textAlign: TextAlign.end,
                style: TextStyle(fontSize: 12, fontFeatures: tab, color: (change ?? 0) >= 0 ? tc.up : tc.down),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------------------------
// Toolbox
// ---------------------------------------------------------------------------------------------------------------

/// MT5 Toolbox: Trade / History / Journal tabs.
class ToolboxPanel extends ConsumerStatefulWidget {
  const ToolboxPanel({super.key, required this.onChart});
  final void Function(String symbol) onChart;

  @override
  ConsumerState<ToolboxPanel> createState() => _ToolboxPanelState();
}

class _ToolboxPanelState extends ConsumerState<ToolboxPanel> {
  int _tab = 0;
  final _journal = <(DateTime, String)>[];

  void _log(String text) {
    setState(() {
      _journal.insert(0, (DateTime.now(), text));
      if (_journal.length > 300) _journal.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) {
    // Journal: every confirmed trade / order event this session (also from other devices, SL / TP, fills).
    ref.listen<TradeEvent?>(lastTradeEventProvider, (_, e) {
      if (e == null) return;
      final what = switch (e.kind) {
        TradeEventKind.opened => 'Position opened',
        TradeEventKind.closed => 'Position closed',
        TradeEventKind.modified => 'Position modified (S/L, T/P)',
      };
      _log('$what #${_shortTicket(e.positionId)}');
    });
    ref.listen<OrderEvent?>(lastOrderEventProvider, (_, e) {
      if (e == null) return;
      final o = e.order;
      final parts = [
        'Order',
        if (o['status'] != null) '${o['status']}'.toLowerCase(),
        if (o['type'] != null) '${o['type']}'.replaceAll('_', ' ').toLowerCase(),
        if (o['symbol'] != null) '${o['symbol']}',
        if (o['volume'] != null) '${o['volume']} lot',
      ];
      _log(parts.join(' '));
    });
    ref.listen<int>(socketEpochProvider, (_, __) => _log('Connected to the trade server'));

    final primary = Theme.of(context).colorScheme.primary;
    Widget tab(int i, String label, String key) => InkWell(
          key: ValueKey(key),
          onTap: () => setState(() => _tab = i),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: _tab == i ? primary : Colors.transparent, width: 2)),
            ),
            child: Text(label, style: TextStyle(fontSize: 12, fontWeight: _tab == i ? FontWeight.w700 : FontWeight.w500, color: _tab == i ? primary : null)),
          ),
        );

    return Column(children: [
      Expanded(
        child: switch (_tab) {
          0 => _TradeTab(onChart: widget.onChart),
          1 => const _HistoryTab(),
          _ => _JournalTab(entries: _journal),
        },
      ),
      Container(
        height: 28,
        decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).dividerColor))),
        child: Row(children: [
          tab(0, 'Trade', 'tb-trade'),
          tab(1, 'History', 'tb-history'),
          tab(2, 'Journal', 'tb-journal'),
        ]),
      ),
    ]);
  }
}

String _shortTicket(String id) {
  final c = id.replaceAll('-', '');
  return (c.length > 8 ? c.substring(0, 8) : c).toUpperCase();
}

/// A column of the toolbox tables: title, flex weight and alignment.
typedef _Col = (String, int, TextAlign);

const _tradeCols = <_Col>[
  ('Symbol', 5, TextAlign.start),
  ('Ticket', 4, TextAlign.start),
  ('Time', 6, TextAlign.start),
  ('Type', 3, TextAlign.start),
  ('Volume', 3, TextAlign.end),
  ('Price', 4, TextAlign.end),
  ('S / L', 4, TextAlign.end),
  ('T / P', 4, TextAlign.end),
  ('Price', 4, TextAlign.end),
  ('Swap', 3, TextAlign.end),
  ('Profit', 4, TextAlign.end),
  ('Comment', 5, TextAlign.start),
];

class _TableHeader extends StatelessWidget {
  const _TableHeader(this.cols, {this.trailing = 0});
  final List<_Col> cols;
  final double trailing;

  @override
  Widget build(BuildContext context) => Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.05),
        child: Row(children: [
          for (var i = 0; i < cols.length; i++)
            Expanded(
              flex: cols[i].$2,
              // Same gap as the rows (see _Cells).
              child: Padding(
                padding: EdgeInsets.only(left: i > 0 && cols[i - 1].$3 == TextAlign.end && cols[i].$3 == TextAlign.start ? 16 : 0),
                child: Text(cols[i].$1, textAlign: cols[i].$3, maxLines: 1, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
              ),
            ),
          if (trailing > 0) SizedBox(width: trailing),
        ]),
      );
}

class _Cells extends StatelessWidget {
  const _Cells(this.cols, this.values, {this.colors = const {}, this.trailing});
  final List<_Col> cols;
  final List<String> values;
  final Map<int, Color> colors;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    const tab = [FontFeature.tabularFigures()];
    return Row(children: [
      for (var i = 0; i < cols.length; i++)
        Expanded(
          flex: cols[i].$2,
          // A left-aligned column right after a right-aligned one (Profit | Comment) gets a gap, so the two never touch.
          child: Padding(
            padding: EdgeInsets.only(left: i > 0 && cols[i - 1].$3 == TextAlign.end && cols[i].$3 == TextAlign.start ? 16 : 0),
            child: Text(
            values[i],
            textAlign: cols[i].$3,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, fontFeatures: tab, color: colors[i], fontWeight: i == 0 ? FontWeight.w600 : null),
            ),
          ),
        ),
      if (trailing != null) trailing!,
    ]);
  }
}

/// Trade tab: open positions, the account line, then pending orders (MT5 order).
class _TradeTab extends ConsumerStatefulWidget {
  const _TradeTab({required this.onChart});
  final void Function(String symbol) onChart;

  @override
  ConsumerState<_TradeTab> createState() => _TradeTabState();
}

class _TradeTabState extends ConsumerState<_TradeTab> {
  void _snack(String text) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));

  /// Same close as the Trade screen: blocked symbols send nothing; the row leaves on the confirmed close.
  Future<void> _close(Position p, {double? volume}) async {
    final block = orderBlockFor(ref.read, p.symbol);
    if (block != null) {
      SoundService.instance.error();
      _snack(block);
      return;
    }
    final closes = ref.read(positionClosesProvider);
    Object? res;
    var failure = 'Close failed';
    try {
      res = await ref.read(apiClientProvider).post('/positions/${p.id}/close', volume != null ? {'volume': volume} : {});
    } catch (e) {
      res = null;
      failure = apiErrorMessage(e, fallback: 'Close failed');
    }
    if (closes.applyCloseResponse(res, id: p.id, openVolume: p.volume, requestedVolume: volume)) {
      SoundService.instance.tradeClose();
    } else {
      SoundService.instance.error();
      _snack(failure);
    }
  }

  Future<void> _partial(Position p) async {
    final symbols = ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    final spec = symbols.where((s) => s.symbol == p.symbol);
    final minLot = spec.isEmpty ? 0.01 : spec.first.minLot;
    final ctrl = TextEditingController(text: (p.volume / 2).clamp(minLot, p.volume).toStringAsFixed(2));
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Partial close ${ref.read(symbolNameProvider)(p.symbol)}'),
        content: SizedBox(
          width: 300,
          child: TextField(
            key: const ValueKey('partial-volume'),
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Lots to close (open ${p.volume.toStringAsFixed(2)})'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(ctrl.text)), child: const Text('Close')),
        ],
      ),
    );
    ctrl.dispose();
    if (v == null || v <= 0) return;
    final vol = double.parse(v.clamp(minLot, p.volume).toStringAsFixed(2));
    await _close(p, volume: vol >= p.volume ? null : vol);
  }

  /// Same SL / TP change as the Trade screen (PATCH /positions/:id). An empty field removes the level.
  Future<void> _modify(Position p) async {
    final sl = TextEditingController(text: p.slPrice == null ? '' : price(p.slPrice!, p.digits));
    final tp = TextEditingController(text: p.tpPrice == null ? '' : price(p.tpPrice!, p.digits));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Modify ${ref.read(symbolNameProvider)(p.symbol)} #${_shortTicket(p.id)}'),
        content: SizedBox(
          width: 320,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              key: const ValueKey('modify-sl'),
              controller: sl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Stop Loss'),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('modify-tp'),
              controller: tp,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Take Profit'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('modify-save'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Modify')),
        ],
      ),
    );
    final slV = double.tryParse(sl.text.trim());
    final tpV = double.tryParse(tp.text.trim());
    sl.dispose();
    tp.dispose();
    if (ok != true || !mounted) return;
    final block = orderBlockFor(ref.read, p.symbol);
    if (block != null) {
      SoundService.instance.error();
      _snack(block);
      return;
    }
    try {
      await ref.read(apiClientProvider).patch('/positions/${p.id}', {'slPrice': slV, 'tpPrice': tpV});
      SoundService.instance.orderModified(position: true);
    } catch (e) {
      SoundService.instance.error();
      _snack(apiErrorMessage(e, fallback: 'Could not save SL/TP'));
    }
    ref.invalidate(openPositionsProvider);
    ref.invalidate(accountsProvider);
  }

  Future<void> _cancelOrder(PendingOrder o) async {
    final n = await ref.read(pendingOrdersProvider.notifier).cancelWhere((x) => x.id == o.id);
    if (n > 0) {
      SoundService.instance.orderCancelled(count: n);
    } else {
      SoundService.instance.error();
      final why = ref.read(pendingOrdersProvider.notifier).lastCancelMessage;
      if (why != null) _snack(why);
    }
  }

  Future<void> _positionMenu(Offset at, Position p, bool readonly) async {
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (!readonly) const PopupMenuItem(value: 'close', child: Text('Close Position')),
        if (!readonly) const PopupMenuItem(value: 'partial', child: Text('Partial Close')),
        if (!readonly) const PopupMenuItem(value: 'modify', child: Text('Modify (S/L, T/P)')),
        if (!readonly) const PopupMenuItem(value: 'order', child: Text('New Order')),
        const PopupMenuItem(value: 'chart', child: Text('Chart')),
      ],
    );
    switch (v) {
      case 'close':
        await _close(p);
      case 'partial':
        await _partial(p);
      case 'modify':
        await _modify(p);
      case 'order':
        if (mounted) TraderNav.openTrade(context, p.symbol);
      case 'chart':
        widget.onChart(p.symbol);
    }
  }

  Future<void> _orderMenu(Offset at, PendingOrder o, bool readonly) async {
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (!readonly) const PopupMenuItem(value: 'delete', child: Text('Delete Order')),
        const PopupMenuItem(value: 'chart', child: Text('Chart')),
      ],
    );
    switch (v) {
      case 'delete':
        await _cancelOrder(o);
      case 'chart':
        widget.onChart(o.symbol);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    final hint = Theme.of(context).hintColor;
    final switching = ref.watch(tradingSessionProvider.select((s) => s.loading));
    final positions = switching ? const AsyncLoading<List<Position>>() : ref.watch(accountPositionsProvider);
    final livePL = ref.watch(livePositionProvider);
    final liveSnap = ref.watch(livePositionNotifierProvider);
    final acctCcy = ref.watch(activeAccountCurrencyProvider);
    final quotes = ref.watch(quotesProvider);
    final symbols = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    final readonly = ref.watch(tradingSessionProvider.select((t) => t.readonly));
    final orders = ref.watch(pendingOrdersProvider).valueOrNull ?? const <PendingOrder>[];
    final symbolName = ref.watch(symbolNameProvider);

    final posList = positions.valueOrNull ?? const <Position>[];
    double pl(Position p) => resolvePositionPl(p, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy);

    int digitsOf(String sym, int? fallback) {
      final s = symbols.where((x) => x.symbol == sym);
      return fallback ?? (s.isEmpty ? 5 : s.first.digits);
    }

    Widget rowFrame({required Key key, required Widget child, required void Function(Offset) onMenu, VoidCallback? onDouble}) => Listener(
          key: key,
          onPointerDown: (e) {
            if (e.kind == PointerDeviceKind.mouse && e.buttons == kSecondaryMouseButton) onMenu(e.position);
          },
          child: InkWell(
            onDoubleTap: onDouble,
            onTap: () {},
            child: Container(height: 26, padding: const EdgeInsets.only(left: 10), child: child),
          ),
        );

    final rows = <Widget>[];
    if (positions.hasError && !positions.hasValue) {
      rows.add(Padding(
        padding: const EdgeInsets.all(12),
        child: LoadErrorView(positions.error!, onRetry: () => ref.invalidate(openPositionsProvider)),
      ));
    } else if (!positions.hasValue) {
      rows.add(const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2))));
    }
    final sorted = [...posList]..sort((a, b) => b.openedAt.compareTo(a.openedAt));
    for (final p in sorted) {
      final q = quotes[p.symbol];
      final cur = q == null ? null : (p.side == 'BUY' ? q.bid : q.ask);
      final profit = pl(p);
      final comment = displayComment(p.comment);
      rows.add(rowFrame(
        key: ValueKey('pos-${p.id}'),
        onMenu: (at) => _positionMenu(at, p, readonly),
        onDouble: readonly ? null : () => _modify(p),
        child: _Cells(
          _tradeCols,
          [
            symbolName(p.symbol),
            _shortTicket(p.id),
            dateTime(p.openedAt),
            p.side.toLowerCase(),
            p.volume.toStringAsFixed(2),
            price(p.openPrice, p.digits),
            p.slPrice == null ? '' : price(p.slPrice!, p.digits),
            p.tpPrice == null ? '' : price(p.tpPrice!, p.digits),
            cur == null ? '—' : price(cur, p.digits),
            mt5Money(p.swap),
            mt5Money(profit),
            comment.startsWith('{') || comment.startsWith('[') ? '' : comment,
          ],
          colors: {3: p.side == 'BUY' ? tc.buy : tc.sell, 10: profit >= 0 ? tc.profit : tc.loss},
          trailing: SizedBox(
            width: 28,
            child: readonly
                ? null
                : IconButton(
                    key: ValueKey('pos-close-${p.id}'),
                    tooltip: 'Close',
                    padding: EdgeInsets.zero,
                    iconSize: 15,
                    icon: Icon(Icons.close, color: hint),
                    onPressed: () => _close(p),
                  ),
          ),
        ),
      ));
    }

    final sortedOrders = [...orders]..sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    for (final o in sortedOrders) {
      final d = digitsOf(o.symbol, o.digits);
      final q = quotes[o.symbol];
      final mkt = q == null ? null : (o.side == 'BUY' ? q.ask : q.bid);
      rows.add(rowFrame(
        key: ValueKey('ord-${o.id}'),
        onMenu: (at) => _orderMenu(at, o, readonly),
        child: _Cells(
          _tradeCols,
          [
            symbolName(o.symbol),
            _shortTicket(o.id),
            o.createdAt == null ? '' : dateTime(o.createdAt!),
            o.kindLabel,
            o.volume.toStringAsFixed(2),
            price(o.entry, d),
            o.sl == null ? '' : price(o.sl!, d),
            o.tp == null ? '' : price(o.tp!, d),
            mkt == null ? '—' : price(mkt, d),
            '',
            'placed',
            displayComment(o.comment),
          ],
          colors: {3: o.side == 'BUY' ? tc.buy : tc.sell},
          trailing: SizedBox(
            width: 28,
            child: readonly
                ? null
                : IconButton(
                    key: ValueKey('ord-delete-${o.id}'),
                    tooltip: 'Delete order',
                    padding: EdgeInsets.zero,
                    iconSize: 15,
                    icon: Icon(Icons.close, color: hint),
                    onPressed: () => _cancelOrder(o),
                  ),
          ),
        ),
      ));
    }

    return Column(children: [
      const _TableHeader(_tradeCols, trailing: 28),
      Expanded(child: ListView(children: rows)),
    ]);
  }
}

const _historyCols = <_Col>[
  ('Time', 6, TextAlign.start),
  ('Ticket', 4, TextAlign.start),
  ('Type', 3, TextAlign.start),
  ('Symbol', 5, TextAlign.start),
  ('Volume', 3, TextAlign.end),
  ('Price', 4, TextAlign.end),
  ('Close price', 4, TextAlign.end),
  ('Commission', 4, TextAlign.end),
  ('Swap', 3, TextAlign.end),
  ('Profit', 4, TextAlign.end),
  ('Comment', 5, TextAlign.start),
];

/// History tab: closed trades and balance operations (same data as the History screen).
class _HistoryTab extends ConsumerWidget {
  const _HistoryTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    final hint = Theme.of(context).hintColor;
    final fetched = ref.watch(historyProvider);
    final activeId = ref.watch(activeAccountIdProvider);
    final symbolName = ref.watch(symbolNameProvider);
    final mine = fetched.valueOrNull;
    Widget body;
    if (fetched.hasError && mine == null) {
      body = Padding(padding: const EdgeInsets.all(12), child: LoadErrorView(fetched.error!, onRetry: () => ref.invalidate(historyProvider)));
    } else if (mine == null || mine.account != activeId) {
      body = const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else {
      final deals = [
        for (final d in mine.deals)
          if (d.isTrade || historyBalanceTypes.contains(d.type)) d,
      ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      double profit = 0, commission = 0, swap = 0, deposits = 0, withdrawals = 0;
      for (final d in deals) {
        if (d.isTrade) {
          profit += d.profit;
          commission += d.commission + d.openCommission;
          swap += d.swap;
        } else if (d.amount >= 0) {
          deposits += d.amount;
        } else {
          withdrawals += d.amount;
        }
      }
      body = deals.isEmpty
          ? Center(child: Text('No history for this period.', style: TextStyle(color: hint)))
          : Column(children: [
              Expanded(
                child: ListView.builder(
                  itemCount: deals.length,
                  itemExtent: 26,
                  itemBuilder: (_, i) {
                    final d = deals[i];
                    final trade = d.isTrade;
                    final amount = trade ? d.profit : d.amount;
                    final ticket = d.ticket ?? (d.positionId == null ? _shortTicket(d.id) : _shortTicket(d.positionId!));
                    return Padding(
                      key: ValueKey('hist-${d.id}'),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: _Cells(
                        _historyCols,
                        [
                          dateTime(d.createdAt),
                          ticket,
                          trade ? (d.side ?? '').toLowerCase() : d.type.toLowerCase(),
                          d.symbol == null ? '' : symbolName(d.symbol!),
                          d.volume == null ? '' : d.volume!.toStringAsFixed(2),
                          d.openPrice == null ? '' : price(d.openPrice!, d.digits),
                          d.price == null || !trade ? '' : price(d.price!, d.digits),
                          trade ? mt5Money(d.commission + d.openCommission) : '',
                          trade ? mt5Money(d.swap) : '',
                          mt5Money(amount),
                          displayComment(d.comment),
                        ],
                        colors: {
                          if (trade) 2: d.side == 'BUY' ? tc.buy : tc.sell,
                          9: amount >= 0 ? tc.profit : tc.loss,
                        },
                      ),
                    );
                  },
                ),
              ),
              Container(
                key: const ValueKey('hist-totals'),
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.06),
                alignment: Alignment.centerLeft,
                child: Text(
                  [
                    'Profit: ${mt5Money(profit)}',
                    'Deposit: ${mt5Money(deposits)}',
                    'Withdrawal: ${mt5Money(withdrawals.abs())}',
                    'Commission: ${mt5Money(commission)}',
                    'Swap: ${mt5Money(swap)}',
                  ].join('    '),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
                ),
              ),
            ]);
    }
    return Column(children: [const _TableHeader(_historyCols), Expanded(child: body)]);
  }
}

/// Journal tab: this session's trading events, newest first.
class _JournalTab extends StatelessWidget {
  const _JournalTab({required this.entries});
  final List<(DateTime, String)> entries;

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    const cols = <_Col>[('Time', 2, TextAlign.start), ('Message', 9, TextAlign.start)];
    return Column(children: [
      const _TableHeader(cols),
      Expanded(
        child: entries.isEmpty
            ? Center(child: Text('Trading events of this session appear here.', style: TextStyle(color: hint)))
            : ListView.builder(
                itemCount: entries.length,
                itemExtent: 24,
                itemBuilder: (_, i) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: _Cells(cols, [dateTime(entries[i].$1), entries[i].$2]),
                ),
              ),
      ),
    ]);
  }
}
