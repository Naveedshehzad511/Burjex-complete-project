import 'package:btrader_core/btrader_core.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../crm/crm.dart';
import '../main.dart' show kNavy;
import '../services/pwa_install.dart';
import '../widgets/portal_ui.dart';

/// Where the installers are kept on the portal server (folder `downloads` next to the portal's index.html). A
/// file put there turns its button on by itself; a link set in the CRM (Trading Platform settings) wins over it.
const kWindowsInstallerFile = 'downloads/BurjexPrime-Terminal-Setup.exe';
const kMacInstallerFile = 'downloads/BurjexPrime-Terminal.dmg';

/// The portal site that serves [kWindowsInstallerFile] / [kMacInstallerFile]: this page's own site in a browser,
/// the production portal in the app.
String get _portalOrigin {
  final base = kIsWeb ? Uri.base : Uri.tryParse(BtConfig.apiBase);
  if (base == null || base.host.isEmpty) return 'https://portal.burjexprime.net';
  return '${base.scheme}://${base.host}${base.hasPort ? ':${base.port}' : ''}';
}

/// [url] when a real file is there: the portal answers a missing path with its own page (HTML), not a 404.
Future<String> _ifPublished(String url) async {
  try {
    final res = await Dio(BaseOptions(connectTimeout: const Duration(seconds: 6), receiveTimeout: const Duration(seconds: 6)))
        .head<void>(url, options: Options(followRedirects: true, validateStatus: (c) => c != null && c < 400));
    final type = res.headers.value('content-type') ?? '';
    return type.contains('text/html') ? '' : url;
  } catch (_) {
    return '';
  }
}

/// Windows / macOS download links: from the CRM (Trading Platform settings) if the admin set one, else the file on
/// the portal server if it is there. Empty ("Coming soon") until one exists.
final desktopDownloadsProvider = FutureProvider.autoDispose<({String windows, String mac})>((ref) async {
  String s(Object? v) => (v ?? '').toString().trim();
  var win = '', mac = '';
  try {
    final res = await ref.watch(crmDioProvider).get('/trading-platforms/');
    final d = (((res.data as Map)['data']) as Map).cast<String, dynamic>();
    for (final p in (d['platforms'] as List? ?? const []).whereType<Map>()) {
      if (win.isEmpty) win = s(p['windows_link']);
      if (mac.isEmpty) mac = s(p['mac_link']);
    }
    final st = d['settings'];
    if (st is Map) {
      if (win.isEmpty) win = s(st['windows_download_link']);
      if (mac.isEmpty) mac = s(st['macos_download_link']);
    }
  } catch (_) {/* fall back to the files on the portal server */}
  final found = await Future.wait([
    win.isEmpty ? _ifPublished('$_portalOrigin/$kWindowsInstallerFile') : Future.value(win),
    mac.isEmpty ? _ifPublished('$_portalOrigin/$kMacInstallerFile') : Future.value(mac),
  ]);
  return (windows: found[0], mac: found[1]);
});

/// "Burjex Prime Terminal for your computer": install from the browser, or download the Windows / macOS app.
class DesktopTerminalScreen extends ConsumerStatefulWidget {
  const DesktopTerminalScreen({super.key});

  @override
  ConsumerState<DesktopTerminalScreen> createState() => _DesktopTerminalScreenState();
}

class _DesktopTerminalScreenState extends ConsumerState<DesktopTerminalScreen> {
  PwaInstall _state = pwaInstallState();
  void Function() _unwatch = () {};

  @override
  void initState() {
    super.initState();
    _unwatch = watchPwaInstall(() {
      if (mounted) setState(() => _state = pwaInstallState());
    });
  }

  @override
  void dispose() {
    _unwatch();
    super.dispose();
  }

  Future<void> _install() async {
    final ok = await promptPwaInstall();
    if (!mounted) return;
    setState(() => _state = ok ? PwaInstall.installed : pwaInstallState());
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Installed. Open "Burjex Prime Terminal" from your desktop, Start menu or Dock.')));
    }
  }

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open the download.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hint = Theme.of(context).hintColor;
    final dl = ref.watch(desktopDownloadsProvider).valueOrNull ?? (windows: '', mac: '');

    Widget feature(IconData icon, String text) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 18, color: kNavy),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 14))),
          ]),
        );

    Widget installPart() {
      switch (_state) {
        case PwaInstall.installed:
          return Row(children: [
            Icon(Icons.check_circle, color: Colors.green.shade700),
            const SizedBox(width: 8),
            const Expanded(child: Text('Installed on this computer.', style: TextStyle(fontWeight: FontWeight.w600))),
          ]);
        case PwaInstall.available:
          return FilledButton.icon(
            key: const ValueKey('pwa-install'),
            onPressed: _install,
            icon: const Icon(Icons.install_desktop),
            label: const Text('Install on this computer'),
            style: FilledButton.styleFrom(backgroundColor: kNavy, foregroundColor: Colors.white, minimumSize: const Size(0, 46)),
          );
        case PwaInstall.addressBar:
          return Text(
            'Click the install icon (a screen with a down arrow) at the right end of the address bar, or open the '
            'browser menu (⋮) → "Cast, save and share" → "Install page as app".',
            style: TextStyle(color: hint, height: 1.4),
          );
        case PwaInstall.safariDock:
          return Text('In Safari choose File → Add to Dock. The terminal then opens from the Dock in its own window.',
              style: TextStyle(color: hint, height: 1.4));
        case PwaInstall.unsupported:
          return Text('Open portal.burjexprime.net in Google Chrome or Microsoft Edge on your computer to install it.',
              style: TextStyle(color: hint, height: 1.4));
      }
    }

    Widget downloadButton(IconData icon, String label, String sub, String url, String key) {
      final ready = url.isNotEmpty;
      return OutlinedButton(
        key: ValueKey(key),
        onPressed: ready ? () => _open(url) : null,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 28),
          const SizedBox(width: 12),
          Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            Text(ready ? sub : 'Coming soon', style: TextStyle(fontSize: 12, color: hint)),
          ]),
        ]),
      );
    }

    return PortalPage(
      title: 'Desktop Terminal',
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              InfoCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Container(
                      width: 52,
                      height: 52,
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: cs.outlineVariant)),
                      child: Image.asset('assets/branding/logo_mark.png', errorBuilder: (_, __, ___) => const Icon(Icons.candlestick_chart)),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Burjex Prime Terminal', style: TextStyle(fontSize: 20, fontWeight: appW800)),
                        Text('For your laptop or desktop computer', style: TextStyle(color: hint)),
                      ]),
                    ),
                  ]),
                  const SizedBox(height: 14),
                  feature(Icons.space_dashboard_outlined, 'MT5-style layout: chart, Market Watch and Toolbox (trades, history, journal) on one screen.'),
                  feature(Icons.mouse_outlined, 'Made for the mouse: right-click menus, double-click a symbol to trade, wheel to zoom, drag to resize panels.'),
                  feature(Icons.keyboard_outlined, 'Keyboard shortcuts: F9 New Order, Ctrl+M Market Watch, Ctrl+T Toolbox, Esc exit full screen.'),
                  feature(Icons.sync, 'Same account, balance and trades as the app and the website, updated live.'),
                ]),
              ),
              const SizedBox(height: 12),
              InfoCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Install from this browser', style: TextStyle(fontSize: 16, fontWeight: appW800)),
                  const SizedBox(height: 2),
                  Text('Quickest: one click, opens in its own window with a desktop icon and always stays up to date.',
                      style: TextStyle(color: hint, fontSize: 13)),
                  const SizedBox(height: 12),
                  installPart(),
                ]),
              ),
              const SizedBox(height: 12),
              InfoCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Download the app', style: TextStyle(fontSize: 16, fontWeight: appW800)),
                  const SizedBox(height: 2),
                  Text('Install it like any program and open it from the Start menu or the Dock.', style: TextStyle(color: hint, fontSize: 13)),
                  const SizedBox(height: 12),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    downloadButton(Icons.desktop_windows_outlined, 'Windows', 'Windows 10 / 11 · .exe', dl.windows, 'dl-windows'),
                    downloadButton(Icons.laptop_mac, 'macOS', 'macOS 11 or later · .dmg', dl.mac, 'dl-mac'),
                  ]),
                ]),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
