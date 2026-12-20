import 'package:flutter/foundation.dart' show kIsWeb;

/// Where a signed-in person lands when the app opens (and right after sign-in): the Quotes list
/// in the phone app, like a trading terminal; Home on the website.
const String kAppStartRoute = kIsWeb ? '/home' : '/quotes';
