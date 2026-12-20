import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';

import '../state/trade_stats.dart';
import 'ios_glass.dart';

/// History > Stats: the client's own results for the selected period (same deals as the list).
class TradeStatsView extends StatelessWidget {
  const TradeStatsView({super.key, required this.deals, required this.periodText, required this.currency, required this.symbolName});

  final List<Deal> deals;
  final String periodText;
  final String currency;
  final String Function(String) symbolName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tc = theme.extension<TradeColors>()!;
    final hint = theme.hintColor;
    final s = computeTradeStats(deals);
    if (s == null) {
      return Center(
        key: const ValueKey('stats-empty'),
        child: Text(iosText('No closed positions in this period', 'No closed trades in this period.'), style: TextStyle(color: hint)),
      );
    }
    Color pl(double v) => v > 0 ? tc.up : (v < 0 ? tc.down : theme.colorScheme.onSurface);
    String signed(double v) => '${v > 0 ? '+' : v < 0 ? '-' : ''}${money(v.abs())}';

    Widget card(String k, String v, {Color? color, Key? key}) => Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.dividerColor.withValues(alpha: 0.5)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(k, style: TextStyle(fontSize: 12, color: hint)),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(v, key: key, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color)),
              ),
            ]),
          ),
        );
    Widget row(String k, String v, {Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(children: [
            Expanded(child: Text(k, style: const TextStyle(fontSize: 14.5))),
            Text(v, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: color)),
          ]),
        );

    final pf = s.profitFactor;
    final best = s.bySymbol.first;
    final worst = s.bySymbol.last;
    return ListView(key: const ValueKey('stats-view'), padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
      Text(iosText('Net Profit · $periodText', 'Net result · $periodText'), style: TextStyle(fontSize: 12.5, color: hint)),
      const SizedBox(height: 2),
      Text('${signed(s.net)} $currency',
          key: const ValueKey('stats-net'), style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: pl(s.net))),
      const SizedBox(height: 8),
      SizedBox(
        height: 90,
        child: CustomPaint(
          key: const ValueKey('stats-curve'),
          painter: _CurvePainter(s.curve, s.net >= 0 ? tc.up : tc.down, theme.dividerColor),
          size: Size.infinite,
        ),
      ),
      const SizedBox(height: 12),
      Row(children: [
        card(iosText('Win Rate', 'Win rate'), '${(s.winRate * 100).toStringAsFixed(0)}%', key: const ValueKey('stats-winrate')),
        const SizedBox(width: 10),
        card(iosText('Profit Factor', 'Profit factor'), pf == null ? '—' : pf.toStringAsFixed(2), key: const ValueKey('stats-pf')),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        card(iosText('Average Profit / Loss', 'Avg win / loss'), '${s.avgWin == null ? '—' : money(s.avgWin!)} / ${s.avgLoss == null ? '—' : money(s.avgLoss!)}'),
        const SizedBox(width: 10),
        card(iosText('Maximal Drawdown', 'Max drawdown'), s.maxDrawdown > 0 ? '-${money(s.maxDrawdown)}' : '0.00',
            color: s.maxDrawdown > 0 ? tc.down : null, key: const ValueKey('stats-dd')),
      ]),
      const SizedBox(height: 10),
      row(iosText('Total Trades', 'Closed trades'), '${s.trades}  (${s.wins} won · ${s.losses} lost)'),
      row(iosText('Largest Profit Trade', 'Largest win'), s.largestWin > 0 ? '+${money(s.largestWin)}' : '—', color: s.largestWin > 0 ? tc.up : null),
      row(iosText('Largest Loss Trade', 'Largest loss'), s.largestLoss > 0 ? '-${money(s.largestLoss)}' : '—', color: s.largestLoss > 0 ? tc.down : null),
      row(iosText('Best Symbol', 'Best symbol'), '${symbolName(best.$1)}  ${signed(best.$2)}', color: pl(best.$2)),
      if (s.bySymbol.length > 1) row(iosText('Worst Symbol', 'Worst symbol'), '${symbolName(worst.$1)}  ${signed(worst.$2)}', color: pl(worst.$2)),
      const SizedBox(height: 8),
      Text('Each closed trade counts once, including its swap and commission. Deposits and withdrawals are not included.',
          style: TextStyle(fontSize: 11.5, color: hint)),
    ]);
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter(this.curve, this.color, this.zero);
  final List<double> curve;
  final Color color;
  final Color zero;

  @override
  void paint(Canvas canvas, Size size) {
    if (curve.length < 2) return;
    var lo = 0.0, hi = 0.0;
    for (final v in curve) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    final span = (hi - lo) == 0 ? 1.0 : hi - lo;
    double y(double v) => size.height - 4 - (v - lo) / span * (size.height - 8);
    double x(int i) => i / (curve.length - 1) * size.width;
    // The zero line: above it the period made money, below it lost.
    canvas.drawLine(Offset(0, y(0)), Offset(size.width, y(0)), Paint()..color = zero..strokeWidth = 1);
    final line = Path()..moveTo(x(0), y(curve[0]));
    for (var i = 1; i < curve.length; i++) {
      line.lineTo(x(i), y(curve[i]));
    }
    final fill = Path.from(line)
      ..lineTo(x(curve.length - 1), y(0))
      ..lineTo(x(0), y(0))
      ..close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.14));
    canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_CurvePainter old) => old.curve != curve || old.color != color;
}
