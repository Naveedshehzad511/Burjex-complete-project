import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart' show Color;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/account_panel.dart' show activeAccountProvider;

/// The colour of an alert: its chart line and the Quotes bell.
const kAlertLineColor = Color(0xFFF5A623);

/// A client price alert: "tell me when EURUSD Bid goes above 1.09000". The server watches it and sends a push
/// (even with the app closed) once, then it is TRIGGERED. Alerts never place or change a trade.
class PriceAlert {
  const PriceAlert({
    required this.id,
    required this.symbol,
    required this.field,
    required this.op,
    required this.price,
    this.note,
    required this.status,
    this.createdAt,
    this.triggeredAt,
    this.triggeredPrice,
  });

  final String id;
  final String symbol;

  /// BID or ASK.
  final String field;

  /// ABOVE or BELOW.
  final String op;
  final double price;
  final String? note;

  /// ACTIVE, TRIGGERED or CANCELLED.
  final String status;
  final DateTime? createdAt;
  final DateTime? triggeredAt;
  final double? triggeredPrice;

  bool get isActive => status == 'ACTIVE';
  bool get isAsk => field == 'ASK';
  bool get isAbove => op == 'ABOVE';

  /// "Bid ≥ 1.09000" style condition, priced with [digits].
  String condition(int digits) => '${isAsk ? 'Ask' : 'Bid'} ${isAbove ? '≥' : '≤'} ${price.toStringAsFixed(digits)}';

  static PriceAlert? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], symbol = j['symbol'], price = j['price'];
    if (id is! String || symbol is! String || price is! num) return null;
    DateTime? at(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
    final tp = j['triggeredPrice'];
    final note = j['note'] is String ? (j['note'] as String).trim() : '';
    return PriceAlert(
      id: id,
      symbol: symbol,
      field: (j['field'] as String? ?? 'BID').toUpperCase(),
      op: (j['op'] as String? ?? 'ABOVE').toUpperCase(),
      price: price.toDouble(),
      note: note.isEmpty ? null : note,
      status: (j['status'] as String? ?? 'ACTIVE').toUpperCase(),
      createdAt: at(j['createdAt']),
      triggeredAt: at(j['triggeredAt']),
      triggeredPrice: tp is num ? tp.toDouble() : null,
    );
  }
}

List<PriceAlert> parsePriceAlerts(Object? body) {
  final list = body is List ? body : (body is Map && body['items'] is List ? body['items'] as List : const []);
  return list.map(PriceAlert.fromJson).whereType<PriceAlert>().toList();
}

/// ABOVE when the alert price is over the current price, BELOW when under; null when it equals it (it would
/// fire at once) or the price is not valid.
String? alertOpFor(double price, double? current) {
  if (!(price > 0)) return null;
  if (current == null || !(current > 0)) return null;
  if (price > current) return 'ABOVE';
  if (price < current) return 'BELOW';
  return null;
}

/// The active account's alerts (active first, then the 20 last triggered). Empty when there is no account or the
/// server has no alerts yet (an older server answers 404: no alerts rather than an error).
final priceAlertsProvider = FutureProvider<List<PriceAlert>>((ref) async {
  final accountId = ref.watch(activeAccountProvider.select((a) => a?.id));
  if (accountId == null) return const [];
  final body = await ref.watch(apiClientProvider).get('/alerts', query: {'accountId': accountId});
  return parsePriceAlerts(body);
});

/// Symbols that have at least one ACTIVE alert (the Quotes bell).
final alertedSymbolsProvider = Provider<Set<String>>((ref) {
  final list = ref.watch(priceAlertsProvider).valueOrNull ?? const [];
  return {for (final a in list) if (a.isActive) a.symbol};
});

/// Active alerts of one symbol (the chart's alert lines).
final symbolAlertsProvider = Provider.family<List<PriceAlert>, String>((ref, symbol) {
  final list = ref.watch(priceAlertsProvider).valueOrNull ?? const [];
  return [for (final a in list) if (a.isActive && a.symbol == symbol) a];
});

/// Creates an alert for the active account; refreshes the list. Throws the server's message on refusal.
Future<PriceAlert?> createPriceAlert(
  WidgetRef ref, {
  required String symbol,
  required String field,
  required String op,
  required double price,
  String? note,
}) async {
  final accountId = ref.read(activeAccountProvider)?.id;
  if (accountId == null) throw StateError('No trading account');
  final body = await ref.read(apiClientProvider).post('/alerts', {
    'accountId': accountId,
    'symbol': symbol,
    'field': field,
    'op': op,
    'price': price,
    if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
  });
  ref.invalidate(priceAlertsProvider);
  return PriceAlert.fromJson(body);
}

Future<void> cancelPriceAlert(WidgetRef ref, String id) async {
  await ref.read(apiClientProvider).delete('/alerts/$id');
  ref.invalidate(priceAlertsProvider);
}
