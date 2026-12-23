import 'dart:async';
import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/account_panel.dart' show symbolNameProvider;
import '../widgets/big_figure_price.dart';
import '../widgets/trade_result.dart' show shortTicket;
import 'close_position_screen.dart' show kMt5CloseOrange;
import 'trade_screen.dart' show kMt5TitleFont, kIosMt5Blue, kIosMt5Red, mt5Volume;

/// MT5 iOS "Modify Position" (iPhone): the position on one line, Stop Loss and Take Profit each with − / + and the
/// price in between (tap it to type; empty = not set), the live Bid / Ask, and a Modify button that stays grey until
/// something was changed. Nothing is sent until Modify is tapped; then [onSave] sends the very same request as the
/// Modify sheet (the server checks the levels and says why it refuses).
class ModifyPositionScreen extends ConsumerStatefulWidget {
  const ModifyPositionScreen({super.key, required this.position, required this.onSave});
  final Position position;

  /// Saves SL / TP (null = remove). True when the server accepted it; false keeps this window open.
  final Future<bool> Function(double? sl, double? tp) onSave;

  @override
  ConsumerState<ModifyPositionScreen> createState() => _ModifyPositionScreenState();
}

const _bg = Color(0xFFF0F0F0);
const _grey = Color(0xFF4C4B51);
const _faint = Color(0xFFB0B0B5);
const _slRed = Color(0xFFD0574A); // MT5 iOS: SL value
const _tpGreen = Color(0xFF3DA544); // MT5 iOS: TP value
const _disabled = Color(0xFFBDBDBD);

class _ModifyPositionScreenState extends ConsumerState<ModifyPositionScreen> {
  late final _sl = TextEditingController(text: _fmt(widget.position.slPrice));
  late final _tp = TextEditingController(text: _fmt(widget.position.tpPrice));
  bool _busy = false;
  double? _lastBid;
  int _move = 0;
  Timer? _repeat;

  Position get p => widget.position;
  int _digits = 5;

  String _fmt(double? v) => v == null || v <= 0 ? '' : price(v, _digitsOf());
  int _digitsOf() {
    final syms = ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    for (final s in syms) {
      if (s.symbol == p.symbol) return s.digits;
    }
    return p.digits;
  }

  double? _val(TextEditingController c) {
    final v = double.tryParse(c.text.trim().replaceAll(',', '.'));
    return v == null || v <= 0 ? null : v;
  }

  bool _same(double? a, double? b) => (a == null || a <= 0) ? b == null : (b != null && (a - b).abs() < 1e-9);
  bool get _changed => !_same(p.slPrice, _val(_sl)) || !_same(p.tpPrice, _val(_tp));

  /// − / +: one point down / up. An empty level starts from the price the position would close at (MT5).
  void _step(TextEditingController c, int dir) {
    final q = ref.read(quotesProvider)[p.symbol];
    final point = math.pow(10, -_digits).toDouble();
    final cur = _val(c) ?? (q == null ? null : (p.side == 'BUY' ? q.bid : q.ask));
    if (cur == null) return;
    final next = _val(c) == null ? cur : cur + dir * point;
    if (next <= 0) return;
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

  Future<void> _save() async {
    if (_busy || !_changed) return;
    setState(() => _busy = true);
    final ok = await widget.onSave(_val(_sl), _val(_tp));
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _repeat?.cancel();
    _sl.dispose();
    _tp.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final syms = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    TradeSymbol? spec;
    for (final s in syms) {
      if (s.symbol == p.symbol) spec = s;
    }
    _digits = spec?.digits ?? p.digits;
    final q = ref.watch(quotesProvider.select((m) => m[p.symbol]));
    if (q != null) {
      final b = _lastBid;
      if (b != null && q.bid != b) _move = q.bid > b ? 1 : -1;
      _lastBid = q.bid;
    }
    final priceColor = _move < 0 ? kIosMt5Red : kIosMt5Blue;
    final display = ref.watch(symbolNameProvider)(p.symbol);
    final desc = spec?.description;
    final side = p.side == 'BUY' ? 'buy' : 'sell';

    const rowText = TextStyle(fontSize: 15, color: _grey, letterSpacing: 0);
    Widget level(String label, String key, TextEditingController c, Color color) {
      Widget btn(String t, int dir) => GestureDetector(
            key: ValueKey('modify-$key-${dir < 0 ? 'minus' : 'plus'}'),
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
                key: ValueKey('modify-$key'),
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

    final canSave = _changed && !_busy;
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
                    key: const ValueKey('modify-back'),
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
              SizedBox(
                height: 46,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('${shortTicket(p.id)} $side ${mt5Volume(p.volume)} $display',
                        key: const ValueKey('modify-position'), style: const TextStyle(fontSize: 15, color: Colors.black, letterSpacing: 0)),
                  ),
                ),
              ),
              const Divider(height: 0.5, thickness: 0.5, color: Color(0xFFE5E5EA)),
              level('Stop Loss', 'sl', _sl, _slRed),
              level('Take Profit', 'tp', _tp, _tpGreen),
            ]),
          ),
          const SizedBox(height: 8),
          // Live Bid / Ask.
          SizedBox(
            height: 64,
            child: Row(children: [
              Expanded(child: Center(child: q == null ? const Text('—') : BigFigurePrice(value: q.bid, digits: _digits, color: priceColor, fontFamily: kMt5TitleFont, baseSize: 24, weight: FontWeight.w500, bigWeight: FontWeight.w600, raisedSup: true))),
              Expanded(child: Center(child: q == null ? const Text('—') : BigFigurePrice(value: q.ask, digits: _digits, color: priceColor, fontFamily: kMt5TitleFont, baseSize: 24, weight: FontWeight.w500, bigWeight: FontWeight.w600, raisedSup: true))),
            ]),
          ),
          const SizedBox(height: 4),
          // Modify: grey until SL or TP differs from the position's own (MT5).
          Material(
            color: canSave ? kMt5CloseOrange : _disabled,
            child: InkWell(
              key: const ValueKey('modify-confirm'),
              onTap: canSave ? _save : null,
              child: SizedBox(
                height: 46,
                child: Center(
                  child: _busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Text('Modify',
                          style: TextStyle(fontFamily: 'packages/btrader_core/Roboto', fontSize: 15.5, color: Colors.white, fontWeight: FontWeight.w500, letterSpacing: 0)),
                ),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 14, 24, 0),
            child: Text('Stop Loss or Take Profit you set must differ from market price. Stops processing is performed on the broker side.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, color: _grey, height: 1.25)),
          ),
        ]),
      ),
    );
  }
}
