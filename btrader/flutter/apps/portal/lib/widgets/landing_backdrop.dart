import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart' show kAppFontFamily;
import 'package:flutter/material.dart';

/// Brand colours of the app landing.
const kLandingNavy = Color(0xFF002D58);
const kLandingNavyDeep = Color(0xFF000E1F);
const kLandingCyan = Color(0xFF4FC3F7);
const kLandingGold = Color(0xFFF5B93D);

/// Full-screen animated background of the app landing ("market pulse"): a deep navy gradient with
/// two drifting light glows, a faint dot grid, ghost candles and a glowing price line that keeps
/// flowing to the left, plus the brand mark and floating market chips in the upper part.
///
/// Everything is painted (no video, no network, no package). The motion loops seamlessly every
/// 20 seconds; with the phone's "remove animations" setting on, it holds a still frame.
/// No prices are shown: the chips name markets only, so nothing here can be mistaken for a quote.
class LandingBackdrop extends StatefulWidget {
  const LandingBackdrop({super.key, required this.heroHeight});

  /// Height of the upper area that holds the brand and the chips (the rest is behind the buttons).
  final double heroHeight;

  @override
  State<LandingBackdrop> createState() => _LandingBackdropState();
}

class _LandingBackdropState extends State<LandingBackdrop> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 20));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (still) {
      _c.stop();
      _c.value = 0.3;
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
      final w = box.maxWidth;
      final h = widget.heroHeight;
      final logo = math.min(76.0, h * 0.2);
      return Stack(children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: _c,
              builder: (_, __) => CustomPaint(painter: _PulsePainter(t: _c.value, heroH: h)),
            ),
          ),
        ),
        // Brand: mark, name, tagline.
        Positioned(
          left: 24,
          right: 24,
          top: h * 0.08,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              key: const ValueKey('landing-hero-logo'),
              width: logo,
              height: logo,
              padding: EdgeInsets.all(logo * 0.16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(logo * 0.28),
                boxShadow: [
                  BoxShadow(color: kLandingCyan.withValues(alpha: 0.45), blurRadius: 30, spreadRadius: 1),
                ],
              ),
              child: Image.asset('assets/branding/logo_mark.png', fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox()),
            ),
            SizedBox(height: logo * 0.24),
            const Text(
              'BURJEX PRIME',
              key: ValueKey('landing-hero-title'),
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: kAppFontFamily, color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: 4),
            ),
            const SizedBox(height: 6),
            Text(
              'Trade global markets with confidence',
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: kAppFontFamily, color: Colors.white.withValues(alpha: 0.78), fontSize: 14, letterSpacing: 0.3),
            ),
          ]),
        ),
        // Floating market chips around the price line.
        if (h >= 300)
          AnimatedBuilder(
            animation: _c,
            builder: (_, __) {
              final t = _c.value * 2 * math.pi;
              Widget chip(String label, IconData icon, Color c, double fx, double fy, double phase) => Positioned(
                    left: w * fx,
                    top: h * fy + 5 * math.sin(t * 2 + phase),
                    child: _MarketChip(label: label, icon: icon, color: c),
                  );
              return Stack(children: [
                chip('EUR/USD', Icons.trending_up_rounded, const Color(0xFF4ADE80), 0.06, 0.55, 0),
                chip('XAU/USD', Icons.diamond_outlined, kLandingGold, 0.58, 0.50, 1.7),
                chip('BTC/USD', Icons.currency_bitcoin_rounded, const Color(0xFFFB923C), 0.12, 0.80, 3.1),
                chip('US30', Icons.show_chart_rounded, kLandingCyan, 0.64, 0.76, 4.4),
              ]);
            },
          ),
      ]);
    });
  }
}

/// A frosted pill with a market name and an icon.
class _MarketChip extends StatelessWidget {
  const _MarketChip({required this.label, required this.icon, required this.color});
  final String label;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 12, 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(color: color.withValues(alpha: 0.18), shape: BoxShape.circle),
          child: Icon(icon, size: 14, color: color),
        ),
        const SizedBox(width: 7),
        Text(label,
            style: const TextStyle(fontFamily: kAppFontFamily, color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700, letterSpacing: 0.4)),
      ]),
    );
  }
}

class _PulsePainter extends CustomPainter {
  _PulsePainter({required this.t, required this.heroH});

  final double t; // 0..1, loops seamlessly
  final double heroH;

  static const _tau = 2 * math.pi;

  /// Price line height (0..1, larger = higher) at horizontal position [u] (0..1). Every time term
  /// uses a whole number of turns per loop, so t = 1 draws exactly what t = 0 draws.
  double _price(double u) {
    final a = _tau * t;
    return 0.5 +
        0.16 * math.sin(_tau * 1.2 * u + a) +
        0.08 * math.sin(_tau * 3.1 * u - 2 * a + 1.3) +
        0.035 * math.sin(_tau * 7.3 * u + 3 * a + 0.4) +
        0.10 * (u - 0.5);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final a = _tau * t;

    // 1. Deep navy gradient.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [kLandingNavyDeep, kLandingNavy, kLandingNavyDeep],
          stops: [0, 0.45, 1],
        ).createShader(Offset.zero & size),
    );

    // 2. Two slow glows (cyan and gold) drifting on closed paths.
    void glow(Offset c, double r, Color col, double alpha) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(colors: [col.withValues(alpha: alpha), col.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    glow(Offset(w * (0.25 + 0.12 * math.sin(a)), heroH * (0.35 + 0.08 * math.cos(a))), w * 0.75, kLandingCyan, 0.22);
    glow(Offset(w * (0.80 + 0.10 * math.cos(a + 1)), heroH * (0.75 + 0.07 * math.sin(2 * a))), w * 0.6, kLandingGold, 0.13);

    // 3. Faint dot grid, fading towards the bottom.
    const gap = 22.0;
    final dot = Paint();
    for (double y = gap / 2; y < h; y += gap) {
      final fade = (1 - y / h).clamp(0.0, 1.0);
      dot.color = Colors.white.withValues(alpha: 0.07 * fade);
      for (double x = gap / 2; x < w; x += gap) {
        canvas.drawCircle(Offset(x, y), 0.9, dot);
      }
    }

    // Chart band in the hero area.
    final top = heroH * 0.46, bottom = heroH * 0.96;
    double yOf(double v) => bottom - v.clamp(0.0, 1.0) * (bottom - top);

    // 4. Ghost candles built from the same line, so they move with it.
    const step = 14.0;
    for (double x = step; x < w; x += step) {
      final o = _price((x - step) / w), c = _price(x / w);
      final hi = math.max(o, c) + 0.025, lo = math.min(o, c) - 0.025;
      final up = c >= o;
      final col = (up ? const Color(0xFF4ADE80) : const Color(0xFFF87171)).withValues(alpha: 0.16);
      canvas.drawLine(Offset(x, yOf(hi)), Offset(x, yOf(lo)), Paint()..color = col..strokeWidth = 1);
      final r = Rect.fromLTRB(x - 3.5, yOf(math.max(o, c)), x + 3.5, math.max(yOf(math.min(o, c)), yOf(math.max(o, c)) + 1.5));
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(1)), Paint()..color = col);
    }

    // 5. The price line: soft fill below, wide glow, crisp line.
    const headU = 0.86;
    final line = Path();
    final n = (w / 3).ceil();
    for (var i = 0; i <= n; i++) {
      final u = headU * i / n;
      final p = Offset(u * w, yOf(_price(u)));
      i == 0 ? line.moveTo(p.dx, p.dy) : line.lineTo(p.dx, p.dy);
    }
    final head = Offset(headU * w, yOf(_price(headU)));
    final fill = Path.from(line)
      ..lineTo(w, head.dy) // continue at the last level, so the glow has no hard edge under the dot
      ..lineTo(w, bottom + 20)
      ..lineTo(0, bottom + 20)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [kLandingCyan.withValues(alpha: 0.28), kLandingCyan.withValues(alpha: 0)],
        ).createShader(Rect.fromLTRB(0, top, w, bottom + 20)),
    );
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..color = kLandingCyan.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round
        ..shader = const LinearGradient(colors: [Color(0x004FC3F7), kLandingCyan, Colors.white]).createShader(Rect.fromLTRB(0, 0, head.dx, 1)),
    );

    // 6. Live head: a dashed level line to the right edge and a pulsing dot.
    final dash = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 1;
    for (double x = head.dx + 8; x < w; x += 8) {
      canvas.drawLine(Offset(x, head.dy), Offset(math.min(x + 4, w), head.dy), dash);
    }
    final pulse = (t * 10) % 1; // 10 pulses per loop
    canvas.drawCircle(head, 6 + 16 * pulse, Paint()..color = kLandingCyan.withValues(alpha: 0.45 * (1 - pulse)));
    canvas.drawCircle(head, 5.5, Paint()..color = Colors.white);
    canvas.drawCircle(head, 3, Paint()..color = kLandingCyan);
  }

  @override
  bool shouldRepaint(_PulsePainter old) => old.t != t || old.heroH != heroH;
}
