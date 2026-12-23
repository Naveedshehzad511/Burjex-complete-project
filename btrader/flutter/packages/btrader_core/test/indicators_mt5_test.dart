import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// A deterministic random walk of [n] bars with real-looking OHLC and volume.
List<Candle> walk(int n, {int seed = 7}) {
  final r = math.Random(seed);
  var p = 1.1000;
  return [
    for (var i = 0; i < n; i++)
      () {
        final o = p;
        final c = o + (r.nextDouble() - 0.5) * 0.004;
        final h = math.max(o, c) + r.nextDouble() * 0.002;
        final l = math.min(o, c) - r.nextDouble() * 0.002;
        p = c;
        return Candle(t: 1700000000 + i * 60, o: o, h: h, l: l, c: c, v: 50 + r.nextInt(500).toDouble());
      }()
  ];
}

void main() {
  final candles = walk(400);

  test('every indicator type computes, aligned 1:1 with the candles, with real values at the end', () {
    for (final t in IndicatorType.values) {
      final ind = computeIndicator(IndicatorConfig.defaults(t, t.name), candles);
      final series = [...ind.lines.map((l) => l.values), if (ind.histogram != null) ind.histogram!.values, if (ind.histogram2 != null) ind.histogram2!.values];
      expect(series, isNotEmpty, reason: t.name);
      for (final s in series) {
        expect(s.length, candles.length, reason: t.name);
        expect(s.whereType<double>().every((v) => v.isFinite), isTrue, reason: '${t.name} has a NaN / infinity');
      }
      if (t != IndicatorType.fractals) {
        expect(series.any((s) => s.sublist(candles.length - 5).any((v) => v != null)), isTrue, reason: '${t.name} has no recent value');
      }
      expect(t.lineLabels.length, t.defaultColors.length, reason: t.name);
      for (final f in t.paramFields) {
        expect(t.defaultParams.containsKey(f.key), isTrue, reason: '${t.name}.${f.key}');
      }
    }
  });

  test('bounded oscillators stay in their ranges', () {
    final c = candles;
    for (final v in williamsR(c, 14).whereType<double>()) {
      expect(v, inInclusiveRange(-100, 0));
    }
    for (final v in deMarker(c, 14).whereType<double>()) {
      expect(v, inInclusiveRange(0, 1));
    }
    for (final v in mfi(c, 14).whereType<double>()) {
      expect(v, inInclusiveRange(0, 100));
    }
    for (final v in adxEma(c, 14).adx.whereType<double>()) {
      expect(v, inInclusiveRange(0, 100));
    }
  });

  test('known values', () {
    // Momentum of a straight line from 100 by +1: close / close 4 bars ago × 100.
    final line = [for (var i = 0; i < 10; i++) 100.0 + i];
    expect(momentum(line, 4)[9], closeTo(109 / 105 * 100, 1e-9));
    // DEMA and TEMA follow a straight line exactly once warmed up.
    final up = [for (var i = 0; i < 200; i++) i.toDouble()];
    expect(dema(up, 10).last, closeTo(199, 1e-6));
    expect(tema(up, 10).last, closeTo(199, 1e-6));
    // Envelopes are ± deviation % around the SMA.
    final e = envelopes([for (var i = 0; i < 20; i++) 100.0], 14, 0.1);
    expect(e.upper.last, closeTo(100.1, 1e-9));
    expect(e.lower.last, closeTo(99.9, 1e-9));
    // Standard deviation of a constant series is 0.
    expect(stdDev([for (var i = 0; i < 30; i++) 5.0], 20).last, 0);
    // Bulls Power = High − EMA(Close); Bears Power = Low − EMA(Close).
    final flat = [for (var i = 0; i < 40; i++) Candle(t: i, o: 10, h: 11, l: 9, c: 10, v: 1)];
    expect(bullsPower(flat, 13).last, closeTo(1, 1e-9));
    expect(bearsPower(flat, 13).last, closeTo(-1, 1e-9));
    // A fractal: a bar higher than the two on each side.
    final f = fractals([
      for (final double h in [1.0, 2.0, 5.0, 2.0, 1.0, 1.0]) Candle(t: 0, o: h, h: h, l: h - 0.5, c: h, v: 1),
    ]);
    expect(f.up[2], 5);
    expect(f.up.where((v) => v != null).length, 1);
    // OBV starts at the first bar's volume (MT5), adds volume on an up close and subtracts it on a down close.
    final o = obv([
      const Candle(t: 0, o: 1, h: 1, l: 1, c: 1, v: 10),
      const Candle(t: 1, o: 1, h: 2, l: 1, c: 2, v: 5),
      const Candle(t: 2, o: 2, h: 2, l: 1, c: 1.5, v: 3),
    ]);
    expect(o, [10, 15, 12]);
  });

  test('a saved config of a new type survives JSON', () {
    final cfg = IndicatorConfig.defaults(IndicatorType.alligator, 'x');
    final back = IndicatorConfig.fromJson(cfg.toJson());
    expect(back.type, IndicatorType.alligator);
    expect(back.paramInt('jawShift'), 8);
  });
}
