import 'dart:math' as math;
import 'dart:ui';

import 'package:btrader_core/btrader_core.dart';

/// Pixel geometry of the MT5 objects that are built from several lines (channels, Gann, the Fibonacci tools other
/// than the retracement, Elliott waves, triangle). The painter draws exactly these lines and the hit-test measures
/// the touch against the same lines, so what is seen is what is grabbed.
class DrawingShape {
  final List<(Offset, Offset)> segs = [];

  /// Circle arcs: (centre, radius, start angle, sweep), angles in radians as Canvas.drawArc takes them.
  final List<(Offset, double, double, double)> arcs = [];

  /// Small labels: (where the label's top-left goes, text).
  final List<(Offset, String)> labels = [];

  /// A light fill under the object (channel body, triangle).
  Path? fill;
}

const double _far = 4000; // "to the edge of the plot"; everything is clipped to the price pane

Offset _unit(Offset d) => d.distance == 0 ? Offset.zero : d / d.distance;

String _pct(double lv) {
  final s = (lv * 100).toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// [p] are the anchors already in pixels. [top] is the top of the price pane (labels on vertical lines go there),
/// [priceAt] formats the price at a pixel y. Returns null for the types the chart draws itself.
DrawingShape? drawingShape(
    DrawingType type, List<Offset> p, double chartW, double top, String Function(double y) priceAt) {
  final s = DrawingShape();
  if (p.length < type.anchorCount && type != DrawingType.regressionChannel && type != DrawingType.stdDevChannel) {
    return null;
  }
  switch (type) {
    case DrawingType.cycleLines:
    case DrawingType.fibTimeZones:
      final dx = p[1].dx - p[0].dx;
      if (dx.abs() < 2) {
        s.segs.add((Offset(p[0].dx, -_far), Offset(p[0].dx, _far)));
        break;
      }
      final steps = type == DrawingType.fibTimeZones ? kFibTimeZones : [for (var k = 0; k < 400; k++) k];
      for (final n in steps) {
        final x = p[0].dx + n * dx;
        if ((dx > 0 && x > chartW + 4) || (dx < 0 && x < -4)) break;
        s.segs.add((Offset(x, -_far), Offset(x, _far)));
        if (type == DrawingType.fibTimeZones) s.labels.add((Offset(x + 3, top + 2), '$n'));
      }
      break;
    case DrawingType.equidistantChannel:
    case DrawingType.fibChannel:
      final o = _parallelOffset(p[0], p[1], p[2]);
      if (type == DrawingType.equidistantChannel) {
        s.segs.add((p[0], p[1]));
        s.segs.add((p[0] + o, p[1] + o));
        s.fill = Path()
          ..moveTo(p[0].dx, p[0].dy)
          ..lineTo(p[1].dx, p[1].dy)
          ..lineTo((p[1] + o).dx, (p[1] + o).dy)
          ..lineTo((p[0] + o).dx, (p[0] + o).dy)
          ..close();
      } else {
        for (final lv in kFibChannelLevels) {
          final a = p[0] + o * lv, b = p[1] + o * lv;
          s.segs.add((a, b));
          s.labels.add((Offset(math.max(a.dx, b.dx) + 3, (a.dx > b.dx ? a.dy : b.dy) - 6), _pct(lv)));
        }
      }
      break;
    case DrawingType.pitchfork:
      final mid = (p[1] + p[2]) / 2;
      final u = _unit(mid - p[0]);
      s.segs.add((p[0], p[0] + u * _far));
      s.segs.add((p[1], p[1] + u * _far));
      s.segs.add((p[2], p[2] + u * _far));
      s.segs.add((p[1], p[2]));
      break;
    case DrawingType.gannLine:
      s.segs.add((p[0], p[0] + _unit(p[1] - p[0]) * _far));
      s.labels.add((p[1] + const Offset(4, -12), '1x1'));
      break;
    case DrawingType.gannFan:
      final d = p[1] - p[0];
      if (d.distance == 0) break;
      for (final (t, pr) in kGannFanRatios) {
        final dir = Offset(d.dx * t, d.dy * pr);
        final u = _unit(dir);
        s.segs.add((p[0], p[0] + u * _far));
        s.labels.add((p[0] + u * math.max(140.0, d.distance * 2) + const Offset(3, -10), '${t}x$pr'));
      }
      break;
    case DrawingType.gannGrid:
      final d = p[1] - p[0];
      if (d.dx.abs() < 3) break;
      final step = d.dx.abs();
      final u1 = _unit(d), u2 = _unit(Offset(d.dx, -d.dy));
      final kMin = ((-chartW * 2 - p[0].dx) / step).floor(), kMax = ((chartW * 3 - p[0].dx) / step).ceil();
      for (var k = math.max(kMin, -150); k <= math.min(kMax, 150); k++) {
        final o = Offset(p[0].dx + k * step, p[0].dy);
        s.segs.add((o - u1 * _far, o + u1 * _far));
        s.segs.add((o - u2 * _far, o + u2 * _far));
      }
      break;
    case DrawingType.fibFan:
      for (final lv in kFibFanLevels) {
        final t = Offset(p[1].dx, p[0].dy + lv * (p[1].dy - p[0].dy));
        s.segs.add((p[0], p[0] + _unit(t - p[0]) * _far));
        s.labels.add((t + const Offset(3, -11), _pct(lv)));
      }
      break;
    case DrawingType.fibArcs:
      final r = (p[1] - p[0]).distance;
      final upper = p[0].dy < p[1].dy; // the arcs face back toward the first point, as MT5 draws them
      s.segs.add((p[0], p[1]));
      for (final lv in kFibArcLevels) {
        s.arcs.add((p[1], r * lv, upper ? math.pi : 0, math.pi));
        s.labels.add((Offset(p[1].dx + 3, p[1].dy + (upper ? -r * lv - 11 : r * lv)), _pct(lv)));
      }
      break;
    case DrawingType.fibExpansion:
      s.segs.add((p[0], p[1]));
      s.segs.add((p[1], p[2]));
      final left = math.min(p[1].dx, p[2].dx);
      for (final lv in kFibExpansionLevels) {
        final y = p[2].dy + lv * (p[1].dy - p[0].dy);
        s.segs.add((Offset(left, y), Offset(chartW, y)));
        s.labels.add((Offset(left + 2, y - 10), '${_pct(lv)}  ${priceAt(y)}'));
      }
      break;
    case DrawingType.elliottImpulse:
    case DrawingType.elliottCorrection:
      final names = type == DrawingType.elliottImpulse ? const ['1', '2', '3', '4', '5'] : const ['A', 'B', 'C'];
      for (var i = 0; i + 1 < p.length; i++) {
        s.segs.add((p[i], p[i + 1]));
      }
      for (var i = 0; i < p.length && i < names.length; i++) {
        // A top sits above its point, a bottom below it.
        final prev = i > 0 ? p[i - 1].dy : null, next = i + 1 < p.length ? p[i + 1].dy : null;
        final isTop = (prev == null || p[i].dy <= prev) && (next == null || p[i].dy <= next);
        s.labels.add((p[i] + Offset(-6, isTop ? -16 : 4), '(${names[i]})'));
      }
      break;
    case DrawingType.triangle:
      s.segs.addAll([(p[0], p[1]), (p[1], p[2]), (p[2], p[0])]);
      s.fill = Path()
        ..moveTo(p[0].dx, p[0].dy)
        ..lineTo(p[1].dx, p[1].dy)
        ..lineTo(p[2].dx, p[2].dy)
        ..close();
      break;
    case DrawingType.regressionChannel:
    case DrawingType.stdDevChannel:
      // [p] here are the six points regressionAnchors() gives: centre, upper, lower (start and end each).
      if (p.length < 6) {
        if (p.length >= 2) s.segs.add((p[0], p[1]));
        break;
      }
      s.segs.addAll([(p[0], p[1]), (p[2], p[3]), (p[4], p[5])]);
      s.fill = Path()
        ..moveTo(p[2].dx, p[2].dy)
        ..lineTo(p[3].dx, p[3].dy)
        ..lineTo(p[5].dx, p[5].dy)
        ..lineTo(p[4].dx, p[4].dy)
        ..close();
      break;
    default:
      return null;
  }
  return s;
}

/// The shift that carries the line [a]-[b] onto the parallel through [c] (vertical, as MT5's channels move).
Offset _parallelOffset(Offset a, Offset b, Offset c) {
  final dx = b.dx - a.dx;
  if (dx.abs() < 0.5) return Offset(c.dx - a.dx, 0);
  final yOn = a.dy + (c.dx - a.dx) * (b.dy - a.dy) / dx;
  return Offset(0, c.dy - yOn);
}

/// MT5's linear regression channel and standard deviation channel over the bars between the two anchor times:
/// the least-squares line of the closes, and the band around it - at the largest distance of a close from the line
/// (regression channel) or at one standard deviation (standard deviation channel). Returns six anchors: centre,
/// upper and lower line, start and end each; empty when fewer than two bars lie in the range.
List<DrawingAnchor> regressionAnchors(List<Candle> bars, int t1, int t2, {required bool stdDev}) {
  final lo = math.min(t1, t2), hi = math.max(t1, t2);
  final pts = [
    for (final c in bars)
      if (c.t >= lo && c.t <= hi) c
  ];
  if (pts.length < 2) return const [];
  final n = pts.length;
  double sx = 0, sy = 0, sxx = 0, sxy = 0;
  for (var i = 0; i < n; i++) {
    sx += i;
    sy += pts[i].c;
    sxx += i * i;
    sxy += i * pts[i].c;
  }
  final den = n * sxx - sx * sx;
  final b = den == 0 ? 0.0 : (n * sxy - sx * sy) / den;
  final a = (sy - b * sx) / n;
  double maxDev = 0, ss = 0;
  for (var i = 0; i < n; i++) {
    final dv = pts[i].c - (a + b * i);
    if (dv.abs() > maxDev) maxDev = dv.abs();
    ss += dv * dv;
  }
  final w = stdDev ? math.sqrt(ss / n) : maxDev;
  final y0 = a, y1 = a + b * (n - 1);
  final ta = pts.first.t, tb = pts.last.t;
  return [
    DrawingAnchor(ta, y0),
    DrawingAnchor(tb, y1),
    DrawingAnchor(ta, y0 + w),
    DrawingAnchor(tb, y1 + w),
    DrawingAnchor(ta, y0 - w),
    DrawingAnchor(tb, y1 - w),
  ];
}

/// Extra anchors for a tool drawn with one drag from [a] to [b] (pixels), as MT5 places them: the points the
/// drag does not give are set at a sensible spot and can then be dragged one by one.
List<Offset> seedAnchorPixels(DrawingType type, Offset a, Offset b) {
  final d = b - a;
  final gap = math.max(36.0, d.dy.abs() * 0.5);
  switch (type) {
    case DrawingType.equidistantChannel:
    case DrawingType.fibChannel:
      return [a, b, a + Offset(0, d.dy <= 0 ? gap : -gap)];
    case DrawingType.pitchfork:
      return [a, b, a + Offset(d.dx * 1.5, d.dy * 0.4)];
    case DrawingType.fibExpansion:
      return [a, b, b + Offset(d.dx * 0.5, -d.dy * 0.5)];
    case DrawingType.triangle:
      return [a, b, Offset(b.dx, a.dy)];
    case DrawingType.elliottImpulse:
      // (1) is where the finger went down; (2) retraces below it, (3) and (5) make the new highs.
      const fx = [0.0, 0.2, 0.55, 0.75, 1.0], fy = [0.0, -0.3, 0.65, 0.35, 1.0];
      return [for (var i = 0; i < 5; i++) a + Offset(d.dx * fx[i], d.dy * fy[i])];
    case DrawingType.elliottCorrection:
      return [a, a + Offset(d.dx * 0.5, d.dy * 0.55), b];
    default:
      return [a, b];
  }
}
