import 'dart:ui';

import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/widgets/drawing_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('old saved drawings still load, new fields round-trip', () {
    final old = DrawingObject.fromJson({
      'id': 'trendline-1',
      'symbol': 'EURUSD',
      'type': 'trendline',
      'anchors': [
        {'t': 1, 'p': 1.1},
        {'t': 2, 'p': 1.2},
      ],
      'color': 0xFF42A5F5,
    });
    expect(old.hidden, isFalse);
    expect(old.text, isNull);
    expect(old.visibleOn('h1'), isTrue);

    final t = DrawingObject(
      id: 'text-1',
      symbol: 'EURUSD',
      type: DrawingType.text,
      anchors: const [DrawingAnchor(5, 1.3)],
      colorArgb: 0xFFFFFFFF,
      text: 'Buy zone',
      hidden: true,
    );
    final back = DrawingObject.fromJson(t.toJson());
    expect(back.type, DrawingType.text);
    expect(back.text, 'Buy zone');
    expect(back.hidden, isTrue);
    expect(back.visibleOn('h1'), isFalse, reason: 'a hidden object is not drawn on any timeframe');
    expect(back.copyWith(hidden: false).visibleOn('h1'), isTrue);
  });

  test('every type has a group and a sensible point count', () {
    for (final t in DrawingType.values) {
      expect(t.label, isNotEmpty);
      expect(t.anchorCount, inInclusiveRange(1, 5));
      expect(DrawingGroup.values, contains(t.group));
    }
    expect(DrawingType.pitchfork.anchorCount, 3);
    expect(DrawingType.elliottImpulse.anchorCount, 5);
    expect(DrawingType.text.anchorCount, 1);
  });

  test('seeded anchors give each many-point tool all its points', () {
    for (final t in DrawingType.values) {
      if (t.anchorCount < 2) continue;
      final pts = seedAnchorPixels(t, const Offset(10, 100), const Offset(110, 40));
      expect(pts.length, t.anchorCount, reason: t.name);
      expect(pts[0], const Offset(10, 100), reason: '${t.name} starts where the finger went down');
    }
  });

  test('geometry: channel lines are parallel, time zones follow Fibonacci', () {
    final ch = drawingShape(DrawingType.equidistantChannel,
        const [Offset(0, 100), Offset(100, 50), Offset(0, 140)], 400, 0, (_) => '')!;
    expect(ch.segs.length, 2);
    final (a, b) = ch.segs[1];
    expect(a, const Offset(0, 140));
    expect(b, const Offset(100, 90));

    final tz = drawingShape(DrawingType.fibTimeZones, const [Offset(10, 0), Offset(20, 0)], 400, 0, (_) => '')!;
    final xs = [for (final (p, _) in tz.segs) p.dx];
    expect(xs.take(6), [10, 20, 30, 40, 60, 90]);

    final fan = drawingShape(DrawingType.gannFan, const [Offset(0, 100), Offset(10, 90)], 400, 0, (_) => '')!;
    expect(fan.segs.length, kGannFanRatios.length);
  });

  test('regression channel fits the closes', () {
    final bars = [for (var i = 0; i < 10; i++) Candle(t: i * 60, o: 0, h: 0, l: 0, c: 1.0 + i * 0.01, v: 0)];
    final r = regressionAnchors(bars, 0, 540, stdDev: false);
    expect(r.length, 6);
    expect(r[0].price, closeTo(1.0, 1e-9));
    expect(r[1].price, closeTo(1.09, 1e-9));
    expect(r[2].price - r[0].price, closeTo(0, 1e-9), reason: 'closes on a straight line: no band');
    expect(regressionAnchors(bars, 0, 0, stdDev: true), isEmpty);
  });
}
