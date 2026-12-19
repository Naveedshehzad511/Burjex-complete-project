import 'dart:async';

import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/state/order_submit.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _req = PlaceOrderRequest(accountId: 'a1', symbol: 'EURUSD', side: 'BUY', type: OrderType.market, volume: 0.1);

DioException _http(int status, [Object? data]) => DioException(
      requestOptions: RequestOptions(path: '/orders'),
      response: Response(requestOptions: RequestOptions(path: '/orders'), statusCode: status, data: data),
      type: DioExceptionType.badResponse,
    );

DioException _noConnection() =>
    DioException(requestOptions: RequestOptions(path: '/orders'), type: DioExceptionType.connectionError);

/// A fake gateway: [order] answers POST /orders, [settle] answers each POST /orders/abandon in turn.
class _Gw {
  _Gw({required this.order, List<Future<dynamic> Function()>? settle}) : settle = settle ?? [];
  final Future<dynamic> Function() order;
  final List<Future<dynamic> Function()> settle;
  final calls = <(String, Map<String, dynamic>)>[];

  Future<dynamic> post(String path, Map<String, dynamic> body) {
    calls.add((path, body));
    if (path == '/orders') return order();
    final i = calls.where((c) => c.$1 == '/orders/abandon').length - 1;
    return (i < settle.length ? settle[i] : settle.last)();
  }

  int get settles => calls.where((c) => c.$1 == '/orders/abandon').length;
}

Future<OrderOutcome> _run(_Gw gw, {void Function()? onSlow}) => submitOrder(
      gw.post,
      _req,
      timeout: const Duration(milliseconds: 60),
      settleGap: const Duration(milliseconds: 10),
      settleFor: const Duration(milliseconds: 250),
      onSlow: onSlow,
    );

void main() {
  test('answered in time and filled: placed, nothing settled', () async {
    final gw = _Gw(order: () async => {'accepted': true, 'orderId': 'o1', 'positionId': 'p1', 'fillPrice': 1.1});
    final r = await _run(gw);
    expect(r, isA<OrderPlaced>());
    expect((r as OrderPlaced).late, isFalse);
    expect(gw.settles, 0);
  });

  test('refused by the server (4xx): not placed, with its reason, nothing settled', () async {
    final gw = _Gw(order: () => Future.error(_http(400, {'message': 'market closed'})));
    final r = await _run(gw);
    expect(r, isA<OrderNotPlaced>());
    expect((r as OrderNotPlaced).reason, 'market closed');
    expect(r.timedOut, isFalse);
    expect(gw.settles, 0);
  });

  test('accepted:false reply: not placed', () async {
    final gw = _Gw(order: () async => {'accepted': false, 'reason': 'not enough margin'});
    final r = await _run(gw);
    expect((r as OrderNotPlaced).reason, 'not enough margin');
    expect(gw.settles, 0);
  });

  test('no answer in time, but it WAS placed: shown as placed, never as failed', () async {
    var slow = 0;
    final gw = _Gw(
      order: () => Completer<dynamic>().future, // never answers
      settle: [() async => {'found': true, 'order': {'accepted': true, 'orderId': 'o9', 'positionId': 'p9', 'fillPrice': 1.2}}],
    );
    final r = await _run(gw, onSlow: () => slow++);
    expect(r, isA<OrderPlaced>());
    expect((r as OrderPlaced).late, isTrue);
    expect(r.res['positionId'], 'p9');
    expect(slow, 1);
  });

  test('no answer in time and not placed: settled as cancelled, so it can never execute', () async {
    final gw = _Gw(order: () => Completer<dynamic>().future, settle: [() async => {'found': false, 'cancelled': true}]);
    final r = await _run(gw);
    expect(r, isA<OrderNotPlaced>());
    expect((r as OrderNotPlaced).timedOut, isTrue);
  });

  test('the settle step uses the SAME clientOrderId and the order details', () async {
    final gw = _Gw(order: () => Completer<dynamic>().future, settle: [() async => {'found': false}]);
    await _run(gw);
    final order = gw.calls.firstWhere((c) => c.$1 == '/orders').$2;
    final settle = gw.calls.firstWhere((c) => c.$1 == '/orders/abandon').$2;
    expect(order['clientOrderId'], isNotEmpty);
    expect(settle['clientOrderId'], order['clientOrderId']);
    expect(settle, containsPair('accountId', 'a1'));
    expect(settle, containsPair('symbol', 'EURUSD'));
    expect(settle, containsPair('side', 'BUY'));
    expect(settle, containsPair('type', 'MARKET'));
    expect(settle, containsPair('volume', 0.1));
  });

  test('a server error (5xx) or a dropped connection is not a "failed": it is settled', () async {
    for (final err in [_http(502), _noConnection()]) {
      final gw = _Gw(order: () => Future.error(err), settle: [() async => {'found': true, 'order': {'accepted': true, 'orderId': 'o2'}}]);
      final r = await _run(gw);
      expect(r, isA<OrderPlaced>(), reason: '$err');
      expect(gw.settles, 1);
    }
  });

  test('the settle step is retried until the server answers', () async {
    final gw = _Gw(order: () => Future.error(_noConnection()), settle: [
      () => Future.error(_noConnection()),
      () => Future.error(_http(503)),
      () async => {'found': false},
    ]);
    final r = await _run(gw);
    expect(r, isA<OrderNotPlaced>());
    expect(gw.settles, 3);
  });

  test('server never reachable: "not confirmed", never "failed"', () async {
    final gw = _Gw(order: () => Future.error(_noConnection()), settle: [() => Future.error(_noConnection())]);
    final r = await _run(gw);
    expect(r, isA<OrderUnconfirmed>());
    expect(gw.settles, greaterThan(1));
  });

  test('a server without the settle route (404): "not confirmed", never "failed"', () async {
    final gw = _Gw(order: () => Completer<dynamic>().future, settle: [() => Future.error(_http(404))]);
    expect(await _run(gw), isA<OrderUnconfirmed>());
  });

  test('a settled order that the server had rejected earlier stays not placed', () async {
    final gw = _Gw(order: () => Completer<dynamic>().future, settle: [() async => {'found': true, 'order': {'accepted': false, 'status': 'REJECTED'}}]);
    expect(await _run(gw), isA<OrderNotPlaced>());
  });
}
