import 'dart:math' as math;

import 'package:btrader_core/btrader_core.dart' show kAppFontFamily, appW800, appFigures;
import 'package:flutter/material.dart';

/// Animated hero of the app landing, on white: a rendered 3D scene (glossy candlesticks, a brand
/// navy trend arrow, spinning gold and silver coins) that loops seamlessly.
///
/// The scene is a pre-rendered animated WebP with a transparent background (made in Blender from
/// `tool/landing_hero/scene.py`), so it looks the same on every phone and costs no CPU to draw.
/// On top of it the whole picture floats gently. With the phone's "remove animations" setting
/// on, a single still frame is shown and nothing moves.
class LandingHero extends StatefulWidget {
  const LandingHero({super.key});

  static const animated = 'assets/landing/hero.webp';
  static const still = 'assets/landing/hero_still.webp';

  @override
  State<LandingHero> createState() => _LandingHeroState();
}

class _LandingHeroState extends State<LandingHero> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 6));
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (_still) {
      _c.stop();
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
    final image = Image.asset(
      _still ? LandingHero.still : LandingHero.animated,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
    );
    if (_still) return Center(child: image);
    return AnimatedBuilder(
      animation: _c,
      child: image,
      builder: (_, child) => Transform.translate(
        offset: Offset(0, 6 * math.sin(_c.value * 2 * math.pi)),
        child: child,
      ),
    );
  }
}

/// The landing's brand bar, alive: the logo tile fades and scales in, then a light sheen sweeps
/// across it and across "BURJEX PRIME" every few seconds while a soft glow breathes behind the
/// tile. Holds still (no sheen) with the phone's "remove animations" setting on.
class LandingBrand extends StatefulWidget {
  const LandingBrand({super.key, required this.color});

  /// Colour of the name.
  final Color color;

  @override
  State<LandingBrand> createState() => _LandingBrandState();
}

class _LandingBrandState extends State<LandingBrand> with TickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  late final AnimationController _loop = AnimationController(vsync: this, duration: const Duration(milliseconds: 3600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (still) {
      _intro.value = 1;
      _loop.stop();
      _loop.value = 0.95; // sheen parked off the tile
    } else {
      if (_intro.value == 0 && !_intro.isAnimating) _intro.forward();
      if (!_loop.isAnimating) _loop.repeat();
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    _loop.dispose();
    super.dispose();
  }

  /// A diagonal white sheen; [p] 0..1 moves it from off-left to off-right in the first 45% of
  /// the loop, then it rests off the tile.
  LinearGradient _sheen(double p, {required Color base, required Color light}) {
    final x = -1.6 + 3.2 * Curves.easeInOut.transform((p / 0.45).clamp(0.0, 1.0));
    return LinearGradient(
      begin: Alignment(x - 0.6, -1),
      end: Alignment(x + 0.6, 1),
      colors: [base, light, base],
      stops: const [0.25, 0.5, 0.75],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_intro, _loop]),
      builder: (context, _) {
        final intro = Curves.easeOutBack.transform(_intro.value.clamp(0.0, 1.0));
        final breathe = 0.5 + 0.5 * math.sin(_loop.value * 2 * math.pi);
        final p = _loop.value;
        return Row(mainAxisSize: MainAxisSize.min, children: [
          Opacity(
            opacity: _intro.value.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: 0.6 + 0.4 * intro,
              child: Container(
                key: const ValueKey('landing-hero-logo'),
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: [
                    BoxShadow(color: Colors.black.withValues(alpha: 0.10), blurRadius: 8, offset: const Offset(0, 2)),
                    BoxShadow(color: const Color(0xFF29B6F6).withValues(alpha: 0.18 + 0.22 * breathe), blurRadius: 10 + 8 * breathe),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(fit: StackFit.expand, children: [
                    Padding(
                      padding: const EdgeInsets.all(6),
                      child: Image.asset('assets/branding/logo_mark.png', fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox()),
                    ),
                    // Sheen over the tile.
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: _sheen(p, base: Colors.white.withValues(alpha: 0), light: Colors.white.withValues(alpha: 0.8)),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Opacity(
              opacity: _intro.value.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(-12 * (1 - _intro.value), 0),
                child: ShaderMask(
                  blendMode: BlendMode.srcIn,
                  // The name catches the same light just after the tile.
                  shaderCallback: (r) => _sheen((p - 0.08).clamp(0.0, 1.0), base: widget.color, light: const Color(0xFF29B6F6)).createShader(r),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('BURJEX PRIME',
                        key: const ValueKey('landing-hero-title'),
                        maxLines: 1,
                        style: TextStyle(fontFamily: kAppFontFamily, fontFeatures: appFigures, color: widget.color, fontSize: 16, fontWeight: appW800, letterSpacing: 2.5)),
                  ),
                ),
              ),
            ),
          ),
        ]);
      },
    );
  }
}
