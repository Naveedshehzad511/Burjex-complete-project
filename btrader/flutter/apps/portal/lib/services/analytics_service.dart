import 'dart:async';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Firebase Analytics, iPhone / iPad only.
///
/// `first_open` (which is also the install measurement on iOS) is recorded by the Firebase SDK itself once it is
/// started, so nothing here logs it. The app logs `sign_up` when a new client verifies their email.
///
/// Android and web are left out: they have no Firebase configuration for Analytics, and nothing is sent from them.
/// On iOS the configuration is `ios/Runner/GoogleService-Info.plist`, which is kept out of the repository and copied
/// into the app at build time when present. Without it every call here is a silent no-op: the app works as before.
class AnalyticsService {
  AnalyticsService._();
  static final AnalyticsService instance = AnalyticsService._();

  Future<bool>? _start;

  static bool get _supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Starts Firebase once. Called from `main()`; safe to call again.
  Future<bool> init() => _start ??= _init();

  Future<bool> _init() async {
    if (!_supported) return false;
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      await FirebaseAnalytics.instance.setAnalyticsCollectionEnabled(true);
      return true;
    } catch (e) {
      debugPrint('Analytics disabled: $e');
      return false;
    }
  }

  /// A new client verified their email: the account now exists and can sign in.
  Future<void> signUp() async {
    if (!await init()) return;
    try {
      await FirebaseAnalytics.instance.logSignUp(signUpMethod: 'email');
    } catch (e) {
      debugPrint('Analytics sign_up failed: $e');
    }
  }
}
