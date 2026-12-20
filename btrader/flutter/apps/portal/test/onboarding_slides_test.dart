import 'package:burjex_portal/crm/onboarding_slides.dart';
import 'package:burjex_portal/screens/onboarding_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

OnboardingSlideData _slide(int i, {String title = '', String desc = ''}) =>
    OnboardingSlideData(id: i, title: title, description: desc, imageUrl: 'http://invalid.test/$i.png');

Future<void> _pump(WidgetTester t, OnboardingSlides data) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(ProviderScope(
    overrides: [onboardingSlidesProvider.overrideWith((ref) => Stream.value(data))],
    child: const MaterialApp(home: OnboardingScreen()),
  ));
  await t.pump();
  await t.pump();
}

void main() {
  group('OnboardingSlides.fromBody', () {
    test('reads slides, drops ones without an image, clamps the interval', () {
      final s = OnboardingSlides.fromBody({
        'success': true,
        'data': {
          'interval_seconds': 99,
          'slides': [
            {'id': 1, 'title': 'A', 'description': 'a', 'image_url': 'https://x/1.png'},
            {'id': 2, 'title': 'B', 'description': '', 'image_url': ''},
            {'id': 3, 'title': '', 'description': '', 'image_url': 'https://x/3.png'},
          ],
        },
      });
      expect(s.slides.map((e) => e.id), [1, 3]);
      expect(s.slides.first.hasText, isTrue);
      expect(s.slides.last.hasText, isFalse, reason: 'no copy → full-bleed artwork');
      expect(s.interval, const Duration(seconds: 15));
    });

    test('a failed / malformed response is just "no slides"', () {
      expect(OnboardingSlides.fromBody(null).slides, isEmpty);
      expect(OnboardingSlides.fromBody({'success': false}).slides, isEmpty);
      expect(OnboardingSlides.fromBody({'success': true, 'data': 'x'}).slides, isEmpty);
    });
  });

  group('OnboardingScreen', () {
    testWidgets('the app landing shows the animated Burjex Prime backdrop instead of slides, even when the CRM has slides', (t) async {
      await _pump(t, OnboardingSlides([_slide(1, title: 'First title'), _slide(2, title: 'Second title')]));
      expect(find.byKey(const ValueKey('landing-hero')), findsOneWidget);
      expect(find.byKey(const ValueKey('landing-hero-logo')), findsOneWidget);
      expect(find.text('BURJEX PRIME'), findsOneWidget);
      expect(find.byType(PageView), findsNothing, reason: 'no slide carousel any more');
      expect(find.text('First title'), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('the hero keeps animating and leaves cleanly', (t) async {
      await _pump(t, OnboardingSlides.empty);
      await t.pump(const Duration(seconds: 5));
      expect(t.takeException(), isNull);
      expect(t.binding.hasScheduledFrame, isTrue, reason: 'the scene is moving');
      await t.pumpWidget(const SizedBox());
      expect(t.takeException(), isNull);
    });

    testWidgets('with animations turned off on the phone, the hero holds still', (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(ProviderScope(
        overrides: [onboardingSlidesProvider.overrideWith((ref) => Stream.value(OnboardingSlides.empty))],
        child: const MediaQuery(data: MediaQueryData(disableAnimations: true), child: MaterialApp(home: OnboardingScreen())),
      ));
      await t.pumpAndSettle();
      expect(find.text('BURJEX PRIME'), findsOneWidget);
    });

    testWidgets('buttons follow the client layout: Google, Apple (iOS), Register, or, Sign In', (t) async {
      await _pump(t, OnboardingSlides.empty);
      double y(String label) => t.getTopLeft(find.text(label)).dy;
      expect(y('Google'), lessThan(y('Apple')));
      expect(y('Apple'), lessThan(y('Register')));
      expect(y('Register'), lessThan(y('or')));
      expect(y('or'), lessThan(y('Sign In')));
      expect(find.text('Login'), findsNothing, reason: 'the old Login button is now "Sign In"');
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('Apple is not offered on Android', (t) async {
      await _pump(t, OnboardingSlides.empty);
      expect(find.text('Apple'), findsNothing);
      expect(find.text('Google'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('the ? button opens a help sheet with sign-in / register / forgot-password', (t) async {
      await _pump(t, OnboardingSlides.empty);
      await t.tap(find.byKey(const ValueKey('landing-help')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600)); // the hero animates forever: no pumpAndSettle
      expect(find.text('Need help?'), findsOneWidget);
      expect(find.text('Sign in to my account'), findsOneWidget);
      expect(find.text('Create an account'), findsOneWidget);
      expect(find.text('I forgot my password'), findsOneWidget);
    });

    testWidgets('a very short window scrolls instead of overflowing', (t) async {
      t.view.physicalSize = const Size(320, 480);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(ProviderScope(
        overrides: [onboardingSlidesProvider.overrideWith((ref) => Stream.value(OnboardingSlides([_slide(1, title: 'T', desc: 'D')])))],
        child: const MaterialApp(home: OnboardingScreen()),
      ));
      await t.pump();
      await t.pump();
      expect(t.takeException(), isNull);
    });

  });
}
