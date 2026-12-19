import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/forex_hero_3d.dart';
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
  Widget _btn(String label, VoidCallback onTap, {Color bg = _kBtnGrey, Color fg = _kInk, Widget? leading}) {
    return SizedBox(
      height: 50,
      width: double.infinity,
      child: FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: fg, // explicit: the dark theme's default label colour is light-on-dark
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Align(alignment: Alignment.centerLeft, child: Text('Need help?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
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
                    const Text('Welcome to Burjex Prime',
                        key: ValueKey('web-landing-title'),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: _kPrimary)),
                    const SizedBox(height: 6),
                    Text('Sign in or create your account', textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: Colors.grey.shade700)),
                    const SizedBox(height: 28),
                    _btn('Google', () => _social('google'), leading: const GoogleMark()),
                    if (showApple) ...[
                      const SizedBox(height: 10),
                      _btn('Apple', () => _social('apple'), leading: const AppleMark()),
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
    if (kIsWeb) return _webLanding(showApple);
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: LayoutBuilder(builder: (context, c) {
          // Everything below the hero has a fixed height; the hero takes the rest (never
          // less than 260), and the page scrolls on a very short window instead of overflowing.
          final belowH = showApple ? 300.0 : 240.0;
          final sliderH = math.max(260.0, c.maxHeight - belowH);
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: c.maxHeight),
              child: Column(children: [
                Stack(children: [
                  // App landing: an animated 3D forex scene with the Burjex Prime mark (no slides).
                  SizedBox(height: sliderH, width: double.infinity, child: const ForexHero3D(key: ValueKey('landing-hero'))),
                  Positioned(
                    top: 8,
                    right: 12,
                    child: IconButton(
                      key: const ValueKey('landing-help'),
                      tooltip: 'Help',
                      onPressed: _showHelp,
                      icon: const Icon(Icons.help_outline, color: Colors.white, size: 24),
                    ),
                  ),
                ]),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(children: [
                    _btn('Google', () => _social('google'), leading: const GoogleMark()),
                    if (showApple) ...[
                      const SizedBox(height: 10),
                      _btn('Apple', () => _social('apple'), leading: const AppleMark()),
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
                    const SizedBox(height: 16),
                  ]),
                ),
              ]),
            ),
          );
        }),
      ),
    );
  }
}
