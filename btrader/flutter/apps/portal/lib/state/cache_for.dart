import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../crm/crm.dart';

/// Keeps an auto-disposing CRM page's data for [d] after its screen closes, so reopening it shows the
/// last answer at once instead of a loader. Tied to the signed-in session: a sign-out or another
/// user's sign-in rebuilds it, so one client's data never shows for another.
///
/// Only for read-only, informational pages. Pages that act on money (deposit, withdraw, transfer,
/// payment methods) must keep loading fresh every time.
extension CacheFor on AutoDisposeRef<Object?> {
  void cacheFor(Duration d) {
    watch(crmSessionProvider.select((s) => s.token));
    final link = keepAlive();
    Timer? timer;
    onCancel(() {
      timer?.cancel();
      timer = Timer(d, link.close);
    });
    onResume(() => timer?.cancel());
    onDispose(() => timer?.cancel());
  }
}

/// How long a closed informational page keeps its data.
const kPageCache = Duration(minutes: 10);
