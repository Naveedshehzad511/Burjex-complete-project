import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../widgets/ios_glass.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:btrader_core/btrader_core.dart';

import '../widgets/account_panel.dart' show symbolNameProvider;
import '../widgets/big_figure_price.dart';
import '../widgets/trade_result.dart';
import 'trade_screen.dart' show kMt5TitleFont, kIosMt5Blue, kIosMt5Red, mt5Volume;

/// MT5 iOS "Close Position": the order window of the position, with its volume (a smaller volume is a partial
/// close), its SL / TP, the live prices, and one orange button that says exactly what will happen:
/// "Close #2485836 buy 0.05 by Market with Loss -3.41". Nothing is sent until that button is tapped; then
/// [onClose] runs the same close as before (null volume = the whole position) and the window goes away.
class ClosePositionScreen extends ConsumerStatefulWidget {
  const ClosePositionScreen({super.key, required this.position, required this.onClose, this.onMarketOrder});
  final Position position;

  /// Closes [volume] lots of the position, or all of it when null. The caller reports the result.
  final void Function(double? volume) onClose;

  /// MT5's "Sell by Market" / "Buy by Market" under the prices: a NEW market order of [volume] lots on this symbol,
  /// sent only by the client's own tap (the window goes away first). Null: the two buttons are not shown.
  final void Function(String side, double volume)? onMarketOrder;

  @override
  ConsumerState<ClosePositionScreen> createState() => _ClosePositionScreenState();
}

/// MT5 iOS colours of this window, sampled from MT5's own screen.
const kMt5CloseOrange = Color(0xFFE09335);
const kMt5SellBtn = kIosSystemRed; // Apple's system red (was MT5's #CE6555)
const kMt5BuyBtn = Color(0xFF5C91EC);
const _bg = Color(0xFFF0F0F0);
const _grey = Color(0xFF4C4B51);
const _faint = Color(0xFFB0B0B5);

class _ClosePositionScreenState extends ConsumerState<ClosePositionScreen> {
  late double _volume = widget.position.volume;
  bool _sent = false;
  double? _lastBid;
  int _move = 0;

  Position get p => widget.position;

  TradeSymbol? _spec(List<TradeSymbol> syms) {
    for (final s in syms) {
      if (s.symbol == p.symbol) return s;
    }
    return null;
  }

  /// [delta] lots more or less, on the symbol's lot step, never below its minimum. Above the open volume only when
  /// Sell / Buy by Market are offered (a new order may be larger); the close itself never exceeds the position.
  void _step(double delta, TradeSymbol? spec) {
    final step = spec?.lotStep ?? 0.01;
    final minLot = (spec?.minLot ?? 0.01).clamp(0.0, p.volume);
    final maxLot = widget.onMarketOrder != null ? math.max(p.volume, spec?.maxLot ?? p.volume) : p.volume;
    var v = ((_volume + delta) / step).round() * step;
    v = v.clamp(minLot, maxLot);
    setState(() => _volume = double.parse(v.toStringAsFixed(2)));
  }

  void _market(String side) {
    if (_sent) return;
    _sent = true;
    final v = _volume;
    Navigator.of(context).pop();
    widget.onMarketOrder!(side, v);
  }

  /// What the orange button closes: the chosen volume, at most the whole position.
  double get _closeVolume => math.min(_volume, p.volume);

  void _confirm() {
    if (_sent) return;
    _sent = true;
    // The tap is felt at once, as on MT5; the close's own sound and vibration follow the server's answer.
    HapticFeedback.lightImpact();
    final all = (_closeVolume - p.volume).abs() < 1e-9;
    Navigator.of(context).pop();
    widget.onClose(all ? null : _closeVolume);
  }

  @override
  Widget build(BuildContext context) {
    final syms = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    final spec = _spec(syms);
    final q = ref.watch(quotesProvider.select((m) => m[p.symbol]));
    final digits = spec?.digits ?? p.digits;
    if (q != null) {
      final b = _lastBid;
      if (b != null && q.bid != b) _move = q.bid > b ? 1 : -1;
      _lastBid = q.bid;
    }
    final priceColor = _move < 0 ? kIosMt5Red : kIosMt5Blue;
    final plAll = resolvePositionPl(p,
        livePl: ref.watch(livePositionProvider),
        quotes: ref.watch(quotesProvider),
        symbols: syms,
        snap: ref.watch(livePositionNotifierProvider),
        accountCurrency: ref.watch(activeAccountCurrencyProvider));
    final pl = p.volume == 0 ? plAll : plAll * _closeVolume / p.volume;
    final side = p.side == 'BUY' ? 'buy' : 'sell';
    final desc = spec?.description;
    final display = ref.watch(symbolNameProvider)(p.symbol);

    const rowText = TextStyle(fontSize: 15, color: Colors.black, letterSpacing: 0);
    Widget row(String k, String v, {Color? vColor, Key? key}) => SizedBox(
          height: 46,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11),
            child: Row(children: [
              Text(k, style: rowText),
              const Spacer(),
              Text(v, key: key, style: rowText.copyWith(color: vColor ?? _faint)),
            ]),
          ),
        );
    Widget stepBtn(String t, double d) => Expanded(
          child: InkWell(
            key: ValueKey('close-vol-$t'),
            onTap: () => _step(d, spec),
            child: SizedBox(height: 50, child: Center(child: Text(t, style: const TextStyle(fontSize: 15, color: kIosMt5Blue, fontWeight: FontWeight.w500)))),
          ),
        );

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Header: round back button, the symbol and its description.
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
                    key: const ValueKey('close-back'),
                    customBorder: const CircleBorder(),
                    onTap: () => Navigator.of(context).pop(),
                    child: const SizedBox(width: 52, height: 52, child: Icon(Icons.arrow_back_ios_new, size: 24, weight: 700, color: Colors.black)),
                  ),
                ),
              ),
              Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(display, style: const TextStyle(fontFamily: kMt5TitleFont, fontSize: 19, fontWeight: FontWeight.w600, letterSpacing: -0.6, color: Colors.black)),
                  if (desc != null && desc.trim().isNotEmpty)
                    Text(desc, style: const TextStyle(fontSize: 13, color: _grey)),
                ]),
              ),
            ]),
          ),
          Container(
            color: Colors.white,
            child: Column(children: [
              row('Market Execution', '', vColor: Colors.black),
              const Divider(height: 0.5, thickness: 0.5, color: Color(0xFFE5E5EA), indent: 11),
              Row(children: [
                stepBtn('-0.5', -0.5),
                stepBtn('-0.1', -0.1),
                Expanded(
                  child: GestureDetector(
                    // MT5: a smaller volume closes only part of the position; tap here for the whole of it again.
                    onTap: () => setState(() => _volume = p.volume),
                    child: Center(child: Text(mt5Volume(_volume), key: const ValueKey('close-volume'), style: const TextStyle(fontSize: 15, color: Colors.black))),
                  ),
                ),
                stepBtn('+0.1', 0.1),
                stepBtn('+0.5', 0.5),
              ]),
              row('Stop Loss', p.slPrice == null ? 'not set' : price(p.slPrice!, digits), vColor: p.slPrice == null ? _faint : Colors.black),
              row('Take Profit', p.tpPrice == null ? 'not set' : price(p.tpPrice!, digits), vColor: p.tpPrice == null ? _faint : Colors.black),
            ]),
          ),
          const SizedBox(height: 8),
          // Live Bid / Ask.
          SizedBox(
            height: 64,
            child: Row(children: [
              Expanded(child: Center(child: q == null ? const Text('—') : BigFigurePrice(value: q.bid, digits: digits, color: priceColor, fontFamily: kMt5TitleFont, baseSize: 24, weight: FontWeight.w500, bigWeight: FontWeight.w600, raisedSup: true))),
              Expanded(child: Center(child: q == null ? const Text('—') : BigFigurePrice(value: q.ask, digits: digits, color: priceColor, fontFamily: kMt5TitleFont, baseSize: 24, weight: FontWeight.w500, bigWeight: FontWeight.w600, raisedSup: true))),
            ]),
          ),
          const SizedBox(height: 4),
          if (widget.onMarketOrder != null)
            Row(children: [
              for (final (side, label, color) in [('SELL', 'Sell by Market', kMt5SellBtn), ('BUY', 'Buy by Market', kMt5BuyBtn)])
                Expanded(
                  child: Material(
                    color: color,
                    child: InkWell(
                      key: ValueKey('close-market-$side'),
                      onTap: () => _market(side),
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
          if (widget.onMarketOrder != null) const SizedBox(height: 4),
          // The orange button: exactly what will be closed, live.
          Material(
            color: kMt5CloseOrange,
            child: InkWell(
              key: const ValueKey('close-confirm'),
              // No live price or a closed market: the close itself says so (nothing is sent), as before.
              onTap: _confirm,
              child: SizedBox(
                height: 46,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        'Close ${shortTicket(p.id)} $side ${mt5Volume(_closeVolume)} by Market with ${pl < 0 ? 'Loss' : 'Profit'} ${mt5Money(pl)}',
                        maxLines: 1,
                        style: const TextStyle(fontFamily: 'packages/btrader_core/Roboto', fontSize: 15.5, color: Colors.white, fontWeight: FontWeight.w400, letterSpacing: 0),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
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
