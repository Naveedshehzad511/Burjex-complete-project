import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:btrader_core/btrader_core.dart';

import '../widgets/trade_result.dart';
import 'close_position_screen.dart';
import 'modify_position_screen.dart';
import '../state/market_order.dart';
import '../widgets/margin_warning.dart';
import '../widgets/trailing_stop_sheet.dart';
import '../widgets/ios_glass.dart';
import '../widgets/ios_ui.dart';
import '../widgets/state_views.dart';
import '../nav.dart';
import '../services/sound_service.dart';
import '../state/bulk_close.dart';
import '../state/pending_orders.dart';
import '../session/sessions.dart';
import '../widgets/account_panel.dart';
import '../widgets/manage_accounts.dart';

/// One size for a position's "buy 0.80" and its live P/L, so the two always match.
const double kPositionTextSize = 16;

/// MT5-style account summary + open positions. Header shows floating P/L (blue
/// in profit, red in loss); rows show Balance / Equity / Credit / Margin / Free
/// margin; an accounts strip switches the active account; open trades list below
/// is sortable with MT5's ⇅ (order / time / symbol / profit) and scrolls for long lists.
/// MT5's ⇅ sort keys; tapping the chosen key again flips the direction.
enum _Sort { order, time, symbol, profit }

class TradeScreen extends ConsumerStatefulWidget {
  const TradeScreen({super.key, this.symbol});
  final String? symbol;
  @override
  ConsumerState<TradeScreen> createState() => _TradeScreenState();
}

class _TradeScreenState extends ConsumerState<TradeScreen> {
  _Sort _sort = _Sort.time;
  bool _desc = true; // newest first, as before
  /// A bulk close (Close all / profitable / losing) is running: a second tap is ignored until it answers.
  bool _bulkBusy = false;

  @override
  Widget build(BuildContext context) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    if (ref.watch(tradingAccountStatusProvider) == TradingAccountStatus.none) {
      return Scaffold(appBar: AppBar(title: const Text('Trade')), body: const NoTradingAccountView(what: 'trade'));
    }
    final accounts = ref.watch(accountsProvider).valueOrNull ?? const <Account>[];
    final liveAcc = ref.watch(liveAccountProvider);
    final id = ref.watch(activeAccountIdProvider);
    // While another account is being opened (its login is in flight) the old account's data must not
    // show as the new one's: the loading state is shown until the switch is done.
    final switching = ref.watch(tradingSessionProvider.select((s) => s.loading));
    final scoped = ref.watch(accountPositionsProvider);
    final positions = switching ? const AsyncLoading<List<Position>>() : scoped;
    final livePL = ref.watch(livePositionProvider);
    final liveSnap = ref.watch(livePositionNotifierProvider);
    final acctCcy = ref.watch(activeAccountCurrencyProvider);
    final quotes = ref.watch(quotesProvider);
    final symbols = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    final api = ref.read(apiClientProvider);
    final readonly = ref.watch(tradingSessionProvider.select((t) => t.readonly));
    final orders = ref.watch(pendingOrdersProvider).valueOrNull ?? const <PendingOrder>[];
    // Nothing open: no position (known, not still loading) and no pending order - MT5's bare summary.
    final flat = (positions.valueOrNull?.isEmpty ?? false) && orders.isEmpty;
    final showPositions = iosGlass ? !(positions.valueOrNull?.isEmpty ?? false) : !flat;

    Account? base;
    for (final a in accounts) {
      if (a.id == id) base = a;
    }
    final acc = (id != null ? liveAcc[id] : null) ?? base;

    // Derive the money figures from the ACTUAL open positions the user sees, so
    // the header can never disagree with the trades list (e.g. show floating P/L
    // while "No open trades"). Prefer engine WS P/L; else estimate from live quotes
    // so the row never sticks at 0.00 while the market moves.
    final posList = positions.valueOrNull ?? const <Position>[];
    // The live-merged account (engine snapshot over the REST row) - the same one Home and the account panel use.
    final balanceV = acc?.balance ?? base?.balance ?? 0;
    final creditV = acc?.credit ?? base?.credit ?? 0;
    double floatingV = 0;
    for (final p in posList) {
      floatingV += resolvePositionPl(p, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy);
    }
    final marginV = posList.isEmpty ? 0.0 : (acc?.margin ?? base?.margin ?? 0);
    // Funds held for pending withdrawal requests: still in the balance, but not available to trade.
    final reservedV = acc?.reservedWithdraw ?? base?.reservedWithdraw ?? 0;
    final availableV = balanceV > reservedV ? balanceV - reservedV : 0.0;
    final equityV = balanceV + creditV + floatingV;
    final freeMarginV = equityV - marginV - reservedV;
    final marginLevelV = marginV > 0 ? equityV / marginV * 100 : 0.0;

    Future<void> refresh() async {
      ref.invalidate(openPositionsProvider);
      ref.invalidate(accountsProvider);
    }

    // The row leaves the list as soon as the server confirms the close (its answer or the engine's push,
    // whichever comes first), not when the reload that follows lands. A failed close leaves it as it is.
    Future<void> close(Position p, {double? volume}) async {
      final notice = Notice.of(context);
      // Market closed / no live price: nothing is sent, and the user is told why.
      final block = orderBlockFor(ref.read, p.symbol);
      if (block != null) {
        SoundService.instance.error();
        notice.show(block, kind: NoticeKind.error);
        return;
      }
      final closes = ref.read(positionClosesProvider);
      // MT5: "Please wait…", then a tick and "#ticket market sell 0.01 XAUUSD at 3622.752 done".
      final result = showTradeResult(context);
      Object? res;
      var failure = iosText('Close position failed', 'Close failed');
      try {
        res = await api.post('/positions/${p.id}/close', volume != null ? {'volume': volume} : {});
      } catch (e) {
        res = null;
        failure = apiErrorMessage(e, fallback: iosText('Close position failed', 'Close failed'));
      }
      if (closes.applyCloseResponse(res, id: p.id, openVolume: p.volume, requestedVolume: volume)) {
        SoundService.instance.tradeClose();
        final m = res is Map ? res : const {};
        final fill = m['fillPrice'];
        final fillD = fill is num ? fill.toDouble() : double.tryParse('${fill ?? ''}');
        final closedVol = volume ?? p.volume;
        final closeSide = p.side == 'BUY' ? 'sell' : 'buy'; // a long is closed by a sell, a short by a buy (MT5 wording)
        result.done(TradeResultText(
          ticket: shortTicket(p.id),
          what: 'market $closeSide ${closedVol.toStringAsFixed(2)}',
          buy: closeSide == 'buy',
          symbol: p.symbol,
          price: fillD == null ? null : price(fillD, p.digits),
        ));
      } else {
        SoundService.instance.error();
        result.failed(failure);
      }
    }

    // Partial close: the client chooses how many lots of the open volume to
    // close (stepped by the symbol's lot step, clamped to the open volume).
    void partialClose(Position p) {
      final symbols = ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
      final specs = symbols.where((s) => s.symbol == p.symbol);
      final spec = specs.isEmpty ? null : specs.first;
      final step = spec?.lotStep ?? 0.01;
      final minLot = spec?.minLot ?? 0.01;
      final maxV = p.volume;
      double vol = double.parse((p.volume / 2).clamp(minLot, maxV).toStringAsFixed(2));
      final ctrl = TextEditingController(text: vol.toStringAsFixed(2));
      final display = ref.read(symbolNameProvider)(p.symbol);
      double? picked = 0.5; // the sheet opens at half the volume
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
          void setVol(double v) {
            picked = null;
            vol = double.parse(v.clamp(minLot, maxV).toStringAsFixed(2));
            ctrl.text = vol.toStringAsFixed(2);
            ctrl.selection = TextSelection.collapsed(offset: ctrl.text.length);
            setSheet(() {});
          }

          // The chosen 25% / 50% / 75% / Max turns green, so the tap is seen; − / + or typing clears it.
          Widget frac(String label, double f) {
            final on = picked == f;
            const green = Color(0xFF34C759); // Apple's system green
            return Expanded(
              child: OutlinedButton(
                key: ValueKey('partial-$label'),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  setVol(double.parse((maxV * f).toStringAsFixed(2)));
                  setSheet(() => picked = f);
                },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  backgroundColor: on ? green : null,
                  foregroundColor: on ? Colors.white : null,
                  side: on ? const BorderSide(color: green) : null,
                ),
                child: Text(label),
              ),
            );
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Center(child: Text(iosText('Partial Close · $display', 'Partial close $display'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
              const SizedBox(height: 2),
              Center(child: Text('Open volume ${p.volume.toStringAsFixed(2)}', style: TextStyle(color: Theme.of(ctx).hintColor, fontSize: 12))),
              const SizedBox(height: 14),
              Row(children: [
                Text(iosText('Volume to Close', 'Lots to close'), style: TextStyle(color: Theme.of(ctx).hintColor)),
                const Spacer(),
                IconButton.filledTonal(onPressed: () => setVol(vol - step), icon: const Icon(Icons.remove)),
                SizedBox(
                  width: 78,
                  child: TextField(
                    controller: ctrl,
                    textAlign: TextAlign.center,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(vertical: 8)),
                    onChanged: (v) {
                      final d = double.tryParse(v);
                      if (d != null) vol = d;
                      if (picked != null) setSheet(() => picked = null);
                    },
                    onEditingComplete: () {
                      setVol(vol);
                      FocusScope.of(ctx).unfocus();
                    },
                  ),
                ),
                IconButton.filledTonal(onPressed: () => setVol(vol + step), icon: const Icon(Icons.add)),
              ]),
              const SizedBox(height: 10),
              Row(children: [frac('25%', 0.25), const SizedBox(width: 8), frac('50%', 0.5), const SizedBox(width: 8), frac('75%', 0.75), const SizedBox(width: 8), frac('Max', 1.0)]),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () {
                  final v = double.parse(vol.clamp(minLot, maxV).toStringAsFixed(2));
                  Navigator.pop(ctx);
                  // Closing the whole open volume is a full close.
                  close(p, volume: v >= maxV ? null : v);
                },
                style: FilledButton.styleFrom(backgroundColor: tc.loss, padding: const EdgeInsets.symmetric(vertical: 14)),
                child: Text('Close ${vol.toStringAsFixed(2)} lots'),
              ),
            ]),
          );
        }),
      );
    }

    // iPhone (MT5 iOS): a details card over a centred action list, both floating above the dimmed screen.
    // The actions are this app's own (close, modify, partial close, trailing stop, new order, chart).
    void showIosActions(Position p) {
      final light = Theme.of(context).brightness == Brightness.light;
      final card = light ? Colors.white : const Color(0xFF1C1C1E);
      final head = light ? const Color(0xFFF2F2F2) : const Color(0xFF2C2C2E);
      final ink = light ? Colors.black : Colors.white;
      final grey = light ? const Color(0xFF8A8A8E) : const Color(0xFF98989F);
      const blue = Color(0xFF2F7CF6);
      const tab = [FontFeature.tabularFigures()];
      final sideColor = p.side == 'BUY' ? tc.buy : tc.sell;
      final desc = (ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[]).where((x) => x.symbol == p.symbol).map((x) => x.description).firstWhere((d) => d != null && d.trim().isNotEmpty, orElse: () => null);

      void run(BuildContext ctx, VoidCallback f) {
        Navigator.pop(ctx);
        f();
      }

      Widget action(BuildContext ctx, String key, String text, VoidCallback f, {bool red = false}) => InkWell(
            key: ValueKey('ios-pos-$key'),
            onTap: () => run(ctx, f),
            child: SizedBox(
              height: 50,
              child: Center(
                // Sized against MT5 iOS on the same phone (labels, card text ~ 0.87 of before).
                child: Text(text, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w500, letterSpacing: 0, color: red ? tc.loss : blue)),
              ),
            ),
          );

      showModalBottomSheet(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
        barrierColor: Colors.black.withValues(alpha: 0.25),
        builder: (ctx) {
          final actions = <Widget>[
            // MT5 iOS: Close Position opens the position's order window; the orange "Close #… with Loss / Profit"
            // button there is the one that closes it.
            if (!readonly)
              action(ctx, 'close', 'Close Position', () {
                Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
                  builder: (_) => ClosePositionScreen(
                    position: p,
                    onClose: (v) => close(p, volume: v),
                    onMarketOrder: (side, v) => placeMarketOrder(context, ref, symbol: p.symbol, side: side, volume: v),
                  ),
                ));
              }, red: true),
            if (!readonly) action(ctx, 'modify', 'Modify Position', () => _modify(context, ref, p, refresh)),
            if (!readonly) action(ctx, 'partial', 'Partial Close', () => partialClose(p)),
            if (!readonly)
              action(ctx, 'trailing', 'Trailing Stop / Breakeven',
                  () => showTrailingStopSheet(context, p, digits: p.digits, onSaved: refresh)),
            if (!readonly) action(ctx, 'trade', 'New Order', () => TraderNav.openTrade(context, p.symbol)),
            action(ctx, 'chart', 'Chart', () {
              ref.read(chartSymbolProvider.notifier).set(p.symbol);
              TraderNav.openChart(context, p.symbol);
            }),
          ];
          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                // Details card — live (price, Δ and P/L move while it is open).
                Consumer(builder: (ctx, ref, _) {
                  final q = ref.watch(quotesProvider.select((m) => m[p.symbol]));
                  final syms = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
                  final plNow = resolvePositionPl(p,
                      livePl: ref.watch(livePositionProvider),
                      quotes: ref.watch(quotesProvider),
                      symbols: syms,
                      snap: ref.watch(livePositionNotifierProvider),
                      accountCurrency: ref.watch(activeAccountCurrencyProvider));
                  final cur = q == null ? null : (p.side == 'BUY' ? q.bid : q.ask);
                  final dir = p.side == 'BUY' ? 1.0 : -1.0;
                  final move = cur == null ? null : (cur - p.openPrice) * dir;
                  final pts = move == null ? null : (move / math.pow(10, -p.digits)).round();
                  final pc = (move == null || p.openPrice == 0) ? null : move / p.openPrice * 100;
                  final small = TextStyle(fontSize: 14.5, height: 1.25, letterSpacing: 0, color: grey, fontFeatures: tab);
                  final val = TextStyle(fontSize: 14.5, height: 1.25, letterSpacing: 0, color: ink, fontFeatures: tab);
                  Widget kv(String k, String v) => Row(children: [Text(k, style: small), const SizedBox(width: 8), Text(v, style: val)]);
                  return Container(
                    key: const ValueKey('ios-pos-card'),
                    decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(14)),
                    clipBehavior: Clip.antiAlias,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Container(
                        color: head,
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text.rich(
                                TextSpan(children: [
                                  TextSpan(text: p.symbol, style: TextStyle(color: ink)),
                                  const TextSpan(text: ' '),
                                  TextSpan(text: '${p.side.toLowerCase()} ${p.volume.toStringAsFixed(2)}', style: TextStyle(color: sideColor, fontWeight: FontWeight.w500)),
                                ]),
                                style: const TextStyle(fontFamily: kMt5TitleFont, fontSize: 18, height: 1.15, letterSpacing: 0, fontWeight: FontWeight.w600),
                              ),
                              if (desc != null) Text(desc, style: small),
                            ]),
                          ),
                          Text(_ticketOf(p), style: TextStyle(fontSize: 14, letterSpacing: 0, color: ink.withValues(alpha: 0.75), fontFeatures: tab)),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Row(children: [
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text('${price(p.openPrice, p.digits)} → ${cur == null ? '—' : price(cur, p.digits)}',
                                    style: val.copyWith(fontSize: 16.5, color: light ? const Color(0xFF3A3A3C) : ink)),
                                if (pts != null && pc != null)
                                  Text('Δ = $pts (${pc < 0 ? '-' : ''}${pc.abs().toStringAsFixed(2)}%)',
                                      style: TextStyle(fontSize: 14, letterSpacing: 0, color: move! >= 0 ? blue : tc.loss, fontFeatures: tab)),
                              ]),
                            ),
                            Text(mt5Money(plNow),
                                style: TextStyle(fontFamily: kMt5TitleFont, fontSize: 24, fontWeight: FontWeight.w500, letterSpacing: 0, color: mt5PlColor(context, plNow), fontFeatures: tab)),
                          ]),
                          const SizedBox(height: 6),
                          Row(children: [
                            Expanded(child: kv('S/L:', p.slPrice != null ? price(p.slPrice!, p.digits) : '-')),
                            kv('Swap:', mt5Money(p.swap)),
                          ]),
                          Row(children: [
                            Expanded(child: kv('T/P:', p.tpPrice != null ? price(p.tpPrice!, p.digits) : '-')),
                            Text(dateTime(p.openedAt), style: val),
                          ]),
                        ]),
                      ),
                    ]),
                  );
                }),
                const SizedBox(height: 10),
                Container(
                  decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(14)),
                  clipBehavior: Clip.antiAlias,
                  child: Material(
                    color: Colors.transparent,
                    child: Column(children: [
                      for (var i = 0; i < actions.length; i++) ...[
                        // MT5 iOS: no lines between the actions.
                        actions[i],
                      ],
                    ]),
                  ),
                ),
              ]),
            ),
          );
        },
      );
    }

    // Tap a running trade → actions popup: close / modify / add / chart.
    void showActions(Position p) {
      if (iosGlass) return showIosActions(p);
      final display = ref.read(symbolNameProvider)(p.symbol);
      showModalBottomSheet(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useRootNavigator: true,
        builder: (ctx) => SafeArea(
          top: false,
          child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // Live header: rebuilt from the same tick / P&L streams as the list, so the
            // price and P/L move while the sheet is open (never a snapshot from tap time).
            Consumer(builder: (ctx, ref, _) {
              final q = ref.watch(quotesProvider.select((m) => m[p.symbol]));
              final live = ref.watch(livePositionProvider);
              final syms = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
              final spec = syms.where((x) => x.symbol == p.symbol);
              final open = (spec.isEmpty || isSymbolTradableNow(spec.first, DateTime.now().toUtc())) &&
                  !feedSaysClosed(symbolLive: ref.watch(symbolFeedLiveProvider(p.symbol)), anyLive: ref.watch(anyFeedLiveProvider));
              // A long closes at the Bid, a short at the Ask (same rule as the P/L resolver).
              final cur = q == null ? null : (p.side == 'BUY' ? q.bid : q.ask);
              final plNow = resolvePositionPl(p, livePl: live, quotes: ref.watch(quotesProvider), symbols: syms, snap: ref.watch(livePositionNotifierProvider), accountCurrency: ref.watch(activeAccountCurrencyProvider));
              final hint = Theme.of(ctx).hintColor;
              final String priceText;
              if (!open) {
                priceText = '@ ${price(p.openPrice, p.digits)} · Market closed';
              } else if (cur == null) {
                priceText = '@ ${price(p.openPrice, p.digits)} → —';
              } else {
                priceText = '@ ${price(p.openPrice, p.digits)} → ${price(cur, p.digits)}';
              }
              return ListTile(
                title: Row(children: [
                  Text(display, style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(width: 8),
                  Text('${p.side} ${p.volume.toStringAsFixed(2)}',
                      style: TextStyle(color: p.side == 'BUY' ? tc.buy : tc.sell, fontWeight: FontWeight.w600, fontSize: 13)),
                ]),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(priceText, style: TextStyle(color: hint, fontFeatures: const [FontFeature.tabularFigures()])),
                  // MT5's "Δ = -514 (-0.12%)": move since open, in points and percent, from the live price.
                  if (cur != null && open) ...[
                    Builder(builder: (_) {
                      final dir = p.side == 'BUY' ? 1.0 : -1.0;
                      final move = (cur - p.openPrice) * dir;
                      final pts = (move / math.pow(10, -p.digits)).round();
                      final pc = p.openPrice == 0 ? 0.0 : move / p.openPrice * 100;
                      return Text('Δ = $pts (${pc >= 0 ? '' : '-'}${pc.abs().toStringAsFixed(2)}%)',
                          style: TextStyle(fontSize: 12.5, color: move >= 0 ? tc.profit : tc.loss, fontFeatures: const [FontFeature.tabularFigures()]));
                    }),
                  ],
                ]),
                trailing: Text(mt5Money(plNow),
                    style: TextStyle(color: plNow >= 0 ? tc.profit : tc.loss, fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
              );
            }),
            _PositionDetails(p: p),
            const Divider(height: 1),
            if (!readonly) ListTile(
              leading: Icon(Icons.close, color: tc.loss),
              title: Text(iosText('Close Position', 'Close trade'), style: TextStyle(color: tc.loss, fontWeight: FontWeight.w600)),
              trailing: Consumer(builder: (ctx, ref, _) {
                final plNow = resolvePositionPl(p,
                    livePl: ref.watch(livePositionProvider),
                    quotes: ref.watch(quotesProvider),
                    symbols: ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[],
                    snap: ref.watch(livePositionNotifierProvider),
                    accountCurrency: ref.watch(activeAccountCurrencyProvider));
                return Text(mt5Money(plNow), style: TextStyle(color: plNow >= 0 ? tc.profit : tc.loss, fontFeatures: const [FontFeature.tabularFigures()]));
              }),
              onTap: () {
                Navigator.pop(ctx);
                close(p);
              },
            ),
            ListTile(
              leading: const Icon(Icons.candlestick_chart_outlined),
              title: const Text('Chart'),
              onTap: () {
                Navigator.pop(ctx);
                ref.read(chartSymbolProvider.notifier).set(p.symbol);
                TraderNav.openChart(context, p.symbol);
              },
            ),
            if (!readonly) ListTile(
              leading: const Icon(Icons.add_chart_outlined),
              title: Text(iosText('New Order', 'Add position')),
              subtitle: Text('New order on ${ref.read(symbolNameProvider)(p.symbol)}'),
              onTap: () {
                Navigator.pop(ctx);
                TraderNav.openTrade(context, p.symbol);
              },
            ),
            if (!readonly) ListTile(
              leading: const Icon(Icons.tune),
              title: Text(iosText('Modify Position', 'Modify position')),
              subtitle: Text(iosText('Set Stop Loss / Take Profit', 'Set stop loss / take profit')),
              onTap: () {
                Navigator.pop(ctx);
                _modify(context, ref, p, refresh);
              },
            ),
            if (!readonly) ListTile(
              key: const Key('position-menu-trailing'),
              leading: const Icon(Icons.trending_up_rounded),
              title: Text(iosText('Trailing Stop / Breakeven', 'Trailing stop / Break-even')),
              subtitle: Text(trailingSummary(p)),
              onTap: () {
                Navigator.pop(ctx);
                showTrailingStopSheet(context, p, digits: p.digits, onSaved: refresh);
              },
            ),
            if (!readonly) ListTile(
              leading: const Icon(Icons.call_split),
              title: Text(iosText('Partial Close', 'Partial close')),
              subtitle: Text(iosText('Choose the volume to close', 'Choose how many lots to close')),
              onTap: () {
                Navigator.pop(ctx);
                partialClose(p);
              },
            ),
            const SizedBox(height: 8),
          ]),
          ),
        ),
      );
    }

    final fpl = floatingV;
    final plColor = mt5PlColor(context, fpl);

    // iPhone: MT5 iOS header - a round button each side and the title centred (the currency, or the
    // floating P/L while trades are open). + opens the accounts menu (the ☰ of Android); the card opens a new order.
    final iosTitle = posList.isEmpty ? (acc?.currency ?? 'USD') : '${mt5Money(fpl)} ${acc?.currency ?? 'USD'}';
    final PreferredSizeWidget? iosBar = !iosGlass
        ? null
        : PreferredSize(
            preferredSize: const Size.fromHeight(60),
            child: SafeArea(
              bottom: false,
              child: SizedBox(
                height: 60,
                child: Row(children: [
                  const SizedBox(width: 17),
                  if (!readonly)
                    _IosRoundButton(
                      key: const ValueKey('trade-new-order'),
                      tooltip: iosText('New Order', 'New order'),
                      icon: Icons.payment_outlined,
                      onTap: () => TraderNav.openTrade(context, widget.symbol ?? ref.read(chartSymbolProvider)),
                    )
                  else
                    const SizedBox(width: 40),
                  Expanded(
                    // iPhone: tapping the P/L opens Apple's pull-down sort menu (✓ on the current key).
                    child: Builder(builder: (anchor) => GestureDetector(
                      key: const ValueKey('trade-sort'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () async {
                        final k = await showIosPullDown<_Sort>(anchor, [
                          for (final k in _Sort.values)
                            IosMenuItem(k, _sortLabel(k),
                                checked: k == _sort,
                                trailing: k == _sort ? (_desc ? Icons.arrow_downward : Icons.arrow_upward) : null,
                                key: ValueKey('sort-${k.name}')),
                        ]);
                        if (k == null || !mounted) return;
                        setState(() {
                          if (k == _sort) {
                            _desc = !_desc;
                          } else {
                            _sort = k;
                            _desc = false;
                          }
                        });
                      },
                      child: Center(
                        child: Text(iosTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            // MT5 iOS: the floating P/L in the narrow (condensed) title font, larger.
                            style: TextStyle(
                                fontFamily: kMt5TitleFont,
                                fontSize: 20, // smaller, client's request (was 23)
                                fontWeight: FontWeight.w500,
                                color: posList.isEmpty ? Colors.black : plColor,
                                fontFeatures: const [FontFeature.tabularFigures()])),
                      ),
                    )),
                  ),
                  _IosRoundButton(
                    key: const ValueKey('trade-account-menu'),
                    tooltip: 'Accounts',
                    icon: Icons.add,
                    onTap: () => showAccountMenuSheet(context),
                  ),
                  const SizedBox(width: 17),
                ]),
              ),
            ),
          );

    return Scaffold(
      appBar: iosBar ?? AppBar(
        // MT5 Android: ☰ account menu, the title, then ⇅ sort and 📄+ new order on the right.
        automaticallyImplyLeading: false,
        centerTitle: false,
        titleSpacing: 0,
        leading: IconButton(
          key: const ValueKey('trade-account-menu'),
          tooltip: 'Accounts',
          icon: const Icon(Icons.menu),
          onPressed: () => showAccountMenuSheet(context),
        ),
        // No open positions: "Trade", as MT5. With positions: their floating P/L.
        title: posList.isEmpty
            ? const Text('Trade', style: TextStyle(fontFamily: kMt5TitleFont, fontSize: 22, fontWeight: FontWeight.w400))
            : Text('${mt5Money(fpl)} ${acc?.currency ?? 'USD'}',
                style: TextStyle(fontFamily: kMt5TitleFont, fontSize: 22, fontWeight: FontWeight.w400, color: plColor, fontFeatures: const [FontFeature.tabularFigures()])),
        actions: [
          PopupMenuButton<_Sort>(
            key: const ValueKey('trade-sort'),
            tooltip: 'Sort',
            // MT5's ↓↑ (down arrow on the left, up arrow on the right).
            icon: Transform.flip(flipX: true, child: const Icon(Icons.swap_vert)),
            onSelected: (k) => setState(() {
              if (k == _sort) {
                _desc = !_desc;
              } else {
                _sort = k;
                _desc = false;
              }
            }),
            itemBuilder: (_) => _sortItems(),
          ),
          if (!readonly)
            IconButton(
              key: const ValueKey('trade-new-order'),
              tooltip: iosText('New Order', 'New order'),
              icon: const Icon(Icons.note_add_outlined),
              onPressed: () => TraderNav.openTrade(context, widget.symbol ?? ref.read(chartSymbolProvider)),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: refresh,
        child: Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
          // const ActiveAccountBar(),
          // const SizedBox(height: 4),
          // ── Account summary rows ──
          // MT5: with nothing open (no position, no pending order) only Balance / Equity / Free margin and a
          // line under them; Margin and Margin Level appear once something is open.
          if (acc != null)
            Builder(builder: (context) {
              final danger = marginInDanger(margin: marginV, marginLevel: marginLevelV, stopOutLevel: acc.stopOutLevel);
              return Padding(
              // iPhone: MT5 iOS's wider side margin (measured on its screenshot: ~21 pt).
              padding: EdgeInsets.symmetric(horizontal: iosGlass ? 20 : 16),
              child: Column(children: [
                _row('Balance', mt5Money(availableV)),
                if (reservedV > 0) _row(iosText('Pending Withdrawal', 'Pending withdrawal'), mt5Money(reservedV)),
                _row('Equity', mt5Money(equityV)),
                if (creditV != 0) _row('Credit', mt5Money(creditV)),
                // MT5 iOS lists Margin and Margin Level only while some margin is in use.
                // The last few points before the stop-out ([kMarginRedPoints]): Margin, Free Margin and Margin Level red.
                if (iosGlass ? marginV != 0 : !flat) _row('Margin', mt5Money(marginV), color: danger ? tc.loss : null),
                _row(iosGlass ? 'Free Margin' : 'Free margin', mt5Money(freeMarginV), color: danger ? tc.loss : null),
                if (iosGlass ? marginV != 0 : !flat) _row('Margin Level (%)', mt5Money(marginLevelV), color: danger ? tc.loss : null),
              ]),
            );
            }),
          if (acc != null && flat)
            const Padding(padding: EdgeInsets.fromLTRB(16, 10, 16, 0), child: Divider(height: 1, key: ValueKey('trade-flat-line'))),
          if (acc != null)
            MarginWarningBanner(
              margin: marginV,
              marginLevel: marginLevelV,
              callLevel: acc.marginCallLevel,
              stopOutLevel: acc.stopOutLevel,
              accountLogin: acc.login,
            ),
          const SizedBox(height: 6),
          // ── Positions ── (MT5 shows no Positions bar and no "no positions" text when nothing is open)
          // iPhone (MT5 iOS): no Positions bar while there is no open trade, even with pending orders.
          if (showPositions) Container(
            color: _barColor(context),
            padding: EdgeInsets.fromLTRB(iosGlass ? 20 : 16, 0, 8, 0),
            constraints: BoxConstraints(minHeight: iosGlass ? 23 : 28),
            child: Row(children: [
              Text('Positions', style: _barText(context)),
              const Spacer(),
              // MT5's "..." on the Positions bar - Close all lives in this menu.
              // valueOrNull keeps the last list while a background refetch runs, so the
              // menu never blinks away.
              Builder(builder: (_) {
                final l = positions.valueOrNull;
                if (l == null || l.isEmpty || readonly) return const SizedBox.shrink();
                Future<void> onBulk(String v) async {
                          final scope = switch (v) {
                            'closeAll' => BulkClose.all,
                            'closeProfitable' => BulkClose.profitable,
                            'closeLosing' => BulkClose.losing,
                            _ => null,
                          };
                          if (scope != null && id != null && !_bulkBusy) {
                            final notice = Notice.of(context);
                            // Nothing to close right now (every symbol is blocked): do not send it. A
                            // mix is sent; the server closes the open ones and reports the rest.
                            final all = positions.valueOrNull ?? const <Position>[];
                            // Close all profitable / losing: only the positions in that category right now (the live P/L
                            // shown on their rows). The server decides again from its own P/L; this keeps the checks
                            // below to the positions the request is about.
                            final held = scope == BulkClose.all
                                ? all
                                : [
                                    for (final hp in all)
                                      if (inBulkScope(scope, resolvePositionPl(hp, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy))) hp,
                                  ];
                            if (scope != BulkClose.all && held.isEmpty) {
                              notice.show(scope.nothingToClose);
                              return;
                            }
                            String? firstBlock;
                            var allBlocked = held.isNotEmpty;
                            for (final hp in held) {
                              final b = orderBlockFor(ref.read, hp.symbol);
                              if (b == null) {
                                allBlocked = false;
                                break;
                              }
                              firstBlock ??= b;
                            }
                            if (allBlocked && firstBlock != null) {
                              SoundService.instance.error();
                              notice.show(firstBlock, kind: NoticeKind.error);
                              return;
                            }
                            final Object? res;
                            // One bulk close at a time: a second tap while the first is still running (the group's
                            // configured delay can make it take a while) is ignored, never a second request.
                            _bulkBusy = true;
                            try {
                              res = await api.post(scope.path(id), scope.body);
                            } catch (e) {
                              SoundService.instance.error();
                              notice.show(apiErrorMessage(e, fallback: iosText('Close all positions failed', 'Close all failed')), kind: NoticeKind.error);
                              ref.read(positionsRefreshProvider).request();
                              return;
                            } finally {
                              _bulkBusy = false;
                            }
                            // Some positions were skipped (blocked symbol or a failed close): say exactly so.
                            final skipped = res is Map ? res['skipped'] : null;
                            final summary = res is Map ? res['message'] : null;
                            final partly = skipped is num && skipped > 0 && summary is String && summary.isNotEmpty;
                            if (partly) {
                              notice.show(summary, kind: NoticeKind.error);
                            }
                            // The server says how many it closed: one sound per closed position. Each row
                            // already left the list on its own confirmed close push; this reload only
                            // reconciles (coalesced with the ones those pushes asked for).
                            final closed = res is Map ? res['closed'] : null;
                            if (scope != BulkClose.all && closed is num && closed == 0) {
                              // The server found nothing in that category (the P/L moved): say so, close nothing.
                              if (summary is String && summary.isNotEmpty && !(skipped is num && skipped > 0)) {
                                notice.show(summary);
                              }
                              ref.read(positionsRefreshProvider).request();
                              return;
                            }
                            SoundService.instance.tradeClose(count: closed is num ? closed.toInt() : 1);
                            // iPhone: a "closed" banner at the top (the server's own count). Android / web unchanged.
                            if (iosGlass && !partly && closed is num && closed > 0) {
                              notice.show(closed == 1 ? 'Position Closed' : '${closed.toInt()} Positions Closed', kind: NoticeKind.success);
                            }
                            ref.read(positionsRefreshProvider).request();
                            ref.read(accountsRefreshProvider).request();
                            ref.read(tradeEventEpochProvider.notifier).state++;
                          }
                }

                // The categories come from the live P/L of the open positions at the moment the menu opens
                // (the same figures as the rows below): a category shows only if a position is in it.
                List<(String, BulkClose)> bulkOptions() {
                  final o = bulkCloseOptions([
                    for (final hp in positions.valueOrNull ?? const <Position>[])
                      resolvePositionPl(hp, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy),
                  ]);
                  return [
                    ('closeAll', BulkClose.all),
                    if (o.profitable) ('closeProfitable', BulkClose.profitable),
                    if (o.losing) ('closeLosing', BulkClose.losing),
                  ];
                }

                // iPhone: Apple's action sheet, then an alert to confirm. Same choices and the same close code.
                if (iosGlass) {
                  int countIn(BulkClose b) => [
                        for (final hp in positions.valueOrNull ?? const <Position>[])
                          if (inBulkScope(b, resolvePositionPl(hp, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy))) hp,
                      ].length;
                  Future<void> confirmBulk(String v, BulkClose b) async {
                    final n = countIn(b);
                    final ok = await showIosConfirm(
                      context,
                      title: '${b.menuLabel}?',
                      message: '$n position${n == 1 ? '' : 's'} will be closed at the market price.',
                      confirm: b == BulkClose.all ? 'Close All' : 'Close',
                      destructive: true,
                    );
                    if (ok && mounted) await onBulk(v);
                  }

                  return IconButton(
                    key: const ValueKey('positions-menu'),
                    tooltip: 'Positions menu',
                    style: IconButton.styleFrom(minimumSize: const Size(40, 28), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    icon: const Icon(Icons.more_horiz, color: Color(0xFF929292)),
                    onPressed: () => showIosActionSheet(
                      context,
                      title: 'Bulk Operations',
                      actions: [
                        for (final (v, b) in bulkOptions())
                          IosSheetAction(b.menuLabel, () => confirmBulk(v, b), destructive: true, key: ValueKey('bulk-$v')),
                      ],
                    ),
                  );
                }

                return PopupMenuButton<String>(
                        tooltip: 'Positions menu',
                        style: IconButton.styleFrom(minimumSize: const Size(40, 28), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                        icon: Icon(Icons.more_horiz, color: iosGlass ? const Color(0xFF929292) : Theme.of(context).hintColor),
                        onSelected: onBulk,
                        itemBuilder: (_) => [
                          for (final (v, b) in bulkOptions())
                            PopupMenuItem(value: v, child: Text(b.menuLabel, style: TextStyle(color: tc.loss, fontWeight: FontWeight.w600))),
                        ],
                      );
              }),
            ]),
          ),
          // Background refetches (30s ticker, socket events, a Close All burst) must never blank
          // the list: whenever there is a list, show it, whatever the reload state is. The
          // loader is only for the very first load, when there is nothing to show yet.
          if (showPositions) (positions.hasValue ? AsyncData<List<Position>>(positions.requireValue) : positions).when(
            skipLoadingOnReload: true,
            skipLoadingOnRefresh: true,
            loading: () => const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
            error: (e, _) => Padding(padding: const EdgeInsets.all(24), child: LoadErrorView(e, onRetry: () => ref.invalidate(openPositionsProvider))),
            data: (list) {
              if (list.isEmpty) {
                return Padding(
                    padding: const EdgeInsets.all(40),
                    child: Center(child: Text(iosText('No open positions', 'No open positions.'), style: TextStyle(color: Theme.of(context).hintColor))));
              }
              final sorted = [...list];
              double plOf(Position p) =>
                  resolvePositionPl(p, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy);
              int cmp(Position a, Position b) => switch (_sort) {
                    _Sort.order => _ticketCompare(a.id, b.id),
                    _Sort.time => a.openedAt.compareTo(b.openedAt),
                    _Sort.symbol => a.symbol.compareTo(b.symbol),
                    _Sort.profit => plOf(a).compareTo(plOf(b)),
                  };
              sorted.sort((a, b) => _desc ? cmp(b, a) : cmp(a, b));
              final symbolName = ref.watch(symbolNameProvider);
              return Column(children: [
                for (final p in sorted)
                  _TradeTile(
                    p: p,
                    display: symbolName(p.symbol),
                    pl: resolvePositionPl(p, livePl: livePL, quotes: quotes, symbols: symbols, snap: liveSnap, accountCurrency: acctCcy),
                    tc: tc,
                    cur: quotes[p.symbol] == null ? null : (p.side == 'BUY' ? quotes[p.symbol]!.bid : quotes[p.symbol]!.ask),
                    onTap: () => showActions(p),
                  ),
              ]);
            },
          ),
          // ── Orders (pending) — live from the same store that draws the chart lines ──
          _ordersSection(context, orders, symbols, tc, readonly),
          const SizedBox(height: 24),
        ]))),
      ),
    );
  }

  static String _sortLabel(_Sort k) => switch (k) { _Sort.order => 'Order', _Sort.time => 'Time', _Sort.symbol => 'Symbol', _Sort.profit => 'Profit' };

  List<PopupMenuEntry<_Sort>> _sortItems() => [
        for (final k in _Sort.values)
          PopupMenuItem(
            value: k,
            child: Row(children: [
              Expanded(child: Text(switch (k) { _Sort.order => 'Order', _Sort.time => 'Time', _Sort.symbol => 'Symbol', _Sort.profit => 'Profit' },
                  style: TextStyle(fontWeight: k == _sort ? FontWeight.w700 : FontWeight.w400))),
              if (k == _sort) Icon(_desc ? Icons.arrow_downward : Icons.arrow_upward, size: 18),
            ]),
          ),
      ];

  int _digitsFor(PendingOrder o, List<TradeSymbol> symbols) {
    if (o.digits != null) return o.digits!;
    for (final s in symbols) {
      if (s.symbol == o.symbol) return s.digits;
    }
    return 5;
  }

  /// Ticket order: numerically when both ids are numbers, else as text.
  static int _ticketCompare(String a, String b) {
    final x = int.tryParse(a), y = int.tryParse(b);
    return (x != null && y != null) ? x.compareTo(y) : a.compareTo(b);
  }

  Future<void> _deleteOrders(String label, bool Function(PendingOrder)? test, int count) async {
    final bool ok;
    if (iosGlass) {
      ok = await showIosConfirm(context,
          title: '$label?', message: '$count pending order${count == 1 ? '' : 's'} will be cancelled.', confirm: 'Delete', destructive: true);
    } else {
      ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(label),
              content: Text('Cancel $count pending order${count == 1 ? '' : 's'}?'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
                TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes')),
              ],
            ),
          ) ==
          true;
    }
    if (!ok || !mounted) return;
    final notice = Notice.of(context);
    final done = await ref.read(pendingOrdersProvider.notifier).cancelWhere(test);
    if (!mounted) return;
    if (done > 0) SoundService.instance.orderCancelled(count: done); // one per cancelled pending order
    if (done < count) {
      SoundService.instance.error();
      final why = ref.read(pendingOrdersProvider.notifier).lastCancelMessage;
      notice.show('Cancelled $done of $count orders${why == null ? '' : ' — $why'}', kind: NoticeKind.error);
    }
  }

  Widget _ordersSection(BuildContext context, List<PendingOrder> orders, List<TradeSymbol> symbols, TradeColors tc, bool readonly) {
    if (orders.isEmpty) return const SizedBox.shrink();
    final hint = Theme.of(context).hintColor;
    final symbolName = ref.watch(symbolNameProvider);
    // Same ⇅ choice as the positions (a pending order has no profit: Profit sorts them by time).
    int cmp(PendingOrder a, PendingOrder b) => switch (_sort) {
          _Sort.order => _ticketCompare(a.id, b.id),
          _Sort.symbol => a.symbol.compareTo(b.symbol),
          _ => (a.createdAt ?? DateTime(0)).compareTo(b.createdAt ?? DateTime(0)),
        };
    final sorted = [...orders]..sort((a, b) => _desc ? cmp(b, a) : cmp(a, b));
    final limits = orders.where((o) => o.isLimitKind).length;
    final stops = orders.where((o) => o.isStopKind).length;
    final stopLimits = orders.where((o) => o.isStopLimit).length;
    const tab = [FontFeature.tabularFigures()];

    PopupMenuItem<String> item(String v, String text, int n) =>
        PopupMenuItem(value: v, enabled: n > 0, child: Text(text, style: TextStyle(color: n > 0 ? tc.loss : null, fontWeight: FontWeight.w600)));

    void showOrder(PendingOrder o) {
      final d = _digitsFor(o, symbols);
      final display = symbolName(o.symbol);
      showModalBottomSheet(
        context: context,
        showDragHandle: true,
        useRootNavigator: true,
        builder: (ctx) => SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              title: Row(children: [
                Text(display, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                Text(o.label, style: TextStyle(color: o.side == 'BUY' ? tc.buy : tc.sell, fontWeight: FontWeight.w600, fontSize: 13)),
              ]),
              subtitle: Text([
                o.isStopLimit ? 'Stop ${price(o.entry, d)} · Limit ${o.limit != null ? price(o.limit!, d) : '—'}' : 'Price ${price(o.entry, d)}',
                'SL ${o.sl != null ? price(o.sl!, d) : '—'} · TP ${o.tp != null ? price(o.tp!, d) : '—'}',
                if (o.createdAt != null) 'Placed ${dateTime(o.createdAt!)}',
                if (o.expiresAt != null) 'Expires ${dateTime(o.expiresAt!)}' else if (o.timeInForce != null) o.timeInForce!,
                'Status ${o.status.toLowerCase()}',
              ].join('\n')),
              isThreeLine: true,
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.candlestick_chart_outlined),
              title: Text(readonly ? 'Chart' : iosText('Chart / Modify', 'Chart / modify')),
              onTap: () {
                Navigator.pop(ctx);
                ref.read(chartSymbolProvider.notifier).set(o.symbol);
                TraderNav.openChart(context, o.symbol);
              },
            ),
            if (!readonly)
              ListTile(
                leading: Icon(Icons.delete_outline, color: tc.loss),
                title: Text(iosText('Delete Order', 'Delete order'), style: TextStyle(color: tc.loss, fontWeight: FontWeight.w600)),
                onTap: () {
                  Navigator.pop(ctx);
                  final notice = Notice.of(context);
                  ref.read(pendingOrdersProvider.notifier).cancelWhere((x) => x.id == o.id).then((n) {
                    if (n > 0) {
                      SoundService.instance.orderCancelled(count: n);
                    } else {
                      SoundService.instance.error();
                      final why = ref.read(pendingOrdersProvider.notifier).lastCancelMessage;
                      if (why != null) notice.show(why, kind: NoticeKind.error);
                    }
                  });
                },
              ),
          ]),
        ),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        color: _barColor(context),
        padding: EdgeInsets.fromLTRB(iosGlass ? 20 : 16, 0, 8, 0),
        constraints: BoxConstraints(minHeight: iosGlass ? 23 : 28),
        child: Row(children: [
          Text('Orders', style: _barText(context)),
          const Spacer(),
          if (!readonly && iosGlass)
            IconButton(
              key: const ValueKey('orders-menu'),
              tooltip: 'Orders menu',
              style: IconButton.styleFrom(minimumSize: const Size(40, 23), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              icon: Icon(Icons.more_horiz, color: hint),
              onPressed: () => showIosActionSheet(context, title: 'Orders', actions: [
                IosSheetAction('Delete All Orders', () => _deleteOrders('Delete All Orders', null, orders.length), destructive: true),
                if (limits > 0) IosSheetAction('Delete Limit Orders', () => _deleteOrders('Delete Limit Orders', (o) => o.isLimitKind, limits), destructive: true),
                if (stops > 0) IosSheetAction('Delete Stop Orders', () => _deleteOrders('Delete Stop Orders', (o) => o.isStopKind, stops), destructive: true),
                if (stopLimits > 0)
                  IosSheetAction('Delete Stop Limit Orders', () => _deleteOrders('Delete Stop Limit Orders', (o) => o.isStopLimit, stopLimits), destructive: true),
              ]),
            ),
          if (!readonly && !iosGlass)
            PopupMenuButton<String>(
              tooltip: 'Orders menu',
              style: IconButton.styleFrom(minimumSize: Size(40, iosGlass ? 23 : 28), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              icon: Icon(Icons.more_horiz, color: hint),
              onSelected: (v) {
                switch (v) {
                  case 'all':
                    _deleteOrders(iosText('Delete All Orders', 'Delete all orders'), null, orders.length);
                  case 'limit':
                    _deleteOrders(iosText('Delete Limit Orders', 'Delete limit orders'), (o) => o.isLimitKind, limits);
                  case 'stop':
                    _deleteOrders(iosText('Delete Stop Orders', 'Delete stop orders'), (o) => o.isStopKind, stops);
                  case 'stopLimit':
                    _deleteOrders(iosText('Delete Stop Limit Orders', 'Delete stop limit orders'), (o) => o.isStopLimit, stopLimits);
                }
              },
              itemBuilder: (_) => [
                item('all', iosText('Delete All Orders', 'Delete all orders'), orders.length),
                item('limit', iosText('Delete Limit Orders', 'Delete limit orders'), limits),
                item('stop', iosText('Delete Stop Orders', 'Delete stop orders'), stops),
                item('stopLimit', iosText('Delete Stop Limit Orders', 'Delete stop limit orders'), stopLimits),
              ],
            ),
        ]),
      ),
      for (final o in sorted)
        InkWell(
          onTap: () => showOrder(o),
          child: iosGlass
              ? _IosRow(
                  symbol: symbolName(o.symbol),
                  tag: o.kindLabel,
                  tagColor: o.side == 'BUY' ? kIosMt5Blue : kIosMt5Red,
                  line2: '${mt5Volume(o.volume)} / 0 at ${price(o.entry, _digitsFor(o, symbols))}'
                      '${o.isStopLimit && o.limit != null ? ' (limit ${price(o.limit!, _digitsFor(o, symbols))})' : ''}',
                  line3: (o.sl != null || o.tp != null)
                      ? 'SL ${o.sl != null ? price(o.sl!, _digitsFor(o, symbols)) : '—'} · TP ${o.tp != null ? price(o.tp!, _digitsFor(o, symbols)) : '—'}'
                      : null,
                  right: const Text('placed', style: TextStyle(fontFamily: kMt5TitleFont, fontSize: 21, letterSpacing: 0, fontWeight: FontWeight.w400, color: kIosMt5Placed)),
                )
              : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(text: symbolName(o.symbol), style: const TextStyle(fontWeight: FontWeight.w700)),
                      const TextSpan(text: ' '),
                      TextSpan(text: o.kindLabel, style: TextStyle(color: o.side == 'BUY' ? tc.up : tc.down, fontWeight: FontWeight.w500)),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16),
                  ),
                  Text(
                    '${o.volume.toStringAsFixed(2)} / 0 at ${price(o.entry, _digitsFor(o, symbols))}'
                    '${o.isStopLimit && o.limit != null ? ' (limit ${price(o.limit!, _digitsFor(o, symbols))})' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: hint, fontFeatures: tab),
                  ),
                  if (o.sl != null || o.tp != null)
                    Text('SL ${o.sl != null ? price(o.sl!, _digitsFor(o, symbols)) : '—'} · TP ${o.tp != null ? price(o.tp!, _digitsFor(o, symbols)) : '—'}',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: hint, fontFeatures: tab)),
                ]),
              ),
              const SizedBox(width: 8),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text('placed', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: Theme.of(context).colorScheme.primary)),
              ]),
            ]),
          ),
        ),
    ]);
  }

  Color _barColor(BuildContext context) =>
      iosGlass && Theme.of(context).brightness == Brightness.light ? kIosMt5Bar : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06);

  /// Section bar title: MT5 iOS is a bold condensed black "Orders"; Android a medium grey one.
  TextStyle _barText(BuildContext context) {
    final on = Theme.of(context).colorScheme.onSurface;
    return iosGlass
        ? TextStyle(fontFamily: kMt5TitleFont, fontSize: 15.5, fontWeight: FontWeight.w700, letterSpacing: -0.7, color: on) // MT5 iOS: condensed
        : TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: on.withValues(alpha: 0.85));
  }

  Widget _row(String k, String v, {Color? color}) => LayoutBuilder(builder: (context, box) {
        final on = Theme.of(context).colorScheme.onSurface;
        if (iosGlass) {
          // MT5 iOS: label semibold, figure bold, both black, no dotted leader, tight rows.
          final ink = Theme.of(context).brightness == Brightness.light ? Colors.black : on;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.5),
                child: Text('$k:', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, height: 1.2, letterSpacing: 0, fontWeight: FontWeight.w600, color: ink)),
              ),
              const Spacer(),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.48),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(v,
                      key: ValueKey('trade-row-$k'),
                      maxLines: 1,
                      style: TextStyle(fontSize: 17.2, height: 1.2, letterSpacing: 0, fontWeight: FontWeight.w600, color: color ?? ink, fontFeatures: const [FontFeature.tabularFigures()])),
                ),
              ),
            ]),
          );
        }
        // The same colour and font as the "Trade" title above, for the label and the figure alike.
        final ink = Theme.of(context).appBarTheme.foregroundColor ?? on;
        // MT5: label and figure both bold and black.
        final style = TextStyle(fontSize: 16, height: 1.25, fontWeight: FontWeight.w700, color: ink);
        // MT5: the label on the left, a dotted line running the whole way from it to the figure, the figure
        // pinned to the right edge. A very long figure shrinks to fit instead of pushing the label away.
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2.5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * 0.42),
              child: Text('$k:',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style),
            ),
            Expanded(
              child: Padding(
                // MT5: a clear gap after the label and before the figure, light grey dots between.
                padding: const EdgeInsets.fromLTRB(18, 0, 14, 5),
                child: CustomPaint(size: const Size.fromHeight(2), painter: _DotLeader(on.withValues(alpha: 0.22))),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * 0.5),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(v,
                    key: ValueKey('trade-row-$k'),
                    maxLines: 1,
                    style: style.copyWith(color: color ?? ink, fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ),
          ]),
        );
      });

  /// Sends SL / TP for [p] (null removes it): the one request both the iPhone Modify window and the sheet use.
  /// Market closed / no live price: nothing is sent and the user is told why. True when the server accepted it.
  Future<bool> _saveSlTp(BuildContext context, WidgetRef ref, Position p, double? sl, double? tp, Future<void> Function() refresh) async {
    final block = orderBlockFor(ref.read, p.symbol);
    if (block != null) {
      SoundService.instance.error();
      Notice.of(context).show(block, kind: NoticeKind.error);
      return false;
    }
    var ok = false;
    try {
      await ref.read(apiClientProvider).patch('/positions/${p.id}', {'slPrice': sl, 'tpPrice': tp});
      SoundService.instance.orderModified(position: true);
      ok = true;
    } catch (e) {
      // Server is authoritative — say why it refused, and reconcile.
      SoundService.instance.error();
      if (context.mounted) {
        Notice.of(context).show(apiErrorMessage(e, fallback: iosText('Stop Loss / Take Profit not saved', 'Could not save SL/TP')), kind: NoticeKind.error);
      }
    }
    await refresh();
    return ok;
  }

  Future<void> _modify(BuildContext context, WidgetRef ref, Position p, Future<void> Function() refresh) async {
    // iPhone: MT5's Modify Position window (− / + per level, live prices, Modify). Same request as the sheet.
    if (iosGlass) {
      await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
        builder: (ctx) => ModifyPositionScreen(position: p, onSave: (sl, tp) => _saveSlTp(ctx, ref, p, sl, tp, refresh)),
      ));
      return;
    }
    final sl = TextEditingController(text: p.slPrice?.toString() ?? '');
    final tp = TextEditingController(text: p.tpPrice?.toString() ?? '');
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom, left: 20, right: 20, top: 20),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Modify ${ref.read(symbolNameProvider)(p.symbol)}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 16),
          TextField(controller: sl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: iosText('Stop Loss', 'Stop loss'))),
          const SizedBox(height: 10),
          TextField(controller: tp, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: iosText('Take Profit', 'Take profit'))),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () async {
                final ok = await _saveSlTp(context, ref, p, double.tryParse(sl.text), double.tryParse(tp.text), refresh);
                if (ok && ctx.mounted) Navigator.pop(ctx);
              },
              child: Text(iosText('Save', 'Save SL/TP')),
            ),
          ),
          const SizedBox(height: 20),
        ]),
      ),
    );
  }
}

/// MT5-style expanded trade details, shown in the position sheet: ticket and open time,
/// S/L + swap, T/P + commission, then whatever else the positions API returned for this
/// trade (close time, margin, a human comment). A missing S/L or T/P shows "-"; fields the
/// API did not return are simply omitted. Internal engine fields (book, LP cover, execution
/// claims) are deliberately never shown to the client.
/// Short ticket shown for a position: "#" and the first 8 characters of its id.
String _ticketOf(Position p) {
  final compact = p.id.replaceAll('-', '');
  return '#${(compact.length > 8 ? compact.substring(0, 8) : compact).toUpperCase()}';
}

class _PositionDetails extends StatelessWidget {
  const _PositionDetails({required this.p});
  final Position p;

  String _ticket() => _ticketOf(p);

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final label = TextStyle(fontSize: 13, color: hint);
    final value = TextStyle(fontSize: 13, color: onSurface, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]);

    // One two-column grid for every row (left 4 : right 6) so the right-hand labels
    // (Open / Swap / Commission) all start at the same x and their values end at the same
    // right edge — and the wider right column leaves room for "Commission:" + its value.
    Widget row(Widget left, String l2, String v2) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 1.5),
          child: Row(children: [
            Expanded(flex: 4, child: left),
            const SizedBox(width: 12),
            Expanded(
              flex: 6,
              child: Row(children: [
                Text(l2, style: label),
                const SizedBox(width: 6),
                Expanded(child: Text(v2, style: value, textAlign: TextAlign.end, maxLines: 1, overflow: TextOverflow.ellipsis)),
              ]),
            ),
          ]),
        );
    Widget pair(String l1, String v1, String l2, String v2) => row(
          Row(children: [Text(l1, style: label), const SizedBox(width: 6), Expanded(child: Text(v1, style: value, maxLines: 1, overflow: TextOverflow.ellipsis))]),
          l2,
          v2,
        );

    final comment = p.comment?.trim() ?? '';
    final showComment = comment.isNotEmpty && !comment.startsWith('{') && !comment.startsWith('[');
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(border: Border.all(color: Theme.of(context).dividerColor), borderRadius: BorderRadius.circular(6)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        row(Text(_ticket(), style: value.copyWith(fontWeight: appW800)), 'Open:', dateTime(p.openedAt)),
        pair('S/L:', p.slPrice != null ? price(p.slPrice!, p.digits) : '-', 'Swap:', mt5Money(p.swap)),
        pair('T/P:', p.tpPrice != null ? price(p.tpPrice!, p.digits) : '-', 'Commission:', mt5Money(p.commission)),
        // Margin is hidden for now; to restore, replace the Closed row below with:
        // if (p.marginUsed > 0 || p.closedAt != null)
        //   if (p.closedAt != null)
        //     pair(p.marginUsed > 0 ? 'Margin:' : '', p.marginUsed > 0 ? mt5Money(p.marginUsed) : '', 'Closed:', dateTime(p.closedAt!))
        //   else
        //     pair('Margin:', mt5Money(p.marginUsed), '', ''),
        if (p.closedAt != null) pair('', '', 'Closed:', dateTime(p.closedAt!)),
        if (showComment) Padding(padding: const EdgeInsets.only(top: 2), child: Text(comment, style: label.copyWith(fontStyle: FontStyle.italic))),
      ]),
    );
  }
}

class _TradeTile extends StatelessWidget {
  const _TradeTile({required this.p, required this.display, required this.pl, required this.tc, required this.onTap, this.cur});
  /// Live closing price (bid for a buy, ask for a sell), when a quote is available.
  final double? cur;
  final Position p;
  final String display;
  final double pl;
  final TradeColors tc;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final plColor = mt5PlColor(context, pl);
    final hint = Theme.of(context).hintColor;
    const tab = [FontFeature.tabularFigures()];
    // MT5 position row: "SYMBOL, side vol" over the open price, P/L on the right.
    // Fonts are compact and everything shrinks/ellipsizes instead of overflowing.
    if (iosGlass) {
      return InkWell(
        onTap: onTap,
        child: _IosRow(
          symbol: display,
          tag: '${p.side.toLowerCase()} ${mt5Volume(p.volume)}',
          tagColor: p.side == 'BUY' ? kIosMt5Blue : kIosMt5Red,
          line2: cur != null ? '${price(p.openPrice, p.digits)} → ${price(cur!, p.digits)}' : price(p.openPrice, p.digits),
          right: Text(mt5Money(pl), style: TextStyle(fontFamily: kMt5TitleFont, fontSize: 24.5, fontWeight: FontWeight.w500, color: plColor, fontFeatures: tab)), // MT5 iOS: large condensed
        ),
      );
    }
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: display, style: const TextStyle(fontWeight: FontWeight.w700)),
                  // MT5: "XAUUSD.s buy 0.3" — a space, not a comma.
                  const TextSpan(text: ' '),
                  TextSpan(
                      text: '${p.side.toLowerCase()} ${p.volume.toStringAsFixed(2)}',
                      // The same blue / red the chart's BUY / SELL panel flashes on a tick, a touch bolder.
                      style: TextStyle(color: p.side == 'BUY' ? tc.up : tc.down, fontWeight: FontWeight.w500)),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: kPositionTextSize),
              ),
              Text(cur != null ? '${price(p.openPrice, p.digits)} → ${price(cur!, p.digits)}' : price(p.openPrice, p.digits),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: hint, fontFeatures: tab)),
            ]),
          ),
          const SizedBox(width: 8),
          // MT5: a larger, medium-weight figure, and no chevron.
          Text(mt5Money(pl), style: TextStyle(fontSize: kPositionTextSize, color: plColor, fontWeight: FontWeight.w500, fontFeatures: tab)),
        ]),
      ),
    );
  }
}

/// MT5's title font on the Trade tab (bundled in this app, see pubspec.yaml).
const String kMt5TitleFont = 'RobotoCondensed';

/// P/L colour of open trades: full blue for a profit, full red for a loss (the app's own profit / loss colours).
Color mt5PlColor(BuildContext context, double pl) {
  // MT5 iOS (light): its own blue / red.
  if (iosGlass && Theme.of(context).brightness == Brightness.light) return pl >= 0 ? kIosMt5Blue : kIosMt5Red;
  final tc = Theme.of(context).extension<TradeColors>()!;
  return pl >= 0 ? tc.profit : tc.loss;
}

/// MT5's dotted leader between a summary label and its figure.
class _DotLeader extends CustomPainter {
  _DotLeader(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // MT5: small round dots, well spaced, ending on a whole dot on both sides.
    const step = 8.0, r = 1.0;
    final p = Paint()..color = color;
    final n = ((size.width - 2 * r) / step).floor() + 1;
    if (n <= 0) return;
    final x0 = (size.width - (n - 1) * step) / 2;
    for (var i = 0; i < n; i++) {
      canvas.drawCircle(Offset(x0 + i * step, size.height / 2), r, p);
    }
  }

  @override
  bool shouldRepaint(_DotLeader old) => old.color != color;
}

// ── MT5 iOS look (iPhone only) ──
const kIosMt5Blue = Color(0xFF3478F6); // sampled from MT5 iOS
const kIosMt5Red = kIosSystemRed; // Apple's system red (was MT5's #D54A36)
const kIosMt5Placed = Color(0xFF0B3A73);
const kIosMt5Bar = Color(0xFFF8F8F8);
const kIosMt5Grey = Color(0xFF3C3C3C);

/// MT5 lot size: no trailing zeros ("0.2", "1", "0.05").
String mt5Volume(double v) {
  var t = v.toStringAsFixed(2);
  if (t.contains('.')) t = t.replaceFirst(RegExp(r'\.?0+$'), '');
  return t;
}

/// One MT5 iOS trade / order row: "SYMBOL tag" (bold condensed, the tag blue or red), a grey second line,
/// and a figure on the right.
class _IosRow extends StatelessWidget {
  const _IosRow({required this.symbol, required this.tag, required this.tagColor, required this.line2, required this.right, this.line3});
  final String symbol, tag, line2;
  final String? line3;
  final Color tagColor;
  final Widget right;

  @override
  Widget build(BuildContext context) {
    final light = Theme.of(context).brightness == Brightness.light;
    final ink = light ? Colors.black : Theme.of(context).colorScheme.onSurface;
    final grey = light ? kIosMt5Grey : Theme.of(context).hintColor;
    const tab = [FontFeature.tabularFigures()];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 7, 20, 7),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.rich(
              TextSpan(children: [
                TextSpan(text: symbol, style: TextStyle(color: ink)),
                const TextSpan(text: ' '),
                TextSpan(text: tag, style: TextStyle(color: tagColor, fontWeight: FontWeight.w500)),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // MT5 iOS: "XAUUSD sell 0.01" in the narrow (condensed) font, larger than the price line.
              style: const TextStyle(fontFamily: kMt5TitleFont, fontSize: 18.5, height: 1.15, letterSpacing: -1.1, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 5),
            // MT5 iOS: the price line in the regular font, plain weight, grey.
            Text(line2, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17.5, height: 1.2, letterSpacing: 0.3, fontWeight: FontWeight.w400, color: light ? const Color(0xFF4C4B51) : grey, fontFeatures: tab)),
            if (line3 != null)
              Text(line3!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: grey, fontFeatures: tab)),
          ]),
        ),
        const SizedBox(width: 8),
        right,
      ]),
    );
  }
}

/// MT5 iOS round header button: a white circle with a soft edge and shadow.
class _IosRoundButton extends StatelessWidget {
  const _IosRoundButton({super.key, required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final light = Theme.of(context).brightness == Brightness.light;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: light ? Colors.white : const Color(0xFF2A2D35),
              border: Border.all(color: Colors.black.withValues(alpha: 0.06), width: 0.8),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.10), blurRadius: 8, offset: const Offset(0, 2))],
            ),
            child: Icon(icon, size: 23, color: light ? const Color(0xFF3A3A3A) : Colors.white),
          ),
        ),
      ),
    );
  }
}
