import 'dart:math' as math;

import '../models/candle.dart';
import 'engine.dart';

/// The rest of MT5's standard indicators (Trend, Oscillators, Volumes, Bill Williams), as pure functions over a
/// candle list. Every result is aligned 1:1 with the candles; null where the indicator has no value yet.
/// Formulas follow MetaQuotes' published definitions of the MT5 built-in indicators.

List<double?> _nulls(int n) => List<double?>.filled(n, null);

/// Smoothed Moving Average (SMMA, Wilder's): seeded with the SMA of the first [period] values.
List<double?> smma(List<double> src, int period) {
  final n = src.length;
  final out = _nulls(n);
  if (period <= 0 || n < period) return out;
  double s = 0;
  for (var i = 0; i < period; i++) {
    s += src[i];
  }
  var prev = s / period;
  out[period - 1] = prev;
  for (var i = period; i < n; i++) {
    prev = (prev * (period - 1) + src[i]) / period;
    out[i] = prev;
  }
  return out;
}

/// EMA over a series that may start with nulls (the first non-null run seeds it).
List<double?> emaOf(List<double?> src, int period) {
  final n = src.length;
  final out = _nulls(n);
  if (period <= 0) return out;
  final k = 2 / (period + 1);
  double? prev;
  var count = 0;
  double seed = 0;
  for (var i = 0; i < n; i++) {
    final v = src[i];
    if (v == null) continue;
    if (prev == null) {
      seed += v;
      count++;
      if (count == period) {
        prev = seed / period;
        out[i] = prev;
      }
      continue;
    }
    prev = v * k + prev * (1 - k);
    out[i] = prev;
  }
  return out;
}

/// SMA over a series that may contain nulls (a window with a null has no value).
List<double?> smaOf(List<double?> src, int period) {
  final n = src.length;
  final out = _nulls(n);
  if (period <= 0) return out;
  for (var i = period - 1; i < n; i++) {
    double s = 0;
    var ok = true;
    for (var j = i - period + 1; j <= i; j++) {
      final v = src[j];
      if (v == null) {
        ok = false;
        break;
      }
      s += v;
    }
    if (ok) out[i] = s / period;
  }
  return out;
}

List<double?> _sub(List<double?> a, List<double?> b) =>
    [for (var i = 0; i < a.length; i++) (a[i] == null || b[i] == null) ? null : a[i]! - b[i]!];

/// Double Exponential MA: 2·EMA − EMA(EMA).
List<double?> dema(List<double> src, int period) {
  final e1 = emaOf(src, period);
  final e2 = emaOf(e1, period);
  return [for (var i = 0; i < src.length; i++) (e1[i] == null || e2[i] == null) ? null : 2 * e1[i]! - e2[i]!];
}

/// Triple Exponential MA: 3·E1 − 3·E2 + E3.
List<double?> tema(List<double> src, int period) {
  final e1 = emaOf(src, period);
  final e2 = emaOf(e1, period);
  final e3 = emaOf(e2, period);
  return [
    for (var i = 0; i < src.length; i++)
      (e1[i] == null || e2[i] == null || e3[i] == null) ? null : 3 * e1[i]! - 3 * e2[i]! + e3[i]!
  ];
}

/// Envelopes: an SMA of [period] and bands [deviation] percent above and below it.
({List<double?> upper, List<double?> lower}) envelopes(List<double> src, int period, double deviation) {
  final m = sma(src, period);
  return (
    upper: [for (final v in m) v == null ? null : v * (1 + deviation / 100)],
    lower: [for (final v in m) v == null ? null : v * (1 - deviation / 100)],
  );
}

/// Standard Deviation of the price around its SMA over [period].
List<double?> stdDev(List<double> src, int period) {
  final n = src.length;
  final out = _nulls(n);
  final m = sma(src, period);
  for (var i = period - 1; i < n; i++) {
    final mean = m[i];
    if (mean == null) continue;
    double s = 0;
    for (var j = i - period + 1; j <= i; j++) {
      s += (src[j] - mean) * (src[j] - mean);
    }
    out[i] = math.sqrt(s / period);
  }
  return out;
}

/// Adaptive Moving Average (Kaufman): efficiency ratio over [period], fast / slow EMA periods.
List<double?> ama(List<double> src, int period, int fast, int slow) {
  final n = src.length;
  final out = _nulls(n);
  if (period <= 0 || n <= period) return out;
  final fastSc = 2 / (fast + 1), slowSc = 2 / (slow + 1);
  var prev = src[period - 1];
  out[period - 1] = prev;
  for (var i = period; i < n; i++) {
    final change = (src[i] - src[i - period]).abs();
    double vol = 0;
    for (var j = i - period + 1; j <= i; j++) {
      vol += (src[j] - src[j - 1]).abs();
    }
    final er = vol == 0 ? 0.0 : change / vol;
    final sc = math.pow(er * (fastSc - slowSc) + slowSc, 2).toDouble();
    prev = prev + sc * (src[i] - prev);
    out[i] = prev;
  }
  return out;
}

/// Fractal Adaptive Moving Average (Ehlers): the smoothing follows the fractal dimension of the last [period] bars.
List<double?> frama(List<Candle> candles, List<double> src, int period) {
  final n = candles.length;
  final out = _nulls(n);
  final p = period.isEven ? period : period + 1;
  if (p < 2 || n < p) return out;
  final half = p ~/ 2;
  double hl(int from, int to) {
    var hi = -double.infinity, lo = double.infinity;
    for (var j = from; j <= to; j++) {
      hi = math.max(hi, candles[j].h);
      lo = math.min(lo, candles[j].l);
    }
    return hi - lo;
  }

  var prev = src[p - 1];
  out[p - 1] = prev;
  for (var i = p; i < n; i++) {
    final n1 = hl(i - p + 1, i - half) / half;
    final n2 = hl(i - half + 1, i) / half;
    final n3 = hl(i - p + 1, i) / p;
    var alpha = 1.0;
    if (n1 > 0 && n2 > 0 && n3 > 0) {
      final d = (math.log(n1 + n2) - math.log(n3)) / math.ln2;
      alpha = math.exp(-4.6 * (d - 1)).clamp(0.01, 1.0);
    }
    prev = alpha * src[i] + (1 - alpha) * prev;
    out[i] = prev;
  }
  return out;
}

/// Variable Index Dynamic Average: an EMA of [emaPeriod] whose speed is scaled by the Chande Momentum Oscillator of
/// [cmoPeriod].
List<double?> vidya(List<double> src, int cmoPeriod, int emaPeriod) {
  final n = src.length;
  final out = _nulls(n);
  if (cmoPeriod <= 0 || n <= cmoPeriod) return out;
  final k = 2 / (emaPeriod + 1);
  var prev = src[cmoPeriod];
  out[cmoPeriod] = prev;
  for (var i = cmoPeriod + 1; i < n; i++) {
    double up = 0, dn = 0;
    for (var j = i - cmoPeriod + 1; j <= i; j++) {
      final d = src[j] - src[j - 1];
      if (d > 0) {
        up += d;
      } else {
        dn -= d;
      }
    }
    final cmo = (up + dn) == 0 ? 0.0 : (up - dn) / (up + dn);
    prev = src[i] * k * cmo.abs() + prev * (1 - k * cmo.abs());
    out[i] = prev;
  }
  return out;
}

/// MT5 "Average Directional Movement Index" (the EMA form; [adx] in engine.dart is the Wilder form).
({List<double?> adx, List<double?> plusDi, List<double?> minusDi}) adxEma(List<Candle> candles, int period) {
  final n = candles.length;
  final pdi = List<double?>.filled(n, null), mdi = List<double?>.filled(n, null);
  for (var i = 1; i < n; i++) {
    final c = candles[i], p = candles[i - 1];
    var up = c.h - p.h, dn = p.l - c.l;
    if (up < 0) up = 0;
    if (dn < 0) dn = 0;
    if (up > dn) {
      dn = 0;
    } else if (dn > up) {
      up = 0;
    } else {
      up = 0;
      dn = 0;
    }
    final tr = math.max(c.h - c.l, math.max((c.h - p.c).abs(), (c.l - p.c).abs()));
    pdi[i] = tr == 0 ? 0 : 100 * up / tr;
    mdi[i] = tr == 0 ? 0 : 100 * dn / tr;
  }
  final p = emaOf(pdi, period), m = emaOf(mdi, period);
  final dx = [
    for (var i = 0; i < n; i++)
      (p[i] == null || m[i] == null) ? null : ((p[i]! + m[i]!) == 0 ? 0.0 : 100 * (p[i]! - m[i]!).abs() / (p[i]! + m[i]!))
  ];
  return (adx: emaOf(dx, period), plusDi: p, minusDi: m);
}

/// Bears Power: Low − EMA(Close, period).
List<double?> bearsPower(List<Candle> c, int period) {
  final e = ema([for (final k in c) k.c], period);
  return [for (var i = 0; i < c.length; i++) e[i] == null ? null : c[i].l - e[i]!];
}

/// Bulls Power: High − EMA(Close, period).
List<double?> bullsPower(List<Candle> c, int period) {
  final e = ema([for (final k in c) k.c], period);
  return [for (var i = 0; i < c.length; i++) e[i] == null ? null : c[i].h - e[i]!];
}

/// DeMarker (0..1).
List<double?> deMarker(List<Candle> c, int period) {
  final n = c.length;
  final mx = List<double?>.filled(n, null), mn = List<double?>.filled(n, null);
  for (var i = 1; i < n; i++) {
    mx[i] = c[i].h > c[i - 1].h ? c[i].h - c[i - 1].h : 0;
    mn[i] = c[i].l < c[i - 1].l ? c[i - 1].l - c[i].l : 0;
  }
  final a = smaOf(mx, period), b = smaOf(mn, period);
  return [for (var i = 0; i < n; i++) (a[i] == null || b[i] == null) ? null : ((a[i]! + b[i]!) == 0 ? 0.5 : a[i]! / (a[i]! + b[i]!))];
}

/// Force Index: SMA of (Close − previous Close) × Volume.
List<double?> forceIndex(List<Candle> c, int period) {
  final raw = <double?>[null, for (var i = 1; i < c.length; i++) (c[i].c - c[i - 1].c) * c[i].v];
  return smaOf(raw, period);
}

/// Momentum: Close / Close [period] bars ago × 100.
List<double?> momentum(List<double> src, int period) =>
    [for (var i = 0; i < src.length; i++) (i < period || src[i - period] == 0) ? null : src[i] / src[i - period] * 100];

/// Relative Vigor Index and its signal line.
({List<double?> rvi, List<double?> signal}) rvi(List<Candle> c, int period) {
  final n = c.length;
  final num = List<double?>.filled(n, null), den = List<double?>.filled(n, null);
  for (var i = 3; i < n; i++) {
    num[i] = ((c[i].c - c[i].o) + 2 * (c[i - 1].c - c[i - 1].o) + 2 * (c[i - 2].c - c[i - 2].o) + (c[i - 3].c - c[i - 3].o)) / 6;
    den[i] = ((c[i].h - c[i].l) + 2 * (c[i - 1].h - c[i - 1].l) + 2 * (c[i - 2].h - c[i - 2].l) + (c[i - 3].h - c[i - 3].l)) / 6;
  }
  final a = smaOf(num, period), b = smaOf(den, period);
  final r = [for (var i = 0; i < n; i++) (a[i] == null || b[i] == null || b[i] == 0) ? null : a[i]! / b[i]!];
  final s = _nulls(n);
  for (var i = 3; i < n; i++) {
    if (r[i] == null || r[i - 1] == null || r[i - 2] == null || r[i - 3] == null) continue;
    s[i] = (r[i]! + 2 * r[i - 1]! + 2 * r[i - 2]! + r[i - 3]!) / 6;
  }
  return (rvi: r, signal: s);
}

/// TRIX: the rate of change of a triple EMA.
List<double?> trix(List<double> src, int period) {
  final e3 = emaOf(emaOf(emaOf(src, period), period), period);
  return [for (var i = 0; i < src.length; i++) (i == 0 || e3[i] == null || e3[i - 1] == null || e3[i - 1] == 0) ? null : (e3[i]! - e3[i - 1]!) / e3[i - 1]!];
}

/// Williams' Percent Range (−100..0).
List<double?> williamsR(List<Candle> c, int period) {
  final out = _nulls(c.length);
  for (var i = period - 1; i < c.length; i++) {
    var hh = -double.infinity, ll = double.infinity;
    for (var j = i - period + 1; j <= i; j++) {
      hh = math.max(hh, c[j].h);
      ll = math.min(ll, c[j].l);
    }
    out[i] = hh == ll ? -50 : -100 * (hh - c[i].c) / (hh - ll);
  }
  return out;
}

/// Accumulation / Distribution.
List<double?> accDist(List<Candle> c) {
  double ad = 0;
  return [
    for (final k in c)
      () {
        final r = k.h - k.l;
        if (r > 0) ad += ((k.c - k.l) - (k.h - k.c)) / r * k.v;
        return ad;
      }()
  ];
}

/// Chaikin Oscillator: EMA(fast) − EMA(slow) of Accumulation / Distribution.
List<double?> chaikinOsc(List<Candle> c, int fast, int slow) {
  final ad = accDist(c);
  return _sub(emaOf(ad, fast), emaOf(ad, slow));
}

/// On Balance Volume (MT5's OBV.mq5: starts at the first bar's volume).
List<double?> obv(List<Candle> c) {
  double v = 0;
  return [
    for (var i = 0; i < c.length; i++)
      () {
        if (i == 0) {
          v = c[0].v;
        } else {
          if (c[i].c > c[i - 1].c) v += c[i].v;
          if (c[i].c < c[i - 1].c) v -= c[i].v;
        }
        return v;
      }()
  ];
}

/// Money Flow Index (0..100).
List<double?> mfi(List<Candle> c, int period) {
  final n = c.length;
  final out = _nulls(n);
  double tp(int i) => (c[i].h + c[i].l + c[i].c) / 3;
  for (var i = period; i < n; i++) {
    double pos = 0, neg = 0;
    for (var j = i - period + 1; j <= i; j++) {
      final f = tp(j) * c[j].v;
      if (tp(j) > tp(j - 1)) pos += f;
      if (tp(j) < tp(j - 1)) neg += f;
    }
    out[i] = neg == 0 ? 100 : 100 - 100 / (1 + pos / neg);
  }
  return out;
}

List<double> _median(List<Candle> c) => [for (final k in c) (k.h + k.l) / 2];

/// Awesome Oscillator: SMA(median, 5) − SMA(median, 34).
List<double?> awesome(List<Candle> c) {
  final m = _median(c);
  return _sub(sma(m, 5), sma(m, 34));
}

/// Accelerator Oscillator: AO − SMA(AO, 5).
List<double?> accelerator(List<Candle> c) {
  final ao = awesome(c);
  return _sub(ao, smaOf(ao, 5));
}

/// Alligator: SMMA(median) Jaw 13 / Teeth 8 / Lips 5 (drawn shifted 8 / 5 / 3 bars forward).
({List<double?> jaw, List<double?> teeth, List<double?> lips}) alligator(List<Candle> c, int jaw, int teeth, int lips) {
  final m = _median(c);
  return (jaw: smma(m, jaw), teeth: smma(m, teeth), lips: smma(m, lips));
}

/// Gator Oscillator: |Jaw − Teeth| above zero and −|Teeth − Lips| below, with the Alligator's own shifts applied.
({List<double?> upper, List<double?> lower}) gator(List<Candle> c, int jaw, int jawShift, int teeth, int teethShift, int lips, int lipsShift) {
  final a = alligator(c, jaw, teeth, lips);
  final n = c.length;
  double? at(List<double?> s, int i, int shift) => (i - shift >= 0 && i - shift < n) ? s[i - shift] : null;
  final up = _nulls(n), dn = _nulls(n);
  for (var i = 0; i < n; i++) {
    final j = at(a.jaw, i, jawShift), t = at(a.teeth, i, teethShift), l = at(a.lips, i, lipsShift);
    if (j != null && t != null) up[i] = (j - t).abs();
    if (t != null && l != null) dn[i] = -(t - l).abs();
  }
  return (upper: up, lower: dn);
}

/// Fractals: the high of a bar higher than the two on each side (up) and the low of one lower (down).
({List<double?> up, List<double?> down}) fractals(List<Candle> c) {
  final n = c.length;
  final up = _nulls(n), dn = _nulls(n);
  for (var i = 2; i < n - 2; i++) {
    final h = c[i].h, l = c[i].l;
    // MT5's Fractals.mq5: strictly beyond the two later bars, at least equal to the two earlier ones.
    if (h > c[i + 1].h && h > c[i + 2].h && h >= c[i - 1].h && h >= c[i - 2].h) up[i] = h;
    if (l < c[i + 1].l && l < c[i + 2].l && l <= c[i - 1].l && l <= c[i - 2].l) dn[i] = l;
  }
  return (up: up, down: dn);
}

/// Market Facilitation Index (Bill Williams): (High − Low) / Volume.
List<double?> bwMfi(List<Candle> c) => [for (final k in c) k.v <= 0 ? null : (k.h - k.l) / k.v];
