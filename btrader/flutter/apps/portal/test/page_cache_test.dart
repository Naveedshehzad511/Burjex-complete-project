import 'package:burjex_portal/crm/crm.dart';
import 'package:burjex_portal/state/cache_for.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a closed page keeps its data for 10 minutes, then loads fresh; a new sign-in never sees the old data',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    var fetches = 0;
    final page = FutureProvider.autoDispose<int>((ref) async {
      ref.cacheFor(kPageCache);
      return ++fetches;
    });
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await t.pump();

    // Open the page, then close it.
    var sub = c.listen(page, (_, __) {});
    await c.read(page.future);
    expect(fetches, 1);
    sub.close();
    await t.pump(const Duration(minutes: 5));

    // Reopened within 10 minutes: the same answer, no new fetch.
    sub = c.listen(page, (_, __) {});
    expect(c.read(page).valueOrNull, 1);
    expect(fetches, 1);
    sub.close();

    // Closed for more than 10 minutes: gone, the next open fetches again.
    await t.pump(const Duration(minutes: 11));
    sub = c.listen(page, (_, __) {});
    await c.read(page.future);
    expect(fetches, 2);

    // Another sign-in (token change) rebuilds it at once, even while it is cached.
    sub.close();
    c.read(crmSessionProvider.notifier).state = const CrmAuthState(loading: false, token: 'someone-else');
    sub = c.listen(page, (_, __) {});
    await c.read(page.future);
    expect(fetches, 3);
    sub.close();
    await t.pump(const Duration(minutes: 11));
  });
}
