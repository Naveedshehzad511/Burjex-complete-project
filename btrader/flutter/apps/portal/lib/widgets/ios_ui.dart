import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ios_glass.dart';

/// Apple's own controls for the iPhone app: action sheet, alert, top banner, pull-down menu,
/// date wheel and swipe actions. Every helper here falls back to the current Material widget
/// off iOS ([iosGlass] false), so Android and the website do not change.
///
/// Look only: callers keep their own logic; a helper just returns which choice was made.

const Color kIosBlue = Color(0xFF007AFF);
const Color kIosRed = Color(0xFFFF3B30);
const Color kIosGreen = Color(0xFF34C759);
const Color kIosOrange = Color(0xFFFF9500);

/// Apple's look for a Cupertino popup: iOS blue (not the app's navy) and the iOS text style, which a
/// popup outside the page's Material does not get by itself.
Widget _iosLook(BuildContext context, Widget child) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final theme = CupertinoThemeData(brightness: dark ? Brightness.dark : Brightness.light, primaryColor: kIosBlue);
  return CupertinoTheme(
    data: theme,
    child: Builder(
      builder: (c) => DefaultTextStyle(style: CupertinoTheme.of(c).textTheme.textStyle, child: child),
    ),
  );
}

// ── Action sheet ────────────────────────────────────────────────────────────

/// One choice in [showIosActionSheet].
class IosSheetAction {
  const IosSheetAction(this.label, this.onTap, {this.destructive = false, this.key, this.icon});
  final String label;
  final VoidCallback onTap;
  final bool destructive;
  final Key? key;

  /// Shown only by the Material fallback (a ListTile icon).
  final IconData? icon;
}

/// iPhone: Apple's action sheet from the bottom (options, then a separate Cancel).
/// Elsewhere: the Material bottom sheet with a title and one ListTile per action.
/// An action closes the sheet first, then runs.
Future<void> showIosActionSheet(
  BuildContext context, {
  String? title,
  String? message,
  required List<IosSheetAction> actions,
}) {
  if (!iosGlass) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (title != null) ...[
            ListTile(
              title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: message == null ? null : Text(message),
            ),
            const Divider(height: 1),
          ],
          for (final a in actions)
            ListTile(
              key: a.key,
              leading: a.icon == null ? null : Icon(a.icon, color: a.destructive ? const Color(0xFFE5484D) : null),
              title: Text(a.label, style: a.destructive ? const TextStyle(color: Color(0xFFE5484D)) : null),
              onTap: () {
                Navigator.pop(ctx);
                a.onTap();
              },
            ),
        ]),
      ),
    );
  }
  HapticFeedback.selectionClick();
  return showCupertinoModalPopup<void>(
    context: context,
    builder: (ctx) => _iosLook(ctx, CupertinoActionSheet(
      title: title == null ? null : Text(title, style: const TextStyle(fontWeight: _kIosCardTitle)),
      message: message == null ? null : Text(message, style: const TextStyle(fontWeight: _kIosCardText)),
      actions: [
        for (final a in actions)
          CupertinoActionSheetAction(
            key: a.key,
            isDestructiveAction: a.destructive,
            onPressed: () {
              Navigator.pop(ctx);
              a.onTap();
            },
            child: Text(a.label, style: const TextStyle(fontWeight: _kIosCardText)),
          ),
      ],
      cancelButton: CupertinoActionSheetAction(
        key: const ValueKey('ios-sheet-cancel'),
        isDefaultAction: true,
        onPressed: () => Navigator.pop(ctx),
        child: const Text('Cancel', style: TextStyle(fontWeight: _kIosCardDefault)),
      ),
    )),
  );
}

/// iPhone alert / action-sheet text, one step heavier than Apple's default (400) so it reads firmly
/// on the frosted card; the default (bold) choice stays a step above the rest.
const _kIosCardText = FontWeight.w500;
const _kIosCardDefault = FontWeight.w600;
const _kIosCardTitle = FontWeight.w600;

// ── Alert ───────────────────────────────────────────────────────────────────

/// A yes/no question. True only when [confirm] was tapped.
/// iPhone: Apple's alert (Cancel left, the action right, red when [destructive]).
/// Elsewhere: the Material AlertDialog.
Future<bool> showIosConfirm(
  BuildContext context, {
  required String title,
  String? message,
  required String confirm,
  String cancel = 'Cancel',
  bool destructive = false,
}) async {
  if (!iosGlass) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: message == null ? null : Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancel)),
          FilledButton(
            key: const ValueKey('ios-confirm-ok'),
            style: destructive ? FilledButton.styleFrom(backgroundColor: const Color(0xFFE5484D)) : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    return ok == true;
  }
  final ok = await showCupertinoDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _iosLook(ctx, CupertinoAlertDialog(
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      content: message == null ? null : Text(message, style: const TextStyle(fontWeight: _kIosCardText)),
      actions: [
        CupertinoDialogAction(
            key: const ValueKey('ios-confirm-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(cancel, style: const TextStyle(fontWeight: _kIosCardText))),
        CupertinoDialogAction(
          key: const ValueKey('ios-confirm-ok'),
          isDestructiveAction: destructive,
          isDefaultAction: !destructive,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirm, style: TextStyle(fontWeight: destructive ? _kIosCardText : _kIosCardDefault)),
        ),
      ],
    )),
  );
  return ok == true;
}

// ── Banner (in place of a SnackBar) ─────────────────────────────────────────

enum NoticeKind { info, success, error, alert }

/// A short message after an action.
/// iPhone: a rounded banner that drops in at the top like a notification (tap or swipe up to
/// hide; it goes by itself after a few seconds). Elsewhere: the usual SnackBar.
///
/// Take it before an `await` (like a ScaffoldMessenger): `final notice = Notice.of(context);`.
class Notice {
  Notice._(this._messenger, this._overlay);

  factory Notice.of(BuildContext context) => Notice._(
        ScaffoldMessenger.maybeOf(context),
        iosGlass ? Overlay.maybeOf(context, rootOverlay: true) : null,
      );

  final ScaffoldMessengerState? _messenger;
  final OverlayState? _overlay;

  void show(String text, {String? subtitle, NoticeKind kind = NoticeKind.info}) {
    final o = _overlay;
    if (iosGlass && o != null && o.mounted) {
      IosBanner.show(o, text, subtitle: subtitle, kind: kind);
      return;
    }
    _messenger?.showSnackBar(SnackBar(content: Text(subtitle == null ? text : '$text — $subtitle')));
  }
}

/// The iPhone banner itself (see [Notice]). One at a time: a new one replaces the old.
class IosBanner {
  static OverlayEntry? _current;
  static Timer? _timer;

  static void show(OverlayState overlay, String title, {String? subtitle, NoticeKind kind = NoticeKind.info}) {
    hide();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (ctx) => _BannerView(
        key: const ValueKey('ios-banner'),
        title: title,
        subtitle: subtitle,
        kind: kind,
        onDismiss: () {
          if (_current == entry) hide();
        },
      ),
    );
    _current = entry;
    overlay.insert(entry);
    HapticFeedback.lightImpact();
    _timer = Timer(const Duration(milliseconds: 3200), () {
      if (_current == entry) hide();
    });
  }

  static void hide() {
    _timer?.cancel();
    _timer = null;
    final e = _current;
    _current = null;
    if (e != null && e.mounted) e.remove();
  }
}

class _BannerView extends StatefulWidget {
  const _BannerView({super.key, required this.title, this.subtitle, required this.kind, required this.onDismiss});
  final String title;
  final String? subtitle;
  final NoticeKind kind;
  final VoidCallback onDismiss;

  @override
  State<_BannerView> createState() => _BannerViewState();
}

class _BannerViewState extends State<_BannerView> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 320))..forward();

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  (Color, IconData) get _badge => switch (widget.kind) {
        NoticeKind.success => (kIosGreen, Icons.check_rounded),
        NoticeKind.error => (kIosRed, Icons.priority_high_rounded),
        NoticeKind.alert => (kIosOrange, Icons.notifications_rounded),
        NoticeKind.info => (kIosBlue, Icons.info_outline_rounded),
      };

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (color, icon) = _badge;
    final top = MediaQuery.paddingOf(context).top + 6;
    return Positioned(
      left: 10,
      right: 10,
      top: top,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, -1.6), end: Offset.zero).animate(CurvedAnimation(parent: _a, curve: Curves.easeOutBack)),
        child: GestureDetector(
          onTap: widget.onDismiss,
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) < 0) widget.onDismiss();
          },
          child: Material(
            type: MaterialType.transparency,
            child: GlassSurface(
              radius: 20,
              padding: const EdgeInsets.fromLTRB(12, 11, 14, 11),
              child: Row(children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8)),
                  child: Icon(icon, color: Colors.white, size: 21),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(widget.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: dark ? Colors.white : Colors.black)),
                    if (widget.subtitle != null)
                      Text(widget.subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: dark ? Colors.white70 : const Color(0x993C3C43))),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Pull-down menu ──────────────────────────────────────────────────────────

/// One row of [showIosPullDown].
class IosMenuItem<T> {
  const IosMenuItem(this.value, this.label, {this.checked = false, this.trailing, this.key});
  final T value;
  final String label;
  final bool checked;
  final IconData? trailing;
  final Key? key;
}

/// iOS pull-down menu next to the widget of [anchor] (the button's context): a rounded, frosted
/// list with a ✓ on the chosen row. Returns the picked value, or null if dismissed.
/// Use only when [iosGlass]; elsewhere keep the PopupMenuButton.
Future<T?> showIosPullDown<T>(BuildContext anchor, List<IosMenuItem<T>> items) {
  final box = anchor.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(anchor, rootOverlay: true).context.findRenderObject() as RenderBox?;
  final rect = (box != null && overlay != null)
      ? box.localToGlobal(Offset.zero, ancestor: overlay) & box.size
      : Rect.zero;
  HapticFeedback.selectionClick();
  return showGeneralDialog<T>(
    context: anchor,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: 0.06),
    transitionDuration: const Duration(milliseconds: 200),
    transitionBuilder: (_, a, __, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(
        alignment: Alignment.topCenter,
        scale: Tween(begin: 0.85, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
        child: child,
      ),
    ),
    pageBuilder: (ctx, _, __) {
      final size = MediaQuery.sizeOf(ctx);
      const w = 250.0;
      final left = (rect.center.dx - w / 2).clamp(8.0, size.width - w - 8);
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      final ink = dark ? Colors.white : Colors.black;
      final line = dark ? Colors.white24 : const Color(0x4A3C3C43);
      return Stack(children: [
        Positioned(
          left: left,
          top: rect.bottom + 4,
          width: w,
          child: Material(
            type: MaterialType.transparency,
            child: GlassSurface(
              radius: 14,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < items.length; i++)
                  InkWell(
                    key: items[i].key,
                    onTap: () => Navigator.pop(ctx, items[i].value),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        border: i == items.length - 1 ? null : Border(bottom: BorderSide(color: line, width: 0.5)),
                      ),
                      child: Row(children: [
                        SizedBox(width: 24, child: items[i].checked ? Icon(Icons.check_rounded, size: 18, color: ink) : null),
                        Expanded(child: Text(items[i].label, style: TextStyle(fontSize: 17, color: ink))),
                        if (items[i].trailing != null) Icon(items[i].trailing, size: 18, color: ink.withValues(alpha: 0.6)),
                      ]),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ]);
    },
  );
}

// ── Date range wheel ────────────────────────────────────────────────────────

/// iPhone: a bottom sheet with "From | To" and Apple's date wheel. Returns the range, or null
/// on Cancel. Use only when [iosGlass]; elsewhere keep showDateRangePicker.
Future<DateTimeRange?> showIosDateRange(
  BuildContext context, {
  required DateTime first,
  required DateTime last,
  DateTimeRange? initial,
  String title = 'Custom Period',
}) {
  return showCupertinoModalPopup<DateTimeRange>(
    context: context,
    builder: (ctx) => _iosLook(ctx, _DateRangeSheet(first: first, last: last, initial: initial, title: title)),
  );
}

class _DateRangeSheet extends StatefulWidget {
  const _DateRangeSheet({required this.first, required this.last, this.initial, required this.title});
  final DateTime first, last;
  final DateTimeRange? initial;
  final String title;

  @override
  State<_DateRangeSheet> createState() => _DateRangeSheetState();
}

class _DateRangeSheetState extends State<_DateRangeSheet> {
  late DateTime _from = _clamp(widget.initial?.start ?? widget.last.subtract(const Duration(days: 30)));
  late DateTime _to = _clamp(widget.initial?.end ?? widget.last);
  int _side = 0; // 0 = From, 1 = To

  DateTime _clamp(DateTime d) {
    final day = DateTime(d.year, d.month, d.day);
    final lo = DateTime(widget.first.year, widget.first.month, widget.first.day);
    final hi = DateTime(widget.last.year, widget.last.month, widget.last.day);
    return day.isBefore(lo) ? lo : (day.isAfter(hi) ? hi : day);
  }

  String _fmt(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day.toString().padLeft(2, '0')} ${m[d.month - 1]} ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final bg = CupertinoColors.systemGroupedBackground.resolveFrom(context);
    final lo = DateTime(widget.first.year, widget.first.month, widget.first.day);
    final hi = DateTime(widget.last.year, widget.last.month, widget.last.day);
    return Container(
      decoration: BoxDecoration(color: bg, borderRadius: const BorderRadius.vertical(top: Radius.circular(12))),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            CupertinoButton(key: const ValueKey('ios-range-cancel'), onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            Expanded(
              child: Text(widget.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: CupertinoColors.label.resolveFrom(context))),
            ),
            CupertinoButton(
              key: const ValueKey('ios-range-done'),
              onPressed: () {
                final a = _from.isAfter(_to) ? _to : _from;
                final b = _from.isAfter(_to) ? _from : _to;
                Navigator.pop(context, DateTimeRange(start: a, end: b));
              },
              child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SizedBox(
              width: double.infinity,
              child: CupertinoSlidingSegmentedControl<int>(
                groupValue: _side,
                onValueChanged: (v) => setState(() => _side = v ?? 0),
                children: {
                  0: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('From  ${_fmt(_from)}')),
                  1: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('To  ${_fmt(_to)}')),
                },
              ),
            ),
          ),
          SizedBox(
            height: 216,
            child: CupertinoDatePicker(
              key: ValueKey('ios-range-wheel-$_side'),
              mode: CupertinoDatePickerMode.date,
              dateOrder: DatePickerDateOrder.dmy,
              minimumDate: lo,
              maximumDate: hi,
              initialDateTime: _side == 0 ? _from : _to,
              onDateTimeChanged: (d) => setState(() => _side == 0 ? _from = _clamp(d) : _to = _clamp(d)),
            ),
          ),
        ]),
      ),
    );
  }
}

// ── Segmented control ───────────────────────────────────────────────────────

/// Apple's segmented control, full width, for 2–3 tabs on iPhone.
class IosSegmented<T extends Object> extends StatelessWidget {
  const IosSegmented({super.key, required this.value, required this.items, required this.onChanged});
  final T value;
  final Map<T, String> items;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: CupertinoSlidingSegmentedControl<T>(
        groupValue: value,
        onValueChanged: (v) {
          if (v == null || v == value) return;
          HapticFeedback.selectionClick();
          onChanged(v);
        },
        children: {
          for (final e in items.entries)
            e.key: Padding(
              key: ValueKey('ios-seg-${e.value}'),
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(e.value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ),
        },
      ),
    );
  }
}

// ── Swipe actions ───────────────────────────────────────────────────────────

/// One button behind a swiped row.
class IosSwipeAction {
  const IosSwipeAction(this.label, this.color, this.onTap, {this.key});
  final String label;
  final Color color;
  final VoidCallback onTap;
  final Key? key;
}

/// iOS Mail-style row: swipe left to show buttons on the right; tap one, tap the row or swipe
/// back to close. Only one row is open at a time.
class IosSwipeRow extends StatefulWidget {
  const IosSwipeRow({super.key, required this.child, required this.actions, this.buttonWidth = 84});
  final Widget child;
  final List<IosSwipeAction> actions;
  final double buttonWidth;

  @override
  State<IosSwipeRow> createState() => _IosSwipeRowState();
}

class _IosSwipeRowState extends State<IosSwipeRow> with SingleTickerProviderStateMixin {
  static _IosSwipeRowState? _open;
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  double get _max => widget.buttonWidth * widget.actions.length;

  @override
  void dispose() {
    if (_open == this) _open = null;
    _c.dispose();
    super.dispose();
  }

  void close() {
    _c.animateTo(0, curve: Curves.easeOut);
    if (_open == this) _open = null;
  }

  void _openUp() {
    if (_open != null && _open != this) _open!.close();
    _open = this;
    _c.animateTo(1, curve: Curves.easeOut);
    HapticFeedback.selectionClick();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) {
        if (_open != null && _open != this) _open!.close();
      },
      onHorizontalDragUpdate: (d) => _c.value = (_c.value - d.delta.dx / _max).clamp(0.0, 1.0),
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v < -300 || (v <= 300 && _c.value > 0.45)) {
          _openUp();
        } else {
          close();
        }
      },
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final dx = -_c.value * _max;
          return Stack(children: [
            if (_c.value > 0)
              Positioned.fill(
                child: Row(children: [
                  const Spacer(),
                  SizedBox(
                    width: -dx,
                    child: Row(children: [
                      for (final a in widget.actions)
                        Expanded(
                          child: GestureDetector(
                            key: a.key,
                            onTap: () {
                              close();
                              a.onTap();
                            },
                            child: Container(
                              color: a.color,
                              alignment: Alignment.center,
                              child: Text(a.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.clip,
                                  softWrap: false,
                                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w500)),
                            ),
                          ),
                        ),
                    ]),
                  ),
                ]),
              ),
            Transform.translate(
              offset: Offset(dx, 0),
              child: _c.value > 0
                  ? GestureDetector(behavior: HitTestBehavior.opaque, onTap: close, child: AbsorbPointer(child: child))
                  : child,
            ),
          ]);
        },
        child: ColoredBox(color: Theme.of(context).scaffoldBackgroundColor, child: widget.child),
      ),
    );
  }
}
