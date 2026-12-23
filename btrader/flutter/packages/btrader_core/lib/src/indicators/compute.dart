import '../models/candle.dart';
import 'engine.dart';
import 'engine_more.dart';
import 'indicator_config.dart';

/// One drawable line of an indicator, aligned 1:1 with the candle list. When
/// [dots] is true it's rendered as discrete points (e.g. Parabolic SAR) instead
/// of a connected line.
class ComputedLine {
  final List<double?> values;
  final int colorArgb;
  final double width;
  final String label;
  final bool dots;

  /// Horizontal render offset in bars: +N plots the value N bars into the future
  /// (Ichimoku Senkou spans), −N N bars in the past (Chikou). 0 = at its own bar.
  final int shift;

  const ComputedLine(this.values, this.colorArgb,
      {this.width = 1.4, this.label = '', this.dots = false, this.shift = 0});
}

/// How histogram bars are coloured: by sign (MACD), by whether the bar rose or fell from the previous one (Awesome /
/// Accelerator / Gator, as in MT5), or in the line's own colour (OsMA, Bears / Bulls Power).
enum HistColoring { sign, change, fixed }

/// A fully evaluated indicator, ready to render. Overlays are painted on the
/// price pane; the rest go in an oscillator sub-pane described by [guides],
/// [fixedRange], [zeroLine] and [histogram].
class ComputedIndicator {
  final String id;
  final IndicatorType type;
  final bool isOverlay;
  final List<ComputedLine> lines;

  /// MACD histogram (bars), sign-colored by the painter. Null for others.
  final ComputedLine? histogram;

  /// A second histogram in the same pane (Gator's lower half).
  final ComputedLine? histogram2;

  /// How [histogram] / [histogram2] are coloured.
  final HistColoring histColoring;

  /// Horizontal reference levels drawn inside an oscillator pane (e.g. RSI
  /// 30/70, Stochastic 20/80).
  final List<double> guides;

  /// Forces the oscillator pane's vertical range (e.g. 0..100 for RSI/Stoch).
  /// Null → the pane auto-scales to the visible data.
  final ({double lo, double hi})? fixedRange;

  /// Draw a zero baseline in the pane (MACD).
  final bool zeroLine;

  /// Volume pane, as MT5's Volumes: `lines[0]` drawn as bars rising from zero, `lines[0].width` pixels wide, in
  /// `lines[0]`'s colour when the volume is higher than the previous bar's and in `lines[1]`'s colour otherwise.
  final bool volumeBars;

  /// Ichimoku: fill the Kumo cloud between `lines[2]` (Senkou A) and `lines[3]`
  /// (Senkou B), and how many bars of future space the projection needs.
  final bool ichimokuCloud;
  final int futureShift;

  /// Display label for the oscillator pane header, e.g. "RSI 14".
  final String label;

  const ComputedIndicator({
    required this.id,
    required this.type,
    required this.isOverlay,
    required this.lines,
    this.histogram,
    this.histogram2,
    this.histColoring = HistColoring.sign,
    this.guides = const [],
    this.fixedRange,
    this.zeroLine = false,
    this.volumeBars = false,
    this.ichimokuCloud = false,
    this.futureShift = 0,
    this.label = '',
  });

  ComputedIndicator withLabel(String l) => ComputedIndicator(
        id: id,
        type: type,
        isOverlay: isOverlay,
        lines: lines,
        histogram: histogram,
        histogram2: histogram2,
        histColoring: histColoring,
        guides: guides,
        fixedRange: fixedRange,
        zeroLine: zeroLine,
        volumeBars: volumeBars,
        ichimokuCloud: ichimokuCloud,
        futureShift: futureShift,
        label: l,
      );

  /// Every value across all lines (for auto-scaling an oscillator pane).
  Iterable<double> get allValues sync* {
    for (final ln in lines) {
      for (final v in ln.values) {
        if (v != null) yield v;
      }
    }
    for (final h in [histogram, histogram2]) {
      if (h == null) continue;
      for (final v in h.values) {
        if (v != null) yield v;
      }
    }
  }
}

/// Evaluate one [IndicatorConfig] against a candle series. Pure/Flutter-free:
/// colors stay as ARGB ints. Returns null for a config whose type isn't handled.
ComputedIndicator computeIndicator(IndicatorConfig cfg, List<Candle> candles) {
  final t = cfg.type;
  final colors = cfg.colors;
  int color(int i) => i < colors.length ? colors[i] : (t.defaultColors.isNotEmpty ? t.defaultColors[i % t.defaultColors.length] : 0xFF2196F3);
  final labels = t.lineLabels;
  String lbl(int i) => i < labels.length ? labels[i] : '';

  List<double> src() => priceSeries(candles, cfg.source);

  ComputedIndicator overlay1(List<double?> v) =>
      ComputedIndicator(id: cfg.id, type: t, isOverlay: true, lines: [ComputedLine(v, color(0), width: 1.6, label: lbl(0))]);
  ComputedIndicator pane1(List<double?> v, {List<double> guides = const [], ({double lo, double hi})? range, bool zero = false}) =>
      ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [ComputedLine(v, color(0), width: 1.4, label: lbl(0))],
        guides: guides,
        fixedRange: range,
        zeroLine: zero,
      );
  ComputedIndicator histPane(List<double?> v, HistColoring coloring, {bool zero = true}) => ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: const [],
        histogram: ComputedLine(v, color(0), label: lbl(0)),
        histColoring: coloring,
        zeroLine: zero,
      );

  switch (t) {
    case IndicatorType.sma:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: true,
        lines: [ComputedLine(sma(src(), cfg.paramInt('period')), color(0), width: 1.6, label: lbl(0))],
      );
    case IndicatorType.ema:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: true,
        lines: [ComputedLine(ema(src(), cfg.paramInt('period')), color(0), width: 1.6, label: lbl(0))],
      );
    case IndicatorType.smma:
      return overlay1(smma(src(), cfg.paramInt('period')));
    case IndicatorType.wma:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: true,
        lines: [ComputedLine(wma(src(), cfg.paramInt('period')), color(0), width: 1.6, label: lbl(0))],
      );
    case IndicatorType.bollinger:
      final bb = bollinger(src(), cfg.paramInt('period'), cfg.paramDouble('mult'));
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: true,
        lines: [
          ComputedLine(bb.upper, color(0), width: 1.3, label: lbl(0)),
          ComputedLine(bb.middle, color(1), width: 1.2, label: lbl(1)),
          ComputedLine(bb.lower, color(2), width: 1.3, label: lbl(2)),
        ],
      );
    case IndicatorType.rsi:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [ComputedLine(rsi(src(), cfg.paramInt('period')), color(0), width: 1.4, label: lbl(0))],
        guides: const [30, 70],
        fixedRange: (lo: 0, hi: 100),
      );
    case IndicatorType.macd:
      // MT5: the MACD line drawn as bars in its own colour, the (SMA) signal as a line over them.
      final m = macd(src(), cfg.paramInt('fast'), cfg.paramInt('slow'), cfg.paramInt('signal'));
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [ComputedLine(m.signal, color(1), width: 1.4, label: lbl(1))],
        histogram: ComputedLine(m.macd, color(0), label: lbl(0)),
        histColoring: HistColoring.fixed,
        zeroLine: true,
      );
    case IndicatorType.stochastic:
      final s = stochastic(candles, cfg.paramInt('kPeriod'), cfg.paramInt('kSlow'), cfg.paramInt('dPeriod'));
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [
          ComputedLine(s.k, color(0), width: 1.4, label: lbl(0)),
          ComputedLine(s.d, color(1), width: 1.4, label: lbl(1)),
        ],
        guides: const [20, 80],
        fixedRange: (lo: 0, hi: 100),
      );
    case IndicatorType.atr:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [ComputedLine(atr(candles, cfg.paramInt('period')), color(0), width: 1.4, label: lbl(0))],
      );
    case IndicatorType.cci:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [ComputedLine(cci(candles, cfg.paramInt('period')), color(0), width: 1.4, label: lbl(0))],
        guides: const [-100, 100],
        zeroLine: true,
      );
    case IndicatorType.adx:
      final a = adx(candles, cfg.paramInt('period'));
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [
          ComputedLine(a.adx, color(0), width: 1.6, label: lbl(0)),
          ComputedLine(a.plusDi, color(1), width: 1.2, label: lbl(1)),
          ComputedLine(a.minusDi, color(2), width: 1.2, label: lbl(2)),
        ],
        guides: const [25],
        fixedRange: (lo: 0, hi: 100),
      );
    case IndicatorType.psar:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: true,
        lines: [ComputedLine(parabolicSar(candles, cfg.paramDouble('step'), cfg.paramDouble('max')), color(0), width: 2.4, label: lbl(0), dots: true)],
      );
    case IndicatorType.volume:
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: [
          ComputedLine([for (final k in candles) k.v], color(0), label: lbl(0), width: cfg.paramInt('width').clamp(1, 5).toDouble()),
          // Only carries the "volume fell" colour: no values of its own (kept aligned with the candles).
          ComputedLine(List<double?>.filled(candles.length, null), color(1), label: lbl(1)),
        ],
        volumeBars: true,
      );
    case IndicatorType.ichimoku:
      final ich = ichimoku(candles, cfg.paramInt('tenkan'), cfg.paramInt('kijun'), cfg.paramInt('senkouB'));
      final disp = cfg.paramInt('displacement');
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: true,
        lines: [
          ComputedLine(ich.tenkan, color(0), width: 1.3, label: lbl(0)),
          ComputedLine(ich.kijun, color(1), width: 1.3, label: lbl(1)),
          ComputedLine(ich.senkouA, color(2), width: 1.0, label: lbl(2), shift: disp),
          ComputedLine(ich.senkouB, color(3), width: 1.0, label: lbl(3), shift: disp),
          ComputedLine(ich.chikou, color(4), width: 1.2, label: lbl(4), shift: -disp),
        ],
        ichimokuCloud: true,
        futureShift: disp,
      );
    case IndicatorType.adxMt5:
      final a = adxEma(candles, cfg.paramInt('period'));
      return ComputedIndicator(id: cfg.id, type: t, isOverlay: false, lines: [
        ComputedLine(a.adx, color(0), width: 1.6, label: lbl(0)),
        ComputedLine(a.plusDi, color(1), width: 1.2, label: lbl(1)),
        ComputedLine(a.minusDi, color(2), width: 1.2, label: lbl(2)),
      ]);
    case IndicatorType.ama:
      return overlay1(ama(src(), cfg.paramInt('period'), cfg.paramInt('fast'), cfg.paramInt('slow')));
    case IndicatorType.dema:
      return overlay1(dema(src(), cfg.paramInt('period')));
    case IndicatorType.tema:
      return overlay1(tema(src(), cfg.paramInt('period')));
    case IndicatorType.frama:
      return overlay1(frama(candles, src(), cfg.paramInt('period')));
    case IndicatorType.vidya:
      return overlay1(vidya(src(), cfg.paramInt('cmo'), cfg.paramInt('period')));
    case IndicatorType.envelopes:
      final e = envelopes(src(), cfg.paramInt('period'), cfg.paramDouble('deviation'));
      return ComputedIndicator(id: cfg.id, type: t, isOverlay: true, lines: [
        ComputedLine(e.upper, color(0), width: 1.3, label: lbl(0)),
        ComputedLine(e.lower, color(1), width: 1.3, label: lbl(1)),
      ]);
    case IndicatorType.stdDev:
      return pane1(stdDev(src(), cfg.paramInt('period')));
    case IndicatorType.bearsPower:
      return histPane(bearsPower(candles, cfg.paramInt('period')), HistColoring.fixed);
    case IndicatorType.bullsPower:
      return histPane(bullsPower(candles, cfg.paramInt('period')), HistColoring.fixed);
    case IndicatorType.chaikin:
      return pane1(chaikinOsc(candles, cfg.paramInt('fast'), cfg.paramInt('slow')), zero: true);
    case IndicatorType.deMarker:
      return pane1(deMarker(candles, cfg.paramInt('period')), guides: const [0.3, 0.7], range: (lo: 0, hi: 1));
    case IndicatorType.force:
      return pane1(forceIndex(candles, cfg.paramInt('period')), zero: true);
    case IndicatorType.momentum:
      return pane1(momentum(src(), cfg.paramInt('period')), guides: const [100]);
    case IndicatorType.osma:
      final m = macd(src(), cfg.paramInt('fast'), cfg.paramInt('slow'), cfg.paramInt('signal'));
      return histPane(m.hist, HistColoring.fixed);
    case IndicatorType.rvi:
      final r = rvi(candles, cfg.paramInt('period'));
      return ComputedIndicator(id: cfg.id, type: t, isOverlay: false, zeroLine: true, lines: [
        ComputedLine(r.rvi, color(0), width: 1.4, label: lbl(0)),
        ComputedLine(r.signal, color(1), width: 1.2, label: lbl(1)),
      ]);
    case IndicatorType.trix:
      return pane1(trix(src(), cfg.paramInt('period')), zero: true);
    case IndicatorType.williamsR:
      return pane1(williamsR(candles, cfg.paramInt('period')), guides: const [-20, -80], range: (lo: -100, hi: 0));
    case IndicatorType.accDist:
      return pane1(accDist(candles));
    case IndicatorType.mfi:
      return pane1(mfi(candles, cfg.paramInt('period')), guides: const [20, 80], range: (lo: 0, hi: 100));
    case IndicatorType.obv:
      return pane1(obv(candles));
    case IndicatorType.ao:
      return histPane(awesome(candles), HistColoring.change);
    case IndicatorType.ac:
      return histPane(accelerator(candles), HistColoring.change);
    case IndicatorType.bwMfi:
      return histPane(bwMfi(candles), HistColoring.change, zero: false);
    case IndicatorType.alligator:
      final a = alligator(candles, cfg.paramInt('jaw'), cfg.paramInt('teeth'), cfg.paramInt('lips'));
      final shifts = [cfg.paramInt('jawShift'), cfg.paramInt('teethShift'), cfg.paramInt('lipsShift')];
      final maxShift = shifts.reduce((a, b) => a > b ? a : b);
      return ComputedIndicator(id: cfg.id, type: t, isOverlay: true, futureShift: maxShift, lines: [
        ComputedLine(a.jaw, color(0), width: 1.3, label: lbl(0), shift: shifts[0]),
        ComputedLine(a.teeth, color(1), width: 1.3, label: lbl(1), shift: shifts[1]),
        ComputedLine(a.lips, color(2), width: 1.3, label: lbl(2), shift: shifts[2]),
      ]);
    case IndicatorType.fractals:
      final f = fractals(candles);
      return ComputedIndicator(id: cfg.id, type: t, isOverlay: true, lines: [
        ComputedLine(f.up, color(0), width: 3.2, label: lbl(0), dots: true),
        ComputedLine(f.down, color(1), width: 3.2, label: lbl(1), dots: true),
      ]);
    case IndicatorType.gator:
      final g = gator(candles, cfg.paramInt('jaw'), cfg.paramInt('jawShift'), cfg.paramInt('teeth'), cfg.paramInt('teethShift'),
          cfg.paramInt('lips'), cfg.paramInt('lipsShift'));
      return ComputedIndicator(
        id: cfg.id,
        type: t,
        isOverlay: false,
        lines: const [],
        histogram: ComputedLine(g.upper, color(0), label: lbl(0)),
        histogram2: ComputedLine(g.lower, color(1), label: lbl(1)),
        histColoring: HistColoring.change,
        zeroLine: true,
      );
  }
}
