import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/order_submit.dart' show errorMessage;
import '../state/price_alerts.dart';
import 'ios_glass.dart';
import 'ios_ui.dart';

/// Opens the "Price alert" sheet for [s]: Bid or Ask, a price (starts at the current one), and the condition
/// follows from it (over the price = "rises to", under = "falls to"). The server sends a push when it is reached.
Future<void> showPriceAlertSheet(BuildContext context, TradeSymbol s) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: PriceAlertSheet(symbol: s),
    ),
  );
}

class PriceAlertSheet extends ConsumerStatefulWidget {
  const PriceAlertSheet({super.key, required this.symbol});
  final TradeSymbol symbol;

  @override
  ConsumerState<PriceAlertSheet> createState() => _PriceAlertSheetState();
}

class _PriceAlertSheetState extends ConsumerState<PriceAlertSheet> {
  final _price = TextEditingController();
  final _note = TextEditingController();
  bool _ask = false;
  bool _seeded = false;
  bool _busy = false;
  String? _error;

  TradeSymbol get s => widget.symbol;

  @override
  void initState() {
    super.initState();
    _price.addListener(() => setState(() => _error = null));
  }

  @override
  void dispose() {
    _price.dispose();
    _note.dispose();
    super.dispose();
  }

  double? _current(Tick? t) => t == null ? null : (_ask ? t.ask : t.bid);

  void _step(int dir, double? current) {
    final base = double.tryParse(_price.text.trim()) ?? current;
    if (base == null) return;
    final next = base + dir * s.pipSize;
    if (next <= 0) return;
    _price.text = next.toStringAsFixed(s.digits);
  }

  Future<void> _save(String op, double price) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    final notice = Notice.of(context);
    try {
      await createPriceAlert(ref,
          symbol: s.symbol, field: _ask ? 'ASK' : 'BID', op: op, price: price, note: _note.text);
      if (!mounted) return;
      nav.pop();
      final what = '${s.displaySymbol} ${_ask ? 'Ask' : 'Bid'} ${op == 'ABOVE' ? '≥' : '≤'} ${price.toStringAsFixed(s.digits)}';
      // iPhone: banner from the top ("Price Alert Set" + the rule). Elsewhere: the same SnackBar text as before.
      if (iosGlass) {
        notice.show('Price Alert Set', subtitle: what, kind: NoticeKind.alert);
      } else {
        notice.show('Alert set: $what');
      }
    } catch (e) {
      if (mounted) setState(() => _error = errorMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final raw = ref.watch(quotesProvider.select((m) => m[s.symbol]));
    final tick = raw == null ? null : s.applyGroupMarkup(raw);
    final current = _current(tick);
    if (!_seeded && current != null) {
      _seeded = true;
      _price.text = current.toStringAsFixed(s.digits);
    }
    final price = double.tryParse(_price.text.trim());
    final op = price == null ? null : alertOpFor(price, current);
    final faint = Theme.of(context).hintColor;
    final side = _ask ? 'Ask' : 'Bid';

    String hint;
    if (current == null) {
      hint = 'Waiting for a price…';
    } else if (price == null || !(price > 0)) {
      hint = 'Enter a price';
    } else if (op == null) {
      hint = 'Move the price above or below the current $side';
    } else {
      hint = 'Notify me when $side ${op == 'ABOVE' ? 'rises to' : 'falls to'} ${price.toStringAsFixed(s.digits)}';
    }

    return SafeArea(
      child: Padding(
        key: const Key('price-alert-sheet'),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.notifications_active_outlined, color: kAlertLineColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Price alert · ${s.displaySymbol}',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            ),
          ]),
          const SizedBox(height: 4),
          Text(
            tick == null
                ? 'Bid —   Ask —'
                : 'Bid ${tick.bid.toStringAsFixed(s.digits)}   Ask ${tick.ask.toStringAsFixed(s.digits)}',
            key: const Key('price-alert-current'),
            style: TextStyle(color: faint, fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            key: const Key('price-alert-field'),
            segments: const [
              ButtonSegment(value: false, label: Text('Bid')),
              ButtonSegment(value: true, label: Text('Ask')),
            ],
            selected: {_ask},
            onSelectionChanged: (v) => setState(() {
              _ask = v.first;
              final c = _current(tick);
              if (c != null) _price.text = c.toStringAsFixed(s.digits);
            }),
          ),
          const SizedBox(height: 12),
          Row(children: [
            IconButton.outlined(
              key: const Key('price-alert-minus'),
              onPressed: () => _step(-1, current),
              icon: const Icon(Icons.remove),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: const Key('price-alert-price'),
                controller: _price,
                textAlign: TextAlign.center,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                decoration: const InputDecoration(labelText: 'Price', isDense: true, border: OutlineInputBorder()),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.outlined(
              key: const Key('price-alert-plus'),
              onPressed: () => _step(1, current),
              icon: const Icon(Icons.add),
            ),
          ]),
          const SizedBox(height: 8),
          Text(hint, key: const Key('price-alert-hint'), style: TextStyle(color: op == null ? faint : null)),
          const SizedBox(height: 12),
          TextField(
            key: const Key('price-alert-note'),
            controller: _note,
            maxLength: 120,
            decoration: InputDecoration(labelText: iosText('Comment (optional)', 'Note (optional)'), isDense: true, border: OutlineInputBorder()),
          ),
          if (_error != null) ...[
            Text(_error!, key: const Key('price-alert-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 8),
          ],
          FilledButton.icon(
            key: const Key('price-alert-save'),
            onPressed: (op == null || price == null || _busy) ? null : () => _save(op, price),
            icon: _busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.notifications_outlined),
            label: Text(iosText('Set Alert', 'Set alert')),
          ),
          const SizedBox(height: 6),
          Text(
              'You get a notification when the price is reached, even with the app closed. '
              '${iosText('An alert never opens or closes a position.', 'An alert never opens or closes a trade.')}',
              style: TextStyle(fontSize: 11, color: faint)),
        ]),
      ),
    );
  }
}
