import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart' show kClientFontFamily;
import 'package:flutter/material.dart';

/// Landing hero for the app: a slowly turning 3D wireframe globe with the Burjex Prime mark at
/// its core, a tilted orbit of market coins ($ € £ ¥ ₿ gold) passing in front of and behind it,
/// a live-looking price line and a perspective grid floor, on the brand navy.
///
/// Everything is painted (no video, no package), so it is light, sharp at any size and works
/// offline. With the platform's "remove animations" setting on, it holds a still frame.
class ForexHero3D extends StatefulWidget {
  const ForexHero3D({super.key});

  @override
  State<ForexHero3D> createState() => _ForexHero3DState();
}

class _ForexHero3DState extends State<ForexHero3D> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 24));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (still) {
      _c.stop();
      _c.value = 0.12;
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
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      // Globe size and centre: room left above for the help button and below for the brand name.
      final r = math.min(w * 0.26, h * 0.23);
      final centre = Offset(w / 2, h * 0.43);
      final logo = r * 0.78;
      return ClipRect(
        child: Stack(children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: _c,
                builder: (_, __) => CustomPaint(painter: _HeroPainter(t: _c.value, centre: centre, r: r)),
              ),
            ),
          ),
          // The brand mark at the globe's core, on a white glowing disc.
          Positioned(
            left: centre.dx - logo / 2,
            top: centre.dy - logo / 2,
            width: logo,
            height: logo,
            child: Container(
              key: const ValueKey('landing-hero-logo'),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
                boxShadow: [
                  BoxShadow(color: const Color(0xFF4FC3F7).withValues(alpha: 0.55), blurRadius: 28, spreadRadius: 2),
                ],
              ),
              padding: EdgeInsets.all(logo * 0.17),
              child: Image.asset('assets/branding/logo_mark.png', fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox()),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: h * 0.05,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text(
                'BURJEX PRIME',
                key: ValueKey('landing-hero-title'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: kClientFontFamily,
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 4,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Forex  ·  Metals  ·  Crypto  ·  Indices',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: kClientFontFamily, color: Colors.white.withValues(alpha: 0.78), fontSize: 13.5, letterSpacing: 0.6),
              ),
            ]),
          ),
        ]),
      );
    });
  }
}

/// A point after rotation, with its projected screen position and depth (negative = towards the viewer).
class _P {
  const _P(this.o, this.z, this.s);
  final Offset o;
  final double z;
  final double s; // perspective scale
}

class _HeroPainter extends CustomPainter {
  _HeroPainter({required this.t, required this.centre, required this.r});

  final double t; // 0..1 over one full turn
  final Offset centre;
  final double r;

  static const _navyTop = Color(0xFF00152B);
  static const _navy = Color(0xFF002D58);
  static const _cyan = Color(0xFF4FC3F7);
  static const _tilt = 0.38; // globe tilt towards the viewer (radians)

  /// Rotate a unit-sphere point by [yaw] about Y, then tilt about X, and project.
  _P _project(double x, double y, double z, double yaw, double radius, {double tilt = _tilt}) {
    final cy = math.cos(yaw), sy = math.sin(yaw);
    var x1 = x * cy + z * sy;
    var z1 = -x * sy + z * cy;
    final ct = math.cos(tilt), st = math.sin(tilt);
    final y2 = y * ct - z1 * st;
    final z2 = y * st + z1 * ct;
    const f = 3.2; // camera distance in radii
    final s = f / (f + z2);
    return _P(centre + Offset(x1 * radius * s, y2 * radius * s), z2, s);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final full = Offset.zero & size;
    // Background: deep navy with a soft glow behind the globe.
    canvas.drawRect(
      full,
      Paint()
        ..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_navyTop, _navy, Color(0xFF003B73)])
            .createShader(full),
    );
    canvas.drawCircle(
      centre,
      r * 2.1,
      Paint()
        ..shader = RadialGradient(colors: [_cyan.withValues(alpha: 0.22), _cyan.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: centre, radius: r * 2.1)),
    );

    _paintFloor(canvas, size);
    _paintPriceLine(canvas, size);

    final yaw = t * 2 * math.pi;
    final coins = _coins(yaw);
    for (final c in coins.where((c) => c.p.z > 0)) {
      _paintCoin(canvas, c); // behind the globe
    }
    _paintOrbit(canvas, yaw, front: false);
    _paintGlobe(canvas, yaw);
    _paintOrbit(canvas, yaw, front: true);
    for (final c in coins.where((c) => c.p.z <= 0)) {
      _paintCoin(canvas, c); // in front
    }
  }

  void _paintFloor(Canvas canvas, Size size) {
    // Perspective grid rolling towards the viewer, like a trading floor.
    final horizon = size.height * 0.70;
    final p = Paint()
      ..strokeWidth = 0.8
      ..color = _cyan.withValues(alpha: 0.18);
    final vx = size.width / 2;
    for (var i = -10; i <= 10; i++) {
      canvas.drawLine(Offset(vx + i * 6, horizon), Offset(vx + i * size.width * 0.16, size.height), p);
    }
    final phase = (t * 6) % 1;
    for (var i = 0; i < 9; i++) {
      final d = (i + phase) / 9; // 0 at horizon → 1 at bottom
      final yy = horizon + (size.height - horizon) * d * d;
      canvas.drawLine(Offset(0, yy), Offset(size.width, yy), p..color = _cyan.withValues(alpha: 0.05 + 0.18 * d));
    }
    // Fade the floor into the sky.
    final fade = Rect.fromLTRB(0, horizon - 2, size.width, horizon + 30);
    canvas.drawRect(
      fade,
      Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_navy, _navy.withValues(alpha: 0)]).createShader(fade),
    );
  }

  void _paintPriceLine(Canvas canvas, Size size) {
    // A glowing market line drifting left behind the globe.
    final base = size.height * 0.62;
    final amp = size.height * 0.07;
    final path = Path();
    final shift = t * 2 * math.pi * 3;
    for (var x = 0.0; x <= size.width; x += 4) {
      final u = x / size.width * 2 * math.pi;
      final yy = base - amp * (0.55 * math.sin(u * 1.3 + shift) + 0.3 * math.sin(u * 3.1 + shift * 1.7) + 0.15 * math.sin(u * 7 + shift * 2.3)) - x / size.width * amp * 0.8;
      x == 0 ? path.moveTo(x, yy) : path.lineTo(x, yy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..color = const Color(0xFF26A69A).withValues(alpha: 0.18)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = const Color(0xFF4DD0B1).withValues(alpha: 0.75));
  }

  void _paintGlobe(Canvas canvas, double yaw) {
    // Solid body so the back half of the orbit is hidden behind it.
    canvas.drawCircle(
      centre,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.4),
          colors: [const Color(0xFF0B4A86), const Color(0xFF032447)],
        ).createShader(Rect.fromCircle(center: centre, radius: r)),
    );
    final front = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = _cyan.withValues(alpha: 0.75);

    void segs(List<List<double>> pts) {
      for (var i = 0; i + 1 < pts.length; i++) {
        final a = _project(pts[i][0], pts[i][1], pts[i][2], yaw, r);
        final b = _project(pts[i + 1][0], pts[i + 1][1], pts[i + 1][2], yaw, r);
        if (a.z <= 0.05 && b.z <= 0.05) canvas.drawLine(a.o, b.o, front);
      }
    }

    // Latitude rings.
    for (var lat = -60; lat <= 60; lat += 30) {
      final la = lat * math.pi / 180;
      segs([
        for (var i = 0; i <= 64; i++)
          [math.cos(la) * math.cos(i / 64 * 2 * math.pi), math.sin(la), math.cos(la) * math.sin(i / 64 * 2 * math.pi)]
      ]);
    }
    // Meridians.
    for (var lon = 0; lon < 180; lon += 30) {
      final lo = lon * math.pi / 180;
      segs([
        for (var i = 0; i <= 64; i++)
          [math.cos(i / 64 * 2 * math.pi) * math.cos(lo), math.sin(i / 64 * 2 * math.pi), math.cos(i / 64 * 2 * math.pi) * math.sin(lo)]
      ]);
    }
    // City lights: glowing nodes where the market centres sit.
    const hubs = [
      [51.5, -0.1], // London
      [40.7, -74.0], // New York
      [35.7, 139.7], // Tokyo
      [25.2, 55.3], // Dubai
      [1.35, 103.8], // Singapore
      [-33.9, 151.2], // Sydney
      [50.1, 8.7], // Frankfurt
      [22.3, 114.2], // Hong Kong
    ];
    final dot = Paint()..color = const Color(0xFFFFD54F);
    final glow = Paint()
      ..color = const Color(0xFFFFD54F).withValues(alpha: 0.45)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
    for (final hub in hubs) {
      final la = hub[0] * math.pi / 180, lo = hub[1] * math.pi / 180;
      final p = _project(math.cos(la) * math.cos(lo), -math.sin(la), math.cos(la) * math.sin(lo), yaw, r);
      if (p.z < 0) {
        final pulse = 0.6 + 0.4 * math.sin(t * 2 * math.pi * 8 + hub[1]);
        canvas.drawCircle(p.o, 5 * p.s * pulse, glow);
        canvas.drawCircle(p.o, 2.1 * p.s, dot);
      }
    }
    // Rim light.
    canvas.drawCircle(
        centre,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = _cyan.withValues(alpha: 0.55));
  }

  // Orbit: a ring tilted more steeply than the globe, turning the other way.
  static const _orbitTilt = 1.02;
  static const _orbitR = 1.48;

  _P _orbitPoint(double a, double yaw) => _project(math.cos(a) * _orbitR, 0.18 * math.sin(a), math.sin(a) * _orbitR, -yaw * 0.6, r, tilt: _orbitTilt);

  void _paintOrbit(Canvas canvas, double yaw, {required bool front}) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: front ? 0.35 : 0.14);
    const n = 96;
    for (var i = 0; i < n; i++) {
      final a = _orbitPoint(i / n * 2 * math.pi, yaw);
      final b = _orbitPoint((i + 1) / n * 2 * math.pi, yaw);
      if ((a.z <= 0) == front) canvas.drawLine(a.o, b.o, p);
    }
  }

  List<({_P p, String sym, Color c})> _coins(double yaw) {
    const items = [
      ('\$', Color(0xFF26A69A)),
      ('€', Color(0xFF42A5F5)),
      ('£', Color(0xFFAB47BC)),
      ('¥', Color(0xFFEF5350)),
      ('₿', Color(0xFFFF9800)),
      ('Au', Color(0xFFFFC107)),
    ];
    return [
      for (var i = 0; i < items.length; i++) (p: _orbitPoint(i / items.length * 2 * math.pi + t * 2 * math.pi * 0.5, yaw), sym: items[i].$1, c: items[i].$2),
    ];
  }

  void _paintCoin(Canvas canvas, ({_P p, String sym, Color c}) coin) {
    final s = coin.p.s;
    final rad = r * 0.19 * s;
    final depth = coin.p.z > 0 ? 0.55 : 1.0; // dim the ones behind
    final rect = Rect.fromCircle(center: coin.p.o, radius: rad);
    canvas.drawCircle(
        coin.p.o,
        rad * 1.25,
        Paint()
          ..color = coin.c.withValues(alpha: 0.35 * depth)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
    canvas.drawCircle(
      coin.p.o,
      rad,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.4, -0.45),
          colors: [Color.lerp(coin.c, Colors.white, 0.45)!.withValues(alpha: depth), coin.c.withValues(alpha: depth)],
        ).createShader(rect),
    );
    canvas.drawCircle(
        coin.p.o,
        rad,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = Colors.white.withValues(alpha: 0.7 * depth));
    final tp = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: coin.sym,
        style: TextStyle(
          fontFamily: kClientFontFamily,
          color: Colors.white.withValues(alpha: depth),
          fontSize: rad * (coin.sym.length > 1 ? 0.8 : 1.05),
          fontWeight: FontWeight.w800,
        ),
      ),
    )..layout();
    tp.paint(canvas, coin.p.o - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _HeroPainter old) => old.t != t || old.centre != centre || old.r != r;
}
