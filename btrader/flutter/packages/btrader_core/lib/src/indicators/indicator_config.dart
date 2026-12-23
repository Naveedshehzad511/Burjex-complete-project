import 'engine.dart';

/// The indicator types the chart can draw. Overlays render on the price pane;
/// oscillators render in their own sub-pane with an independent scale.
enum IndicatorType {
  sma, ema, wma, bollinger, rsi, macd, stochastic, atr, cci, adx, psar, volume, ichimoku,
  // MT5's other standard indicators.
  adxMt5, ama, dema, envelopes, frama, stdDev, tema, vidya, bearsPower, bullsPower, chaikin, deMarker, force, momentum, osma, rvi, trix, williamsR, accDist, mfi, obv, ac, alligator, ao, fractals, gator, bwMfi,
  // Added later; new values go at the END so saved configs keep their names.
  smma,
}

/// MT5's indicator groups, in the order of its "Add indicator" list.
enum IndicatorCategory { trend, oscillators, volumes, billWilliams }

extension IndicatorCategoryLabel on IndicatorCategory {
  String get label => switch (this) {
        IndicatorCategory.trend => 'Trend',
        IndicatorCategory.oscillators => 'Oscillators',
        IndicatorCategory.volumes => 'Volumes',
        IndicatorCategory.billWilliams => 'Bill Williams',
      };
}

/// An editable numeric parameter of an indicator (period, multiplier, …).
class IndicatorParamField {
  final String key;
  final String label;
  final double min;
  final double max;
  final bool isInt;
  final double? step; // editor increment; defaults to 1 (int) or 0.1 (double)
  const IndicatorParamField(this.key, this.label,
      {this.min = 1, this.max = 500, this.isInt = true, this.step});
}

extension IndicatorTypeMeta on IndicatorType {
  String get displayName => switch (this) {
        IndicatorType.sma => 'Simple MA',
        IndicatorType.ema => 'Exponential MA',
        IndicatorType.wma => 'Weighted MA',
        IndicatorType.smma => 'Smoothed MA',
        IndicatorType.bollinger => 'Bollinger Bands',
        IndicatorType.rsi => 'RSI',
        IndicatorType.macd => 'MACD',
        IndicatorType.stochastic => 'Stochastic',
        IndicatorType.atr => 'ATR',
        IndicatorType.cci => 'CCI',
        IndicatorType.adx => 'ADX Wilder',
        IndicatorType.psar => 'Parabolic SAR',
        IndicatorType.volume => 'Volume',
        IndicatorType.ichimoku => 'Ichimoku Cloud',
        IndicatorType.adxMt5 => 'Average Directional Movement Index',
        IndicatorType.ama => 'Adaptive Moving Average',
        IndicatorType.dema => 'Double Exponential MA',
        IndicatorType.envelopes => 'Envelopes',
        IndicatorType.frama => 'Fractal Adaptive MA',
        IndicatorType.stdDev => 'Standard Deviation',
        IndicatorType.tema => 'Triple Exponential MA',
        IndicatorType.vidya => 'Variable Index Dynamic Average',
        IndicatorType.bearsPower => 'Bears Power',
        IndicatorType.bullsPower => 'Bulls Power',
        IndicatorType.chaikin => 'Chaikin Oscillator',
        IndicatorType.deMarker => 'DeMarker',
        IndicatorType.force => 'Force Index',
        IndicatorType.momentum => 'Momentum',
        IndicatorType.osma => 'Moving Average of Oscillator',
        IndicatorType.rvi => 'Relative Vigor Index',
        IndicatorType.trix => 'Triple Exponential Average',
        IndicatorType.williamsR => "Williams' Percent Range",
        IndicatorType.accDist => 'Accumulation/Distribution',
        IndicatorType.mfi => 'Money Flow Index',
        IndicatorType.obv => 'On Balance Volume',
        IndicatorType.ac => 'Accelerator Oscillator',
        IndicatorType.alligator => 'Alligator',
        IndicatorType.ao => 'Awesome Oscillator',
        IndicatorType.fractals => 'Fractals',
        IndicatorType.gator => 'Gator Oscillator',
        IndicatorType.bwMfi => 'Market Facilitation Index',
      };

  String get shortName => switch (this) {
        IndicatorType.sma => 'SMA',
        IndicatorType.ema => 'EMA',
        IndicatorType.wma => 'WMA',
        IndicatorType.smma => 'SMMA',
        IndicatorType.bollinger => 'BB',
        IndicatorType.rsi => 'RSI',
        IndicatorType.macd => 'MACD',
        IndicatorType.stochastic => 'Stoch',
        IndicatorType.atr => 'ATR',
        IndicatorType.cci => 'CCI',
        IndicatorType.adx => 'ADX',
        IndicatorType.psar => 'SAR',
        IndicatorType.volume => 'Vol',
        IndicatorType.ichimoku => 'Ichimoku',
        IndicatorType.adxMt5 => 'ADX',
        IndicatorType.ama => 'AMA',
        IndicatorType.dema => 'DEMA',
        IndicatorType.envelopes => 'Env',
        IndicatorType.frama => 'FrAMA',
        IndicatorType.stdDev => 'StdDev',
        IndicatorType.tema => 'TEMA',
        IndicatorType.vidya => 'VIDYA',
        IndicatorType.bearsPower => 'Bears',
        IndicatorType.bullsPower => 'Bulls',
        IndicatorType.chaikin => 'CHO',
        IndicatorType.deMarker => 'DeM',
        IndicatorType.force => 'Force',
        IndicatorType.momentum => 'Mom',
        IndicatorType.osma => 'OsMA',
        IndicatorType.rvi => 'RVI',
        IndicatorType.trix => 'TRIX',
        IndicatorType.williamsR => 'WPR',
        IndicatorType.accDist => 'A/D',
        IndicatorType.mfi => 'MFI',
        IndicatorType.obv => 'OBV',
        IndicatorType.ac => 'AC',
        IndicatorType.alligator => 'Alligator',
        IndicatorType.ao => 'AO',
        IndicatorType.fractals => 'Fractals',
        IndicatorType.gator => 'Gator',
        IndicatorType.bwMfi => 'BW MFI',
      };

  /// True → drawn over the candles (shares the price scale).
  /// False → drawn in a separate oscillator pane below the chart.
  bool get isOverlay => switch (this) {
        IndicatorType.sma ||
        IndicatorType.ema ||
        IndicatorType.wma ||
        IndicatorType.smma ||
        IndicatorType.bollinger ||
        IndicatorType.psar ||
        IndicatorType.ichimoku ||
        IndicatorType.ama ||
        IndicatorType.dema ||
        IndicatorType.envelopes ||
        IndicatorType.frama ||
        IndicatorType.tema ||
        IndicatorType.vidya ||
        IndicatorType.alligator ||
        IndicatorType.fractals =>
          true,
        _ => false,
      };

  /// The group MT5 lists it under.
  IndicatorCategory get category => switch (this) {
        IndicatorType.rsi ||
        IndicatorType.macd ||
        IndicatorType.stochastic ||
        IndicatorType.atr ||
        IndicatorType.cci ||
        IndicatorType.bearsPower ||
        IndicatorType.bullsPower ||
        IndicatorType.chaikin ||
        IndicatorType.deMarker ||
        IndicatorType.force ||
        IndicatorType.momentum ||
        IndicatorType.osma ||
        IndicatorType.rvi ||
        IndicatorType.trix ||
        IndicatorType.williamsR =>
          IndicatorCategory.oscillators,
        IndicatorType.volume || IndicatorType.accDist || IndicatorType.mfi || IndicatorType.obv => IndicatorCategory.volumes,
        IndicatorType.ac ||
        IndicatorType.alligator ||
        IndicatorType.ao ||
        IndicatorType.fractals ||
        IndicatorType.gator ||
        IndicatorType.bwMfi =>
          IndicatorCategory.billWilliams,
        _ => IndicatorCategory.trend,
      };

  /// Whether the indicator is computed from a selectable price source. The
  /// OHLC-based indicators (ATR, Stochastic, CCI, ADX, PSAR, Volume) ignore it.
  bool get usesSource => switch (this) {
        IndicatorType.atr ||
        IndicatorType.stochastic ||
        IndicatorType.cci ||
        IndicatorType.adx ||
        IndicatorType.psar ||
        IndicatorType.volume ||
        IndicatorType.ichimoku ||
        IndicatorType.adxMt5 ||
        IndicatorType.bearsPower ||
        IndicatorType.bullsPower ||
        IndicatorType.chaikin ||
        IndicatorType.deMarker ||
        IndicatorType.force ||
        IndicatorType.rvi ||
        IndicatorType.williamsR ||
        IndicatorType.accDist ||
        IndicatorType.mfi ||
        IndicatorType.obv ||
        IndicatorType.ac ||
        IndicatorType.alligator ||
        IndicatorType.ao ||
        IndicatorType.fractals ||
        IndicatorType.gator ||
        IndicatorType.bwMfi =>
          false,
        _ => true,
      };

  List<IndicatorParamField> get paramFields => switch (this) {
        IndicatorType.sma ||
        IndicatorType.ema ||
        IndicatorType.wma ||
        IndicatorType.smma ||
        IndicatorType.rsi ||
        IndicatorType.atr =>
          const [IndicatorParamField('period', 'Period')],
        IndicatorType.bollinger => const [
            IndicatorParamField('period', 'Period'),
            IndicatorParamField('mult', 'Std Dev', min: 0.1, max: 10, isInt: false),
          ],
        IndicatorType.macd => const [
            IndicatorParamField('fast', 'Fast'),
            IndicatorParamField('slow', 'Slow'),
            IndicatorParamField('signal', 'Signal'),
          ],
        IndicatorType.stochastic => const [
            IndicatorParamField('kPeriod', '%K Period'),
            IndicatorParamField('kSlow', '%K Slowing'),
            IndicatorParamField('dPeriod', '%D Period'),
          ],
        IndicatorType.cci || IndicatorType.adx => const [IndicatorParamField('period', 'Period')],
        IndicatorType.psar => const [
            IndicatorParamField('step', 'Step', min: 0.001, max: 1, isInt: false, step: 0.01),
            IndicatorParamField('max', 'Max Step', min: 0.01, max: 1, isInt: false, step: 0.02),
          ],
        // MT5's Volumes: the bar thickness (its "Width" style), 1 = a thin line as in MT5.
        IndicatorType.volume => const [IndicatorParamField('width', 'Width', max: 5)],
        IndicatorType.ichimoku => const [
            IndicatorParamField('tenkan', 'Tenkan'),
            IndicatorParamField('kijun', 'Kijun'),
            IndicatorParamField('senkouB', 'Senkou B'),
            IndicatorParamField('displacement', 'Shift'),
          ],
        IndicatorType.adxMt5 ||
        IndicatorType.dema ||
        IndicatorType.frama ||
        IndicatorType.stdDev ||
        IndicatorType.tema ||
        IndicatorType.bearsPower ||
        IndicatorType.bullsPower ||
        IndicatorType.deMarker ||
        IndicatorType.force ||
        IndicatorType.momentum ||
        IndicatorType.rvi ||
        IndicatorType.trix ||
        IndicatorType.williamsR ||
        IndicatorType.mfi =>
          const [IndicatorParamField('period', 'Period')],
        IndicatorType.ama => const [
            IndicatorParamField('period', 'Period'),
            IndicatorParamField('fast', 'Fast EMA'),
            IndicatorParamField('slow', 'Slow EMA'),
          ],
        IndicatorType.envelopes => const [
            IndicatorParamField('period', 'Period'),
            IndicatorParamField('deviation', 'Deviation %', min: 0.01, max: 10, isInt: false, step: 0.05),
          ],
        IndicatorType.vidya => const [
            IndicatorParamField('cmo', 'CMO period'),
            IndicatorParamField('period', 'EMA period'),
          ],
        IndicatorType.chaikin => const [
            IndicatorParamField('fast', 'Fast'),
            IndicatorParamField('slow', 'Slow'),
          ],
        IndicatorType.osma => const [
            IndicatorParamField('fast', 'Fast'),
            IndicatorParamField('slow', 'Slow'),
            IndicatorParamField('signal', 'Signal'),
          ],
        IndicatorType.alligator || IndicatorType.gator => const [
            IndicatorParamField('jaw', 'Jaw period'),
            IndicatorParamField('jawShift', 'Jaw shift', min: 0),
            IndicatorParamField('teeth', 'Teeth period'),
            IndicatorParamField('teethShift', 'Teeth shift', min: 0),
            IndicatorParamField('lips', 'Lips period'),
            IndicatorParamField('lipsShift', 'Lips shift', min: 0),
          ],
        IndicatorType.accDist ||
        IndicatorType.obv ||
        IndicatorType.ac ||
        IndicatorType.ao ||
        IndicatorType.fractals ||
        IndicatorType.bwMfi =>
          const [],
      };

  Map<String, double> get defaultParams => switch (this) {
        IndicatorType.sma => {'period': 20},
        IndicatorType.ema => {'period': 20},
        IndicatorType.wma => {'period': 20},
        IndicatorType.smma => {'period': 20},
        IndicatorType.bollinger => {'period': 20, 'mult': 2},
        IndicatorType.rsi => {'period': 14},
        IndicatorType.macd => {'fast': 12, 'slow': 26, 'signal': 9},
        IndicatorType.stochastic => {'kPeriod': 5, 'kSlow': 3, 'dPeriod': 3}, // MT5's defaults
        IndicatorType.atr => {'period': 14},
        IndicatorType.cci => {'period': 20},
        IndicatorType.adx => {'period': 14},
        IndicatorType.psar => {'step': 0.02, 'max': 0.2},
        IndicatorType.volume => {'width': 1},
        IndicatorType.ichimoku => {'tenkan': 9, 'kijun': 26, 'senkouB': 52, 'displacement': 26},
        IndicatorType.adxMt5 => {'period': 14},
        IndicatorType.ama => {'period': 9, 'fast': 2, 'slow': 30},
        IndicatorType.dema => {'period': 14},
        IndicatorType.envelopes => {'period': 14, 'deviation': 0.1},
        IndicatorType.frama => {'period': 14},
        IndicatorType.stdDev => {'period': 20},
        IndicatorType.tema => {'period': 14},
        IndicatorType.vidya => {'cmo': 9, 'period': 12},
        IndicatorType.bearsPower => {'period': 13},
        IndicatorType.bullsPower => {'period': 13},
        IndicatorType.chaikin => {'fast': 3, 'slow': 10},
        IndicatorType.deMarker => {'period': 14},
        IndicatorType.force => {'period': 13},
        IndicatorType.momentum => {'period': 14},
        IndicatorType.osma => {'fast': 12, 'slow': 26, 'signal': 9},
        IndicatorType.rvi => {'period': 10},
        IndicatorType.trix => {'period': 14},
        IndicatorType.williamsR => {'period': 14},
        IndicatorType.accDist => {},
        IndicatorType.mfi => {'period': 14},
        IndicatorType.obv => {},
        IndicatorType.ac => {},
        IndicatorType.alligator => {'jaw': 13, 'jawShift': 8, 'teeth': 8, 'teethShift': 5, 'lips': 5, 'lipsShift': 3},
        IndicatorType.ao => {},
        IndicatorType.fractals => {},
        IndicatorType.gator => {'jaw': 13, 'jawShift': 8, 'teeth': 8, 'teethShift': 5, 'lips': 5, 'lipsShift': 3},
        IndicatorType.bwMfi => {},
      };

  /// Human labels for each drawn line, in order (drives the color editor too).
  List<String> get lineLabels => switch (this) {
        IndicatorType.sma => const ['SMA'],
        IndicatorType.ema => const ['EMA'],
        IndicatorType.wma => const ['WMA'],
        IndicatorType.smma => const ['SMMA'],
        IndicatorType.bollinger => const ['Upper', 'Basis', 'Lower'],
        IndicatorType.rsi => const ['RSI'],
        IndicatorType.macd => const ['MACD', 'Signal'],
        IndicatorType.stochastic => const ['%K', '%D'],
        IndicatorType.atr => const ['ATR'],
        IndicatorType.cci => const ['CCI'],
        IndicatorType.adx => const ['ADX', '+DI', '-DI'],
        IndicatorType.psar => const ['SAR'],
        IndicatorType.volume => const ['Volume up', 'Volume down'],
        IndicatorType.ichimoku => const ['Tenkan', 'Kijun', 'Senkou A', 'Senkou B', 'Chikou'],
        IndicatorType.adxMt5 => const ['ADX', '+DI', '-DI'],
        IndicatorType.ama => const ['AMA'],
        IndicatorType.dema => const ['DEMA'],
        IndicatorType.envelopes => const ['Upper', 'Lower'],
        IndicatorType.frama => const ['FrAMA'],
        IndicatorType.stdDev => const ['StdDev'],
        IndicatorType.tema => const ['TEMA'],
        IndicatorType.vidya => const ['VIDYA'],
        IndicatorType.bearsPower => const ['Bears'],
        IndicatorType.bullsPower => const ['Bulls'],
        IndicatorType.chaikin => const ['CHO'],
        IndicatorType.deMarker => const ['DeMarker'],
        IndicatorType.force => const ['Force'],
        IndicatorType.momentum => const ['Momentum'],
        IndicatorType.osma => const ['OsMA'],
        IndicatorType.rvi => const ['RVI', 'Signal'],
        IndicatorType.trix => const ['TRIX'],
        IndicatorType.williamsR => const ['%R'],
        IndicatorType.accDist => const ['A/D'],
        IndicatorType.mfi => const ['MFI'],
        IndicatorType.obv => const ['OBV'],
        IndicatorType.ac => const ['AC'],
        IndicatorType.alligator => const ['Jaw', 'Teeth', 'Lips'],
        IndicatorType.ao => const ['AO'],
        IndicatorType.fractals => const ['Up', 'Down'],
        IndicatorType.gator => const ['Upper', 'Lower'],
        IndicatorType.bwMfi => const ['MFI'],
      };

  /// Default line colors (ARGB), one per entry in [lineLabels].
  List<int> get defaultColors => switch (this) {
        IndicatorType.sma => const [0xFF2196F3],
        IndicatorType.ema => const [0xFFFF9800],
        IndicatorType.wma => const [0xFFAB47BC],
        IndicatorType.smma => const [0xFF26A69A],
        IndicatorType.bollinger => const [0xFF42A5F5, 0xFF90A4AE, 0xFF42A5F5],
        IndicatorType.rsi => const [0xFF7E57C2],
        IndicatorType.macd => const [0xFF9E9E9E, 0xFFEF5350], // MT5: grey bars, red signal
        IndicatorType.stochastic => const [0xFF2196F3, 0xFFFF7043],
        IndicatorType.atr => const [0xFF26A69A],
        IndicatorType.cci => const [0xFF26A69A],
        IndicatorType.adx => const [0xFFFFB74D, 0xFF42A5F5, 0xFFEF5350],
        IndicatorType.psar => const [0xFF26C6DA],
        IndicatorType.volume => const [0xFF26A69A, 0xFFEF5350],
        IndicatorType.ichimoku => const [0xFF2196F3, 0xFFEF5350, 0xFF66BB6A, 0xFFEF9A9A, 0xFF9C7BF0],
        IndicatorType.adxMt5 => const [0xFF42A5F5, 0xFF66BB6A, 0xFFFFB74D],
        IndicatorType.ama => const [0xFFEF5350],
        IndicatorType.dema => const [0xFFEF5350],
        IndicatorType.envelopes => const [0xFF2196F3, 0xFFEF5350],
        IndicatorType.frama => const [0xFFEF5350],
        IndicatorType.stdDev => const [0xFF2196F3],
        IndicatorType.tema => const [0xFFEF5350],
        IndicatorType.vidya => const [0xFFEF5350],
        IndicatorType.bearsPower => const [0xFF90A4AE],
        IndicatorType.bullsPower => const [0xFF90A4AE],
        IndicatorType.chaikin => const [0xFF2196F3],
        IndicatorType.deMarker => const [0xFF2196F3],
        IndicatorType.force => const [0xFF2196F3],
        IndicatorType.momentum => const [0xFF2196F3],
        IndicatorType.osma => const [0xFF90A4AE],
        IndicatorType.rvi => const [0xFF66BB6A, 0xFFEF5350],
        IndicatorType.trix => const [0xFFEF5350],
        IndicatorType.williamsR => const [0xFF2196F3],
        IndicatorType.accDist => const [0xFF2196F3],
        IndicatorType.mfi => const [0xFF2196F3],
        IndicatorType.obv => const [0xFF2196F3],
        IndicatorType.ac => const [0xFF66BB6A],
        IndicatorType.alligator => const [0xFF2196F3, 0xFFEF5350, 0xFF66BB6A],
        IndicatorType.ao => const [0xFF66BB6A],
        IndicatorType.fractals => const [0xFF90A4AE, 0xFF90A4AE],
        IndicatorType.gator => const [0xFF66BB6A, 0xFFEF5350],
        IndicatorType.bwMfi => const [0xFF66BB6A],
      };
}

/// A configured indicator instance: type + parameters + colors + on/off. Held
/// in [chartIndicatorsProvider] and persisted to disk as JSON.
class IndicatorConfig {
  final String id;
  final IndicatorType type;
  final bool enabled;
  final IndicatorSource source;
  final Map<String, double> params;
  final List<int> colors; // ARGB, aligned to type.lineLabels

  const IndicatorConfig({
    required this.id,
    required this.type,
    this.enabled = true,
    this.source = IndicatorSource.close,
    required this.params,
    required this.colors,
  });

  /// A fresh config with the type's default params/colors.
  factory IndicatorConfig.defaults(IndicatorType type, String id) => IndicatorConfig(
        id: id,
        type: type,
        enabled: true,
        source: IndicatorSource.close,
        params: Map<String, double>.from(type.defaultParams),
        colors: List<int>.from(type.defaultColors),
      );

  int paramInt(String key) => (params[key] ?? type.defaultParams[key] ?? 0).round();
  double paramDouble(String key) => params[key] ?? type.defaultParams[key] ?? 0;

  IndicatorConfig copyWith({
    bool? enabled,
    IndicatorSource? source,
    Map<String, double>? params,
    List<int>? colors,
  }) =>
      IndicatorConfig(
        id: id,
        type: type,
        enabled: enabled ?? this.enabled,
        source: source ?? this.source,
        params: params ?? this.params,
        colors: colors ?? this.colors,
      );

  /// Short "type period" summary for the manage list, e.g. "EMA 20" or
  /// "MACD 12,26,9".
  String get summary {
    // MT5 names the pane "Volumes"; its only setting is the bar width, which is not worth repeating.
    if (type == IndicatorType.volume) return 'Volumes';
    final ps = type.paramFields
        .map((f) => f.isInt ? paramInt(f.key).toString() : _fmt(paramDouble(f.key)))
        .join(',');
    return '${type.shortName} $ps';
  }

  static String _fmt(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'enabled': enabled,
        'source': source.name,
        'params': params,
        'colors': colors,
      };

  factory IndicatorConfig.fromJson(Map<String, dynamic> j) {
    final type = IndicatorType.values.firstWhere(
      (t) => t.name == j['type'],
      orElse: () => IndicatorType.sma,
    );
    return IndicatorConfig(
      id: j['id'] as String,
      type: type,
      enabled: j['enabled'] as bool? ?? true,
      source: IndicatorSource.values.firstWhere(
        (s) => s.name == j['source'],
        orElse: () => IndicatorSource.close,
      ),
      params: (j['params'] as Map?)?.map((k, v) => MapEntry(k as String, (v as num).toDouble())) ??
          Map<String, double>.from(type.defaultParams),
      colors: _colorsFor(type, (j['colors'] as List?)?.map((e) => (e as num).toInt()).toList()),
    );
  }

  /// Saved colours, or the type's defaults. A Volume saved before it had MT5's two colours (one grey colour) takes
  /// MT5's green / red.
  static List<int> _colorsFor(IndicatorType type, List<int>? saved) {
    if (saved == null) return List<int>.from(type.defaultColors);
    if (type == IndicatorType.volume && saved.length < 2) return List<int>.from(type.defaultColors);
    return saved;
  }
}
