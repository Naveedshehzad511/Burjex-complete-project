import 'dart:async';
import 'dart:convert';

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Home -> "News & Events" from the platform's own server (`GET /market/news`, `GET /market/calendar`).
///
/// The server reads TradingView once an hour and keeps a copy; the app shows the copy saved on this phone at once
/// (no loader on a revisit or a new launch) and fetches the server's copy quietly behind it. When the server has
/// no copy at all (older server, or TradingView unreachable from it) the section says so with [InfoFeed.unavailable]
/// and Home falls back to TradingView's own widget.

/// The news categories (the server's `market` values).
enum NewsMarket {
  all('All'),
  forex('Forex'),
  crypto('Crypto'),
  stocks('Stocks');

  const NewsMarket(this.label);
  final String label;
}

class NewsStory {
  const NewsStory({required this.id, required this.title, required this.published, required this.source, required this.url, this.symbols = const []});
  final String id;
  final String title;
  final DateTime published;
  final String source;
  final String url;
  final List<String> symbols;

  static NewsStory? tryParse(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], title = j['title'], url = j['url'], p = j['published'];
    if (id is! String || title is! String || url is! String || p is! num) return null;
    final u = Uri.tryParse(url);
    if (u == null || u.scheme != 'https' || u.host.isEmpty) return null; // only web addresses are ever opened
    return NewsStory(
      id: id,
      title: title,
      published: DateTime.fromMillisecondsSinceEpoch(p.toInt() * 1000, isUtc: true),
      source: j['source'] is String ? j['source'] as String : 'TradingView',
      url: url,
      symbols: [for (final s in (j['symbols'] is List ? j['symbols'] as List : const [])) if (s is String) s],
    );
  }

  Map<String, Object?> toJson() =>
      {'id': id, 'title': title, 'published': published.millisecondsSinceEpoch ~/ 1000, 'source': source, 'url': url, 'symbols': symbols};
}

class CalendarEvent {
  const CalendarEvent({
    required this.id,
    required this.title,
    required this.country,
    required this.currency,
    required this.date,
    required this.importance,
    this.actual,
    this.forecast,
    this.previous,
    this.period,
  });
  final String id;
  final String title;
  final String country;
  final String currency;
  final DateTime date;

  /// -1 low, 0 medium, 1 high.
  final int importance;
  final String? actual;
  final String? forecast;
  final String? previous;
  final String? period;

  static CalendarEvent? tryParse(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], title = j['title'], country = j['country'];
    final date = j['date'] is String ? DateTime.tryParse(j['date'] as String) : null;
    if (id is! String || title is! String || country is! String || date == null) return null;
    String? s(Object? v) => v is String && v.isNotEmpty ? v : null;
    return CalendarEvent(
      id: id,
      title: title,
      country: country,
      currency: s(j['currency']) ?? '',
      date: date.toUtc(),
      importance: j['importance'] is num ? (j['importance'] as num).toInt().clamp(-1, 1) : 0,
      actual: s(j['actual']),
      forecast: s(j['forecast']),
      previous: s(j['previous']),
      period: s(j['period']),
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'country': country,
        'currency': currency,
        'date': date.toIso8601String(),
        'importance': importance,
        'actual': actual,
        'forecast': forecast,
        'previous': previous,
        'period': period,
      };
}

/// One list on Home. [items] null = nothing to show yet (first ever load).
class InfoFeed<T> {
  const InfoFeed({this.items, this.unavailable = false});
  final List<T>? items;

  /// The server had nothing and nothing is saved on the phone: show TradingView's own widget instead.
  final bool unavailable;
}

List<T> _parseList<T>(Object? body, T? Function(Object?) parse) {
  final raw = body is Map ? body['items'] : null;
  if (raw is! List) return const [];
  return raw.map(parse).whereType<T>().toList();
}

/// Fetches one list, keeps it on the phone, and refreshes it every [_every] while Home is open.
class InfoFeedNotifier<T> extends StateNotifier<InfoFeed<T>> {
  InfoFeedNotifier(this._ref, {required this.path, this.query, required this.cacheKey, required this.parse, required this.encode})
      : super(InfoFeed<T>(items: _mem[cacheKey] as List<T>?)) {
    if (state.items == null) unawaited(_restore());
    unawaited(refresh());
    _timer = Timer.periodic(_every, (_) => refresh());
  }

  static const _every = Duration(minutes: 15);

  /// What this app session last showed, per list: coming back to Home shows it on the first frame.
  static final Map<String, List<Object?>> _mem = {};

  final Ref _ref;
  final String path;
  final Map<String, String>? query;
  final String cacheKey;
  final T? Function(Object?) parse;
  final Map<String, Object?> Function(T) encode;
  Timer? _timer;
  bool _busy = false;

  String get _prefsKey => 'bt_info|$cacheKey';

  Future<void> _restore() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw == null || !mounted || state.items != null) return;
      final items = _parseList<T>(jsonDecode(raw), parse);
      if (items.isNotEmpty) state = InfoFeed<T>(items: items);
    } catch (_) {/* nothing saved, or unreadable: wait for the server */}
  }

  Future<void> refresh() async {
    if (_busy) return;
    _busy = true;
    try {
      final body = await _ref.read(apiClientProvider).get(path, query: query);
      final items = _parseList<T>(body, parse);
      if (!mounted) return;
      if (items.isNotEmpty) {
        _mem[cacheKey] = items;
        state = InfoFeed<T>(items: items);
        try {
          await (await SharedPreferences.getInstance()).setString(_prefsKey, jsonEncode({'items': [for (final i in items) encode(i)]}));
        } catch (_) {/* best effort */}
      } else if (state.items == null) {
        // The server has no copy (yet): keep anything saved, otherwise fall back to the widget.
        await _restore();
        if (mounted && state.items == null) state = InfoFeed<T>(unavailable: true);
      }
    } catch (_) {
      // Offline / server unreachable: whatever is on screen stays; with nothing at all, fall back to the widget.
      if (!mounted) return;
      if (state.items == null) {
        await _restore();
        if (mounted && state.items == null) state = InfoFeed<T>(unavailable: true);
      }
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

final newsFeedProvider = StateNotifierProvider.autoDispose.family<InfoFeedNotifier<NewsStory>, InfoFeed<NewsStory>, NewsMarket>((ref, market) {
  ref.watch(authControllerProvider);
  // Kept while the app runs, so switching tabs back and forth never loads again.
  ref.keepAlive();
  return InfoFeedNotifier<NewsStory>(ref,
      path: '/market/news', query: {'market': market.name}, cacheKey: 'news_${market.name}', parse: NewsStory.tryParse, encode: (s) => s.toJson());
});

final calendarFeedProvider = StateNotifierProvider.autoDispose<InfoFeedNotifier<CalendarEvent>, InfoFeed<CalendarEvent>>((ref) {
  ref.watch(authControllerProvider);
  ref.keepAlive();
  return InfoFeedNotifier<CalendarEvent>(ref,
      path: '/market/calendar', cacheKey: 'calendar', parse: CalendarEvent.tryParse, encode: (e) => e.toJson());
});
