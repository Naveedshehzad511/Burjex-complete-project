import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'screens/charts_screen.dart';
import 'screens/mt5_new_order_screen.dart';
import 'screens/new_order_screen.dart';
import 'widgets/ios_glass.dart';

/// Optional host bridge when BTrader screens are embedded outside GoRouter
/// (e.g. CRM MainShell). Standalone trader app leaves this null and uses routes.
class BTraderEmbedNav extends InheritedWidget {
  const BTraderEmbedNav({
    super.key,
    required this.openChart,
    required this.openTrade,
    required super.child,
  });

  final void Function(String symbol) openChart;
  final void Function(String symbol) openTrade;

  static BTraderEmbedNav? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<BTraderEmbedNav>();

  @override
  bool updateShouldNotify(BTraderEmbedNav old) =>
      openChart != old.openChart || openTrade != old.openTrade;
}

/// Web Trading Terminal: the chart fills the whole window (Market Watch, Toolbox and the side menu hidden).
final terminalMaximizedProvider = StateProvider<bool>((_) => false);

/// iPhone chart: the SL / TP edit bar is open, so the tab bar steps aside and the bar sits at the bottom (MT5).
final chartEditBarProvider = StateProvider<bool>((_) => false);

/// Set by the web Trading Terminal: inside it, New Order and Chart open in the terminal itself instead of
/// navigating away. Absent everywhere else, so nothing else changes.
class TerminalNav extends InheritedWidget {
  const TerminalNav({super.key, required this.openChart, required this.openTrade, required super.child});

  final void Function(String symbol) openChart;
  final void Function(String symbol) openTrade;

  static TerminalNav? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<TerminalNav>();

  @override
  bool updateShouldNotify(TerminalNav old) => openChart != old.openChart || openTrade != old.openTrade;
}

/// Routing helper: prefers the web terminal, then GoRouter (standalone), then embed bridge, then push.
class TraderNav {
  static void openTrade(BuildContext context, String symbol) {
    final term = TerminalNav.maybeOf(context);
    if (term != null) {
      term.openTrade(symbol);
      return;
    }
    // iPhone: MT5's New Order window (market order, Sell / Buy by Market). "Pending Order" in it opens the full
    // order screen as before.
    if (iosGlass) {
      final nav = Navigator.of(context, rootNavigator: true);
      nav.push(MaterialPageRoute<void>(
        builder: (_) => Mt5NewOrderScreen(symbol: symbol, onPendingOrder: (s) => _openFullOrder(nav.context, s)),
      ));
      return;
    }
    _openFullOrder(context, symbol);
  }

  /// The full order screen (market and pending orders), on the route each surface uses.
  static void _openFullOrder(BuildContext context, String symbol) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.go('/new-order?symbol=${Uri.encodeComponent(symbol)}');
      return;
    }
    final embed = BTraderEmbedNav.maybeOf(context);
    if (embed != null) {
      embed.openTrade(symbol);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => NewOrderScreen(symbol: symbol)),
    );
  }

  static void openChart(BuildContext context, String symbol) {
    final term = TerminalNav.maybeOf(context);
    if (term != null) {
      term.openChart(symbol);
      return;
    }
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      // The chart's data starts loading now, not after the Chart tab has been built.
      ProviderScope.containerOf(context, listen: false).read(chartWarmerProvider)(symbol);
      router.go('/chart?symbol=${Uri.encodeComponent(symbol)}');
      return;
    }
    final embed = BTraderEmbedNav.maybeOf(context);
    if (embed != null) {
      embed.openChart(symbol);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ChartsScreen(symbol: symbol)),
    );
  }

  static void openCharts(BuildContext context) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.go('/chart');
      return;
    }
    final embed = BTraderEmbedNav.maybeOf(context);
    if (embed != null) {
      embed.openChart('');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ChartsScreen()),
    );
  }
}
