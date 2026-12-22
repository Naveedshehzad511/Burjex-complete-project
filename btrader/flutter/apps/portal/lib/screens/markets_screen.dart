import '../widgets/symbol_icon.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:btrader_core/btrader_core.dart';

import '../widgets/state_views.dart';
import '../nav.dart';
import '../state/watchlist.dart';
import '../widgets/big_figure_price.dart';
import '../widgets/price_alert_sheet.dart';
import '../state/price_alerts.dart';
import 'price_alerts_screen.dart';
import '../widgets/ios_glass.dart';
import 'trade_screen.dart' show kMt5TitleFont;

/// MT5-style Quotes watchlist. Pure quotes — add/remove pairs with +/swipe, and
/// tap a pair for the New Order / Chart / Properties menu (no page navigation).
class MarketsScreen extends ConsumerStatefulWidget {
  const MarketsScreen({super.key});

  @override
  ConsumerState<MarketsScreen> createState() => _MarketsScreenState();
}

class _MarketsScreenState extends ConsumerState<MarketsScreen> {
  /// Survives auth/account refreshes so Quotes never cold-spins after first load.
  List<TradeSymbol>? _lastSymbols;

  /// The first symbols of the list have their chart data loaded in the background once (the chart opens on data when one
  /// of them is picked), not all of them.
  bool _warmed = false;

  @override
  Widget build(BuildContext context) {
    final ref = this.ref;
    ref.watch(marketSocketProvider);
    ref.watch(feedSubscriptionProvider);
    final symbols = ref.watch(symbolsProvider);
    final mode = ref.watch(themeModeProvider);
    if (ref.watch(tradingAccountStatusProvider) == TradingAccountStatus.none) {
      return Scaffold(appBar: AppBar(title: const Text('Quotes')), body: const NoTradingAccountView());
    }

    // Never full-screen "search"/reload on tab open — paint last symbols while
    // a background refetch runs; spinner only on the true first cold load.
    final fresh = symbols.valueOrNull;
    if (fresh != null) _lastSymbols = fresh;
    final list = fresh ?? _lastSymbols;
    if (symbols.hasError && list == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Quotes')),
        body: LoadErrorView(symbols.error!, title: iosText('Could not load quotes', 'Could not load the quotes'), onRetry: () => ref.invalidate(symbolsProvider)),
      );
    }
    if (list == null) {
      return Scaffold(
        appBar: AppBar(
          title: Text('Quotes', style: iosGlass ? const TextStyle(fontFamily: kMt5TitleFont, fontSize: 23, fontWeight: FontWeight.w500) : null),
          actions: [
            IconButton(
              tooltip: 'Toggle theme',
              icon: Icon(mode == ThemeMode.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
              onPressed: () => ref.read(themeModeProvider.notifier).toggle(),
            ),
          ],
        ),
        body: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }

    final byCode = {for (final s in list) s.symbol: s};
    final allCodes = list.map((s) => s.symbol).toList();
    if (!_warmed && allCodes.isNotEmpty) {
      _warmed = true;
      final warm = ref.read(chartWarmerProvider);
      for (final code in allCodes.take(4)) {
        warm(code);
      }
    }
    // Auto-universe: group Symbol Mappings appear without manual "Add symbols".
    ref.listen<AsyncValue<List<TradeSymbol>>>(symbolsProvider, (prev, next) {
      final codes = next.valueOrNull?.map((s) => s.symbol).toList();
      if (codes != null && codes.isNotEmpty) {
        ref.read(watchlistProvider.notifier).ensureGroupSymbols(codes);
      }
    });
    // Default watchlist = this account group's symbols only (not the full book).
    final watch = ref.watch(watchlistProvider) ?? allCodes;
    final shown = watch.where(byCode.containsKey).toList();
    // Drop stale watchlist entries from other account types/groups.
    final filteredWatch = shown.isEmpty && allCodes.isNotEmpty ? allCodes : shown;

    return Scaffold(
      appBar: AppBar(
        // iPhone (MT5 iOS): the title in the narrow condensed font, as on Trade and History.
        title: Text('Quotes', style: iosGlass ? const TextStyle(fontFamily: kMt5TitleFont, fontSize: 23, fontWeight: FontWeight.w500) : null),
        actions: [
          IconButton(
            key: const Key('quotes-alerts'),
            tooltip: iosText('Price Alerts', 'Price alerts'),
            icon: const Icon(Icons.notifications_none_rounded),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PriceAlertsScreen())),
          ),
          IconButton(
            tooltip: iosText('Add Symbol', 'Add symbols'),
            icon: const Icon(Icons.add),
            onPressed: () => _manageSheet(context, ref, list, filteredWatch, allCodes),
          ),
          IconButton(
            tooltip: 'Toggle theme',
            icon: Icon(mode == ThemeMode.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
            onPressed: () => ref.read(themeModeProvider.notifier).toggle(),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: filteredWatch.isEmpty
          ? _Empty(onAdd: () => _manageSheet(context, ref, list, filteredWatch, allCodes))
          : ListView.separated(
              itemCount: filteredWatch.length,
              // MT5 iOS draws no lines between the rows.
              separatorBuilder: (_, __) => iosGlass ? const SizedBox.shrink() : const Divider(height: 1),
              // Per-row select: apply each tick immediately without rebuilding
              // the entire Quotes list on every symbol update.
              itemBuilder: (_, i) {
                final s = byCode[filteredWatch[i]]!;
                return Dismissible(
                  key: ValueKey(s.symbol),
                  direction: DismissDirection.endToStart,
                  background: Container(
                    color: const Color(0xFFE5484D),
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: 20),
                    child: const Icon(Icons.delete_outline, color: Colors.white),
                  ),
                  onDismissed: (_) => ref.read(watchlistProvider.notifier).remove(s.symbol, allCodes),
                  child: Consumer(
                    builder: (context, ref, _) {
                      final raw = ref.watch(quotesProvider.select((m) => m[s.symbol]));
                      final stat = ref.watch(dayStatsProvider.select((m) => m[s.symbol]));
                      final tick = raw == null ? null : s.applyGroupMarkup(raw);
                      final alerted = ref.watch(alertedSymbolsProvider.select((set) => set.contains(s.symbol)));
                      return _QuoteRow(
                        alerted: alerted,
                        symbol: s,
                        display: s.displaySymbol,
                        tick: tick,
                        stat: stat,
                        onTap: () => _quoteMenu(context, ref, s, allCodes),
                      );
                    },
                  ),
                );
              },
            ),
    );
  }

  // ── Tap menu: New Order / Chart / Properties / Remove ───────────────────────
  void _quoteMenu(BuildContext context, WidgetRef ref, TradeSymbol s, List<String> allCodes) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(s.displaySymbol, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(s.description ?? s.klass),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.add_chart_rounded),
            title: const Text('New Order'),
            onTap: () {
              Navigator.pop(ctx);
              TraderNav.openTrade(context, s.symbol);
            },
          ),
          ListTile(
            leading: const Icon(Icons.candlestick_chart_rounded),
            title: const Text('Chart'),
            onTap: () {
              Navigator.pop(ctx);
              TraderNav.openChart(context, s.symbol);
            },
          ),
          ListTile(
            key: const Key('quote-menu-alert'),
            leading: const Icon(Icons.notifications_none_rounded),
            title: Text(iosText('Price Alert', 'Price alert')),
            onTap: () {
              Navigator.pop(ctx);
              showPriceAlertSheet(context, s);
            },
          ),
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: const Text('Properties'),
            onTap: () {
              Navigator.pop(ctx);
              _properties(context, s);
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: Color(0xFFE5484D)),
            title: Text(iosText('Hide Symbol', 'Remove from Quotes'), style: TextStyle(color: Color(0xFFE5484D))),
            onTap: () {
              Navigator.pop(ctx);
              ref.read(watchlistProvider.notifier).remove(s.symbol, allCodes);
            },
          ),
        ]),
      ),
    );
  }

  void _properties(BuildContext context, TradeSymbol s) {
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(k, style: TextStyle(color: Theme.of(context).hintColor)),
            Text(v, style: const TextStyle(fontWeight: FontWeight.w500)),
          ]),
        );
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('${s.displaySymbol} — Properties'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          row('Description', s.description ?? '—'),
          row(iosText('Category', 'Class'), s.klass),
          row('Digits', '${s.digits}'),
          row(iosText('Symbol', 'Client symbol'), s.displaySymbol),
          for (final (k, v) in s.pricingRows()) row(k, v),
          row(iosText('Minimal Volume', 'Min lot'), '${s.minLot}'),
          row(iosText('Maximal Volume', 'Max lot'), '${s.maxLot}'),
          row(iosText('Volume Step', 'Lot step'), '${s.lotStep}'),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }

  // ── Add/remove symbols sheet ────────────────────────────────────────────────
  void _manageSheet(
    BuildContext context,
    WidgetRef ref,
    List<TradeSymbol> all,
    List<String> watch,
    List<String> allCodes,
  ) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, controller) => Consumer(
          builder: (context, ref, __) {
            final current = ref.watch(watchlistProvider) ?? allCodes;
            return Column(children: [
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text('Symbols', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  controller: controller,
                  itemCount: all.length,
                  itemBuilder: (_, i) {
                    final s = all[i];
                    final inList = current.contains(s.symbol);
                    return ListTile(
                      title: Text(s.displaySymbol),
                      subtitle: Text(s.description ?? s.klass, style: const TextStyle(fontSize: 11)),
                      trailing: Icon(
                        inList ? Icons.check_circle : Icons.add_circle_outline,
                        color: inList ? const Color(0xFF0BB07B) : Theme.of(context).hintColor,
                      ),
                      onTap: () {
                        final n = ref.read(watchlistProvider.notifier);
                        if (inList) {
                          n.remove(s.symbol, allCodes);
                        } else {
                          n.add(s.symbol, allCodes);
                        }
                      },
                    );
                  },
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.onAdd});
  final VoidCallback onAdd;
  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(iosText('No symbols in Quotes', 'No pairs in your watchlist'), style: TextStyle(color: Theme.of(context).hintColor)),
          const SizedBox(height: 12),
          FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: Text(iosText('Add Symbol', 'Add symbols'))),
        ]),
      );
}

/// MT5 iOS Quotes colours, sampled from MT5's own screen: a price that last rose, one that last fell, and the grey of
/// the small lines.
const kMt5QuoteUp = Color(0xFF3478F6);
const kMt5QuoteDown = Color(0xFFD54A36);
const kMt5QuoteGrey = Color(0xFF4C4B51);

class _QuoteRow extends StatefulWidget {
  const _QuoteRow(
      {required this.symbol, required this.display, required this.tick, required this.stat, required this.onTap, this.alerted = false});
  final TradeSymbol symbol;

  /// The symbol has an active price alert: a small bell after its name.
  final bool alerted;
  final String display;
  final Tick? tick;
  final DayStat? stat;
  final VoidCallback onTap;

  @override
  State<_QuoteRow> createState() => _QuoteRowState();
}

class _QuoteRowState extends State<_QuoteRow> {
  /// MT5 iOS colours a price by its last move: blue after a rise, red after a fall, black until it has moved.
  int _lastMove = 0;

  @override
  void didUpdateWidget(_QuoteRow old) {
    super.didUpdateWidget(old);
    final a = old.tick?.bid, b = widget.tick?.bid;
    if (a != null && b != null && b != a) _lastMove = b > a ? 1 : -1;
  }

  TradeSymbol get symbol => widget.symbol;
  Tick? get tick => widget.tick;
  DayStat? get stat => widget.stat;

  @override
  Widget build(BuildContext context) {
    if (iosGlass && Theme.of(context).brightness == Brightness.light) return _mt5Ios(context);
    final display = widget.display;
    final alerted = widget.alerted;
    final onTap = widget.onTap;
    final tc = Theme.of(context).extension<TradeColors>()!;
    final faint = Theme.of(context).hintColor;
    final digits = symbol.digits;
    final point = math.pow(10, -digits).toDouble();

    final mid = tick == null ? null : (tick!.bid + tick!.ask) / 2;
    Color dir = Theme.of(context).colorScheme.onSurface;
    if (mid != null && stat != null) dir = mid >= stat!.open ? tc.up : tc.down;

    final changePct = (mid != null && stat != null) ? stat!.changePct(mid) : 0.0;
    final spread = tick == null ? 0 : ((tick!.ask - tick!.bid) / point).round();
    // iPhone (MT5 iOS, as the Trade tab): the symbol and the prices in the narrow condensed font, the small
    // lines a touch larger and grey.
    final ios = iosGlass;
    final light = Theme.of(context).brightness == Brightness.light;
    final small = ios ? 12.5 : 11.0;
    final grey = ios && light ? const Color(0xFF555557) : faint;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // The symbol's icon: both flags of a pair, a metal coin, the coin's logo, oil, an index's country.
          Padding(padding: const EdgeInsets.only(top: 10, right: 10), child: SymbolIcon(display, klass: symbol.klass, size: 34)),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tick == null ? '' : pct(changePct),
                  style: TextStyle(fontSize: small, color: changePct >= 0 ? tc.up : tc.down, fontWeight: FontWeight.w500)),
              const SizedBox(height: 2),
              Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                    child: Text(display,
                        style: ios
                            ? TextStyle(fontFamily: kMt5TitleFont, fontWeight: FontWeight.w600, fontSize: 19.5, height: 1.15, letterSpacing: 0, color: light ? Colors.black : null)
                            : const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
                if (alerted) ...[
                  const SizedBox(width: 4),
                  Icon(Icons.notifications_active, size: 13, color: kAlertLineColor, key: Key('quote-bell-${symbol.symbol}')),
                ],
              ]),
              const SizedBox(height: 2),
              Row(children: [
                Text(tick == null ? symbol.description ?? '' : hms(DateTime.fromMillisecondsSinceEpoch(tick!.ts)),
                    style: TextStyle(fontSize: small, color: grey, fontFeatures: const [FontFeature.tabularFigures()])),
                if (tick != null) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.hourglass_empty, size: small, color: grey),
                  const SizedBox(width: 2),
                  Text(symbol.quoteCostLabel(spread), style: TextStyle(fontSize: small, color: grey)),
                ],
              ]),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Row(children: [
              tick == null ? Text('—', style: TextStyle(color: faint)) : _price(tick!.bid, digits, dir, ios),
              const SizedBox(width: 18),
              tick == null ? Text('—', style: TextStyle(color: faint)) : _price(tick!.ask, digits, dir, ios),
            ]),
            const SizedBox(height: 6),
            Text(stat == null ? '' : 'L: ${price(stat!.low, digits)}   H: ${price(stat!.high, digits)}',
                style: TextStyle(fontSize: small, color: grey, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        ]),
      ),
    );
  }

  /// The row as MT5 iOS (light) draws it, measured on MT5's own screen at the same size: the change in % and in
  /// points; the symbol in the condensed font with Bid / Ask on its baseline; time, spread and the day's Low / High
  /// under them, each under its own price. No lines between rows.
  Widget _mt5Ios(BuildContext context) {
    final t = tick;
    final digits = symbol.digits;
    final point = math.pow(10, -digits).toDouble();
    final open = stat?.open;
    final moved = t != null && open != null && open > 0;
    final diff = moved ? t.bid - open : 0.0;
    final pctTxt = moved ? '${(diff / open * 100).toStringAsFixed(2)}%' : '';
    final pts = moved ? (diff / point).round() : 0;
    final changeColor = diff < 0 ? kMt5QuoteDown : kMt5QuoteUp;
    final priceColor = _lastMove > 0 ? kMt5QuoteUp : (_lastMove < 0 ? kMt5QuoteDown : Colors.black);
    final spread = t == null ? 0 : ((t.ask - t.bid) / point).round();
    const small = TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kMt5QuoteGrey, height: 1.2, letterSpacing: 0.4, fontFeatures: [FontFeature.tabularFigures()]);
    const col = 96.0; // each price column, right-aligned, as MT5

    Widget priceCol(Widget child) => SizedBox(width: col, child: Align(alignment: Alignment.centerRight, child: child));

    return InkWell(
      onTap: widget.onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 7, 13, 7),
        child: Row(children: [
          SizedBox(width: 45, child: Align(alignment: Alignment.centerLeft, child: SymbolIcon(widget.display, klass: symbol.klass, size: 31))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: pctTxt, style: small.copyWith(color: changeColor)),
                  if (moved) TextSpan(text: ' ${pts > 0 ? '+' : ''}$pts'),
                ]),
                style: small,
              ),
              // Lifted as on MT5: the big price digits would otherwise push the symbol line down.
              Transform.translate(
                offset: const Offset(0, -6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                Expanded(
                  child: Row(children: [
                    Flexible(
                      child: Text(widget.display,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontFamily: kMt5TitleFont, fontWeight: FontWeight.w500, fontSize: 20, height: 1.3, letterSpacing: -1.4, color: Colors.black)),
                    ),
                    if (widget.alerted) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.notifications_active, size: 13, color: kAlertLineColor, key: Key('quote-bell-${symbol.symbol}')),
                    ],
                  ]),
                ),
                if (t == null)
                  priceCol(const Text('—', style: small))
                else ...[
                  priceCol(_mt5IosPrice(t.bid, digits, priceColor)),
                  priceCol(_mt5IosPrice(t.ask, digits, priceColor)),
                ],
                ]),
              ),
              Transform.translate(
                offset: const Offset(0, -2.3),
                child: Row(children: [
                Expanded(
                  child: Row(children: [
                    Flexible(
                        child: Text(t == null ? symbol.description ?? '' : hms(DateTime.fromMillisecondsSinceEpoch(t.ts)),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: small)),
                    if (t != null) ...[
                      const SizedBox(width: 3),
                      const CustomPaint(size: Size(10, 11), painter: _SpreadGlyph()),
                      const SizedBox(width: 3),
                      Text(symbol.quoteCostLabel(spread), style: small),
                    ],
                  ]),
                ),
                if (stat != null) ...[
                  priceCol(Text('L: ${price(stat!.low, digits)}', style: small)),
                  priceCol(Text('H: ${price(stat!.high, digits)}', style: small)),
                ],
                ]),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  /// MT5 iOS's price: the leading digits, the two big digits and a raised last digit, in the condensed font.
  static Widget _mt5IosPrice(double v, int digits, Color color) => BigFigurePrice(
      value: v, digits: digits, color: color, fontFamily: kMt5TitleFont, baseSize: 19, weight: FontWeight.w500, bigWeight: FontWeight.w600, raisedSup: true);

  /// Bid / Ask. iPhone: MT5 iOS's condensed figures, a little larger, the big pips semibold.
  static Widget _price(double v, int digits, Color color, bool ios) => ios
      ? BigFigurePrice(value: v, digits: digits, color: color, fontFamily: kMt5TitleFont, baseSize: 16.5, weight: FontWeight.w500, bigWeight: FontWeight.w600)
      : BigFigurePrice(value: v, digits: digits, color: color);
}

/// MT5 iOS's spread mark in the Quotes row: a "⊔" over a "⊓", in light grey.
class _SpreadGlyph extends CustomPainter {
  const _SpreadGlyph();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0xFFA9AFB7)
      ..strokeWidth = 1.1
      ..style = PaintingStyle.stroke;
    final w = size.width, h = size.height, a = h * 0.42, b = h * 0.62;
    canvas.drawPath(Path()..moveTo(0.5, 0)..lineTo(0.5, a)..lineTo(w - 0.5, a)..lineTo(w - 0.5, 0), p);
    canvas.drawPath(Path()..moveTo(0.5, h)..lineTo(0.5, b)..lineTo(w - 0.5, b)..lineTo(w - 0.5, h), p);
  }

  @override
  bool shouldRepaint(_SpreadGlyph old) => false;
}
