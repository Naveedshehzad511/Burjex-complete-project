import 'package:btrader_core/btrader_core.dart';

/// The client's own trading performance for a History period, from the same deals the History list shows.
/// Each closing deal (CLOSE / PARTIAL_CLOSE) is one result, net of swap and commission exactly as the History
/// rows and totals count them. Deposits, withdrawals and other balance operations are not trading and are left out.
class TradeStats {
  const TradeStats({
    required this.trades,
    required this.wins,
    required this.losses,
    required this.net,
    required this.grossProfit,
    required this.grossLoss,
    required this.largestWin,
    required this.largestLoss,
    required this.maxDrawdown,
    required this.curve,
    required this.bySymbol,
  });

  final int trades;
  final int wins;
  final int losses;

  /// Sum of every result (profit + swap + commission).
  final double net;

  /// Sum of the winning results, and of the losing ones as a positive number.
  final double grossProfit;
  final double grossLoss;
  final double largestWin;
  final double largestLoss;

  /// Largest fall of the cumulative result from a previous high, as a positive amount.
  final double maxDrawdown;

  /// Cumulative result after each trade, oldest first (starts at 0 before the first trade).
  final List<double> curve;

  /// Net result per symbol, best first.
  final List<(String, double)> bySymbol;

  /// Share of trades that made money (0..1).
  double get winRate => trades == 0 ? 0 : wins / trades;

  /// Gross profit / gross loss; null when nothing was lost.
  double? get profitFactor => grossLoss > 0 ? grossProfit / grossLoss : null;

  double? get avgWin => wins == 0 ? null : grossProfit / wins;
  double? get avgLoss => losses == 0 ? null : grossLoss / losses;
}

/// Net result of one closing deal, as its History row shows it.
double dealNet(Deal d) => d.profit + d.swap + tradeRowCommission(d);

/// Stats for [deals] in any order (the server sends newest first). Null when there is no closed trade.
TradeStats? computeTradeStats(List<Deal> deals) {
  final closes = deals.where((d) => d.isTrade).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  if (closes.isEmpty) return null;
  var wins = 0, losses = 0;
  double net = 0, gp = 0, gl = 0, bestWin = 0, worstLoss = 0, peak = 0, dd = 0;
  final curve = <double>[0];
  final sym = <String, double>{};
  for (final d in closes) {
    final n = dealNet(d);
    if (n > 0) {
      wins++;
      gp += n;
      if (n > bestWin) bestWin = n;
    } else if (n < 0) {
      losses++;
      gl += -n;
      if (-n > worstLoss) worstLoss = -n;
    }
    net += n;
    curve.add(net);
    if (net > peak) peak = net;
    if (peak - net > dd) dd = peak - net;
    final s = d.symbol ?? '—';
    sym[s] = (sym[s] ?? 0) + n;
  }
  final bySymbol = [for (final e in sym.entries) (e.key, e.value)]..sort((a, b) => b.$2.compareTo(a.$2));
  return TradeStats(
    trades: closes.length,
    wins: wins,
    losses: losses,
    net: net,
    grossProfit: gp,
    grossLoss: gl,
    largestWin: bestWin,
    largestLoss: worstLoss,
    maxDrawdown: dd,
    curve: curve,
    bySymbol: bySymbol,
  );
}
