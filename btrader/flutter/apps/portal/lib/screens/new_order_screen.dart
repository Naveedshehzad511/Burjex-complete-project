import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:btrader_core/btrader_core.dart';

import '../state/order_calc.dart';
import '../state/order_submit.dart';
import '../widgets/trade_result.dart';
import '../widgets/account_panel.dart';
import '../widgets/big_figure_price.dart';
import '../widgets/trade_toast.dart';
import '../services/sound_service.dart';
import '../session/sessions.dart';
import '../state/pending_orders.dart';
import '../widgets/ios_glass.dart';

/// Pull a human-readable message out of a Dio/API error (e.g. "market closed").
/// Order ticket supporting every order type plus one-click market execution.
class NewOrderScreen extends ConsumerStatefulWidget {
  const NewOrderScreen({super.key, this.symbol});
  final String? symbol;

  @override
  ConsumerState<NewOrderScreen> createState() => _NewOrderScreenState();
}

class _NewOrderScreenState extends ConsumerState<NewOrderScreen> {
  /// No quote, or this symbol's feed has been silent for [kFeedGrace] (judged on when updates
  /// arrived here, not on the server's timestamp vs this device's clock).
  bool _isStale(Tick? q) => q == null || !ref.read(symbolFeedLiveProvider(_symbol));

  late String _symbol;
  OrderType _type = OrderType.market;
  double _volume = 0.10;
  final _price = TextEditingController();
  final _sl = TextEditingController();
  final _tp = TextEditingController();
  late final TextEditingController _volCtrl = TextEditingController(text: _volume.toStringAsFixed(2));
  bool _oneClick = true;
  bool _busy = false;

  /// How the size is chosen: plain lots, a % of the balance at risk, or a money amount at risk.
  _SizeMode _sizeMode = _SizeMode.lots;
  final _risk = TextEditingController(text: '1');

  @override
  void initState() {
    super.initState();
    // Keep the last symbol the user was looking at (shared with the chart)
    // instead of defaulting to EURUSD.
    _symbol = widget.symbol ?? ref.read(chartSymbolProvider);
    // The risk figures follow what is typed.
    for (final c in [_price, _sl, _tp, _risk]) {
      c.addListener(_typed);
    }
  }

  void _typed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in [_price, _sl, _tp, _risk]) {
      c.removeListener(_typed);
    }
    _volCtrl.dispose();
    _risk.dispose();
    super.dispose();
  }

  /// Clamp + round the typed/stepped volume to the symbol's lot limits.
  void _setVolume(double v, TradeSymbol? spec) {
    final mn = spec?.minLot ?? 0.01, mx = spec?.maxLot ?? 100;
    final clamped = double.parse(v.clamp(mn, mx).toStringAsFixed(2));
    setState(() => _volume = clamped);
    _volCtrl.text = clamped.toStringAsFixed(2);
    _volCtrl.selection = TextSelection.collapsed(offset: _volCtrl.text.length);
  }

  @override
  void didUpdateWidget(covariant NewOrderScreen old) {
    super.didUpdateWidget(old);
    if (widget.symbol != null && widget.symbol != _symbol) {
      setState(() => _symbol = widget.symbol!);
    }
  }

  Future<void> _submit(String side) async {
    final accountId = ref.read(activeAccountIdProvider);
    if (accountId == null) return;
    final oneClick = _type == OrderType.market && _oneClick;
    final q = ref.read(quotesProvider)[_symbol];
    // Live-price guard: never send a market order on a missing/stale quote (the
    // server enforces this too, but block here so the user sees why).
    if (_type == OrderType.market && _isStale(q)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(iosText('Off quotes — waiting for prices', 'No live price — trading paused until the feed updates'))));
      return;
    }
    // Every order type (market and all pending kinds) needs an open market and a live price.
    final block = orderBlockFor(ref.read, _symbol);
    if (block != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(block)));
      return;
    }
    final tc = Theme.of(context).extension<TradeColors>()!;
    if (ref.read(tradingSessionProvider).readonly) {
      ToastHost.show(iosText('Investor Account', 'Read-only account'), iosText('Connected with the investor password — trading is disabled.', 'Signed in with the investor password — trading is disabled.'), accent: tc.loss);
      return;
    }
    final accent = side == 'BUY' ? tc.buy : tc.sell;
    final vol = _volume;
    final sym = _symbol;
    TradeSymbol? spec;
    for (final s in ref.read(symbolsProvider).valueOrNull ?? const <TradeSymbol>[]) {
      if (s.symbol == sym) {
        spec = s;
        break;
      }
    }
    final req = PlaceOrderRequest(
      accountId: accountId,
      symbol: _symbol,
      side: side,
      type: _type,
      volume: _volume,
      oneClick: oneClick,
      price: _type == OrderType.market
          ? (side == 'BUY' ? q?.ask : q?.bid)
          : double.tryParse(_price.text),
      stopPrice: _type.api.contains('STOP') ? double.tryParse(_price.text) : null,
      slPrice: double.tryParse(_sl.text),
      tpPrice: double.tryParse(_tp.text),
    );
    // One-click stays instant: don't disable the buttons, so the client can fire
    // multiple trades back-to-back. Each result shows a non-blocking toast.
    if (!oneClick) setState(() => _busy = true);
    // MT5: "Please wait… Order has been sent to server", then a tick and the deal ("… done"). One-click stays a toast.
    final result = oneClick ? null : showTradeResult(context);
    final digits = spec?.digits ?? 5;
    String? px(Object? v) {
      final d = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
      return d == null ? null : d.toStringAsFixed(digits);
    }
    try {
      final api = ref.read(apiClientProvider);
      final outcome = await submitOrder(
        (path, body) => api.post(path, body),
        req,
        onSlow: () => ToastHost.show(iosText('Checking order…', 'Checking your order…'), iosText('Waiting for the server to confirm the order.', 'No answer yet — confirming with the server.'), accent: accent),
      );
      switch (outcome) {
        case OrderPlaced(:final res):
          SoundService.instance.orderPlaced('${res['orderId'] ?? ''}', res['positionId']?.toString());
          // Show the trade the backend just confirmed, then reconcile once (coalesced across a
          // burst of one-click orders) instead of restarting a refetch per order.
          final shown = ref.read(openPositionsProvider.notifier).addConfirmedFill(
                res,
                accountId: accountId,
                symbol: sym,
                digits: spec?.digits ?? 5,
                side: side,
                volume: vol,
                slPrice: req.slPrice,
                tpPrice: req.tpPrice,
              );
          ref.read(accountsRefreshProvider).request();
          ref.read(positionsRefreshProvider).request();
          // A working order lands in the pending book; a market fill does not touch it.
          if (!shown) ref.read(pendingOrdersProvider.notifier).reload();
          if (result != null) {
            final market = _type == OrderType.market;
            result.done(TradeResultText(
              ticket: shortTicket('${res['positionId'] ?? res['orderId'] ?? ''}'),
              what: market
                  ? 'market ${side.toLowerCase()} ${vol.toStringAsFixed(2)}'
                  : '${_type.label.toLowerCase().startsWith(RegExp('buy|sell')) ? _type.label.toLowerCase() : '${side.toLowerCase()} ${_type.label.toLowerCase()}'} ${vol.toStringAsFixed(2)}',
              buy: side == 'BUY',
              symbol: sym,
              price: market ? px(res['fillPrice']) : px(req.stopPrice ?? req.price),
              result: market ? 'done' : 'placed',
            ));
          } else {
            ToastHost.show('$side $sym  ${vol.toStringAsFixed(2)}', 'Filled @ ${res['fillPrice'] ?? '—'}', accent: accent);
          }
        case OrderNotPlaced(:final reason, :final timedOut):
          SoundService.instance.error();
          if (result != null) {
            result.failed('${timedOut ? iosText('Order not placed', 'Order failed — not placed') : 'Order rejected'}\n$reason');
          } else {
            ToastHost.show(timedOut ? iosText('Order not placed', 'Order failed — not placed') : 'Order rejected', reason, accent: tc.loss);
          }
        case OrderUnconfirmed():
          result?.dismiss();
          ref.read(positionsRefreshProvider).request();
          ref.read(pendingOrdersProvider.notifier).reload();
          ToastHost.show('Order not confirmed', iosText('No connection — check your positions before trading again.', 'Connection problem — check your positions before trading again.'), accent: tc.loss);
      }
    } catch (_) {
      result?.dismiss();
      rethrow;
    } finally {
      if (mounted && !oneClick) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final symbols = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    final q = ref.watch(quotesProvider)[_symbol];
    TradeSymbol? spec;
    for (final s in symbols) {
      if (s.symbol == _symbol) {
        spec = s;
        break;
      }
    }
    final digits = spec?.digits ?? 5;
    final tc = Theme.of(context).extension<TradeColors>()!;
    final pending = _type != OrderType.market;
    final feedLive = ref.watch(symbolFeedLiveProvider(_symbol)); // rebuild when it flips
    final stale = q == null || !feedLive;
    final blockMarket = _type == OrderType.market && stale;

    return Scaffold(
      appBar: AppBar(title: Text(ref.watch(symbolNameProvider)(_symbol))),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        const AccountPanel(),
        const SizedBox(height: 12),
        // "Market closed" only when the broker stopped this symbol while others tick (not for a lost connection).
        if (stale && q != null && ref.watch(anyFeedLiveProvider))
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0x22E5484D),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0x55E5484D)),
            ),
            child: Row(children: [
              Icon(Icons.schedule_rounded, size: 16, color: Color(0xFFE5484D)),
              SizedBox(width: 8),
              Expanded(child: Text(iosText('Market closed', 'Market closed — trading resumes when the market opens.'),
                  style: TextStyle(fontSize: 12.5))),
            ]),
          ),
        Row(children: [
          _PriceTile(label: 'SELL', value: q?.bid, digits: digits, color: tc.sell),
          const SizedBox(width: 8),
          _PriceTile(label: 'BUY', value: q?.ask, digits: digits, color: tc.buy),
        ]),
        const SizedBox(height: 14),
        SizedBox(
          height: 36,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final t in OrderType.values)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(label: Text(t.label), selected: _type == t, onSelected: (_) => setState(() => _type = t)),
              ),
          ]),
        ),
        const SizedBox(height: 14),
        Text(iosText('Volume', 'Volume (lots)'), style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
        Row(children: [
          IconButton.filledTonal(onPressed: () => _setVolume(_volume - (spec?.lotStep ?? 0.01), spec), icon: const Icon(Icons.remove)),
          Expanded(child: TextField(
            controller: _volCtrl,
            textAlign: TextAlign.center,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
            decoration: const InputDecoration(isDense: true, border: InputBorder.none),
            onChanged: (v) { final d = double.tryParse(v); if (d != null) setState(() => _volume = d); },
            onEditingComplete: () { _setVolume(_volume, spec); FocusScope.of(context).unfocus(); },
          )),
          IconButton.filledTonal(onPressed: () => _setVolume(_volume + (spec?.lotStep ?? 0.01), spec), icon: const Icon(Icons.add)),
        ]),
        if (pending) ...[
          const SizedBox(height: 8),
          TextField(controller: _price, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Price / Stop')),
        ],
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: TextField(controller: _sl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Stop loss'))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: _tp, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Take profit'))),
        ]),
        const SizedBox(height: 10),
        _riskPanel(spec, q, pending),
        if (_type == OrderType.market)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _oneClick,
            onChanged: (v) => setState(() => _oneClick = v),
            title: Text(iosText('One Click Trading', 'One-click trading')),
            secondary: const Icon(Icons.bolt_rounded),
          ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _ActionButton(label: blockMarket ? 'SELL' : 'SELL ${_volume.toStringAsFixed(2)}', color: tc.sell, busy: _busy, enabled: !blockMarket, onTap: () => _submit('SELL'))),
          const SizedBox(width: 8),
          Expanded(child: _ActionButton(label: blockMarket ? 'BUY' : 'BUY ${_volume.toStringAsFixed(2)}', color: tc.buy, busy: _busy, enabled: !blockMarket, onTap: () => _submit('BUY'))),
        ]),
      ]),
    );
  }

  /// Risk calculator: margin, pip value, money at SL / TP and Risk:Reward for the order as typed, and in a
  /// "Risk %" / "Amount" mode the lot size whose stop-loss loss stays within that risk. Display only: it sets
  /// the volume field, and the order is still sent only by the client's own BUY / SELL tap.
  Widget _riskPanel(TradeSymbol? spec, Tick? q, bool pending) {
    final theme = Theme.of(context);
    final tc = theme.extension<TradeColors>()!;
    final hint = theme.hintColor;
    final acct = ref.watch(activeAccountProvider);
    final quotes = ref.watch(quotesProvider);
    final cur = acct?.currency ?? 'USD';
    double? fx;
    if (spec != null && acct != null) {
      fx = quoteToAccountFactor(spec.symbol, acct.currency, quotes) ??
          ((spec.quoteCurrency ?? '').toUpperCase() == acct.currency.toUpperCase() ? 1.0 : null);
    }
    final sl = double.tryParse(_sl.text.trim());
    final tp = double.tryParse(_tp.text.trim());
    // Entry: the typed price for a pending order, else the side's live price. The side is the one the stop loss
    // protects (below the price = BUY); without a stop loss the figures use the ask.
    String? side;
    double? entry;
    if (pending) {
      entry = double.tryParse(_price.text.trim());
      if (entry != null && sl != null && sl != entry) side = sl < entry ? 'BUY' : 'SELL';
    } else if (q != null) {
      if (sl != null) side = sideForStopLoss(sl: sl, bid: q.bid, ask: q.ask);
      entry = side == 'SELL' ? q.bid : q.ask;
    }
    if (side == null && sl == null && tp != null && entry != null) side = tp > entry ? 'BUY' : 'SELL';

    // Risk modes: the lots come from the risk and the stop loss.
    String? riskNote;
    double vol = _volume;
    if (_sizeMode != _SizeMode.lots) {
      final typed = double.tryParse(_risk.text.trim());
      final riskMoney = typed == null
          ? null
          : _sizeMode == _SizeMode.riskPct
              ? (acct == null ? null : acct.balance * typed / 100)
              : typed;
      if (riskMoney == null || riskMoney <= 0) {
        riskNote = _sizeMode == _SizeMode.riskPct ? 'Enter the % of your balance to risk.' : 'Enter the amount to risk.';
      } else if (sl == null || side == null) {
        riskNote = iosText('Set a Stop Loss — the volume is calculated from it.', 'Set a stop loss — the lot size is worked out from it.');
      } else if (spec == null || fx == null || entry == null) {
        riskNote = 'Waiting for the price…';
      } else {
        final r = lotsForRisk(
          risk: riskMoney,
          entry: entry,
          sl: sl,
          contractSize: spec.contractSize,
          fx: fx,
          minLot: spec.minLot,
          maxLot: spec.maxLot,
          lotStep: spec.lotStep,
        );
        if (r != null) {
          vol = r.lots;
          if (r.belowMinimum) riskNote = 'Below the minimum lot — ${r.lots.toStringAsFixed(2)} risks more than ${money(riskMoney)} $cur.';
          if ((vol - _volume).abs() > 1e-9) {
            // Fill the volume field with the result (after this frame; the order still waits for a tap).
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _sizeMode != _SizeMode.lots) _setVolume(vol, spec);
            });
          }
        }
      }
    }

    double? margin, pip, atSl, atTp, rr;
    if (spec != null && fx != null && entry != null && acct != null) {
      margin = orderMargin(
          volume: vol,
          price: entry,
          contractSize: spec.contractSize,
          marginRate: spec.marginRate,
          marginPercent: spec.marginPercent,
          leverage: acct.leverage,
          fx: fx);
      pip = pipValue(volume: vol, contractSize: spec.contractSize, pipSize: spec.pipSize, fx: fx);
      if (side != null) {
        if (sl != null) atSl = moneyAt(side: side, volume: vol, entry: entry, price: sl, contractSize: spec.contractSize, fx: fx);
        if (tp != null) atTp = moneyAt(side: side, volume: vol, entry: entry, price: tp, contractSize: spec.contractSize, fx: fx);
      }
      rr = rewardToRisk(entry: entry, sl: sl, tp: tp);
    }

    Widget fig(String k, String v, {Color? color, Key? key}) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(k, style: TextStyle(fontSize: 11, color: hint)),
            const SizedBox(height: 2),
            FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(v, key: key, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color))),
          ]),
        );
    String m(double? v) => v == null ? '—' : '${money(v)} $cur';
    String signed(double? v) => v == null ? '—' : '${v >= 0 ? '+' : '-'}${money(v.abs())}';

    return Container(
      key: const ValueKey('risk-panel'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 0, runSpacing: 4, children: [
          for (final (mode, label) in [(_SizeMode.lots, 'Lots'), (_SizeMode.riskPct, 'Risk %'), (_SizeMode.amount, 'Amount')])
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                key: ValueKey('size-${mode.name}'),
                label: Text(label),
                visualDensity: VisualDensity.compact,
                selected: _sizeMode == mode,
                onSelected: (_) => setState(() {
                  _sizeMode = mode;
                  if (mode == _SizeMode.riskPct) _risk.text = '1';
                  if (mode == _SizeMode.amount) _risk.text = acct == null ? '' : (acct.balance * 0.01).toStringAsFixed(0);
                }),
              ),
            ),
        ]),
        if (_sizeMode != _SizeMode.lots)
          TextField(
            key: const ValueKey('risk-input'),
            controller: _risk,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              isDense: true,
              labelText: _sizeMode == _SizeMode.riskPct ? iosText('Risk (% of Balance)', 'Risk (% of balance)') : iosText('Risk Amount', 'Risk amount'),
              suffixText: _sizeMode == _SizeMode.riskPct ? '%' : cur,
            ),
          ),
        if (_sizeMode == _SizeMode.riskPct && acct != null && double.tryParse(_risk.text.trim()) != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('= ${money(acct.balance * double.parse(_risk.text.trim()) / 100)} $cur of your balance',
                style: TextStyle(fontSize: 11.5, color: hint)),
          ),
        const SizedBox(height: 10),
        Row(children: [
          fig('Volume', vol.toStringAsFixed(2), key: const ValueKey('risk-volume')),
          fig('Margin', margin == null ? '—' : '≈ ${m(margin)}', key: const ValueKey('risk-margin')),
          fig(iosText('Pip Value', 'Pip value'), m(pip), key: const ValueKey('risk-pip')),
          fig('Risk : Reward', rr == null ? '—' : '1 : ${rr.toStringAsFixed(rr >= 10 ? 0 : 1)}',
              color: rr == null ? null : (rr >= 1 ? tc.profit : tc.loss)),
        ]),
        if (atSl != null || atTp != null) ...[
          const SizedBox(height: 8),
          Row(children: [
            fig(iosText('At Stop Loss', 'At stop loss'), signed(atSl), color: atSl == null ? null : (atSl < 0 ? tc.loss : tc.profit), key: const ValueKey('risk-at-sl')),
            fig(iosText('At Take Profit', 'At take profit'), signed(atTp), color: atTp == null ? null : (atTp < 0 ? tc.loss : tc.profit), key: const ValueKey('risk-at-tp')),
          ]),
        ],
        if (riskNote != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(riskNote, key: const ValueKey('risk-note'), style: TextStyle(fontSize: 12, color: hint)),
          ),
        if (spec != null && acct != null && fx == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('No conversion rate to $cur for this symbol yet.', style: TextStyle(fontSize: 12, color: hint)),
          ),
      ]),
    );
  }
}

enum _SizeMode { lots, riskPct, amount }

class _PriceTile extends StatelessWidget {
  const _PriceTile({required this.label, required this.value, required this.digits, required this.color});
  final String label;
  final double? value;
  final int digits;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withValues(alpha: 0.4))),
        child: Column(children: [
          Text(label, style: TextStyle(color: color, fontSize: 12)),
          value == null
              ? const Text('—', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w500))
              : BigFigurePrice(value: value!, digits: digits, color: color, baseSize: 18),
        ]),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.label, required this.color, required this.busy, required this.onTap, this.enabled = true});
  final String label;
  final Color color;
  final bool busy;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      onPressed: (busy || !enabled) ? null : onTap,
      style: FilledButton.styleFrom(backgroundColor: color, padding: const EdgeInsets.symmetric(vertical: 16)),
      child: Text(label, style: const TextStyle(fontWeight: FontWeight.w500)),
    );
  }
}
