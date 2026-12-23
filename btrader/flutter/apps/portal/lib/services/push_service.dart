import 'dart:async';

import 'package:btrader_core/btrader_core.dart';
import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import '../security/app_lock.dart' show systemInteraction;

/// Registers this device with the CRM so Deposit / Withdrawal pushes reach it
/// (CRM: `POST /notifications/device/`; delivery goes through FCM, which bridges
/// to APNs on iOS).
///
/// Push is optional infrastructure: when Firebase is not configured for the
/// build (no google-services / GoogleService-Info), or on web, every call is a
/// silent no-op and never affects login or trading.
/// iPhone push is built in (see [PushService._init]).
const bool kIosPushEnabled = bool.fromEnvironment('IOS_PUSH');

class PushService {
  PushService._();
  static final PushService instance = PushService._();

  bool _initTried = false;
  bool _ready = false;
  String? _crmToken;
  String? _deviceToken;
  StreamSubscription<String>? _refreshSub;

  Future<bool> _init() async {
    // Website and the Windows / macOS app: no Firebase push (no Firebase configuration for desktop).
    if (kIsWeb || defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.linux) {
      return false;
    }
    // iPhone / iPad: push only in a build made with it switched on (`--dart-define=IOS_PUSH=true`, set by Codemagic
    // when the APNs key, the Push capability and GoogleService-Info.plist are all in place). Otherwise it stays off:
    // the Firebase configuration added for Analytics alone must not ask for notification permission and register
    // nothing.
    if (defaultTargetPlatform == TargetPlatform.iOS && !kIosPushEnabled) return false;
    if (_initTried) return _ready;
    _initTried = true;
    try {
      await Firebase.initializeApp();
      final m = FirebaseMessaging.instance;
      await systemInteraction(() => m.requestPermission(alert: true, badge: true, sound: true));
      // Show the banner + sound even while the app is open.
      await m.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);
      _ready = true;
    } catch (e) {
      debugPrint('Push disabled: $e');
    }
    return _ready;
  }

  Dio _dio(String crmToken) => newCrmDio(BaseOptions(
        baseUrl: BtConfig.crmBase,
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        headers: {'Authorization': 'Token $crmToken'},
      ));

  String get _platform => defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  /// Call after a CRM login / session restore. Safe to call repeatedly.
  Future<void> register(String crmToken) async {
    _crmToken = crmToken;
    if (!await _init()) return;
    final m = FirebaseMessaging.instance;
    _refreshSub ??= m.onTokenRefresh.listen(_send, onError: (_) {});
    // iPhone: Firebase's token needs Apple's (APNs) token first, which arrives a moment after the permission
    // prompt. Asking too early throws ("APNS token has not been set yet") and the phone was never registered,
    // so no push ever reached it. Wait for Apple's token, and try again a little later if it is still missing.
    for (final wait in const [Duration.zero, Duration(seconds: 20), Duration(seconds: 60)]) {
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      if (_crmToken != crmToken) return; // signed out meanwhile
      try {
        if (defaultTargetPlatform == TargetPlatform.iOS && !await _apnsReady(m)) continue;
        final token = await m.getToken();
        if (token != null && token.isNotEmpty) {
          await _send(token);
          return;
        }
      } catch (e) {
        debugPrint('Push register failed: $e');
      }
    }
  }

  /// Waits up to ~10 s for Apple's push token (iPhone only).
  Future<bool> _apnsReady(FirebaseMessaging m) async {
    for (var i = 0; i < 20; i++) {
      try {
        if ((await m.getAPNSToken()) != null) return true;
      } catch (_) {/* not ready yet */}
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  Future<void> _send(String deviceToken) async {
    final crm = _crmToken;
    if (crm == null) return;
    _deviceToken = deviceToken;
    try {
      await _dio(crm).post('/notifications/device/', data: {'token': deviceToken, 'platform': _platform});
    } catch (e) {
      debugPrint('Push token upload failed: $e');
    }
  }

  /// Call on logout, before the CRM token is discarded, so the next user of this
  /// device does not receive the previous user's deposit alerts.
  Future<void> unregister(String crmToken) async {
    final device = _deviceToken;
    _crmToken = null;
    if (device == null) return;
    _deviceToken = null;
    try {
      await _dio(crmToken).delete('/notifications/device/', data: {'token': device});
    } catch (_) {/* best effort */}
  }
}
