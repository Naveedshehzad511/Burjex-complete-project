import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/sound_service.dart';
import '../state/price_alerts.dart';

/// Tells the client in the app the moment one of their price alerts fires.
///
/// The server fires an alert once (ACTIVE -> TRIGGERED) and the CRM sends a push, but a push needs Firebase on the
/// phone and the server. This works without it: while the app is open and the account has an ACTIVE alert, the alert
/// list is re-read every few seconds; an alert that was ACTIVE and is now TRIGGERED pops up with a sound and a buzz,
/// and the Quotes bell / chart line go away on their own. An alert that fired while the app was in the background
/// pops up as soon as it is back. Read-only: it never places or changes a trade.
class PriceAlertWatcher extends ConsumerStatefulWidget {
  const PriceAlertWatcher({super.key, required this.child, this.interval = const Duration(seconds: 4)});

  final Widget child;
  final Duration interval;

  @override
  ConsumerState<PriceAlertWatcher> createState() => _PriceAlertWatcherState();
}

class _PriceAlertWatcherState extends ConsumerState<PriceAlertWatcher> with WidgetsBindingObserver {
  Timer? _timer;
  bool _foreground = true;

  /// Ids of the alerts that were ACTIVE in the last list seen (null until the first list arrives).
  Set<String>? _active;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(widget.interval, (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) _tick();
  }

  void _tick() {
    if (!mounted || !_foreground) return;
    if (ref.read(alertedSymbolsProvider).isEmpty) return; // nothing to watch: no requests
    ref.invalidate(priceAlertsProvider);
  }

  void _onList(List<PriceAlert> list) {
    final before = _active;
    _active = {for (final a in list) if (a.isActive) a.id};
    if (before == null) return; // first list: nothing has "just" fired
    final hits = [for (final a in list) if (a.status == 'TRIGGERED' && before.contains(a.id)) a];
    if (hits.isNotEmpty) _announce(hits);
  }

  void _announce(List<PriceAlert> hits) {
    HapticFeedback.heavyImpact();
    unawaited(SoundService.instance.orderModified());
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('price-alert-hit'),
        icon: const Icon(Icons.notifications_active, color: kAlertLineColor, size: 40),
        title: Text(hits.length == 1 ? 'Price alert: ${hits.first.symbol}' : 'Price alerts', textAlign: TextAlign.center),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final a in hits)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(alertHitText(a, withSymbol: hits.length > 1), textAlign: TextAlign.center, style: const TextStyle(fontSize: 15)),
              ),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK'))],
        actionsAlignment: MainAxisAlignment.center,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<PriceAlert>>>(priceAlertsProvider, (_, next) {
      if (next.isLoading || next.hasError) return;
      final list = next.valueOrNull;
      if (list != null) _onList(list);
    });
    return widget.child;
  }
}

/// "BTCUSD Bid reached 46585 (now 46580.12)" plus the client's note.
String alertHitText(PriceAlert a, {bool withSymbol = true}) {
  final side = a.isAsk ? 'Ask' : 'Bid';
  final dir = a.isAbove ? 'rose to' : 'fell to';
  final now = a.triggeredPrice != null ? ' (now ${_num(a.triggeredPrice!)})' : '';
  final note = a.note != null ? '\n${a.note}' : '';
  return '${withSymbol ? '${a.symbol} ' : ''}$side $dir ${_num(a.price)}$now$note';
}

String _num(double v) {
  var s = v.toStringAsFixed(5);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return s;
}
