import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart' show kAppFontFamily;
import 'package:flutter/material.dart';

const kLandingNavy = Color(0xFF002D58);
const _cyan = Color(0xFF29B6F6);

/// Animated hero of the app landing, on white: silver 3D candlesticks floating in depth, a brand
/// navy trend arrow that sweeps up through them, and gold / silver coins ($ € £ ₿) that drift and
/// flip around it.
///
/// Everything is painted (no video, no network, no package), so it is light and sharp at any
/// size. The motion loops seamlessly every 12 seconds; with the phone's "remove animations"
/// setting on, it holds a still frame with the arrow fully drawn.
class LandingHero extends StatefulWidget {
  const LandingHero({super.key});

  @override
  State<LandingHero> createState() => _LandingHeroState();
}

class _LandingHeroState extends State<LandingHero> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 12));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (still) {
      _c.stop();
      _c.value = 0.45;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, __) => CustomPaint(painter: _HeroPainter(_c.value), size: Size.infinite),
      ),
    );
  }
}

class _Candle {
  const _Candle(this.fx, this.fy, this.h, this.depth, this.phase, this.up);
  final double fx, fy; // centre, as a fraction of the hero
  final double h; // body height, fraction of the hero height
  final double depth; // 1 = front, smaller = further back
  final double phase;
  final bool up;
}

class _Coin {
  const _Coin(this.fx, this.fy, this.r, this.symbol, this.gold, this.phase, this.spin);
  final double fx, fy, r; // r: radius as a fraction of the hero's shorter side
  final String symbol;
  final bool gold;
  final double phase;
  final int spin; // whole flips per loop (keeps the loop seamless)
}

class _HeroPainter extends CustomPainter {
  _HeroPainter(this.t);
  final double t; // 0..1

  static const _tau = 2 * math.pi;

  static const _candles = [
    _Candle(0.10, 0.62, 0.20, 0.70, 0.0, true),
    _Candle(0.22, 0.52, 0.30, 0.85, 1.1, false),
    _Candle(0.34, 0.60, 0.16, 0.60, 2.3, true),
    _Candle(0.47, 0.40, 0.26, 0.75, 3.0, true),
    _Candle(0.60, 0.50, 0.34, 0.95, 4.2, false),
    _Candle(0.73, 0.30, 0.24, 0.65, 5.1, true),
    _Candle(0.86, 0.38, 0.32, 0.88, 0.6, true),
  ];

  static const _coins = [
    _Coin(0.16, 0.30, 0.085, r'$', true, 0.0, 1),
    _Coin(0.80, 0.68, 0.095, '₿', false, 1.6, 1),
    _Coin(0.40, 0.82, 0.065, '€', false, 3.2, 2),
    _Coin(0.66, 0.16, 0.060, '£', true, 4.4, 2),
    _Coin(0.36, 0.12, 0.045, r'$', false, 2.2, 1),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final a = _tau * t;
    final m = math.min(w, h);

    // Soft light behind the scene, so the white has some depth.
    final glowC = Offset(w * 0.55, h * 0.45);
    canvas.drawCircle(
      glowC,
      m * 0.62,
      Paint()
        ..shader = RadialGradient(colors: [const Color(0xFFE3F2FD).withValues(alpha: 0.9), Colors.white.withValues(alpha: 0)])
            .createShader(Rect.fromCircle(center: glowC, radius: m * 0.62)),
    );

    // Candles, back to front.
    final order = [..._candles]..sort((x, y) => x.depth.compareTo(y.depth));
    for (final c in order) {
      _candle(canvas, w, h, c, a);
    }

    // Coins behind the arrow (the small, far ones) ...
    for (final c in _coins.where((c) => c.r < 0.07)) {
      _coin(canvas, w, h, m, c, a);
    }
    _arrow(canvas, w, h);
    // ... and in front of it.
    for (final c in _coins.where((c) => c.r >= 0.07)) {
      _coin(canvas, w, h, m, c, a);
    }
  }

  void _candle(Canvas canvas, double w, double h, _Candle c, double a) {
    final s = c.depth;
    final cx = w * c.fx;
    final cy = h * c.fy + h * 0.018 * math.sin(a + c.phase); // gentle float
    final bw = math.min(w, h) * 0.075 * s;
    final bh = h * c.h * s;
    final body = Rect.fromCenter(center: Offset(cx, cy), width: bw, height: bh);
    final fade = 0.55 + 0.45 * s; // far candles are lighter

    // Soft shadow on the "floor".
    final floorY = h * 0.94;
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, floorY), width: bw * 1.6, height: bw * 0.35),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.06 * s)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );

    // Wick.
    final wick = Paint()
      ..color = Color.lerp(Colors.white, const Color(0xFF8A929C), fade)!
      ..strokeWidth = math.max(1.2, 2.2 * s)
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(cx, body.top - bh * 0.35), Offset(cx, body.bottom + bh * 0.28), wick);

    // Body: a silver cylinder (light band left of centre, darker edges).
    final rr = RRect.fromRectAndRadius(body, Radius.circular(bw * 0.18));
    canvas.drawRRect(
      rr,
      Paint()
        ..shader = LinearGradient(colors: [
          Color.lerp(Colors.white, const Color(0xFFA9B0B9), fade)!,
          Colors.white,
          Color.lerp(Colors.white, const Color(0xFFDDE1E6), fade)!,
          Color.lerp(Colors.white, const Color(0xFF9AA2AC), fade)!,
        ], stops: const [0, 0.35, 0.65, 1]).createShader(body),
    );
    // A thin brand tint on the cap: green-ish for up, navy for down.
    final cap = Rect.fromLTWH(body.left, body.top, body.width, math.min(bw * 0.28, bh * 0.2));
    canvas.drawRRect(
      RRect.fromRectAndCorners(cap, topLeft: Radius.circular(bw * 0.18), topRight: Radius.circular(bw * 0.18)),
      Paint()..color = (c.up ? const Color(0xFF22C55E) : kLandingNavy).withValues(alpha: 0.22 * fade),
    );
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0xFF8A929C).withValues(alpha: 0.35 * fade),
    );
  }

  void _arrow(Canvas canvas, double w, double h) {
    // Drawn in over the first 45% of the loop, held, then faded out before it starts again.
    final grow = Curves.easeInOutCubic.transform((t / 0.45).clamp(0.0, 1.0));
    final alpha = t < 0.85 ? 1.0 : 1 - (t - 0.85) / 0.15;
    if (grow <= 0.01 || alpha <= 0) return;

    final p0 = Offset(w * 0.06, h * 0.86);
    final p1 = Offset(w * 0.42, h * 0.78);
    final p2 = Offset(w * 0.58, h * 0.34);
    final p3 = Offset(w * 0.86, h * 0.14);
    Offset at(double u) {
      final v = 1 - u;
      return p0 * (v * v * v) + p1 * (3 * v * v * u) + p2 * (3 * v * u * u) + p3 * (u * u * u);
    }

    final path = Path()..moveTo(p0.dx, p0.dy);
    const steps = 60;
    for (var i = 1; i <= steps; i++) {
      final p = at(grow * i / steps);
      path.lineTo(p.dx, p.dy);
    }
    final tip = at(grow);
    final before = at(math.max(0, grow - 0.02));
    final dir = tip - before;
    final ang = math.atan2(dir.dy, dir.dx);
    final m = math.min(w, h);
    final width = m * 0.035;

    // Shadow, then the gradient stroke.
    canvas.drawPath(
      path.shift(Offset(0, m * 0.03)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..color = Colors.black.withValues(alpha: 0.08 * alpha)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..shader = LinearGradient(colors: [
          _cyan.withValues(alpha: 0.15 * alpha),
          _cyan.withValues(alpha: alpha),
          kLandingNavy.withValues(alpha: alpha),
        ], stops: const [0, 0.45, 1])
            .createShader(Rect.fromPoints(p0, p3)),
    );

    // Arrowhead: two faces (light and dark) so it reads as a 3D wedge.
    final len = m * 0.11, half = m * 0.07;
    canvas.save();
    canvas.translate(tip.dx, tip.dy);
    canvas.rotate(ang);
    final nose = Offset(len * 0.55, 0);
    final back = Offset(-len * 0.45, 0);
    final top = Offset(-len * 0.6, -half);
    final bottom = Offset(-len * 0.6, half);
    canvas.drawPath(
      Path()
        ..moveTo(nose.dx, nose.dy)
        ..lineTo(top.dx, top.dy)
        ..lineTo(back.dx, back.dy)
        ..close(),
      Paint()..color = const Color(0xFF1E5A96).withValues(alpha: alpha),
    );
    canvas.drawPath(
      Path()
        ..moveTo(nose.dx, nose.dy)
        ..lineTo(bottom.dx, bottom.dy)
        ..lineTo(back.dx, back.dy)
        ..close(),
      Paint()..color = kLandingNavy.withValues(alpha: alpha),
    );
    canvas.restore();
  }

  void _coin(Canvas canvas, double w, double h, double m, _Coin c, double a) {
    final r = m * c.r;
    final centre = Offset(
      w * c.fx + m * 0.02 * math.cos(a + c.phase),
      h * c.fy + m * 0.035 * math.sin(a + c.phase),
    );
    final flip = math.cos(c.spin * a + c.phase); // -1..1: which face, and how edge-on
    final sx = math.max(0.12, flip.abs());

    final face = c.gold
        ? const [Color(0xFFFFF1C1), Color(0xFFF5B93D), Color(0xFFC98A12)]
        : const [Colors.white, Color(0xFFDDE1E6), Color(0xFF9AA2AC)];
    final rim = c.gold ? const Color(0xFFB07810) : const Color(0xFF858D97);

    // Shadow.
    canvas.drawOval(
      Rect.fromCenter(center: centre + Offset(0, r * 1.25), width: r * 1.6 * sx + r * 0.4, height: r * 0.35),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.07)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );

    canvas.save();
    canvas.translate(centre.dx, centre.dy);
    // Edge thickness: a darker disc peeking out on the side the coin is turning away from.
    final edge = (1 - sx) * r * 0.22 * (flip >= 0 ? 1 : -1);
    canvas.save();
    canvas.scale(sx, 1);
    canvas.drawCircle(Offset(edge / sx, 0), r, Paint()..color = rim);
    final disc = Rect.fromCircle(center: Offset.zero, radius: r);
    canvas.drawCircle(
      Offset.zero,
      r,
      Paint()
        ..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: face).createShader(disc),
    );
    canvas.drawCircle(
      Offset.zero,
      r * 0.8,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, r * 0.06)
        ..color = rim.withValues(alpha: 0.45),
    );
    if (sx > 0.35) {
      final tp = TextPainter(
        text: TextSpan(
          text: c.symbol,
          style: TextStyle(fontFamily: kAppFontFamily, fontSize: r * 1.05, fontWeight: FontWeight.w900, color: rim.withValues(alpha: 0.85)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
    }
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HeroPainter old) => old.t != t;
}
