import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/order_submit.dart' show errorMessage;
import 'ios_glass.dart';
import 'ios_ui.dart';

/// The smallest distance the server accepts for either setting, in points (trailing.rs MIN_PROTECT_POINTS).
const kMinProtectPoints = 10;

/// "Trailing 200 pts · Break-even 100 pts", or "Off".
String trailingSummary(Position p) {
  final parts = <String>[
    if ((p.trailingPoints ?? 0) > 0) iosText('Trailing Stop ${p.trailingPoints} points', 'Trailing ${p.trailingPoints} pts'),
    if ((p.breakEvenPoints ?? 0) > 0) iosText('Breakeven ${p.breakEvenPoints} points', 'Break-even ${p.breakEvenPoints} pts'),
  ];
  return parts.isEmpty ? 'Off' : parts.join(' · ');
}

/// Opens the trailing stop / break-even sheet for an open position. [onSaved] runs after the server accepted it.
Future<void> showTrailingStopSheet(BuildContext context, Position p, {required int digits, Future<void> Function()? onSaved}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    // iPhone: iOS grouped grey behind the white card.
    backgroundColor: iosGlass ? (Theme.of(context).brightness == Brightness.light ? const Color(0xFFF2F2F7) : Colors.black) : null,
    builder: (_) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: TrailingStopSheet(position: p, digits: digits, onSaved: onSaved),
    ),
  );
}

class TrailingStopSheet extends ConsumerStatefulWidget {
  const TrailingStopSheet({super.key, required this.position, required this.digits, this.onSaved});
  final Position position;
  final int digits;
  final Future<void> Function()? onSaved;

  @override
  ConsumerState<TrailingStopSheet> createState() => _TrailingStopSheetState();
}

class _TrailingStopSheetState extends ConsumerState<TrailingStopSheet> {
  late bool _trail = (widget.position.trailingPoints ?? 0) > 0;
  late bool _be = (widget.position.breakEvenPoints ?? 0) > 0;
  late final _trailPts = TextEditingController(text: '${widget.position.trailingPoints ?? 200}');
  late final _bePts = TextEditingController(text: '${widget.position.breakEvenPoints ?? 100}');
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _trailPts.addListener(() => setState(() => _error = null));
    _bePts.addListener(() => setState(() => _error = null));
  }

  @override
  void dispose() {
    _trailPts.dispose();
    _bePts.dispose();
    super.dispose();
  }

  double get _point {
    var p = 1.0;
    for (var i = 0; i < widget.digits; i++) {
      p /= 10;
    }
    return p;
  }

  int? _pts(TextEditingController c) => int.tryParse(c.text.trim());

  /// The distance as a price, e.g. "= 0.00200".
  String _asPrice(int? pts) => pts == null ? '' : '= ${(pts * _point).toStringAsFixed(widget.digits)}';

  String? _check(bool on, int? pts, String name) {
    if (!on) return null;
    if (pts == null || pts < kMinProtectPoints) return '$name: at least $kMinProtectPoints points';
    return null;
  }

  Future<void> _save() async {
    final tr = _trail ? _pts(_trailPts) : null;
    final be = _be ? _pts(_bePts) : null;
    final problem = _check(_trail, tr, iosText('Trailing Stop', 'Trailing stop')) ?? _check(_be, be, iosText('Breakeven', 'Break-even'));
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    final notice = Notice.of(context);
    try {
      await ref.read(apiClientProvider).patch('/positions/${widget.position.id}/trailing', {
        'trailingPoints': tr,
        'breakEvenPoints': be,
      });
      await widget.onSaved?.call();
      if (!mounted) return;
      nav.pop();
      notice.show(tr == null && be == null ? iosText('Trailing Stop and Breakeven off', 'Trailing stop and break-even off') : iosText('Saved: the server now manages the Stop Loss', 'Saved: the server now manages the stop loss'),
          kind: NoticeKind.success);
    } catch (e) {
      if (mounted) setState(() => _error = errorMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _row({
    required Key switchKey,
    required Key fieldKey,
    required String title,
    required String help,
    required bool on,
    required ValueChanged<bool> onChanged,
    required TextEditingController ctl,
  }) {
    final faint = Theme.of(context).hintColor;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SwitchListTile(
        key: switchKey,
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(help, style: TextStyle(fontSize: 12, color: faint)),
        value: on,
        onChanged: _busy ? null : onChanged,
      ),
      if (on)
        Row(children: [
          SizedBox(
            width: 140,
            child: TextField(
              key: fieldKey,
              controller: ctl,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'Points', isDense: true, border: OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: 12),
          Text(_asPrice(_pts(ctl)), style: TextStyle(color: faint, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
      const SizedBox(height: 8),
    ]);
  }

  /// iPhone: an iOS grouped card, each setting a row with an iOS switch and, when on, its points underneath;
  /// a rounded blue Save. Same keys, checks and request as the plain sheet.
  Widget _iosBuild(BuildContext context) {
    final p = widget.position;
    final light = Theme.of(context).brightness == Brightness.light;
    final card = light ? Colors.white : const Color(0xFF1C1C1E);
    final ink = light ? Colors.black : Colors.white;
    final grey = light ? const Color(0xFF8A8A8E) : const Color(0xFF98989F);
    final sep = light ? const Color(0xFFE5E5EA) : const Color(0xFF38383A);
    const blue = Color(0xFF007AFF), green = Color(0xFF34C759);
    const tab = [FontFeature.tabularFigures()];

    Widget setting({
      required Key switchKey,
      required Key fieldKey,
      required String title,
      required String help,
      required bool on,
      required ValueChanged<bool> onChanged,
      required TextEditingController ctl,
    }) =>
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 11, 12, 11),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: TextStyle(fontSize: 16, color: ink, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(help, style: TextStyle(fontSize: 12.5, color: grey, height: 1.25)),
                ]),
              ),
              const SizedBox(width: 10),
              Switch.adaptive(key: switchKey, value: on, activeTrackColor: green, onChanged: _busy ? null : onChanged),
            ]),
          ),
          if (on) ...[
            Divider(height: 0.5, thickness: 0.5, color: sep, indent: 16),
            SizedBox(
              height: 46,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [
                  Text('Points', style: TextStyle(fontSize: 16, color: ink)),
                  const Spacer(),
                  Text(_asPrice(_pts(ctl)), style: TextStyle(fontSize: 14, color: grey, fontFeatures: tab)),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 84,
                    child: TextField(
                      key: fieldKey,
                      controller: ctl,
                      textAlign: TextAlign.right,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: const TextStyle(fontSize: 16, color: blue, fontWeight: FontWeight.w500, fontFeatures: tab),
                      decoration: const InputDecoration(isDense: true, border: InputBorder.none, filled: false, contentPadding: EdgeInsets.zero),
                    ),
                  ),
                ]),
              ),
            ),
          ],
        ]);

    return SafeArea(
      child: Padding(
        key: const Key('trailing-sheet'),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Text('Trailing Stop / Breakeven', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ink))),
          const SizedBox(height: 3),
          Center(
            child: Text(
                '${p.side == 'BUY' ? 'buy' : 'sell'} ${p.volume.toStringAsFixed(2)} at ${p.openPrice.toStringAsFixed(widget.digits)}'
                '${p.slPrice == null ? '' : '  ·  SL ${p.slPrice!.toStringAsFixed(widget.digits)}'}',
                style: TextStyle(fontSize: 13, color: grey, fontFeatures: tab)),
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ColoredBox(
              color: card,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                setting(
                  switchKey: const Key('trailing-switch'),
                  fieldKey: const Key('trailing-points'),
                  title: 'Trailing Stop',
                  help: 'When the position is this many points in profit, the Stop Loss follows the price at this distance.',
                  on: _trail,
                  onChanged: (v) => setState(() => _trail = v),
                  ctl: _trailPts,
                ),
                Divider(height: 0.5, thickness: 0.5, color: sep, indent: 16),
                setting(
                  switchKey: const Key('breakeven-switch'),
                  fieldKey: const Key('breakeven-points'),
                  title: 'Breakeven',
                  help: 'When the position is this many points in profit, the Stop Loss moves to the open price.',
                  on: _be,
                  onChanged: (v) => setState(() => _be = v),
                  ctl: _bePts,
                ),
              ]),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, key: const Key('trailing-error'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 13.5, color: kIosSystemRed)),
          ],
          const SizedBox(height: 16),
          SizedBox(
            height: 50,
            child: FilledButton(
              key: const Key('trailing-save'),
              onPressed: _busy ? null : _save,
              style: FilledButton.styleFrom(backgroundColor: blue, shape: const StadiumBorder()),
              child: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('Save', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: Colors.white)),
            ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (iosGlass) return _iosBuild(context);
    final p = widget.position;
    final faint = Theme.of(context).hintColor;
    return SafeArea(
      child: Padding(
        key: const Key('trailing-sheet'),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Trailing stop / Break-even',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 2),
          Text('${p.side} ${p.volume.toStringAsFixed(2)} at ${p.openPrice.toStringAsFixed(widget.digits)}'
              '${p.slPrice == null ? '' : ' · SL ${p.slPrice!.toStringAsFixed(widget.digits)}'}',
              style: TextStyle(color: faint)),
          const SizedBox(height: 8),
          _row(
            switchKey: const Key('trailing-switch'),
            fieldKey: const Key('trailing-points'),
            title: iosText('Trailing Stop', 'Trailing stop'),
            help: iosText('When the position is this many points in profit, the Stop Loss follows the price at this distance.', 'When the trade is this many points in profit, the stop loss follows the price at this distance.'),
            on: _trail,
            onChanged: (v) => setState(() => _trail = v),
            ctl: _trailPts,
          ),
          _row(
            switchKey: const Key('breakeven-switch'),
            fieldKey: const Key('breakeven-points'),
            title: iosText('Breakeven', 'Break-even'),
            help: iosText('When the position is this many points in profit, the Stop Loss moves to the open price.', 'When the trade is this many points in profit, the stop loss moves to the open price.'),
            on: _be,
            onChanged: (v) => setState(() => _be = v),
            ctl: _bePts,
          ),
          if (_error != null) ...[
            Text(_error!, key: const Key('trailing-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 8),
          ],
          FilledButton(
            key: const Key('trailing-save'),
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Save'),
          ),
        ]),
      ),
    );
  }
}
