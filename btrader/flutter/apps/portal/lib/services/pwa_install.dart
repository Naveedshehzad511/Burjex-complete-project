/// "Install the terminal on this computer" from the browser (Chrome / Edge on Windows and macOS: an installed web
/// app with its own window, Start menu / Dock icon and taskbar entry; Safari on a Mac: File > Add to Dock).
library;

export 'pwa_install_stub.dart' if (dart.library.js_interop) 'pwa_install_web.dart';

/// What this browser can do.
enum PwaInstall {
  /// Not a browser (phone or desktop app), or a browser that cannot install web apps (Firefox).
  unsupported,

  /// Already running as the installed app.
  installed,

  /// Chrome / Edge offered the install: [promptPwaInstall] opens its dialog.
  available,

  /// Chrome / Edge, but no offer (yet, or the user dismissed it): use the install icon in the address bar.
  addressBar,

  /// Safari on a Mac: File > Add to Dock.
  safariDock,
}
