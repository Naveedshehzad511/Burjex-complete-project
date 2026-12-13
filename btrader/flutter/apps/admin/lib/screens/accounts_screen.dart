import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:btrader_core/btrader_core.dart';

import '../admin_providers.dart';
import '../shell.dart';
import '../widgets/adaptive_table.dart';

/// Flat list of every trading account with owner + live balance/equity/floating.
/// Refreshes on the shared admin live ticker so money fields stay current.
final allAccountsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  ref.watch(adminLiveTicker);
  final api = ref.watch(apiClientProvider);
  return (await api.get('/accounts/all') as List).cast<Map<String, dynamic>>();
});

/// Whether an account matches what the admin typed: owner name, account number, email or phone.
/// Every typed word has to be found; a phone number is also found without its spaces, "+" or dashes.
bool accountMatches(Map<String, dynamic> a, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final text = [a['name'], a['login'], a['email'], a['phone']].where((v) => v != null).join(' ').toLowerCase();
  if (q.split(RegExp(r'\s+')).every(text.contains)) return true;
  if (!RegExp(r'^[\d\s+()-]+$').hasMatch(q)) return false;
  final digits = q.replaceAll(RegExp(r'\D'), '');
  return digits.isNotEmpty && '${a['phone'] ?? ''}'.replaceAll(RegExp(r'\D'), '').contains(digits);
}

class AccountsScreen extends ConsumerStatefulWidget {
  const AccountsScreen({super.key});
  @override
  ConsumerState<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends ConsumerState<AccountsScreen> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static double _n(dynamic v) => v == null ? 0 : double.tryParse(v.toString()) ?? 0;

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(allAccountsProvider);
    final tc = Theme.of(context).extension<TradeColors>()!;
    Future<void> refresh() async => ref.invalidate(allAccountsProvider);

    return AdminPage(
      title: 'Trading Accounts',
      actions: [IconButton(onPressed: refresh, icon: const Icon(Icons.refresh))],
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Search name, account #, email or phone',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(tooltip: 'Clear', icon: const Icon(Icons.close, size: 18), onPressed: () => setState(_search.clear)),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(child: SizedBox(width: double.infinity, child: _table(context, accounts, tc))),
      ]),
    );
  }

  Widget _table(BuildContext context, AsyncValue<List<Map<String, dynamic>>> accounts, TradeColors tc) => accounts.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('$e')),
        data: (all) {
          // Real/live accounts only — demo accounts live on their own page.
          final real = all.where((a) => a['isDemo'] != true).toList();
          final list = real.where((a) => accountMatches(a, _search.text)).toList();
          return list.isEmpty
            ? Card(child: Padding(padding: const EdgeInsets.all(40), child: Center(child: Text(real.isEmpty ? 'No trading accounts.' : 'No matching accounts.'))))
            : SingleChildScrollView(
                child: AdaptiveTable(
                  columns: const ['#', 'Name', 'Account #', 'Balance', 'Equity', 'Floating P/L'],
                  rows: [
                    for (var i = 0; i < list.length; i++)
                      () {
                        final a = list[i];
                        final fpl = _n(a['floatingPL']);
                        return AdaptiveRow(
                          onTap: () => context.go('/account/${a['id']}'),
                          cells: [
                            Text('${i + 1}'),
                            Text('${a['name'] ?? '—'}', style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text('${a['login'] ?? ''}'),
                            Text(money(_n(a['balance']))),
                            Text(money(_n(a['equity']))),
                            Text(
                              money(fpl),
                              style: TextStyle(color: fpl > 0 ? tc.profit : (fpl < 0 ? tc.loss : null)),
                            ),
                          ],
                        );
                      }(),
                  ],
                ),
              );
        },
      );
}
