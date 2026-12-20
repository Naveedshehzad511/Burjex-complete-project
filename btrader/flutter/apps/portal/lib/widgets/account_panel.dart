import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:btrader_core/btrader_core.dart';

import '../state/live_figures.dart';
import 'ios_glass.dart';

/// Resolves the active account merged with the latest live snapshot (if any).
final activeAccountProvider = Provider<Account?>((ref) {
  final accounts = ref.watch(accountsProvider).valueOrNull ?? const [];
  final id = ref.watch(activeAccountIdProvider);
  if (accounts.isEmpty) return null;
  final base = accounts.firstWhere((a) => a.id == id, orElse: () => accounts.first);
  final live = ref.watch(liveAccountProvider)[base.id];
  return live ?? base;
});

/// The active account's client symbol suffix (".s" / ".p" / ...), "" if none.
/// Display-only: append to a canonical symbol with [symbolDisplay].
final clientSuffixProvider = Provider<String>((ref) {
  final accounts = ref.watch(accountsProvider).valueOrNull ?? const [];
  final id = ref.watch(activeAccountIdProvider);
  if (accounts.isEmpty) return '';
  final base = accounts.firstWhere((a) => a.id == id, orElse: () => accounts.first);
  return base.symbolSuffix ?? '';
});

/// Append the active group's suffix to a canonical symbol name for display.
String symbolDisplay(String canonical, String suffix) => suffix.isEmpty ? canonical : '$canonical$suffix';

/// The name a canonical symbol has for the active account, the same one Quotes and Chart show: the group's mapped
/// client symbol ("BTCUSD.p") when it has one, else the group suffix, else the canonical name. Display-only: orders,
/// positions and the API keep the canonical symbol.
final symbolNameProvider = Provider<String Function(String)>((ref) {
  final suffix = ref.watch(clientSuffixProvider);
  final names = <String, String>{
    for (final s in ref.watch(symbolsProvider).valueOrNull ?? const <TradeSymbol>[])
      if (s.displaySymbol.isNotEmpty && s.displaySymbol != s.symbol) s.symbol: s.displaySymbol,
  };
  return (canonical) => names[canonical] ?? symbolDisplay(canonical, suffix);
});

/// MT5-style account summary: Balance, Equity, Margin, Free Margin, Margin Level, P/L.
class AccountPanel extends ConsumerWidget {
  const AccountPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = ref.watch(activeAccountProvider);
    final tc = Theme.of(context).extension<TradeColors>()!;
    if (a == null) return const SizedBox.shrink();

    // The one derivation every screen uses (tick-level P/L, equity, free margin): see [LiveFigures].
    final f = ref.watch(activeLiveFiguresProvider);
    final floating = f?.floating ?? a.floatingPL;
    final equity = f?.equity ?? (a.balance + a.credit + a.floatingPL);
    final freeMargin = f?.freeMargin ?? (equity - a.margin - a.reservedWithdraw);
    final reserved = f?.reserved ?? a.reservedWithdraw;
    final marginLevel = a.margin > 0 ? equity / a.margin * 100 : 0.0;
    final plColor = floating >= 0 ? tc.profit : tc.loss;

    Widget cell(String k, String v, {Color? color}) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(k, style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
            Text(v, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: color, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(children: [
          Row(children: [
            cell('Balance', money(f?.available ?? a.availableBalance)),
            cell('Equity', money(equity)),
            cell(iosText('Floating Profit', 'Floating P/L'), money(floating), color: plColor),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            cell('Margin', money(a.margin)),
            cell('Free margin', money(freeMargin)),
            cell(iosText('Margin Level', 'Margin level'), '${marginLevel.toStringAsFixed(0)}%'),
          ]),
          if (reserved > 0) ...[
            const SizedBox(height: 12),
            Row(children: [cell('Pending withdrawal', money(reserved)), const Spacer(), const Spacer()]),
          ],
        ]),
      ),
    );
  }
}
