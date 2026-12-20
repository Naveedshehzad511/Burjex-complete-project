import 'dart:async';

import 'package:btrader_core/btrader_core.dart';
import 'package:dio/dio.dart';
import '../widgets/ios_glass.dart';

/// How long an order may go unanswered before the app settles it with the server.
const kOrderAnswerTimeout = Duration(seconds: 10);

/// The final word on one order.
sealed class OrderOutcome {
  const OrderOutcome();
}

/// The server placed it (filled, or a working order). [res] has the same shape as the order reply
/// (`accepted`, `orderId`, `positionId`, `fillPrice`, ...).
class OrderPlaced extends OrderOutcome {
  const OrderPlaced(this.res, {this.late = false});
  final Map<String, dynamic> res;

  /// True when the answer came from the settle step, after the time limit.
  final bool late;
}

/// It was NOT placed, and never will be: the server refused it, or it was settled as cancelled.
class OrderNotPlaced extends OrderOutcome {
  const OrderNotPlaced(this.reason, {this.timedOut = false});
  final String reason;

  /// Cancelled because no answer came in time (rather than refused for a reason).
  final bool timedOut;
}

/// The server could not be reached even to settle it. The app must not call it failed: the order
/// may have gone through. The positions list will show it either way.
class OrderUnconfirmed extends OrderOutcome {
  const OrderUnconfirmed();
}

typedef PostJson = Future<dynamic> Function(String path, Map<String, dynamic> body);

/// Places [req] so that the app's message is always true:
///
/// * answered in [timeout] → that answer;
/// * refused by the server (an HTTP 4xx) → not placed;
/// * no answer in [timeout], a dropped connection, or a server error (5xx: it may or may not have
///   gone through) → the order is settled under the same `clientOrderId` (`POST /orders/abandon`).
///   The server returns the order if it was placed, else records it as rejected so the original
///   request can never execute afterwards. Only then is "not placed" shown.
///
/// [onSlow] runs once when the time limit passes (to show "Checking your order…").
Future<OrderOutcome> submitOrder(
  PostJson post,
  PlaceOrderRequest req, {
  Duration timeout = kOrderAnswerTimeout,
  Duration settleGap = const Duration(seconds: 2),
  Duration settleFor = const Duration(seconds: 60),
  void Function()? onSlow,
}) async {
  // One id for the order AND its settlement.
  final body = req.toJson();
  final cid = body['clientOrderId'] as String;
  try {
    final res = await post('/orders', body).timeout(timeout);
    return _fromReply(res);
  } on DioException catch (e) {
    final status = e.response?.statusCode;
    if (status != null && status >= 400 && status < 500) {
      return OrderNotPlaced(errorMessage(e));
    }
    // No reply / 5xx: unknown - settle below.
  } on TimeoutException {
    // No answer in time - settle below.
  } catch (_) {
    // Anything else between us and the reply: unknown - settle below.
  }

  onSlow?.call();
  final settle = <String, dynamic>{
    'accountId': req.accountId,
    'clientOrderId': cid,
    'symbol': req.symbol,
    'side': req.side,
    'type': req.type.api,
    'volume': req.volume,
  };
  // Bounded both by time and by attempts (the attempt count also holds where the clock is faked).
  final until = DateTime.now().add(settleFor);
  final maxAttempts = (settleFor.inMilliseconds / settleGap.inMilliseconds).ceil().clamp(1, 1000);
  for (var attempt = 1;; attempt++) {
    try {
      final r = await post('/orders/abandon', settle).timeout(const Duration(seconds: 8));
      if (r is Map && r['found'] == true && r['order'] is Map) {
        final order = Map<String, dynamic>.from(r['order'] as Map);
        if (order['accepted'] == true) return OrderPlaced(order, late: true);
        return OrderNotPlaced(iosText('Request timed out — the order was cancelled.', 'No answer reached the app in time, so the order was cancelled.'), timedOut: true);
      }
      if (r is Map && r['found'] == false) {
        return OrderNotPlaced(iosText('Request timed out — the order was cancelled.', 'No answer reached the app in time, so the order was cancelled.'), timedOut: true);
      }
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      // A server without the settle route (404) cannot say what happened: never call it failed.
      if (status == 404 || status == 403 || status == 401) return const OrderUnconfirmed();
    } catch (_) {/* try again */}
    if (attempt >= maxAttempts || DateTime.now().add(settleGap).isAfter(until)) return const OrderUnconfirmed();
    await Future<void>.delayed(settleGap);
  }
}

OrderOutcome _fromReply(dynamic res) {
  if (res is Map && res['accepted'] == true) return OrderPlaced(Map<String, dynamic>.from(res));
  final reason = res is Map ? '${res['reason'] ?? ''}' : '';
  return OrderNotPlaced(reason.isEmpty ? iosText('Order rejected.', 'The order was rejected.') : reason);
}

/// The server's message from an error reply, or a generic one.
String errorMessage(Object e) {
  try {
    final d = (e as dynamic).response?.data;
    if (d is Map) {
      final m = d['message'] ?? (d['error'] is Map ? d['error']['message'] : d['error']);
      if (m is String && m.trim().isNotEmpty) return m;
    }
  } catch (_) {/* fall through */}
  return 'Please try again';
}
