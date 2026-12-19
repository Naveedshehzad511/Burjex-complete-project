import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/market_info.dart';
import '../state/market_sessions.dart';

/// Home: which forex sessions are open now (on a 24-hour bar in the phone's own time), and the countdown to the
/// next high-impact event from the economic calendar the app already loads. Information only.
class MarketSessionsCard extends ConsumerStatefulWidget {
  const MarketSessionsCard({super.key, this.now});

  /// Fixed time for tests; null = the clock.
  final DateTime Function()? now;

  @override
  ConsumerState<MarketSessionsCard> createState() => _MarketSessionsCardState();
}

class _MarketSessionsCardState extends ConsumerState<MarketSessionsCard> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // The countdowns move by the minute; a 30 s beat keeps them right without busy redraws.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final now = (widget.now?.call() ?? DateTime.now()).toUtc();
    final weekend = forexWeekendAt(now);
    final open = [for (final s in kForexSessions) if (s.isOpenAt(now)) s.name];
    final local = now.toLocal();
    final dayStart = DateTime(local.year, local.month, local.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    const green = Color(0xFF0BB07B), blue = Color(0xFF1E6FD9);

    // Next high-impact event still ahead.
    CalendarEvent? next;
    for (final e in ref.watch(calendarFeedProvider).items ?? const <CalendarEvent>[]) {
      if (e.importance < 1 || !e.date.toUtc().isAfter(now)) continue;
      if (e.date.toUtc().difference(now) > const Duration(days: 7)) continue;
      if (next == null || e.date.isBefore(next.date)) next = e;
    }

    Widget sessionRow(ForexSession s) {
      final isOpen = s.isOpenAt(now);
      // The session's windows that fall on the phone's "today", clipped to it.
      final segs = <(double, double)>[];
      var t = dayStart.toUtc();
      for (var i = 0; i < 3; i++) {
        final (o, c) = s.windowAt(t);
        if (!o.toLocal().isBefore(dayEnd)) break;
        final a = o.toLocal().isBefore(dayStart) ? dayStart : o.toLocal();
        final b = c.toLocal().isAfter(dayEnd) ? dayEnd : c.toLocal();
        segs.add((a.difference(dayStart).inMinutes / 1440, b.difference(dayStart).inMinutes / 1440));
        t = c;
      }
      final (o, c) = s.windowAt(now);
      final status = weekend
          ? 'Closed'
          : isOpen
              ? '${shortDuration(c.difference(now))} left'
              : 'in ${shortDuration(o.difference(now))}';
      final color = isOpen ? (s.name == 'New York' ? blue : green) : theme.dividerColor;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(
            width: 72,
            child: Text(s.name,
                style: TextStyle(fontSize: 12.5, fontWeight: isOpen ? FontWeight.w700 : FontWeight.w400)),
          ),
          Expanded(
            child: LayoutBuilder(builder: (_, box) {
              final w = box.maxWidth;
              return SizedBox(
                height: 10,
                child: Stack(children: [
                  Positioned.fill(
                      child: DecoratedBox(
                          decoration: BoxDecoration(
                              color: theme.dividerColor.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(5)))),
                  for (final (a, b) in segs)
                    Positioned(
                      left: a * w,
                      width: ((b - a) * w).clamp(2.0, w),
                      top: 0,
                      bottom: 0,
                      child: DecoratedBox(
                          decoration: BoxDecoration(
                              color: isOpen ? color : color.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(5))),
                    ),
                ]),
              );
            }),
          ),
          SizedBox(
            width: 74,
            child: Text(status,
                key: ValueKey('session-${s.name}'),
                textAlign: TextAlign.end,
                style: TextStyle(fontSize: 11.5, color: isOpen ? green : hint, fontWeight: isOpen ? FontWeight.w600 : null)),
          ),
        ]),
      );
    }

    final nowFrac = local.difference(dayStart).inMinutes / 1440;
    return Container(
      key: const ValueKey('market-sessions'),
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [BoxShadow(color: Color(0x0D000000), blurRadius: 6, offset: Offset(0, 1))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('Market sessions', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: (weekend || open.isEmpty ? hint : green).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                weekend ? 'Weekend — closed' : (open.isEmpty ? 'Quiet hours' : '${open.join(' + ')} open'),
                key: const ValueKey('sessions-badge'),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: weekend || open.isEmpty ? hint : green),
              ),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Stack(children: [
          Column(children: [for (final s in kForexSessions) sessionRow(s)]),
          // "Now" on the phone's own clock, across the bars.
          Positioned.fill(
            left: 72,
            right: 74,
            child: LayoutBuilder(builder: (_, box) => Stack(children: [
                  Positioned(
                    left: (nowFrac * box.maxWidth).clamp(0.0, box.maxWidth - 2),
                    top: 0,
                    bottom: 0,
                    width: 2,
                    child: const ColoredBox(color: Color(0xFFE5484D)),
                  ),
                ])),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.only(left: 72, right: 74, top: 2),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            for (final h in const ['00', '06', '12', '18', '24']) Text(h, style: TextStyle(fontSize: 9.5, color: hint)),
          ]),
        ),
        if (next != null) ...[
          Divider(height: 18, color: theme.dividerColor.withValues(alpha: 0.4)),
          Row(key: const ValueKey('next-event'), children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: const Color(0x1AE5484D), borderRadius: BorderRadius.circular(5)),
              child: Text(next.currency.isNotEmpty ? next.currency : next.country,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFFE5484D))),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(next.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(width: 8),
            Text('in ${shortDuration(next.date.toUtc().difference(now))}',
                key: const ValueKey('next-event-in'),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFFE5484D))),
          ]),
        ],
      ]),
    );
  }
}
