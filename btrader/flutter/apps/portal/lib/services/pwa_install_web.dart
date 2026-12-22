import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'pwa_install.dart';

// index.html keeps the browser's `beforeinstallprompt` event in window.bxInstallPrompt (it can fire before
// Flutter starts) and sets window.bxInstalled on `appinstalled`.

JSObject? get _prompt {
  final v = web.window.getProperty<JSAny?>('bxInstallPrompt'.toJS);
  return v == null || v.isUndefinedOrNull ? null : v as JSObject;
}

bool get _standalone =>
    web.window.matchMedia('(display-mode: standalone)').matches ||
    web.window.matchMedia('(display-mode: window-controls-overlay)').matches;

PwaInstall pwaInstallState() {
  if (_standalone) return PwaInstall.installed;
  final installed = web.window.getProperty<JSAny?>('bxInstalled'.toJS);
  if (installed != null && !installed.isUndefinedOrNull && (installed as JSBoolean).toDart) return PwaInstall.installed;
  final ua = web.window.navigator.userAgent;
  if (RegExp(r'iPhone|iPad|iPod|Android|Mobile').hasMatch(ua)) return PwaInstall.unsupported;
  if (_prompt != null) return PwaInstall.available;
  final chromium = ua.contains('Chrome/') || ua.contains('Edg/');
  if (chromium && !ua.contains('OPR/')) return PwaInstall.addressBar;
  if (ua.contains('Macintosh') && ua.contains('Safari/') && !chromium && !ua.contains('Firefox')) return PwaInstall.safariDock;
  return PwaInstall.unsupported;
}

Future<bool> promptPwaInstall() async {
  final p = _prompt;
  if (p == null) return false;
  web.window.setProperty('bxInstallPrompt'.toJS, null);
  try {
    p.callMethod<JSAny?>('prompt'.toJS);
    final choice = await (p.getProperty<JSPromise<JSObject>>('userChoice'.toJS)).toDart;
    return (choice.getProperty<JSString>('outcome'.toJS)).toDart == 'accepted';
  } catch (_) {
    return false;
  }
}

void Function() watchPwaInstall(void Function() onChange) {
  void handler(web.Event _) => onChange();
  final js = handler.toJS;
  web.window.addEventListener('bx-install-change', js);
  return () => web.window.removeEventListener('bx-install-change', js);
}
