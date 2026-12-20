import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/order_submit.dart' show errorMessage;
import '../state/price_alerts.dart';
import '../widgets/price_alert_sheet.dart';
import '../widgets/symbol_icon.dart';
import '../widgets/ios_glass.dart';

/// Quotes > 🔔: the account's price alerts. Active ones can be removed; triggered ones are shown with when and at
/// what price they fired. "+" picks a symbol and opens the alert sheet.
class PriceAlertsScreen extends ConsumerWidget {
  const PriceAlertsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = ref.watch(priceAlertsProvider);
    final symbols = ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[];
    final bySymbol = {for (final s in symbols) s.symbol: s};
    final faint = Theme.of(context).hintColor;

    return Scaffold(
      appBar: AppBar(
        title: Text(iosText('Price Alerts', 'Price alerts')),
        actions: [
          IconButton(
            key: const Key('alerts-add'),
            tooltip: iosText('New Alert', 'New alert'),
            icon: const Icon(Icons.add),
            onPressed: symbols.isEmpty ? null : () => _pickSymbol(context, symbols),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.refresh(priceAlertsProvider.future),
        child: alerts.when(
          loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          error: (e, _) => ListView(children: [
            const SizedBox(height: 80),
            Center(child: Text('Could not load your alerts', style: TextStyle(color: faint))),
            Center(child: TextButton(onPressed: () => ref.invalidate(priceAlertsProvider), child: const Text('Retry'))),
          ]),
          data: (list) {
            final active = [for (final a in list) if (a.isActive) a];
            final fired = [for (final a in list) if (!a.isActive) a];
            if (list.isEmpty) {
              return ListView(key: const Key('alerts-empty'), children: [
                const SizedBox(height: 80),
                const Icon(Icons.notifications_none_rounded, size: 48, color: kAlertLineColor),
                const SizedBox(height: 12),
                Center(child: Text('No price alerts yet', style: TextStyle(color: faint))),
                const SizedBox(height: 6),
                Center(
                  child: Text(iosText('Tap + or a symbol in Quotes > Price Alert', 'Tap + or a symbol in Quotes > Price alert'), style: TextStyle(color: faint, fontSize: 12)),
                ),
              ]);
            }
            Widget header(String t) => Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                  child: Text(t, style: TextStyle(color: faint, fontWeight: FontWeight.w600, fontSize: 12)),
                );
            return ListView(children: [
              if (active.isNotEmpty) header('ACTIVE'),
              for (final a in active) _AlertTile(alert: a, spec: bySymbol[a.symbol]),
              if (fired.isNotEmpty) header('TRIGGERED'),
              for (final a in fired) _AlertTile(alert: a, spec: bySymbol[a.symbol]),
            ]);
          },
        ),
      ),
    );
  }

  void _pickSymbol(BuildContext context, List<TradeSymbol> symbols) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.6,
          child: ListView(children: [
            for (final s in symbols)
              ListTile(
                leading: SymbolIcon(s.displaySymbol, klass: s.klass, size: 28),
                title: Text(s.displaySymbol),
                subtitle: s.description == null ? null : Text(s.description!),
                onTap: () {
                  Navigator.pop(ctx);
                  showPriceAlertSheet(context, s);
                },
              ),
          ]),
        ),
      ),
    );
  }
}

class _AlertTile extends ConsumerWidget {
  const _AlertTile({required this.alert, required this.spec});
  final PriceAlert alert;
  final TradeSymbol? spec;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = alert;
    final digits = spec?.digits ?? 5;
    final name = spec?.displaySymbol ?? a.symbol;
    final faint = Theme.of(context).hintColor;
    final when = a.triggeredAt;
    final sub = a.isActive
        ? (a.note ?? 'Waiting')
        : 'Reached ${a.triggeredPrice?.toStringAsFixed(digits) ?? ''}'
            '${when == null ? '' : ' · ${dateTime(when)}'}${a.note == null ? '' : ' · ${a.note}'}';
    return ListTile(
      key: Key('alert-${a.id}'),
      leading: Icon(
        a.isActive ? Icons.notifications_active_outlined : Icons.notifications_off_outlined,
        color: a.isActive ? kAlertLineColor : faint,
      ),
      title: Text('$name  ${a.condition(digits)}',
          style: TextStyle(fontWeight: FontWeight.w600, color: a.isActive ? null : faint)),
      subtitle: Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: a.isActive
          ? IconButton(
              key: Key('alert-remove-${a.id}'),
              tooltip: 'Remove',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                final messenger = ScaffoldMessenger.maybeOf(context);
                try {
                  await cancelPriceAlert(ref, a.id);
                } catch (e) {
                  messenger?.showSnackBar(SnackBar(content: Text(errorMessage(e))));
                }
              },
            )
          : null,
    );
  }
}
