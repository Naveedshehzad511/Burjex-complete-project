import 'package:btrader_core/btrader_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Client sentiment per canonical symbol: % of open volume that is long across the broker's live accounts
/// (`GET /market/sentiment`, refreshed by the server once a minute; only symbols held by at least 5 accounts).
/// Fetched when a chart opens. Nothing (an empty map) when the server has no such data or the call fails, so the
/// chart simply shows no sentiment line.
final sentimentProvider = FutureProvider.autoDispose<Map<String, int>>((ref) async {
  try {
    final body = await ref.watch(apiClientProvider).get('/market/sentiment');
    return parseSentiment(body);
  } catch (_) {
    return const {};
  }
});

Map<String, int> parseSentiment(Object? body) {
  final items = body is Map ? body['items'] : null;
  if (items is! List) return const {};
  final out = <String, int>{};
  for (final i in items) {
    if (i is! Map) continue;
    final s = i['symbol'], p = i['buyPct'];
    if (s is String && p is num && p >= 0 && p <= 100) out[s] = p.round();
  }
  return out;
}
