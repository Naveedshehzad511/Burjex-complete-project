import 'pwa_install.dart';

PwaInstall pwaInstallState() => PwaInstall.unsupported;

Future<bool> promptPwaInstall() async => false;

/// Calls [onChange] when the install offer appears or the app gets installed. Returns a cancel function.
void Function() watchPwaInstall(void Function() onChange) => () {};
