/// User-drawn chart objects: MT5's lines, channels, Gann, Fibonacci, Elliott, shapes, arrows and text.
/// Anchors are stored in chart space — (time, price) — not pixels, so a drawing
/// stays pinned to the same bars/levels through pan, zoom and timeframe changes.

enum DrawingType {
  horizontalLine,
  trendline,
  fibRetracement,
  verticalLine,
  ray,
  arrow,
  rectangle,
  ellipse,
  // MT5 objects added later. New values go at the END so saved drawings keep their names.
  cycleLines,
  equidistantChannel,
  regressionChannel,
  stdDevChannel,
  pitchfork,
  gannLine,
  gannFan,
  gannGrid,
  fibTimeZones,
  fibFan,
  fibArcs,
  fibChannel,
  fibExpansion,
  elliottImpulse,
  elliottCorrection,
  triangle,
  text,
  arrowUp,
  arrowDown,
  thumbsUp,
  thumbsDown,
  checkSign,
  stopSign,
}

/// MT5's object groups, in the order its Objects list shows them.
enum DrawingGroup { lines, channels, gann, fibonacci, elliott, shapes, arrows }

extension DrawingGroupMeta on DrawingGroup {
  String get label => switch (this) {
        DrawingGroup.lines => 'Lines',
        DrawingGroup.channels => 'Channels',
        DrawingGroup.gann => 'Gann',
        DrawingGroup.fibonacci => 'Fibonacci',
        DrawingGroup.elliott => 'Elliott',
        DrawingGroup.shapes => 'Shapes',
        DrawingGroup.arrows => 'Arrows & text',
      };
}

extension DrawingTypeMeta on DrawingType {
  String get label => switch (this) {
        DrawingType.horizontalLine => 'Horizontal line',
        DrawingType.trendline => 'Trend line',
        DrawingType.fibRetracement => 'Fib retracement',
        DrawingType.verticalLine => 'Vertical line',
        DrawingType.ray => 'Ray',
        DrawingType.arrow => 'Arrow',
        DrawingType.rectangle => 'Rectangle',
        DrawingType.ellipse => 'Ellipse',
        DrawingType.cycleLines => 'Cycle lines',
        DrawingType.equidistantChannel => 'Equidistant channel',
        DrawingType.regressionChannel => 'Linear regression channel',
        DrawingType.stdDevChannel => 'Standard deviation channel',
        DrawingType.pitchfork => 'Andrews pitchfork',
        DrawingType.gannLine => 'Gann line',
        DrawingType.gannFan => 'Gann fan',
        DrawingType.gannGrid => 'Gann grid',
        DrawingType.fibTimeZones => 'Fib time zones',
        DrawingType.fibFan => 'Fib fan',
        DrawingType.fibArcs => 'Fib arcs',
        DrawingType.fibChannel => 'Fib channel',
        DrawingType.fibExpansion => 'Fib expansion',
        DrawingType.elliottImpulse => 'Elliott impulse wave',
        DrawingType.elliottCorrection => 'Elliott correction wave',
        DrawingType.triangle => 'Triangle',
        DrawingType.text => 'Text',
        DrawingType.arrowUp => 'Arrow up',
        DrawingType.arrowDown => 'Arrow down',
        DrawingType.thumbsUp => 'Thumbs up',
        DrawingType.thumbsDown => 'Thumbs down',
        DrawingType.checkSign => 'Check sign',
        DrawingType.stopSign => 'Stop sign',
      };

  String get shortLabel => switch (this) {
        DrawingType.horizontalLine => 'H-Line',
        DrawingType.trendline => 'Trend',
        DrawingType.fibRetracement => 'Fib',
        DrawingType.verticalLine => 'V-Line',
        DrawingType.ray => 'Ray',
        DrawingType.arrow => 'Arrow',
        DrawingType.rectangle => 'Rect',
        DrawingType.ellipse => 'Ellipse',
        DrawingType.cycleLines => 'Cycles',
        DrawingType.equidistantChannel => 'Channel',
        DrawingType.regressionChannel => 'Regression',
        DrawingType.stdDevChannel => 'StdDev',
        DrawingType.pitchfork => 'Pitchfork',
        DrawingType.gannLine => 'Gann line',
        DrawingType.gannFan => 'Gann fan',
        DrawingType.gannGrid => 'Gann grid',
        DrawingType.fibTimeZones => 'Fib time',
        DrawingType.fibFan => 'Fib fan',
        DrawingType.fibArcs => 'Fib arcs',
        DrawingType.fibChannel => 'Fib channel',
        DrawingType.fibExpansion => 'Fib exp.',
        DrawingType.elliottImpulse => 'Impulse',
        DrawingType.elliottCorrection => 'Correction',
        DrawingType.triangle => 'Triangle',
        DrawingType.text => 'Text',
        DrawingType.arrowUp => 'Up',
        DrawingType.arrowDown => 'Down',
        DrawingType.thumbsUp => 'Thumbs up',
        DrawingType.thumbsDown => 'Thumbs down',
        DrawingType.checkSign => 'Check',
        DrawingType.stopSign => 'Stop',
      };

  DrawingGroup get group => switch (this) {
        DrawingType.horizontalLine ||
        DrawingType.verticalLine ||
        DrawingType.trendline ||
        DrawingType.ray ||
        DrawingType.arrow ||
        DrawingType.cycleLines =>
          DrawingGroup.lines,
        DrawingType.equidistantChannel ||
        DrawingType.regressionChannel ||
        DrawingType.stdDevChannel ||
        DrawingType.pitchfork =>
          DrawingGroup.channels,
        DrawingType.gannLine || DrawingType.gannFan || DrawingType.gannGrid => DrawingGroup.gann,
        DrawingType.fibRetracement ||
        DrawingType.fibTimeZones ||
        DrawingType.fibFan ||
        DrawingType.fibArcs ||
        DrawingType.fibChannel ||
        DrawingType.fibExpansion =>
          DrawingGroup.fibonacci,
        DrawingType.elliottImpulse || DrawingType.elliottCorrection => DrawingGroup.elliott,
        DrawingType.rectangle || DrawingType.ellipse || DrawingType.triangle => DrawingGroup.shapes,
        DrawingType.text ||
        DrawingType.arrowUp ||
        DrawingType.arrowDown ||
        DrawingType.thumbsUp ||
        DrawingType.thumbsDown ||
        DrawingType.checkSign ||
        DrawingType.stopSign =>
          DrawingGroup.arrows,
      };

  /// Placed with one tap (no drag): lines through one point, text and the arrow signs.
  bool get singlePoint =>
      this == DrawingType.horizontalLine ||
      this == DrawingType.verticalLine ||
      this == DrawingType.text ||
      isSign;

  /// MT5's arrow / sign objects (one glyph at one point).
  bool get isSign =>
      this == DrawingType.arrowUp ||
      this == DrawingType.arrowDown ||
      this == DrawingType.thumbsUp ||
      this == DrawingType.thumbsDown ||
      this == DrawingType.checkSign ||
      this == DrawingType.stopSign;

  /// Number of anchor points the object has once placed. Two-point tools are drawn with one touch-drag; tools with
  /// more points get the rest placed for them from that drag (as MT5 does) and each point can then be dragged.
  int get anchorCount => switch (this) {
        _ when singlePoint => 1,
        DrawingType.pitchfork ||
        DrawingType.equidistantChannel ||
        DrawingType.fibChannel ||
        DrawingType.fibExpansion ||
        DrawingType.triangle ||
        DrawingType.elliottCorrection =>
          3,
        DrawingType.elliottImpulse => 5,
        _ => 2,
      };

  /// Anchors whose price does not matter (only the time is used): the line follows the bars.
  bool get timeOnly =>
      this == DrawingType.verticalLine ||
      this == DrawingType.cycleLines ||
      this == DrawingType.fibTimeZones ||
      this == DrawingType.regressionChannel ||
      this == DrawingType.stdDevChannel;

  int get defaultColor => switch (this) {
        DrawingType.horizontalLine => 0xFFFFB74D,
        DrawingType.trendline => 0xFF42A5F5,
        DrawingType.fibRetracement => 0xFF26A69A,
        DrawingType.verticalLine => 0xFFFFB74D,
        DrawingType.ray => 0xFF42A5F5,
        DrawingType.arrow => 0xFFEF5350,
        DrawingType.rectangle => 0xFFAB47BC,
        DrawingType.ellipse => 0xFF26C6DA,
        DrawingType.cycleLines => 0xFF90A4AE,
        DrawingType.equidistantChannel => 0xFF42A5F5,
        DrawingType.regressionChannel => 0xFF5C6BC0,
        DrawingType.stdDevChannel => 0xFF7E57C2,
        DrawingType.pitchfork => 0xFF26C6DA,
        DrawingType.gannLine || DrawingType.gannFan || DrawingType.gannGrid => 0xFF66BB6A,
        DrawingType.fibTimeZones ||
        DrawingType.fibFan ||
        DrawingType.fibArcs ||
        DrawingType.fibChannel ||
        DrawingType.fibExpansion =>
          0xFF26A69A,
        DrawingType.elliottImpulse || DrawingType.elliottCorrection => 0xFFFFCA28,
        DrawingType.triangle => 0xFFFF7043,
        DrawingType.text => 0xFF2196F3, // blue reads on the light and the dark chart
        DrawingType.arrowUp || DrawingType.thumbsUp || DrawingType.checkSign => 0xFF26A69A,
        DrawingType.arrowDown || DrawingType.thumbsDown || DrawingType.stopSign => 0xFFEF5350,
      };
}

/// MT5 line styles for a drawing: solid, dashed, dotted.
enum DrawingLineStyle { solid, dashed, dotted }

/// Standard Fibonacci retracement levels (0 → 1).
const List<double> kFibLevels = [0.0, 0.236, 0.382, 0.5, 0.618, 0.786, 1.0];

/// MT5 default levels of the other Fibonacci objects.
const List<int> kFibTimeZones = [0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89];
const List<double> kFibFanLevels = [0.382, 0.5, 0.618, 1.0];
const List<double> kFibArcLevels = [0.382, 0.5, 0.618];
const List<double> kFibChannelLevels = [0.0, 0.618, 1.0, 1.618, 2.618];
const List<double> kFibExpansionLevels = [0.0, 0.618, 1.0, 1.618, 2.618];

/// Gann fan rays as (time units, price units) of the 1x1 line set by the two anchors.
const List<(int, int)> kGannFanRatios = [(1, 8), (1, 4), (1, 3), (1, 2), (1, 1), (2, 1), (3, 1), (4, 1), (8, 1)];

/// A single (time, price) anchor point in chart space.
class DrawingAnchor {
  final int t; // epoch seconds
  final double price;
  const DrawingAnchor(this.t, this.price);

  Map<String, dynamic> toJson() => {'t': t, 'p': price};
  factory DrawingAnchor.fromJson(Map<String, dynamic> j) =>
      DrawingAnchor((j['t'] as num).toInt(), (j['p'] as num).toDouble());
}

class DrawingObject {
  final String id;
  final String symbol;
  final DrawingType type;
  final List<DrawingAnchor> anchors;
  final int colorArgb;

  /// MT5 object properties. Older saved drawings have none of these and get the old look
  /// (solid, width 1, filled box, all timeframes, drawn over the candles).
  final DrawingLineStyle lineStyle;
  final int width; // 1..5
  final bool fill; // rectangle / ellipse only
  final bool background; // drawn under the candles
  final String? name; // user name; null = [displayName] default
  final Set<String>? timeframes; // Timeframe names it shows on; null = all
  final bool hidden; // MT5 Objects list "eye": kept but not drawn
  final String? text; // Text object's label

  const DrawingObject({
    required this.id,
    required this.symbol,
    required this.type,
    required this.anchors,
    required this.colorArgb,
    this.lineStyle = DrawingLineStyle.solid,
    this.width = 1,
    this.fill = true,
    this.background = false,
    this.name,
    this.timeframes,
    this.hidden = false,
    this.text,
  });

  bool get supportsFill =>
      type == DrawingType.rectangle || type == DrawingType.ellipse || type == DrawingType.triangle;

  /// MT5-style object name, e.g. "Rectangle 51738" (number taken from the unique id).
  String get displayName {
    final n = name?.trim();
    if (n != null && n.isNotEmpty) return n;
    final digits = id.replaceAll(RegExp(r'[^0-9]'), '');
    final tail = digits.length > 5 ? digits.substring(digits.length - 5) : digits;
    return tail.isEmpty ? type.label : '${type.label} $tail';
  }

  /// Shown on the chart's timeframe [tfName] (a `Timeframe.name`)?
  bool visibleOn(String tfName) => !hidden && (timeframes == null || timeframes!.contains(tfName));

  DrawingObject copyWith({
    String? id,
    List<DrawingAnchor>? anchors,
    int? colorArgb,
    DrawingLineStyle? lineStyle,
    int? width,
    bool? fill,
    bool? background,
    String? name,
    Set<String>? timeframes,
    bool allTimeframes = false,
    bool? hidden,
    String? text,
  }) =>
      DrawingObject(
        id: id ?? this.id,
        symbol: symbol,
        type: type,
        anchors: anchors ?? this.anchors,
        colorArgb: colorArgb ?? this.colorArgb,
        lineStyle: lineStyle ?? this.lineStyle,
        width: width ?? this.width,
        fill: fill ?? this.fill,
        background: background ?? this.background,
        name: name ?? this.name,
        timeframes: allTimeframes ? null : (timeframes ?? this.timeframes),
        hidden: hidden ?? this.hidden,
        text: text ?? this.text,
      );

  /// Copy with anchor [index] replaced (used by drag-to-move).
  DrawingObject withAnchor(int index, DrawingAnchor a) {
    if (index < 0 || index >= anchors.length) return this;
    final list = [...anchors];
    list[index] = a;
    return copyWith(anchors: list);
  }

  /// Short "type @ price" summary for the manage list.
  String summary(int digits) {
    switch (type) {
      case DrawingType.horizontalLine:
        return 'Horizontal @ ${anchors.first.price.toStringAsFixed(digits)}';
      case DrawingType.trendline:
        return 'Trend ${anchors.first.price.toStringAsFixed(digits)} → ${anchors.last.price.toStringAsFixed(digits)}';
      case DrawingType.fibRetracement:
        return 'Fib ${anchors.first.price.toStringAsFixed(digits)} → ${anchors.last.price.toStringAsFixed(digits)}';
      case DrawingType.verticalLine:
        return 'Vertical line';
      case DrawingType.text:
        return '"${text ?? ''}" @ ${anchors.first.price.toStringAsFixed(digits)}';
      default:
        if (type.timeOnly) return type.label;
        if (anchors.length == 1) return '${type.label} @ ${anchors.first.price.toStringAsFixed(digits)}';
        return '${type.label} ${anchors.first.price.toStringAsFixed(digits)} → ${anchors.last.price.toStringAsFixed(digits)}';
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'symbol': symbol,
        'type': type.name,
        'anchors': anchors.map((a) => a.toJson()).toList(),
        'color': colorArgb,
        'style': lineStyle.name,
        'width': width,
        'fill': fill,
        'bg': background,
        if (name != null) 'name': name,
        if (timeframes != null) 'tfs': timeframes!.toList(),
        if (hidden) 'hidden': true,
        if (text != null) 'text': text,
      };

  factory DrawingObject.fromJson(Map<String, dynamic> j) => DrawingObject(
        id: j['id'] as String,
        symbol: j['symbol'] as String,
        type: DrawingType.values.firstWhere(
          (t) => t.name == j['type'],
          orElse: () => DrawingType.horizontalLine,
        ),
        anchors: (j['anchors'] as List)
            .map((e) => DrawingAnchor.fromJson(e as Map<String, dynamic>))
            .toList(),
        colorArgb: (j['color'] as num?)?.toInt() ?? 0xFFFFB74D,
        lineStyle: DrawingLineStyle.values.firstWhere((s) => s.name == j['style'], orElse: () => DrawingLineStyle.solid),
        width: ((j['width'] as num?)?.toInt() ?? 1).clamp(1, 5),
        fill: j['fill'] as bool? ?? true,
        background: j['bg'] as bool? ?? false,
        name: j['name'] as String?,
        timeframes: (j['tfs'] as List?)?.map((e) => e as String).toSet(),
        hidden: j['hidden'] as bool? ?? false,
        text: j['text'] as String?,
      );
}
