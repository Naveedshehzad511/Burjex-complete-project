/// Order figures shown BEFORE an order is sent: margin, pip value, money at SL / TP and the lot size for a
/// chosen risk. Same formulas as the trading engine (`trading-core-rs/src/calc.rs`), so the estimate matches
/// what the engine will charge. Display only: nothing here changes an order the client did not choose.
library;

import 'dart:math' as math;

/// Margin the engine would require: notional x marginPercent (crypto / metals, no leverage), else
/// notional x marginRate / leverage, converted to the account currency with [fx].
double orderMargin({
  required double volume,
  required double price,
  required double contractSize,
  required double marginRate,
  double? marginPercent,
  required int leverage,
  required double fx,
}) {
  final raw = volume * contractSize * price;
  if (marginPercent != null && marginPercent > 0) return raw * marginPercent * fx;
  final lev = leverage <= 0 ? 1 : leverage;
  return raw * marginRate / lev * fx;
}

/// Account-currency value of a one-pip move for [volume] lots.
double pipValue({required double volume, required double contractSize, required double pipSize, required double fx}) =>
    volume * contractSize * pipSize * fx;

/// Profit (+) or loss (-) in the account currency if a [side] trade opened at [entry] closes at [price].
double moneyAt({
  required String side,
  required double volume,
  required double entry,
  required double price,
  required double contractSize,
  required double fx,
}) {
  final dir = side.toUpperCase() == 'BUY' ? 1.0 : -1.0;
  return (price - entry) * dir * volume * contractSize * fx;
}

/// The side a stop loss implies against the current quote: below the bid protects a BUY, above the ask a SELL.
/// Null when the stop loss is inside the spread (it fits neither side).
String? sideForStopLoss({required double sl, required double bid, required double ask}) {
  if (sl < bid) return 'BUY';
  if (sl > ask) return 'SELL';
  return null;
}

/// Result of [lotsForRisk].
class RiskLots {
  const RiskLots(this.lots, {this.belowMinimum = false});

  /// Lots to trade. With [belowMinimum] this is the symbol's minimum lot, which risks MORE than asked.
  final double lots;
  final bool belowMinimum;
}

/// Lots so that a stop-loss hit loses at most [risk] (account currency). Rounded DOWN to the lot step, so the
/// loss never exceeds the risk; capped at the maximum lot. Null when there is no distance to the stop loss or no
/// positive risk.
RiskLots? lotsForRisk({
  required double risk,
  required double entry,
  required double sl,
  required double contractSize,
  required double fx,
  required double minLot,
  required double maxLot,
  required double lotStep,
}) {
  final perLot = (entry - sl).abs() * contractSize * fx;
  if (!(risk > 0) || !(perLot > 0) || !risk.isFinite || !perLot.isFinite) return null;
  final step = lotStep > 0 ? lotStep : 0.01;
  // The small epsilon keeps an exact multiple (0.3 / 0.01 = 29.999...) from dropping a step.
  final steps = (risk / perLot / step + 1e-9).floorToDouble();
  final lots = _roundTo(steps * step, step);
  if (lots < minLot) return RiskLots(minLot, belowMinimum: true);
  return RiskLots(math.min(lots, maxLot));
}

/// Reward-to-risk ratio (2.0 means 1 : 2). Null when either side is missing or the risk is zero.
double? rewardToRisk({required double entry, double? sl, double? tp}) {
  if (sl == null || tp == null) return null;
  final r = (entry - sl).abs();
  if (r <= 0) return null;
  return (tp - entry).abs() / r;
}

double _roundTo(double v, double step) {
  // Round to the step's own decimals so 0.29999999 shows and is sent as 0.3.
  final s = step.toString();
  final dot = s.indexOf('.');
  final decimals = dot < 0 ? 0 : math.min(8, s.length - dot - 1);
  return double.parse(v.toStringAsFixed(decimals));
}
