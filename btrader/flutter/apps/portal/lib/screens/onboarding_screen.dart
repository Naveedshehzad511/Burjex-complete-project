import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:btrader_core/btrader_core.dart' show kAppFontFamily, appW800, appFigures;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/start_route.dart' show isDesktopApp;
import '../widgets/ios_glass.dart' show iosGlass, kIosControlShadow, iosTintShadow;
import '../widgets/landing_glass_hero.dart';
import '../widgets/landing_hero.dart';
import '../widgets/social_brand_icons.dart';

// Landing-screen palette (matches the client's reference): a yellow primary action, light-grey
// secondary buttons, near-black text. Change the three values here to re-skin the screen.
const _kPrimary = Color(0xFF002D58); // brand navy, same as the Login button
const _kBtnGrey = Color(0xFFF1F3F4);
const _kInk = Color(0xFF111111);
const _crmSocial = 'https://crm.burjexprime.net/api/v1/auth';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  /// Google / Apple sign-in is not live yet: show "Coming soon" instead of starting the flow.
  /// The original launch code is kept below as `_socialLaunch`, ready to switch back on.
  void _social(String provider) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Coming soon'), duration: Duration(seconds: 2)));
  }

  // ignore: unused_element
  Future<void> _socialLaunch(String provider) async {
    final origin = kIsWeb ? Uri.base.origin : 'https://portal.burjexprime.net';
    final next = Uri.encodeComponent('$origin/');
    final uri = Uri.parse('$_crmSocial/$provider/start/?mode=token&next=$next');
    if (kIsWeb) {
      await launchUrl(uri, webOnlyWindowName: '_self');
    } else {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  /// Full-width landing button. Secondary buttons are flat light grey; the primary one is yellow.
  Widget _btn(String label, VoidCallback onTap, {Color bg = _kBtnGrey, Color fg = _kInk, Widget? leading, Color? border}) {
    if (iosGlass) return _iosBtn(label, onTap, bg: bg, fg: fg, leading: leading);
    return SizedBox(
      height: 50,
      width: double.infinity,
      child: FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: fg, // explicit: the dark theme's default label colour is light-on-dark
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: border == null ? BorderSide.none : BorderSide(color: border, width: 1.2),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (leading != null) ...[leading, const SizedBox(width: 10)],
            Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }

  /// iPhone: a rounded iOS button with a soft shadow. Light buttons turn white (on the white page the shadow
  /// shows their edge); a coloured one glows softly in its own colour.
  Widget _iosBtn(String label, VoidCallback onTap, {required Color bg, required Color fg, Widget? leading}) {
    // On the navy glass landing: frosted see-through buttons with white text; Register is solid white.
    if (bg == _kBtnGrey) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: SizedBox(
            height: 52,
            width: double.infinity,
            child: FilledButton(
              onPressed: onTap,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.12),
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.22), width: 0.6),
                ),
              ),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (leading != null) ...[leading, const SizedBox(width: 10)],
                Text(label, style: const TextStyle(fontFamily: kAppFontFamily, fontSize: 17, fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
        ),
      );
    }
    if (bg == _kPrimary) {
      bg = Colors.white;
      fg = _kPrimary;
    }
    final light = bg == _kBtnGrey;
    final fill = light ? Colors.white : bg;
    return Container(
      height: 52,
      width: double.infinity,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: light ? kIosControlShadow : iosTintShadow(bg, strength: 0.32, blur: 16, y: 6),
      ),
      child: FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          backgroundColor: fill,
          foregroundColor: fg,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: light ? const BorderSide(color: Color(0x14000000), width: 0.5) : BorderSide.none,
          ),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          if (leading != null) ...[leading, const SizedBox(width: 10)],
          Text(label, style: const TextStyle(fontFamily: kAppFontFamily, fontSize: 17, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  /// Apple's logo: white on the iPhone's dark glass buttons, as Apple asks for dark backgrounds.
  Widget _appleMark() => iosGlass ? const ColorFiltered(colorFilter: ColorFilter.mode(Colors.white, BlendMode.srcIn), child: AppleMark()) : const AppleMark();

  void _register() {
    final refId = (Uri.base.queryParameters['ref'] ?? Uri.base.queryParameters['ib'] ?? '').trim();
    context.push(refId.isEmpty ? '/register' : '/register?ref=$refId');
  }

  /// The "?" in the corner: shortcuts to the screens a person stuck on this page usually wants.
  void _showHelp() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Align(alignment: Alignment.centerLeft, child: Text('Need help?', style: TextStyle(fontSize: 18, fontWeight: appW800))),
          ),
          for (final (icon, label, route) in const [
            (Icons.login, 'Sign in to my account', '/login'),
            (Icons.person_add_alt_1_outlined, 'Create an account', '/register'),
            (Icons.lock_reset, 'I forgot my password', '/forgot-password'),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              onTap: () {
                Navigator.pop(ctx);
                context.push(route);
              },
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  /// Website: no image slider, only the sign-in / register choices in a centred column.
  Widget _webLanding(bool showApple) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Stack(children: [
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('Welcome to Burjex Prime',
                        key: ValueKey('web-landing-title'), textAlign: TextAlign.center, style: TextStyle(fontSize: 28, fontWeight: appW800, color: _kPrimary)),
                    const SizedBox(height: 6),
                    Text('Sign in or create your account', textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: Colors.grey.shade700)),
                    const SizedBox(height: 28),
                    _btn('Google', () => _social('google'), leading: const GoogleMark()),
                    if (showApple) ...[
                      const SizedBox(height: 10),
                      _btn('Apple', () => _social('apple'), leading: _appleMark()),
                    ],
                    const SizedBox(height: 10),
                    _btn('Register', _register, bg: _kPrimary, fg: Colors.white),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(child: Divider(color: Colors.grey.shade300)),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text('or', style: TextStyle(color: Colors.grey.shade700, fontSize: 14, fontWeight: FontWeight.w600)),
                      ),
                      Expanded(child: Divider(color: Colors.grey.shade300)),
                    ]),
                    const SizedBox(height: 12),
                    _btn('Sign In', () => context.push('/login')),
                  ]),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 12,
              child: IconButton(
                key: const ValueKey('landing-help'),
                tooltip: 'Help',
                onPressed: _showHelp,
                icon: const Icon(Icons.help_outline, color: _kInk, size: 24),
              ),
            ),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    // Apple's button shows where Apple sign-in is available: iOS, and the web build.
    final showApple = kIsWeb || defaultTargetPlatform == TargetPlatform.iOS;
    // Website and the Windows / macOS app: the centred sign-in card (the phone landing is made for a phone).
    if (kIsWeb || isDesktopApp) return _webLanding(showApple);
    // App landing (first open, or after sign-out), on white: brand bar, an animated hero (silver
    // candles, a navy trend arrow, flipping coins), a headline and the sign-in choices.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: iosGlass ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: iosGlass ? const Color(0xFF05132A) : Colors.white,
        body: Container(
          // iPhone: the navy glass landing; elsewhere the white page as before.
          decoration: iosGlass ? const BoxDecoration(gradient: kLandingNavyBackground) : null,
          child: SafeArea(
            child: LayoutBuilder(builder: (context, c) {
              // Brand bar, headline and buttons have fixed heights; the hero takes the rest (never
              // less than 220), and the page scrolls on a very short window instead of overflowing.
              const barH = 56.0, headlineH = 64.0;
              final buttonsH = showApple ? 300.0 : 240.0;
              final heroH = math.max(220.0, c.maxHeight - barH - headlineH - buttonsH);
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: c.maxHeight),
                  child: Column(children: [
                    SizedBox(
                      height: barH,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
                        child: Row(children: [
                          Expanded(child: Align(alignment: Alignment.centerLeft, child: LandingBrand(color: iosGlass ? Colors.white : _kPrimary))),
                          if (iosGlass)
                            Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: DecoratedBox(
                                decoration: const BoxDecoration(shape: BoxShape.circle),
                                child: Material(
                                  color: Colors.white.withValues(alpha: 0.15),
                                  shape: const CircleBorder(),
                                  child: InkWell(
                                    key: const ValueKey('landing-help'),
                                    customBorder: const CircleBorder(),
                                    onTap: _showHelp,
                                    child: const SizedBox(
                                        width: 40, height: 40, child: Icon(Icons.question_mark_rounded, color: Colors.white, size: 20, semanticLabel: 'Help')),
                                  ),
                                ),
                              ),
                            )
                          else
                            IconButton(
                              key: const ValueKey('landing-help'),
                              tooltip: 'Help',
                              onPressed: _showHelp,
                              icon: const Icon(Icons.help_outline, color: _kInk, size: 24),
                            ),
                        ]),
                      ),
                    ),
                    SizedBox(
                        height: heroH,
                        width: double.infinity,
                        child: iosGlass ? const LandingGlassHero(key: ValueKey('landing-hero')) : const LandingHero(key: ValueKey('landing-hero'))),
                    SizedBox(
                      height: headlineH,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 20),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          // One line, shrunk on a narrow phone rather than wrapping out of the box.
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('Zero Spreads – Instant Withdrawal',
                                key: ValueKey('landing-tagline'),
                                maxLines: 1,
                                style: TextStyle(
                                    fontFamily: kAppFontFamily,
                                    fontFeatures: appFigures,
                                    color: iosGlass ? Colors.white : _kInk,
                                    fontSize: 23,
                                    fontWeight: appW800,
                                    height: 1.15)),
                          ),
                        ]),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      child: Column(children: [
                        _btn('Google', () => _social('google'), leading: const GoogleMark()),
                        if (showApple) ...[
                          const SizedBox(height: 10),
                          _btn('Apple', () => _social('apple'), leading: _appleMark()),
                        ],
                        const SizedBox(height: 10),
                        _btn('Register', _register, bg: _kPrimary, fg: Colors.white),
                        const SizedBox(height: 12),
                        Row(children: [
                          Expanded(child: Divider(color: iosGlass ? Colors.white.withValues(alpha: 0.18) : Colors.grey.shade300)),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Text('or',
                                style: TextStyle(color: iosGlass ? const Color(0xFF9FB3CC) : Colors.grey.shade700, fontSize: 14, fontWeight: FontWeight.w600)),
                          ),
                          Expanded(child: Divider(color: iosGlass ? Colors.white.withValues(alpha: 0.18) : Colors.grey.shade300)),
                        ]),
                        const SizedBox(height: 12),
                        _btn('Sign In', () => context.push('/login')),
                      ]),
                    ),
                  ]),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}
