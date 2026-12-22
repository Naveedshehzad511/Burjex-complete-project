import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/material.dart';

import 'ios_glass.dart';

/// MT5-style order result card, shown while an order or a close goes to the server (outside the chart):
/// "Please wait… Order has been sent to server", then a green tick and
/// "#ticket market buy 0.01 XAUUSD at 3622.538 done", or a red cross and the reason.
/// Sound and vibration come from SoundService at the same moment (the callers already fire them).
///
/// Use: `final r = showTradeResult(context);` before the request, then [TradeResultController.done] or
/// [TradeResultController.failed] with the answer. It closes by itself, or on a tap.
TradeResultController showTradeResult(BuildContext context) {
  final c = TradeResultController._();
  showGeneralDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Order result',
    barrierColor: Colors.black.withValues(alpha: 0.18),
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (ctx, _, __) {
      c._ctx = ctx;
      // A tap anywhere (card or around it) closes the result at once; the waiting card stays until the answer.
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (c._state.value.phase != _Phase.pending) c._close();
        },
        child: _TradeResultCard(state: c._state),
      );
    },
    transitionBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
  ).whenComplete(() {
    c._open = false;
    c._timer?.cancel();
  });
  return c;
}

/// "#" and the first 8 characters of a server id (UUID), upper case: the ticket shown for a trade.
String shortTicket(String id) {
  final c = id.replaceAll('-', '');
  if (c.isEmpty) return '';
  return '#${(c.length > 8 ? c.substring(0, 8) : c).toUpperCase()}';
}

/// The words of a confirmed trade: ticket, what (market buy 0.01 / buy limit 0.01 / …), symbol, price, result.
class TradeResultText {
  const TradeResultText({required this.ticket, required this.what, required this.buy, required this.symbol, this.price, this.result = 'done'});
  final String ticket, what, symbol, result;
  final bool buy;
  final String? price;
}

class TradeResultController {
  TradeResultController._();
  final _state = ValueNotifier<_ResultState>(const _ResultState.pending());
  BuildContext? _ctx;
  Timer? _timer;
  bool _open = true;

  bool get isOpen => _open;

  /// A confirmed trade's card goes after 1 second, as in MT5 (it stayed 2 seconds); a failure stays 2 seconds so the
  /// reason can be read. A tap anywhere closes either at once.
  void done(TradeResultText t) => _finish(_ResultState.done(t), const Duration(milliseconds: 1000));

  void failed(String reason) => _finish(_ResultState.failed(reason), const Duration(milliseconds: 2000));

  /// Close at once (e.g. the answer is unknown and a toast explains it instead).
  void dismiss() => _close();

  void _finish(_ResultState s, Duration after) {
    if (!_open) return;
    _state.value = s;
    _timer?.cancel();
    _timer = Timer(after, _close);
  }

  void _close() {
    _timer?.cancel();
    final ctx = _ctx;
    if (!_open || ctx == null || !ctx.mounted) return;
    _open = false;
    Navigator.of(ctx).pop();
  }
}

enum _Phase { pending, done, failed }

class _ResultState {
  const _ResultState.pending()
      : phase = _Phase.pending,
        text = null,
        reason = null;
  const _ResultState.done(TradeResultText this.text)
      : phase = _Phase.done,
        reason = null;
  const _ResultState.failed(String this.reason)
      : phase = _Phase.failed,
        text = null;
  final _Phase phase;
  final TradeResultText? text;
  final String? reason;
}

class _TradeResultCard extends StatelessWidget {
  const _TradeResultCard({required this.state});
  final ValueNotifier<_ResultState> state;

  static const _blue = Color(0xFF2F7CF6);
  static Color get _red => iosGlass ? kIosSystemRed : const Color(0xFFEF5350);
  static const _green = Color(0xFF34C759);

  @override
  Widget build(BuildContext context) {
    final light = Theme.of(context).brightness == Brightness.light;
    final card = light ? Colors.white : const Color(0xFF1C1C1E);
    final ink = light ? Colors.black : Colors.white;
    final grey = light ? const Color(0xFF6E6E73) : const Color(0xFFAEAEB2);
    return SafeArea(
      child: Align(
        alignment: const Alignment(0, -0.35),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Material(
            color: card,
            borderRadius: BorderRadius.circular(18),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 280, maxWidth: 360, minHeight: 150),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 22),
                child: ValueListenableBuilder<_ResultState>(
                  valueListenable: state,
                  builder: (context, s, _) {
                    final body = switch (s.phase) {
                      _Phase.pending => Column(key: const ValueKey('trade-result-pending'), mainAxisSize: MainAxisSize.min, children: [
                          const SizedBox(height: 6),
                          CupertinoActivityIndicator(radius: 14, color: grey),
                          const SizedBox(height: 14),
                          Text('Please wait…', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: ink)),
                          const SizedBox(height: 2),
                          Text('Order has been sent to server', textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: grey)),
                        ]),
                      _Phase.done => Column(key: const ValueKey('trade-result-done'), mainAxisSize: MainAxisSize.min, children: [
                          const _Badge(color: _green, icon: Icons.check_rounded),
                          const SizedBox(height: 14),
                          _doneText(s.text!, ink),
                        ]),
                      _Phase.failed => Column(key: const ValueKey('trade-result-failed'), mainAxisSize: MainAxisSize.min, children: [
                          _Badge(color: _red, icon: Icons.close_rounded),
                          const SizedBox(height: 14),
                          Text(s.reason!, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, height: 1.3, color: ink)),
                        ]),
                    };
                    return AnimatedSwitcher(duration: const Duration(milliseconds: 160), child: body);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _doneText(TradeResultText t, Color ink) {
    // Smaller and regular weight, as in MT5 (client: the card's text was too big).
    final base = TextStyle(fontSize: 15, height: 1.35, color: ink, fontWeight: FontWeight.w400, fontFeatures: const [FontFeature.tabularFigures()]);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: '${t.ticket} '),
        TextSpan(text: t.what, style: TextStyle(color: t.buy ? _blue : _red, fontWeight: FontWeight.w500)),
        TextSpan(text: ' ${t.symbol}'),
        if (t.price != null) TextSpan(text: ' at\n${t.price}'),
        TextSpan(text: '\n${t.result}'),
      ]),
      textAlign: TextAlign.center,
      style: base,
    );
  }
}

/// The round tick / cross, popping in.
class _Badge extends StatelessWidget {
  const _Badge({required this.color, required this.icon});
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.4, end: 1),
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        builder: (_, v, child) => Transform.scale(scale: v, child: child),
        child: Container(
          width: 50,
          height: 50,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          child: Icon(icon, color: Colors.white, size: 38),
        ),
      );
}
