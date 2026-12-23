import 'dart:async';
import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/market_order.dart';
import '../widgets/account_panel.dart' show symbolNameProvider;
import '../widgets/big_figure_price.dart';
import '../widgets/ios_glass.dart';
import 'close_position_screen.dart' show kMt5SellBtn, kMt5BuyBtn;
import 'trade_screen.dart' show kMt5TitleFont, kIosMt5Blue, kIosMt5Red, mt5Volume;

/// MT5 iOS New Order (iPhone): Market Execution, the volume with −0.5 / −0.1 / +0.1 / +0.5, Stop Loss and Take Profit
/// with − / +, the live Bid / Ask, and Sell by Market / Buy by Market. Nothing is sent until one of those two is
/// tapped; then the order goes through [placeMarketOrder], the same request, guards and "Please wait…" → tick card as
/// Buy / Sell by Market in Close Position. Once placed this window goes away; a refusal leaves it open.
/// Tapping "Market Execution" offers the full order screen for pending orders ([onPendingOrder]).
class Mt5NewOrderScreen extends ConsumerStatefulWidget {
  const Mt5NewOrderScreen({super.key, required this.symbol, this.onPendingOrder, this.placeOrder});
  final String symbol;

  /// Opens the full order screen (Buy / Sell Limit, Stop, …) for this symbol, after this window has gone away.
  final void Function(String symbol)? onPendingOrder;

  /// Test seam: replaces [placeMarketOrder]. Returns true when the order was placed.
  final Future<bool> Function(String side, double volume, double? sl, double? tp)? placeOrder;

  @override
  ConsumerState<Mt5NewOrderScreen> createState() => _Mt5NewOrderScreenState();
}

const _bg = Color(0xFFF0F0F0);
const _grey = Color(0xFF4C4B51);
const _faint = Color(0xFFB0B0B5);
const _slRed = Color(0xFFD0574A);
const _tpGreen = Color(0xFF3DA544);

class _Mt5NewOrderScreenState extends ConsumerState<Mt5NewOrderScreen> {
  double? _volume;
  late final _volCtrl = TextEditingController();
  final _sl = TextEditingController();
  final _tp = TextEditingController();
  bool _sending = false;
  double? _lastBid;
  int _move = 0;
  int _digits = 5;
  Timer? _repeat;

  @override
  void dispose() {
    _repeat?.cancel();
    _volCtrl.dispose();
    _sl.dispose();
    _tp.dispose();
    super.dispose();
  }

  TradeSymbol? _spec() {
    for (final s in ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[]) {
      if (s.symbol == widget.symbol) return s;
    }
    return null;
  }

  double _clampVol(double v) {
    final spec = _spec();
    final step = spec?.lotStep ?? 0.01;
    final mn = spec?.minLot ?? 0.01, mx = spec?.maxLot ?? 100;
    final stepped = (v / step).round() * step;
    return double.parse(stepped.clamp(mn, mx).toStringAsFixed(2));
  }

  void _setVol(double v) {
    final c = _clampVol(v);
    setState(() => _volume = c);
    _volCtrl.text = mt5Volume(c);
  }

  double? _val(TextEditingController c) {
    final v = double.tryParse(c.text.trim().replaceAll(',', '.'));
    return v == null || v <= 0 ? null : v;
  }

  /// − / +: one point. An empty level starts from the current Bid (MT5).
  void _step(TextEditingController c, int dir) {
    final q = ref.read(quotesProvider)[widget.symbol];
    final point = math.pow(10, -_digits).toDouble();
    final cur = _val(c);
    final next = cur == null ? q?.bid : cur + dir * point;
    if (next == null || next <= 0) return;
    HapticFeedback.selectionClick();
    setState(() => c.text = price(next, _digits));
  }

  void _hold(TextEditingController c, int dir) {
    _repeat?.cancel();
    _repeat = Timer.periodic(const Duration(milliseconds: 70), (_) => _step(c, dir));
  }

  void _release() {
    _repeat?.cancel();
    _repeat = null;
  }

  Future<void> _send(String side) async {
    if (_sending) return;
    final vol = _volume;
    if (vol == null) return;
    FocusScope.of(context).unfocus();
    HapticFeedback.lightImpact();
    setState(() => _sending = true);
    final route = ModalRoute.of(context);
    final nav = Navigator.of(context);
    final sl = _val(_sl), tp = _val(_tp);
    final ok = widget.placeOrder != null
        ? await widget.placeOrder!(side, vol, sl, tp)
        : await placeMarketOrder(context, ref, symbol: widget.symbol, side: side, volume: vol, slPrice: sl, tpPrice: tp);
    if (!mounted) return;
    if (ok && route != null && route.isActive) {
      // The tick card is on top: take this window away from under it, so the card stays and then shows the screen
      // the client came from.
      nav.removeRoute(route);
      return;
    }
    setState(() => _sending = false);
  }

  void _typeMenu() {
    showGlassMenu(context, title: 'Order Type', actions: [
      GlassMenuAction('Market Execution', () {}, key: const Key('new-order-market')),
      if (widget.onPendingOrder != null)
        GlassMenuAction('Pending Order', () {
          final open = widget.onPendingOrder!;
          final sym = widget.symbol;
          Navigator.of(context).pop();
          open(sym);
        }, key: const Key('new-order-pending')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final syms = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    TradeSymbol? spec;
    for (final s in syms) {
      if (s.symbol == widget.symbol) spec = s;
    }
    _digits = spec?.digits ?? 5;
    if (_volume == null) {
      _volume = _clampVol(0.10);
      _volCtrl.text = mt5Volume(_volume!);
    }
    final q = ref.watch(quotesProvider.select((m) => m[widget.symbol]));
    if (q != null) {
      final b = _lastBid;
      if (b != null && q.bid != b) _move = q.bid > b ? 1 : -1;
      _lastBid = q.bid;
    }
    final priceColor = _move < 0 ? kIosMt5Red : kIosMt5Blue;
    final display = ref.watch(symbolNameProvider)(widget.symbol);
    final desc = spec?.description;

    const rowText = TextStyle(fontSize: 15, color: _grey, letterSpacing: 0);
    Widget volBtn(String t, double d) => Expanded(
          child: InkWell(
            key: ValueKey('new-order-vol-$t'),
            onTap: _volume == null ? null : () => _setVol(_volume! + d),
            child: SizedBox(height: 46, child: Center(child: Text(t, style: const TextStyle(fontSize: 15, color: kIosMt5Blue, fontWeight: FontWeight.w500)))),
          ),
        );
    Widget level(String label, String key, TextEditingController c, Color color) {
      Widget btn(String t, int dir) => GestureDetector(
            key: ValueKey('new-order-$key-${dir < 0 ? 'minus' : 'plus'}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _step(c, dir),
            onLongPressStart: (_) => _hold(c, dir),
            onLongPressEnd: (_) => _release(),
            child: SizedBox(width: 56, height: 46, child: Center(child: Text(t, style: const TextStyle(fontSize: 26, color: kIosMt5Blue, fontWeight: FontWeight.w300)))),
          );
      return SizedBox(
        height: 46,
        child: Padding(
          padding: const EdgeInsets.only(left: 11),
          child: Row(children: [
            Expanded(flex: 5, child: Text(label, style: rowText)),
            btn('−', -1),
            Expanded(
              flex: 6,
              child: TextField(
                key: ValueKey('new-order-$key'),
                controller: c,
                textAlign: TextAlign.center,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 15, color: color, fontFeatures: const [FontFeature.tabularFigures()]),
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  filled: false,
                  hintText: 'not set',
                  hintStyle: TextStyle(fontSize: 15, color: _faint),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ),
            btn('+', 1),
          ]),
        ),
      );
    }

    Widget bigPrice(double? v) => Expanded(
          child: Center(
            child: v == null
                ? const Text('—')
                : BigFigurePrice(value: v, digits: _digits, color: priceColor, fontFamily: kMt5TitleFont, baseSize: 24, weight: FontWeight.w500, bigWeight: FontWeight.w600, raisedSup: true),
          ),
        );

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Header: round back button, the symbol and its description (as Close Position).
          SizedBox(
            height: 84,
            child: Stack(children: [
              Positioned(
                left: 8,
                top: 12,
                child: Material(
                  color: Colors.white,
                  shape: const CircleBorder(side: BorderSide(color: Color(0xFFE2E2E2))),
                  elevation: 2,
                  shadowColor: Colors.black26,
                  child: InkWell(
                    key: const ValueKey('new-order-back'),
                    customBorder: const CircleBorder(),
                    onTap: () => Navigator.of(context).pop(),
                    child: const SizedBox(width: 52, height: 52, child: Icon(Icons.arrow_back_ios_new, size: 24, weight: 700, color: Colors.black)),
                  ),
                ),
              ),
              Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(display, style: const TextStyle(fontFamily: kMt5TitleFont, fontSize: 19, fontWeight: FontWeight.w600, letterSpacing: -0.6, color: Colors.black)),
                  if (desc != null && desc.trim().isNotEmpty) Text(desc, style: const TextStyle(fontSize: 13, color: _grey)),
                ]),
              ),
            ]),
          ),
          Container(
            color: Colors.white,
            child: Column(children: [
              InkWell(
                key: const ValueKey('new-order-type'),
                onTap: widget.onPendingOrder == null ? null : _typeMenu,
                child: SizedBox(
                  height: 46,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    child: Row(children: [
                      const Text('Market Execution', style: TextStyle(fontSize: 15, color: Colors.black, letterSpacing: 0)),
                      const Spacer(),
                      if (widget.onPendingOrder != null) const Icon(Icons.keyboard_arrow_down_rounded, size: 22, color: Colors.black),
                    ]),
                  ),
                ),
              ),
              const Divider(height: 0.5, thickness: 0.5, color: Color(0xFFE5E5EA)),
              Row(children: [
                volBtn('-0.5', -0.5),
                volBtn('-0.1', -0.1),
                Expanded(
                  child: TextField(
                    key: const ValueKey('new-order-volume'),
                    controller: _volCtrl,
                    textAlign: TextAlign.center,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                    style: const TextStyle(fontSize: 15, color: Colors.black, fontFeatures: [FontFeature.tabularFigures()]),
                    decoration: const InputDecoration(isDense: true, border: InputBorder.none, filled: false, contentPadding: EdgeInsets.zero),
                    onChanged: (t) {
                      final v = double.tryParse(t.replaceAll(',', '.'));
                      if (v != null && v > 0) setState(() => _volume = _clampVol(v));
                    },
                    onEditingComplete: () {
                      if (_volume != null) _setVol(_volume!);
                      FocusScope.of(context).unfocus();
                    },
                  ),
                ),
                volBtn('+0.1', 0.1),
                volBtn('+0.5', 0.5),
              ]),
              level('Stop Loss', 'sl', _sl, _slRed),
              level('Take Profit', 'tp', _tp, _tpGreen),
            ]),
          ),
          const SizedBox(height: 8),
          // Live Bid / Ask.
          SizedBox(height: 64, child: Row(children: [bigPrice(q?.bid), bigPrice(q?.ask)])),
          const SizedBox(height: 4),
          Row(children: [
            for (final (side, label, color) in [('SELL', 'Sell by Market', kMt5SellBtn), ('BUY', 'Buy by Market', kMt5BuyBtn)])
              Expanded(
                child: Material(
                  color: _sending ? color.withValues(alpha: 0.6) : color,
                  child: InkWell(
                    key: ValueKey('new-order-$side'),
                    onTap: _sending || _volume == null ? null : () => _send(side),
                    child: SizedBox(
                      height: 46,
                      child: Center(
                        child: Text(label,
                            style: const TextStyle(fontFamily: 'packages/btrader_core/Roboto', fontSize: 15.5, color: Colors.white, fontWeight: FontWeight.w400, letterSpacing: 0)),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 14, 24, 0),
            child: Text('Attention! The trade will be executed at market conditions, difference with requested price may be significant!',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, color: _grey, height: 1.25)),
          ),
        ]),
      ),
    );
  }
}
