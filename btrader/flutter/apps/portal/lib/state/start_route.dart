import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/widgets.dart';

/// Where a signed-in person lands when the app opens (and right after sign-in): the Quotes list
/// in the phone app, like a trading terminal; Home on the website.
const String kAppStartRoute = kIsWeb ? '/home' : '/quotes';

/// The installed Windows / macOS / Linux app (not a browser, not a phone).
bool get isDesktopApp =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux);

/// Narrowest window that gets the desktop Trading Terminal. 1000, not 1100: a 1280 px laptop at 125 % Windows
/// scaling is 1024 px wide in the browser.
const double kTerminalMinWidth = 1000;

/// A laptop / desktop browser or the desktop app, wide enough for the MT5-style terminal.
/// The desktop app is only the terminal, at any window size.
bool terminalAvailable(BuildContext context) =>
    isDesktopApp || (kIsWeb && MediaQuery.sizeOf(context).width >= kTerminalMinWidth);

/// Start page for this screen: the Trading Terminal on a laptop / desktop, otherwise [kAppStartRoute].
String startRouteFor(BuildContext context) => terminalAvailable(context) ? '/terminal' : kAppStartRoute;
