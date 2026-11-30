import 'dart:async';

import 'package:btrader_core/btrader_core.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Force / recommended update of the Android and iPhone apps. The CRM decides (`GET /app/version/`, set per platform in
/// its admin panel under App Update); the app sends its platform and build number and shows what the answer says:
/// - "required": a full-screen page whose only button opens the store page (Play Store / App Store). Nothing else in
///   the app can be used until it is updated.
/// - "recommended": a popup with Update and Later; Later hides it for a day.
/// The update itself always happens in the store (no download or install from inside the app). The website and any
/// failure (offline, server down, a bad answer) never block anybody.
enum AppUpdateKind { none, recommended, required }

class AppUpdateInfo {
  const AppUpdateInfo({required this.kind, this.storeUrl = '', this.title = '', this.message = '', this.recommendedBuild = 0});
  final AppUpdateKind kind;
  final String storeUrl;
  final String title;
  final String message;
  final int recommendedBuild;

  static const none = AppUpdateInfo(kind: AppUpdateKind.none);

  /// The CRM answer; anything unexpected is "no update" (never a reason to block).
  static AppUpdateInfo fromBody(dynamic body) {
    if (body is! Map || body['success'] != true || body['data'] is! Map) return none;
    final d = body['data'] as Map;
    final url = '${d['store_url'] ?? ''}'.trim();
    final kind = switch ('${d['update']}') {
      'required' => AppUpdateKind.required,
      'recommended' => AppUpdateKind.recommended,
      _ => AppUpdateKind.none,
    };
    if (kind == AppUpdateKind.none || !url.startsWith('https://')) return none;
    return AppUpdateInfo(
      kind: kind,
      storeUrl: url,
      title: '${d['title'] ?? ''}'.trim(),
      message: '${d['message'] ?? ''}'.trim(),
      recommendedBuild: (d['recommended_build'] as num?)?.toInt() ?? 0,
    );
  }
}

/// "android" / "ios" for the store apps; null on the website and desktop (never checked).
String? get updatePlatform {
  if (kIsWeb) return null;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => 'android',
    TargetPlatform.iOS => 'ios',
    _ => null,
  };
}

/// Asks the CRM about this build. Throws on any failure (the caller keeps what it had).
typedef UpdateCheck = Future<AppUpdateInfo> Function(String platform, int build);

Future<AppUpdateInfo> _crmCheck(String platform, int build) async {
  final res = await newCrmDio(BaseOptions(
    baseUrl: BtConfig.crmBase,
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 10),
  )).get('/app/version/', queryParameters: {'platform': platform, 'build': '$build'});
  return AppUpdateInfo.fromBody(res.data);
}

Future<int?> _installedBuild() async => int.tryParse((await PackageInfo.fromPlatform()).buildNumber);

Future<bool> _openStore(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

const _kLaterKey = 'app_update_later'; // "<recommended build>|<epoch ms>"
const _kLaterFor = Duration(hours: 24);

/// Wraps the whole app (in `MaterialApp.builder`). Checks when the app starts and when it comes back to the foreground
/// (at most every 10 minutes).
class UpdateGate extends StatefulWidget {
  const UpdateGate({super.key, required this.child, this.check, this.platform, this.installedBuild, this.openStore});
  final Widget child;

  /// Tests only: replace the CRM call, the platform, the installed build and the store launcher.
  final UpdateCheck? check;
  final String? platform;
  final Future<int?> Function()? installedBuild;
  final Future<bool> Function(String url)? openStore;

  @override
  State<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends State<UpdateGate> with WidgetsBindingObserver {
  AppUpdateInfo _info = AppUpdateInfo.none;
  bool _laterThisTime = false;
  bool _storeFailed = false;
  DateTime? _lastCheck;
  bool _checking = false;

  String? get _platform => widget.platform ?? updatePlatform;

  @override
  void initState() {
    super.initState();
    if (_platform == null) return;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_run());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final last = _lastCheck;
    // Back from the store with the update page up: check again at once; otherwise at most every 10 minutes.
    if (_info.kind == AppUpdateKind.required || last == null || DateTime.now().difference(last) > const Duration(minutes: 10)) {
      unawaited(_run());
    }
  }

  Future<void> _run() async {
    final platform = _platform;
    if (platform == null || _checking) return;
    _checking = true;
    try {
      final build = await (widget.installedBuild ?? _installedBuild)();
      if (build == null || build <= 0) return;
      final info = await (widget.check ?? _crmCheck)(platform, build);
      _lastCheck = DateTime.now();
      var later = false;
      if (info.kind == AppUpdateKind.recommended) later = await _laterStillOn(info.recommendedBuild);
      if (!mounted) return;
      setState(() {
        _info = info;
        _laterThisTime = later;
      });
    } catch (_) {
      // Offline / server down: keep what is on screen (nothing, on a fresh start). Never block on a failure.
    } finally {
      _checking = false;
    }
  }

  Future<bool> _laterStillOn(int build) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_kLaterKey) ?? '';
      final parts = raw.split('|');
      if (parts.length != 2 || int.tryParse(parts[0]) != build) return false;
      final at = int.tryParse(parts[1]) ?? 0;
      return DateTime.now().millisecondsSinceEpoch - at < _kLaterFor.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  Future<void> _later() async {
    setState(() => _laterThisTime = true);
    try {
      await (await SharedPreferences.getInstance())
          .setString(_kLaterKey, '${_info.recommendedBuild}|${DateTime.now().millisecondsSinceEpoch}');
    } catch (_) {}
  }

  Future<void> _update() async {
    var ok = false;
    try {
      ok = await (widget.openStore ?? _openStore)(_info.storeUrl);
    } catch (_) {}
    if (mounted) setState(() => _storeFailed = !ok);
  }

  @override
  Widget build(BuildContext context) {
    switch (_info.kind) {
      case AppUpdateKind.required:
        return _UpdateRequiredPage(info: _info, onUpdate: _update, storeFailed: _storeFailed);
      case AppUpdateKind.recommended when !_laterThisTime:
        return Stack(children: [
          widget.child,
          const Positioned.fill(child: ModalBarrier(dismissible: false, color: Colors.black54)),
          _UpdatePopup(info: _info, onUpdate: _update, onLater: _later, storeFailed: _storeFailed),
        ]);
      default:
        return widget.child;
    }
  }
}

const _kNoStore = 'The store could not be opened. Please open the Play Store or App Store and update Burjex Prime.';

class _UpdateRequiredPage extends StatelessWidget {
  const _UpdateRequiredPage({required this.info, required this.onUpdate, required this.storeFailed});
  final AppUpdateInfo info;
  final VoidCallback onUpdate;
  final bool storeFailed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Material(
      key: const ValueKey('update-required'),
      color: theme.scaffoldBackgroundColor,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.system_update_rounded, size: 72, color: cs.primary),
                const SizedBox(height: 20),
                Text(info.title.isEmpty ? 'Update required' : info.title,
                    textAlign: TextAlign.center, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                Text(
                    info.message.isEmpty ? 'A new version of Burjex Prime is available. Please update the app to continue.' : info.message,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyLarge),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('update-now'),
                    onPressed: onUpdate,
                    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                    child: const Text('Update now'),
                  ),
                ),
                if (storeFailed) ...[
                  const SizedBox(height: 14),
                  Text(_kNoStore, textAlign: TextAlign.center, style: TextStyle(color: cs.error)),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _UpdatePopup extends StatelessWidget {
  const _UpdatePopup({required this.info, required this.onUpdate, required this.onLater, required this.storeFailed});
  final AppUpdateInfo info;
  final VoidCallback onUpdate;
  final VoidCallback onLater;
  final bool storeFailed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Material(
            key: const ValueKey('update-recommended'),
            color: theme.dialogTheme.backgroundColor ?? theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(18),
            elevation: 8,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 12),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(info.title.isEmpty ? 'Update available' : info.title,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                Text(info.message.isEmpty ? 'A new version of Burjex Prime is available.' : info.message,
                    style: theme.textTheme.bodyMedium),
                if (storeFailed) ...[
                  const SizedBox(height: 10),
                  Text(_kNoStore, style: TextStyle(color: theme.colorScheme.error)),
                ],
                const SizedBox(height: 12),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(key: const ValueKey('update-later'), onPressed: onLater, child: const Text('Later')),
                  const SizedBox(width: 4),
                  FilledButton(key: const ValueKey('update-now'), onPressed: onUpdate, child: const Text('Update')),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
