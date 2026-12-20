import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../main.dart' show kNavy;
import '../state/market_info.dart';
import 'economic_calendar.dart';
import 'market_news.dart';
import 'portal_ui.dart';
import 'package:btrader_core/btrader_core.dart';

/// Home -> "News & Events": the economic calendar and the headlines drawn by the app itself from the platform's own
/// copy (see `state/market_info.dart`). Nothing waits on TradingView, so the lists are on screen at once. With no
/// copy at all, each falls back to TradingView's own widget, as before.

const _kHigh = Color(0xFFDC2626);
const _kMedium = Color(0xFFF59E0B);
const _kLow = Color(0xFF94A3B8);

String _when(DateTime utc, DateTime now) {
  final d = now.difference(utc);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 24) return '${d.inHours}h ago';
  if (d.inDays < 7) return '${d.inDays}d ago';
  return DateFormat('d MMM').format(utc.toLocal());
}

String _dayLabel(DateTime local, DateTime nowLocal) {
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
  final diff = day.difference(today).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Tomorrow';
  if (diff == -1) return 'Yesterday';
  return DateFormat('EEE, d MMM').format(local);
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, {this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Text(text, style: TextStyle(fontSize: 18, fontWeight: appW800))),
        if (trailing != null) trailing!,
      ]);
}

/// "Source: TradingView" under each list.
class _Attribution extends StatelessWidget {
  const _Attribution();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8, left: 4),
        child: Text('Source: TradingView', style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
      );
}

class _MoreButton extends StatelessWidget {
  const _MoreButton({required this.expanded, required this.onTap});
  final bool expanded;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Center(
        child: TextButton(
          onPressed: onTap,
          child: Text(expanded ? 'Show less' : 'Show more', style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      );
}

class _ListSkeleton extends StatelessWidget {
  const _ListSkeleton({this.rows = 4});
  final int rows;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.07);
    Widget bar(double w, double h) => Container(width: w, height: h, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(6)));
    return InfoCard(
      child: Column(children: [
        for (var i = 0; i < rows; i++)
          Padding(
            padding: EdgeInsets.only(bottom: i == rows - 1 ? 0 : 16),
            child: Row(children: [
              bar(44, 30),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [bar(double.infinity, 12), const SizedBox(height: 6), bar(120, 10)])),
            ]),
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- calendar

/// Three bars, filled by impact: high = 3 red, medium = 2 amber, low = 1 grey.
class _ImpactBars extends StatelessWidget {
  const _ImpactBars(this.importance);
  final int importance;
  @override
  Widget build(BuildContext context) {
    final n = importance + 2; // -1..1 -> 1..3
    final color = importance >= 1 ? _kHigh : (importance == 0 ? _kMedium : _kLow);
    final off = Theme.of(context).dividerColor;
    return Semantics(
      label: importance >= 1 ? 'High impact' : (importance == 0 ? 'Medium impact' : 'Low impact'),
      child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < 3; i++)
          Container(
            width: 4,
            height: 6.0 + i * 3,
            margin: const EdgeInsets.only(right: 2),
            decoration: BoxDecoration(color: i < n ? color : off, borderRadius: BorderRadius.circular(1)),
          ),
      ]),
    );
  }
}

class _EventRow extends StatelessWidget {
  const _EventRow(this.e, {required this.now});
  final CalendarEvent e;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final past = e.date.isBefore(now);
    final local = e.date.toLocal();
    Widget fig(String label, String? v, {bool strong = false}) => Padding(
          padding: const EdgeInsets.only(right: 12),
          child: Text.rich(TextSpan(children: [
            TextSpan(text: '$label ', style: TextStyle(color: hint)),
            TextSpan(text: v ?? '—', style: TextStyle(fontWeight: strong ? appW800 : FontWeight.w600, color: theme.colorScheme.onSurface)),
          ])),
        );
    return Opacity(
      opacity: past && e.actual == null ? 0.6 : 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 48,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(DateFormat('HH:mm').format(local), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              _ImpactBars(e.importance),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            margin: const EdgeInsets.only(right: 10, top: 1),
            decoration: BoxDecoration(color: kNavy.withValues(alpha: theme.brightness == Brightness.dark ? 0.5 : 0.08), borderRadius: BorderRadius.circular(6)),
            child: Text(e.currency.isNotEmpty ? e.currency : e.country,
                style: TextStyle(fontSize: 11, fontWeight: appW800, color: theme.brightness == Brightness.dark ? Colors.white : kNavy)),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(e.period == null ? e.title : '${e.title} (${e.period})',
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.25)),
              const SizedBox(height: 5),
              DefaultTextStyle.merge(
                style: const TextStyle(fontSize: 11.5),
                child: Wrap(runSpacing: 2, children: [fig('Act', e.actual, strong: true), fig('Fcst', e.forecast), fig('Prev', e.previous)]),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Home, directly below the market movers: the week's economic calendar (Forex majors, Medium and High impact),
/// grouped by day, from today on. Yesterday's events are left out; today's past ones stay (with their actual).
class CalendarFeedSection extends ConsumerStatefulWidget {
  const CalendarFeedSection({super.key});
  @override
  ConsumerState<CalendarFeedSection> createState() => _CalendarFeedSectionState();
}

class _CalendarFeedSectionState extends ConsumerState<CalendarFeedSection> {
  bool _expanded = false;
  bool _highOnly = false;
  static const _collapsed = 6;

  @override
  Widget build(BuildContext context) {
    final feed = ref.watch(calendarFeedProvider);
    if (feed.unavailable) return const EconomicCalendarSection(); // no copy anywhere: TradingView's widget, as before

    final now = DateTime.now();
    final startOfToday = DateTime(now.year, now.month, now.day).toUtc();
    final all = (feed.items ?? const <CalendarEvent>[]).where((e) => !e.date.isBefore(startOfToday)).toList();
    final list = _highOnly ? all.where((e) => e.importance >= 1).toList() : all;

    // Start at the next events: today's ones from an hour ago, so the screen opens on what is coming.
    var first = list.indexWhere((e) => e.date.isAfter(now.toUtc().subtract(const Duration(hours: 1))));
    if (first < 0) first = list.isEmpty ? 0 : list.length - 1;
    final shown = _expanded ? list : list.skip(first).take(_collapsed).toList();

    final Widget body;
    if (feed.items == null) {
      body = const _ListSkeleton();
    } else if (list.isEmpty) {
      body = InfoCard(child: Text(_highOnly ? 'No high-impact events this week.' : 'No events this week.', style: TextStyle(color: Theme.of(context).hintColor)));
    } else {
      final rows = <Widget>[];
      String? day;
      for (final e in shown) {
        final label = _dayLabel(e.date.toLocal(), now);
        if (label != day) {
          if (day != null) rows.add(const Divider(height: 8));
          rows.add(Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 2),
            child: Text(label.toUpperCase(),
                style: TextStyle(fontSize: 11, letterSpacing: 0.8, fontWeight: appW800, color: Theme.of(context).hintColor)),
          ));
          day = label;
        }
        rows.add(_EventRow(e, now: now.toUtc()));
      }
      body = InfoCard(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ...rows,
          if (list.length > _collapsed) _MoreButton(expanded: _expanded, onTap: () => setState(() => _expanded = !_expanded)),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 22),
      _SectionTitle(
        'News & Events',
        trailing: _FilterChip(label: 'High impact', selected: _highOnly, onTap: () => setState(() => _highOnly = !_highOnly)),
      ),
      const SizedBox(height: 12),
      body,
      const _Attribution(),
    ]);
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? kNavy : Colors.transparent,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: selected ? kNavy : Theme.of(context).dividerColor),
            ),
            child: Text(label,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: selected ? Colors.white : Theme.of(context).colorScheme.onSurface)),
          ),
        ),
      );
}

// ---------------------------------------------------------------- news

class _StoryRow extends ConsumerWidget {
  const _StoryRow(this.s, {required this.now});
  final NewsStory s;
  final DateTime now;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hint = Theme.of(context).hintColor;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () async {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (!await ref.read(newsLinkLauncherProvider)(s.url)) {
          messenger?.showSnackBar(const SnackBar(content: Text('Could not open the article.')));
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${s.source}  ·  ${_when(s.published, now)}', style: TextStyle(fontSize: 11.5, color: hint, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(s.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, height: 1.3)),
          if (s.symbols.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(spacing: 6, children: [
              for (final sym in s.symbols)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(border: Border.all(color: Theme.of(context).dividerColor), borderRadius: BorderRadius.circular(6)),
                  child: Text(sym, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700)),
                ),
            ]),
          ],
        ]),
      ),
    );
  }
}

/// Home, last section: category tabs and the latest headlines. Tapping a story opens it in the browser.
class NewsFeedSection extends ConsumerStatefulWidget {
  const NewsFeedSection({super.key});
  @override
  ConsumerState<NewsFeedSection> createState() => _NewsFeedSectionState();
}

class _NewsFeedSectionState extends ConsumerState<NewsFeedSection> {
  NewsMarket _market = NewsMarket.all;
  bool _expanded = false;
  static const _collapsed = 6;

  @override
  Widget build(BuildContext context) {
    final feed = ref.watch(newsFeedProvider(_market));
    // The "All" list has no copy anywhere: TradingView's own widget, as before.
    if (feed.unavailable && _market == NewsMarket.all) return const MarketNewsSection();

    final now = DateTime.now().toUtc();
    final items = feed.items ?? const <NewsStory>[];
    final shown = _expanded ? items : items.take(_collapsed).toList();

    final Widget body;
    if (feed.items == null && !feed.unavailable) {
      body = const _ListSkeleton(rows: 5);
    } else if (items.isEmpty) {
      body = InfoCard(child: Text('No stories right now.', style: TextStyle(color: Theme.of(context).hintColor)));
    } else {
      body = InfoCard(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
        child: Column(children: [
          for (var i = 0; i < shown.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _StoryRow(shown[i], now: now),
          ],
          if (items.length > _collapsed) _MoreButton(expanded: _expanded, onTap: () => setState(() => _expanded = !_expanded)),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 22),
      const _SectionTitle('Market News'),
      const SizedBox(height: 10),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final m in NewsMarket.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _FilterChip(
                label: m.label,
                selected: m == _market,
                onTap: () => setState(() {
                  _market = m;
                  _expanded = false;
                }),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      body,
      const _Attribution(),
    ]);
  }
}
