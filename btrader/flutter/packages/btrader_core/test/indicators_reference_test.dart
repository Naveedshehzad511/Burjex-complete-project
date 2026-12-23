import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'indicators_mt5_test.dart' show walk;

/// Every indicator checked against a separate, deliberately naive re-implementation of MetaQuotes' MT5 formula
/// (window sums written out bar by bar, no shared helpers with the engine). The two must agree at every bar
/// where the reference has a value, so a slip in the engine shows up here.

const _eps = 1e-9;

void _same(List<double?> got, List<double?> want, String what, {int skip = 0, double tol = _eps}) {
  expect(got.length, want.length, reason: '$what length');
  var compared = 0;
  for (var i = skip; i < want.length; i++) {
    final w = want[i];
    if (w == null) continue;
    final g = got[i];
    expect(g, isNotNull, reason: '$what has no value at bar $i');
    final scale = math.max(1.0, w.abs());
    expect((g! - w).abs() / scale, lessThan(tol), reason: '$what at bar $i: got $g, want $w');
    compared++;
  }
  expect(compared, greaterThan(want.length ~/ 2), reason: '$what compared too few bars');
}

// --- naive references -------------------------------------------------------------------------------------

List<double?> refSma(List<double?> x, int p) => [
      for (var i = 0; i < x.length; i++)
        () {
          if (i < p - 1) return null;
          double s = 0;
          for (var j = i - p + 1; j <= i; j++) {
            if (x[j] == null) return null;
            s += x[j]!;
          }
          return s / p;
        }()
    ];

/// EMA seeded with the SMA of its first full window, then α = 2/(p+1).
List<double?> refEma(List<double?> x, int p) {
  final out = List<double?>.filled(x.length, null);
  final first = x.indexWhere((v) => v != null);
  if (first < 0 || first + p > x.length) return out;
  double prev = 0;
  for (var j = first; j < first + p; j++) {
    prev += x[j]!;
  }
  prev /= p;
  out[first + p - 1] = prev;
  for (var i = first + p; i < x.length; i++) {
    prev = prev + 2 / (p + 1) * (x[i]! - prev);
    out[i] = prev;
  }
  return out;
}

List<double?> refSmma(List<double> x, int p) {
  final out = List<double?>.filled(x.length, null);
  double prev = 0;
  for (var j = 0; j < p; j++) {
    prev += x[j];
  }
  prev /= p;
  out[p - 1] = prev;
  for (var i = p; i < x.length; i++) {
    prev = (prev * (p - 1) + x[i]) / p;
    out[i] = prev;
  }
  return out;
}

double _hh(List<Candle> c, int i, int p) => [for (var j = i - p + 1; j <= i; j++) c[j].h].reduce(math.max);
double _ll(List<Candle> c, int i, int p) => [for (var j = i - p + 1; j <= i; j++) c[j].l].reduce(math.min);
double _tr(List<Candle> c, int i) =>
    i == 0 ? c[0].h - c[0].l : [c[i].h - c[i].l, (c[i].h - c[i - 1].c).abs(), (c[i].l - c[i - 1].c).abs()].reduce(math.max);

List<double?> _ind(IndicatorType t, List<Candle> c, {Map<String, double>? params, int line = 0, bool hist = false, bool hist2 = false}) {
  final cfg = IndicatorConfig.defaults(t, t.name);
  final out = computeIndicator(params == null ? cfg : cfg.copyWith(params: {...cfg.params, ...params}), c);
  if (hist) return out.histogram!.values;
  if (hist2) return out.histogram2!.values;
  return out.lines[line].values;
}

void main() {
  final c = walk(500, seed: 11);
  final close = [for (final k in c) k.c];
  final median = [for (final k in c) (k.h + k.l) / 2];
  final typical = [for (final k in c) (k.h + k.l + k.c) / 3];

  test('Moving averages: SMA, EMA, LWMA, SMMA', () {
    _same(_ind(IndicatorType.sma, c), refSma(close, 20), 'SMA');
    _same(_ind(IndicatorType.ema, c), refEma(close, 20), 'EMA');
    _same(
        _ind(IndicatorType.wma, c),
        [
          for (var i = 0; i < c.length; i++)
            i < 19 ? null : [for (var j = 0; j < 20; j++) close[i - 19 + j] * (j + 1)].reduce((a, b) => a + b) / 210
        ],
        'LWMA');
    _same(smma(close, 13), refSmma(close, 13), 'SMMA');
  });

  test('Bollinger Bands, Envelopes, Standard Deviation', () {
    final m = refSma(close, 20);
    List<double?> sd(int p) => [
          for (var i = 0; i < c.length; i++)
            m[i] == null ? null : math.sqrt([for (var j = i - p + 1; j <= i; j++) math.pow(close[j] - m[i]!, 2)].reduce((a, b) => a + b) / p)
        ];
    final s = sd(20);
    _same(_ind(IndicatorType.bollinger, c, line: 0), [for (var i = 0; i < c.length; i++) m[i] == null ? null : m[i]! + 2 * s[i]!], 'BB upper');
    _same(_ind(IndicatorType.bollinger, c, line: 1), m, 'BB middle');
    _same(_ind(IndicatorType.bollinger, c, line: 2), [for (var i = 0; i < c.length; i++) m[i] == null ? null : m[i]! - 2 * s[i]!], 'BB lower');
    _same(_ind(IndicatorType.stdDev, c), s, 'StdDev');
    final dev = IndicatorType.envelopes.defaultParams['deviation']!;
    final em = refSma(close, IndicatorType.envelopes.defaultParams['period']!.round());
    _same(_ind(IndicatorType.envelopes, c, line: 0), [for (final v in em) v == null ? null : v * (1 + dev / 100)], 'Envelopes upper');
    _same(_ind(IndicatorType.envelopes, c, line: 1), [for (final v in em) v == null ? null : v * (1 - dev / 100)], 'Envelopes lower');
  });

  test('RSI (Wilder, seeded with the simple average)', () {
    const p = 14;
    final want = List<double?>.filled(c.length, null);
    double g = 0, l = 0;
    for (var i = 1; i <= p; i++) {
      final d = close[i] - close[i - 1];
      g += math.max(d, 0);
      l += math.max(-d, 0);
    }
    g /= p;
    l /= p;
    want[p] = 100 - 100 / (1 + g / l);
    for (var i = p + 1; i < c.length; i++) {
      final d = close[i] - close[i - 1];
      g = (g * (p - 1) + math.max(d, 0)) / p;
      l = (l * (p - 1) + math.max(-d, 0)) / p;
      want[i] = 100 - 100 / (1 + g / l);
    }
    _same(_ind(IndicatorType.rsi, c), want, 'RSI');
  });

  test('MACD: bars = EMA12 − EMA26, signal = SMA9 of it (MT5); OsMA = MACD − signal', () {
    final f = refEma(close, 12), s = refEma(close, 26);
    final main = [for (var i = 0; i < c.length; i++) (f[i] == null || s[i] == null) ? null : f[i]! - s[i]!];
    final sig = refSma(main, 9);
    _same(_ind(IndicatorType.macd, c, hist: true), main, 'MACD main');
    _same(_ind(IndicatorType.macd, c, line: 0), sig, 'MACD signal');
    _same(_ind(IndicatorType.osma, c, hist: true), [for (var i = 0; i < c.length; i++) sig[i] == null ? null : main[i]! - sig[i]!], 'OsMA');
  });

  test('Stochastic (MT5 slowing: sums over the slowing window)', () {
    const kp = 5, sl = 3, dp = 3;
    final k = [
      for (var i = 0; i < c.length; i++)
        i < kp + sl - 2
            ? null
            : () {
                double n = 0, d = 0;
                for (var j = i - sl + 1; j <= i; j++) {
                  n += c[j].c - _ll(c, j, kp);
                  d += _hh(c, j, kp) - _ll(c, j, kp);
                }
                return d == 0 ? 100.0 : n / d * 100;
              }()
    ];
    _same(_ind(IndicatorType.stochastic, c, line: 0), k, '%K');
    _same(_ind(IndicatorType.stochastic, c, line: 1), refSma(k, dp), '%D');
  });

  test('ATR = simple average of the True Range (MT5)', () {
    _same(_ind(IndicatorType.atr, c), [for (var i = 0; i < c.length; i++) i < 14 ? null : [for (var j = i - 13; j <= i; j++) _tr(c, j)].reduce((a, b) => a + b) / 14], 'ATR');
  });

  test('CCI, Momentum, Williams %R, DeMarker', () {
    const p = 14;
    final cciP = IndicatorType.cci.defaultParams['period']!.round();
    _same(
        _ind(IndicatorType.cci, c),
        [
          for (var i = 0; i < c.length; i++)
            i < cciP - 1
                ? null
                : () {
                    final w = typical.sublist(i - cciP + 1, i + 1);
                    final m = w.reduce((a, b) => a + b) / cciP;
                    final md = w.map((v) => (v - m).abs()).reduce((a, b) => a + b) / cciP;
                    return md == 0 ? 0.0 : (typical[i] - m) / (0.015 * md);
                  }()
        ],
        'CCI');
    _same(_ind(IndicatorType.momentum, c), [for (var i = 0; i < c.length; i++) i < p ? null : close[i] * 100 / close[i - p]], 'Momentum');
    _same(_ind(IndicatorType.williamsR, c), [for (var i = 0; i < c.length; i++) i < p - 1 ? null : -100 * (_hh(c, i, p) - c[i].c) / (_hh(c, i, p) - _ll(c, i, p))], 'WPR');
    final mx = <double?>[null, for (var i = 1; i < c.length; i++) math.max(c[i].h - c[i - 1].h, 0)];
    final mn = <double?>[null, for (var i = 1; i < c.length; i++) math.max(c[i - 1].l - c[i].l, 0)];
    final a = refSma(mx, p), b = refSma(mn, p);
    _same(_ind(IndicatorType.deMarker, c), [for (var i = 0; i < c.length; i++) a[i] == null ? null : a[i]! / (a[i]! + b[i]!)], 'DeMarker');
  });

  test('Bears / Bulls Power, Force Index, RVI', () {
    final e = refEma(close, 13);
    _same(_ind(IndicatorType.bearsPower, c, hist: true), [for (var i = 0; i < c.length; i++) e[i] == null ? null : c[i].l - e[i]!], 'Bears');
    _same(_ind(IndicatorType.bullsPower, c, hist: true), [for (var i = 0; i < c.length; i++) e[i] == null ? null : c[i].h - e[i]!], 'Bulls');
    final raw = <double?>[null, for (var i = 1; i < c.length; i++) (c[i].c - c[i - 1].c) * c[i].v];
    _same(_ind(IndicatorType.force, c), refSma(raw, 13), 'Force');
    const p = 10;
    double co(int i) => c[i].c - c[i].o;
    double hl(int i) => c[i].h - c[i].l;
    final rvi = [
      for (var i = 0; i < c.length; i++)
        i < p + 2
            ? null
            : () {
                double n = 0, d = 0;
                for (var j = i - p + 1; j <= i; j++) {
                  n += (co(j) + 2 * co(j - 1) + 2 * co(j - 2) + co(j - 3)) / 6;
                  d += (hl(j) + 2 * hl(j - 1) + 2 * hl(j - 2) + hl(j - 3)) / 6;
                }
                return n / d;
              }()
    ];
    _same(_ind(IndicatorType.rvi, c, line: 0), rvi, 'RVI');
    _same(_ind(IndicatorType.rvi, c, line: 1),
        [for (var i = 0; i < c.length; i++) (i < 3 || rvi[i - 3] == null) ? null : (rvi[i]! + 2 * rvi[i - 1]! + 2 * rvi[i - 2]! + rvi[i - 3]!) / 6], 'RVI signal');
  });

  test('ADX (MT5 EMA form) and ADX Wilder', () {
    const p = 14;
    final pd = <double?>[null], nd = <double?>[null];
    for (var i = 1; i < c.length; i++) {
      var up = math.max(c[i].h - c[i - 1].h, 0.0), dn = math.max(c[i - 1].l - c[i].l, 0.0);
      if (up > dn) {
        dn = 0;
      } else if (dn > up) {
        up = 0;
      } else {
        up = 0;
        dn = 0;
      }
      pd.add(100 * up / _tr(c, i));
      nd.add(100 * dn / _tr(c, i));
    }
    final p1 = refEma(pd, p), m1 = refEma(nd, p);
    final dx = [for (var i = 0; i < c.length; i++) p1[i] == null ? null : 100 * (p1[i]! - m1[i]!).abs() / (p1[i]! + m1[i]!)];
    _same(_ind(IndicatorType.adxMt5, c, line: 0), refEma(dx, p), 'ADX');
    _same(_ind(IndicatorType.adxMt5, c, line: 1), p1, '+DI');
    _same(_ind(IndicatorType.adxMt5, c, line: 2), m1, '−DI');

    // Wilder: smoothed sums seeded with the first 14, ADX = Wilder average of DX.
    double sTr = 0, sP = 0, sM = 0;
    final wP = List<double?>.filled(c.length, null), wM = List<double?>.filled(c.length, null), wDx = List<double?>.filled(c.length, null);
    double dmP(int i) {
      final up = c[i].h - c[i - 1].h, dn = c[i - 1].l - c[i].l;
      return (up > dn && up > 0) ? up : 0;
    }

    double dmM(int i) {
      final up = c[i].h - c[i - 1].h, dn = c[i - 1].l - c[i].l;
      return (dn > up && dn > 0) ? dn : 0;
    }

    for (var i = 1; i < c.length; i++) {
      if (i <= p) {
        sTr += _tr(c, i);
        sP += dmP(i);
        sM += dmM(i);
      } else {
        sTr = sTr - sTr / p + _tr(c, i);
        sP = sP - sP / p + dmP(i);
        sM = sM - sM / p + dmM(i);
      }
      if (i >= p) {
        wP[i] = 100 * sP / sTr;
        wM[i] = 100 * sM / sTr;
        wDx[i] = 100 * (wP[i]! - wM[i]!).abs() / (wP[i]! + wM[i]!);
      }
    }
    final wAdx = List<double?>.filled(c.length, null);
    double a = 0;
    for (var i = p + 1; i <= 2 * p; i++) {
      a += wDx[i]!;
    }
    a /= p;
    wAdx[2 * p] = a;
    for (var i = 2 * p + 1; i < c.length; i++) {
      a = (a * (p - 1) + wDx[i]!) / p;
      wAdx[i] = a;
    }
    _same(_ind(IndicatorType.adx, c, line: 0), wAdx, 'ADX Wilder');
    _same(_ind(IndicatorType.adx, c, line: 1), wP, '+DI Wilder');
  });

  test('Volumes: A/D, OBV, MFI, Volumes, Chaikin', () {
    final ad = <double>[];
    double run = 0;
    for (final k in c) {
      if (k.h > k.l) run += ((k.c - k.l) - (k.h - k.c)) / (k.h - k.l) * k.v;
      ad.add(run);
    }
    _same(_ind(IndicatorType.accDist, c), ad, 'A/D');
    final obv = <double>[c[0].v];
    for (var i = 1; i < c.length; i++) {
      obv.add(obv.last + (c[i].c > c[i - 1].c ? c[i].v : (c[i].c < c[i - 1].c ? -c[i].v : 0)));
    }
    _same(_ind(IndicatorType.obv, c), obv, 'OBV');
    const p = 14;
    _same(
        _ind(IndicatorType.mfi, c),
        [
          for (var i = 0; i < c.length; i++)
            i < p
                ? null
                : () {
                    double pos = 0, neg = 0;
                    for (var j = i - p + 1; j <= i; j++) {
                      if (typical[j] > typical[j - 1]) pos += typical[j] * c[j].v;
                      if (typical[j] < typical[j - 1]) neg += typical[j] * c[j].v;
                    }
                    return 100 - 100 / (1 + pos / neg);
                  }()
        ],
        'MFI');
    _same(_ind(IndicatorType.volume, c), [for (final k in c) k.v], 'Volumes');
    final e3 = refEma(ad, 3), e10 = refEma(ad, 10);
    _same(_ind(IndicatorType.chaikin, c), [for (var i = 0; i < c.length; i++) e10[i] == null ? null : e3[i]! - e10[i]!], 'Chaikin');
  });

  test('Bill Williams: AO, AC, Alligator, Gator, Fractals, Market Facilitation Index', () {
    final a5 = refSma(median, 5), a34 = refSma(median, 34);
    final ao = [for (var i = 0; i < c.length; i++) a34[i] == null ? null : a5[i]! - a34[i]!];
    _same(_ind(IndicatorType.ao, c, hist: true), ao, 'AO');
    final ao5 = refSma(ao, 5);
    _same(_ind(IndicatorType.ac, c, hist: true), [for (var i = 0; i < c.length; i++) ao5[i] == null ? null : ao[i]! - ao5[i]!], 'AC');
    final jaw = refSmma(median, 13), teeth = refSmma(median, 8), lips = refSmma(median, 5);
    _same(_ind(IndicatorType.alligator, c, line: 0), jaw, 'Jaw');
    _same(_ind(IndicatorType.alligator, c, line: 1), teeth, 'Teeth');
    _same(_ind(IndicatorType.alligator, c, line: 2), lips, 'Lips');
    double? at(List<double?> s, int i, int sh) => i - sh >= 0 ? s[i - sh] : null;
    _same(_ind(IndicatorType.gator, c, hist: true),
        [for (var i = 0; i < c.length; i++) (at(jaw, i, 8) == null || at(teeth, i, 5) == null) ? null : (at(jaw, i, 8)! - at(teeth, i, 5)!).abs()], 'Gator up');
    _same(_ind(IndicatorType.gator, c, hist2: true),
        [for (var i = 0; i < c.length; i++) (at(teeth, i, 5) == null || at(lips, i, 3) == null) ? null : -(at(teeth, i, 5)! - at(lips, i, 3)!).abs()], 'Gator down');
    _same(_ind(IndicatorType.bwMfi, c, hist: true), [for (final k in c) (k.h - k.l) / k.v], 'BW MFI');

    final up = _ind(IndicatorType.fractals, c, line: 0), dn = _ind(IndicatorType.fractals, c, line: 1);
    var ups = 0;
    for (var i = 2; i < c.length - 2; i++) {
      final isUp = c[i].h > c[i + 1].h && c[i].h > c[i + 2].h && c[i].h >= c[i - 1].h && c[i].h >= c[i - 2].h;
      final isDn = c[i].l < c[i + 1].l && c[i].l < c[i + 2].l && c[i].l <= c[i - 1].l && c[i].l <= c[i - 2].l;
      expect(up[i], isUp ? c[i].h : null, reason: 'fractal up at $i');
      expect(dn[i], isDn ? c[i].l : null, reason: 'fractal down at $i');
      if (isUp) ups++;
    }
    expect(ups, greaterThan(10));
    expect(up[c.length - 1], isNull); // the last two bars can't be a fractal yet
  });

  test('Ichimoku: Tenkan / Kijun / Senkou mid-ranges, Chikou = close', () {
    double mid(int i, int p) => (_hh(c, i, p) + _ll(c, i, p)) / 2;
    _same(_ind(IndicatorType.ichimoku, c, line: 0), [for (var i = 0; i < c.length; i++) i < 8 ? null : mid(i, 9)], 'Tenkan');
    _same(_ind(IndicatorType.ichimoku, c, line: 1), [for (var i = 0; i < c.length; i++) i < 25 ? null : mid(i, 26)], 'Kijun');
    _same(_ind(IndicatorType.ichimoku, c, line: 2), [for (var i = 0; i < c.length; i++) i < 25 ? null : (mid(i, 9) + mid(i, 26)) / 2], 'Senkou A');
    _same(_ind(IndicatorType.ichimoku, c, line: 3), [for (var i = 0; i < c.length; i++) i < 51 ? null : mid(i, 52)], 'Senkou B');
    _same(_ind(IndicatorType.ichimoku, c, line: 4), close, 'Chikou');
  });

  test('DEMA, TEMA, TRIX built from the EMA', () {
    final e1 = refEma(close, 14), e2 = refEma(e1, 14), e3 = refEma(e2, 14);
    _same(_ind(IndicatorType.dema, c), [for (var i = 0; i < c.length; i++) e2[i] == null ? null : 2 * e1[i]! - e2[i]!], 'DEMA');
    _same(_ind(IndicatorType.tema, c), [for (var i = 0; i < c.length; i++) e3[i] == null ? null : 3 * e1[i]! - 3 * e2[i]! + e3[i]!], 'TEMA');
    _same(_ind(IndicatorType.trix, c), [for (var i = 0; i < c.length; i++) (i == 0 || e3[i - 1] == null) ? null : (e3[i]! - e3[i - 1]!) / e3[i - 1]!], 'TRIX');
  });

  test('Parabolic SAR never sits inside the bar it is drawn on, and flips with the trend', () {
    final sar = _ind(IndicatorType.psar, c);
    var flips = 0;
    for (var i = 2; i < c.length; i++) {
      final s = sar[i]!;
      expect(s <= c[i].l || s >= c[i].h, isTrue, reason: 'SAR inside bar $i');
      if ((sar[i - 1]! < c[i - 1].l) != (s < c[i].l)) flips++;
    }
    expect(flips, greaterThan(5));
  });
}
