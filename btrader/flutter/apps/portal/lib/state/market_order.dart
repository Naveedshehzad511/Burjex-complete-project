import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/sound_service.dart';
import '../session/sessions.dart';
import '../widgets/ios_glass.dart';
import '../widgets/trade_result.dart';
import '../widgets/trade_toast.dart';
import 'order_submit.dart';
import 'pending_orders.dart';

/// A market order sent by the client's own tap ("Sell by Market" / "Buy by Market" in the Close Position window), the
/// same way the New Order screen sends one with One Click off: the same guards (live price, open market, investor
/// account), the same request through [submitOrder], and MT5's "Please wait…" then the deal or the refusal. Nothing
/// here retries or sends twice; an unknown outcome is settled by [submitOrder] exactly as on the New Order screen.
/// [slPrice] / [tpPrice] go with the order as on the New Order screen (null = none). True when the order was placed.
Future<bool> placeMarketOrder(
  BuildContext context,
  WidgetRef ref, {
  required String symbol,
  required String side,
  required double volume,
  double? slPrice,
  double? tpPrice,
}) async {
  final accountId = ref.read(activeAccountIdProvider);
  if (accountId == null) return false;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final tc = Theme.of(context).extension<TradeColors>()!;
  final q = ref.read(quotesProvider)[symbol];
  if (q == null || !ref.read(symbolFeedLiveProvider(symbol))) {
    SoundService.instance.error();
    messenger?.showSnackBar(SnackBar(content: Text(iosText('Off quotes — waiting for prices', 'No live price — trading paused until the feed updates'))));
    return false;
  }
  final block = orderBlockFor(ref.read, symbol);
  if (block != null) {
    SoundService.instance.error();
    messenger?.showSnackBar(SnackBar(content: Text(block)));
    return false;
  }
  if (ref.read(tradingSessionProvider).readonly) {
    ToastHost.show(iosText('Investor Account', 'Read-only account'), iosText('Connected with the investor password — trading is disabled.', 'Signed in with the investor password — trading is disabled.'), accent: tc.loss);
    return false;
  }
  TradeSymbol? spec;
  for (final s in ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[]) {
    if (s.symbol == symbol) {
      spec = s;
      break;
    }
  }
  final digits = spec?.digits ?? 5;
  final req = PlaceOrderRequest(
    accountId: accountId,
    symbol: symbol,
    side: side,
    type: OrderType.market,
    volume: volume,
    oneClick: false,
    price: side == 'BUY' ? q.ask : q.bid,
    slPrice: slPrice,
    tpPrice: tpPrice,
  );
  final result = showTradeResult(context);
  final api = ref.read(apiClientProvider);
  final accent = side == 'BUY' ? tc.buy : tc.sell;
  try {
    final outcome = await submitOrder(
      (path, body) => api.post(path, body),
      req,
      onSlow: () => ToastHost.show(iosText('Checking order…', 'Checking your order…'), iosText('Waiting for the server to confirm the order.', 'No answer yet — confirming with the server.'), accent: accent),
    );
    switch (outcome) {
      case OrderPlaced(:final res):
        SoundService.instance.orderPlaced('${res['orderId'] ?? ''}', res['positionId']?.toString());
        final shown = ref.read(openPositionsProvider.notifier).addConfirmedFill(
              res,
              accountId: accountId,
              symbol: symbol,
              digits: digits,
              side: side,
              volume: volume,
              slPrice: slPrice,
              tpPrice: tpPrice,
            );
        ref.read(accountsRefreshProvider).request();
        ref.read(positionsRefreshProvider).request();
        if (!shown) ref.read(pendingOrdersProvider.notifier).reload();
        final fill = res['fillPrice'];
        final fillD = fill is num ? fill.toDouble() : double.tryParse('${fill ?? ''}');
        result.done(TradeResultText(
          ticket: shortTicket('${res['positionId'] ?? res['orderId'] ?? ''}'),
          what: 'market ${side.toLowerCase()} ${volume.toStringAsFixed(2)}',
          buy: side == 'BUY',
          symbol: symbol,
          price: fillD?.toStringAsFixed(digits),
        ));
        return true;
      case OrderNotPlaced(:final reason, :final timedOut):
        SoundService.instance.error();
        result.failed('${timedOut ? iosText('Order not placed', 'Order failed — not placed') : 'Order rejected'}\n$reason');
        return false;
      case OrderUnconfirmed():
        result.dismiss();
        ref.read(positionsRefreshProvider).request();
        ref.read(pendingOrdersProvider.notifier).reload();
        ToastHost.show('Order not confirmed', iosText('No connection — check your positions before trading again.', 'Connection problem — check your positions before trading again.'), accent: tc.loss);
        return false;
    }
  } catch (_) {
    result.dismiss();
    rethrow;
  }
}
