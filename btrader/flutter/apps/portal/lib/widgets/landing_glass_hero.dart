import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:btrader_core/btrader_core.dart' show kAppFontFamily, appFigures;
import 'package:flutter/material.dart';

/// The navy page behind the iPhone landing: a lighter blue glow at the top fading to near-black.
const kLandingNavyBackground = RadialGradient(
  center: Alignment(0, -0.45),
  radius: 1.15,
  colors: [Color(0xFF1D4F8F), Color(0xFF0A2448), Color(0xFF05132A)],
  stops: [0, 0.45, 1],
);

/// iPhone landing hero: two frosted iOS-glass cards (a balance card and a chart card) floating in 3D over soft
/// blue and violet glows, with a gold and a silver coin turning slowly. Everything is drawn by Flutter (no
/// picture files) and loops gently; with the phone's "reduce motion" on, it stands still.
///
/// The figures on the cards are an illustration, not anyone's account.
class LandingGlassHero extends StatefulWidget {
  const LandingGlassHero({super.key});

  @override
  State<LandingGlassHero> createState() => _LandingGlassHeroState();
}

class _LandingGlassHeroState extends State<LandingGlassHero> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 8));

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
      // Laid out on a 390 x 420 design, scaled to the space given.
      final k = math.min(box.maxWidth / 390, box.maxHeight / 420);
      // A picture, not text to read: the phone's larger text size does not resize it.
      return MediaQuery.withNoTextScaling(
        child: Center(
          child: SizedBox(
            width: 390 * k,
            height: 420 * k,
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) {
                final t = _c.value * 2 * math.pi;
                double bob(double phase, double amp) => math.sin(t + phase) * amp * k;
                return Stack(clipBehavior: Clip.none, children: [
                  _glow(left: 50 * k, top: 60 * k, size: 270 * k, color: const Color(0xFF3478F6), alpha: 0.42),
                  _glow(left: 190 * k, top: 210 * k, size: 190 * k, color: const Color(0xFF8B5CF6), alpha: 0.38),
                  // Balance card, tilted left-to-right.
                  Positioned(
                    left: 34 * k,
                    top: 40 * k + bob(0, 6),
                    child: _tilt(
                      rx: 0.12 + math.sin(t) * 0.03,
                      ry: 0.30 + math.cos(t) * 0.05,
                      rz: -0.10,
                      child: _GlassCard(width: 252 * k, height: 150 * k, k: k, child: _BalanceFace(k: k)),
                    ),
                  ),
                  // Chart card, tilted the other way.
                  Positioned(
                    left: 104 * k,
                    top: 208 * k + bob(2.1, 7),
                    child: _tilt(
                      rx: 0.16 + math.cos(t) * 0.03,
                      ry: -0.27 + math.sin(t) * 0.05,
                      rz: 0.07,
                      child: _GlassCard(width: 252 * k, height: 170 * k, k: k, child: _ChartFace(k: k)),
                    ),
                  ),
                  Positioned(left: 292 * k, top: 26 * k + bob(1.0, 9), child: _Coin(size: 70 * k, turn: t, gold: true, symbol: r'$')),
                  Positioned(left: 26 * k, top: 300 * k + bob(3.3, 8), child: _Coin(size: 52 * k, turn: t + 1.4, gold: false, symbol: '€')),
                ]);
              },
            ),
          ),
        ),
      );
    });
  }

  static Widget _glow({required double left, required double top, required double size, required Color color, required double alpha}) => Positioned(
        left: left,
        top: top,
        child: IgnorePointer(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [color.withValues(alpha: alpha), color.withValues(alpha: 0)]),
            ),
          ),
        ),
      );

  static Widget _tilt({required double rx, required double ry, required double rz, required Widget child}) => Transform(
        alignment: Alignment.center,
        transform: Matrix4.identity()
          ..setEntry(3, 2, 0.0011) // perspective
          ..rotateX(rx)
          ..rotateY(ry)
          ..rotateZ(rz),
        child: child,
      );
}

/// A frosted card: what is behind it blurred, a white tint from top-left, a light edge and a deep shadow.
class _GlassCard extends StatelessWidget {
  const _GlassCard({required this.width, required this.height, required this.k, required this.child});
  final double width, height, k;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(22 * k);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 40, offset: Offset(0, 22))],
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            padding: EdgeInsets.all(16 * k),
            decoration: BoxDecoration(
              borderRadius: r,
              border: Border.all(color: Colors.white.withValues(alpha: 0.35), width: 1),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Colors.white.withValues(alpha: 0.26), Colors.white.withValues(alpha: 0.07)],
              ),
            ),
            child: DefaultTextStyle(
              style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: Colors.white, fontSize: 13 * k),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

const _green = Color(0xFF4ADE80);
const _red = Color(0xFFF87171);

class _BalanceFace extends StatelessWidget {
  const _BalanceFace({required this.k});
  final double k;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Total balance', style: TextStyle(fontSize: 12 * k, color: Colors.white.withValues(alpha: 0.75))),
        SizedBox(height: 4 * k),
        Text(r'$ 12,480.50', style: TextStyle(fontSize: 28 * k, fontWeight: FontWeight.w700, height: 1.1)),
        SizedBox(height: 2 * k),
        Row(children: [
          Icon(Icons.arrow_drop_up_rounded, size: 20 * k, color: _green),
          Text('+2.4% today', style: TextStyle(fontSize: 12.5 * k, fontWeight: FontWeight.w600, color: _green)),
        ]),
        SizedBox(height: 8 * k),
        // The line takes whatever height is left, so the card never overflows with a larger text size.
        Expanded(child: SizedBox(width: double.infinity, child: CustomPaint(painter: _LinePainter(k)))),
      ]);
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.k);
  final double k;
  static const _pts = [0.80, 0.65, 0.75, 0.45, 0.55, 0.25, 0.35, 0.05];
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    for (var i = 0; i < _pts.length; i++) {
      final p = Offset(size.width * i / (_pts.length - 1), size.height * _pts[i]);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = _green
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3 * k
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_LinePainter old) => old.k != k;
}

class _ChartFace extends StatelessWidget {
  const _ChartFace({required this.k});
  final double k;
  static const _bars = [(0.45, true), (0.32, false), (0.62, true), (0.52, true), (0.38, false), (0.80, true), (0.96, true)];
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('XAUUSD', style: TextStyle(fontSize: 14 * k, fontWeight: FontWeight.w700)),
          const Spacer(),
          Text('BUY', style: TextStyle(fontSize: 12.5 * k, fontWeight: FontWeight.w700, color: _green)),
        ]),
        SizedBox(height: 10 * k),
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final (h, up) in _bars) ...[
              Container(
                width: 14 * k,
                height: 88 * k * h,
                decoration: BoxDecoration(color: up ? _green : _red, borderRadius: BorderRadius.circular(4 * k)),
              ),
              SizedBox(width: 9 * k),
            ],
          ]),
        ),
        SizedBox(height: 6 * k),
        Text.rich(TextSpan(children: [
          TextSpan(text: 'P/L  ', style: TextStyle(fontSize: 12 * k, color: Colors.white.withValues(alpha: 0.75))),
          TextSpan(text: r'+$ 348.20', style: TextStyle(fontSize: 12.5 * k, fontWeight: FontWeight.w700, color: _green)),
        ])),
      ]);
}

/// A shiny coin seen turning about its upright axis (squeezed sideways by the angle).
class _Coin extends StatelessWidget {
  const _Coin({required this.size, required this.turn, required this.gold, required this.symbol});
  final double size, turn;
  final bool gold;
  final String symbol;

  @override
  Widget build(BuildContext context) {
    // A slow, partial turn: never edge-on, so the coin always reads as a coin.
    final squeeze = 0.62 + 0.38 * math.cos(turn).abs();
    final colors = gold ? const [Color(0xFFFFF6C8), Color(0xFFF2C14E), Color(0xFFA87412)] : const [Color(0xFFFFFFFF), Color(0xFFCFD6DF), Color(0xFF7C8896)];
    return Transform(
      alignment: Alignment.center,
      transform: Matrix4.diagonal3Values(squeeze, 1, 1),
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(center: const Alignment(-0.3, -0.4), colors: colors, stops: const [0, 0.38, 1]),
          boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 24, offset: Offset(0, 12))],
        ),
        child: Text(symbol,
            style: TextStyle(
                fontFamily: kAppFontFamily,
                fontSize: size * 0.42,
                fontWeight: FontWeight.w800,
                color: gold ? const Color(0xFF7A5408) : const Color(0xFF4B5563))),
      ),
    );
  }
}
