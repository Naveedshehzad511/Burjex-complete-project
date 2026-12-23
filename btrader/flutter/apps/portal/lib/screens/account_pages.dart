import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../crm/crm.dart';
import '../main.dart' show kNavy;
import '../widgets/app_version.dart';
import '../widgets/ios_indicators.dart' show IosPalette;
import '../widgets/ios_glass.dart' show iosGlass;
import '../widgets/portal_ui.dart';
import 'security_screens.dart';
import '../widgets/password_field.dart';
import '../state/cache_for.dart';
import 'package:btrader_core/btrader_core.dart';

// ── Open account ────────────────────────────────────────────────────────────

class _AccountType {
  const _AccountType(this.id, this.name, this.leverages);
  final int id;
  final String name;
  final List<int> leverages;
}

final _accountTypesProvider = FutureProvider.autoDispose<({List<_AccountType> types, List<String> currencies})>((ref) async {
  ref.cacheFor(kPageCache); // reopen instantly; refetched after 10 min or on refresh
  final res = await ref.watch(crmDioProvider).get('/accounts/types/');
  final d = ((res.data as Map)['data'] as Map).cast<String, dynamic>();
  final types = <_AccountType>[];
  for (final raw in (d['account_types'] as List? ?? const [])) {
    final t = (raw as Map).cast<String, dynamic>();
    var lev = <int>[
      for (final v in (t['leverage_options'] as List? ?? const [])) int.tryParse('$v') ?? 0,
    ].where((v) => v > 0).toList();
    if (lev.isEmpty) {
      final max = int.tryParse('${t['max_leverage'] ?? 100}') ?? 100;
      lev = [for (final v in const [10, 20, 50, 100, 200, 300, 400, 500, 1000]) if (v <= max) v];
      if (lev.isEmpty) lev = [max];
    }
    types.add(_AccountType(
      int.tryParse('${t['id']}') ?? 0,
      '${t['account_name'] ?? t['name'] ?? t['account_code'] ?? 'Account'}',
      lev,
    ));
  }
  // Client request: USD only for now. PKR / EUR / AED (and any other currency the CRM lists)
  // are disabled; restore the lines below to bring them back.
  // final cur = [for (final c in (d['portal_currencies'] as List? ?? const ['USD'])) '$c'];
  // return (types: types, currencies: cur.isEmpty ? const ['USD'] : cur);
  return (types: types, currencies: const ['USD']);
});

class OpenAccountScreen extends ConsumerStatefulWidget {
  const OpenAccountScreen({super.key, this.demo = false});
  final bool demo;
  @override
  ConsumerState<OpenAccountScreen> createState() => _OpenAccountScreenState();
}

class _OpenAccountScreenState extends ConsumerState<OpenAccountScreen> {
  int? _typeId;
  int? _leverage;
  String _currency = 'USD';
  final _main = TextEditingController();
  final _investor = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _main.dispose();
    _investor.dispose();
    super.dispose();
  }

  Future<void> _submit(_AccountType type) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(crmDioProvider).post('/accounts/open/', data: {
        'account_type': type.id,
        'account_kind': widget.demo ? 'demo' : 'real',
        'leverage': _leverage ?? type.leverages.first,
        'currency': _currency,
        'main_password': _main.text,
        'investor_password': _investor.text,
      });
      ref.invalidate(crmDashboardProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(widget.demo ? 'Demo account created.' : 'Account created.')));
      context.go('/home');
    } on DioException catch (e) {
      if (mounted) setState(() => _error = crmMessage(e, 'Could not open the account.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final types = ref.watch(_accountTypesProvider);
    return PortalPage(
      iosStyle: true,
      title: widget.demo ? 'Open Demo Account' : 'Open Real Account',
      child: types.when(
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Padding(padding: const EdgeInsets.all(16), child: ErrorBox(crmMessage(e, 'Could not load account types.'))),
        data: (d) {
          if (d.types.isEmpty) {
            return const Padding(padding: EdgeInsets.all(16), child: ErrorBox('No account types are available right now.'));
          }
          final type = d.types.firstWhere((t) => t.id == _typeId, orElse: () => d.types.first);
          final lev = type.leverages;
          final levValue = lev.contains(_leverage) ? _leverage! : lev.first;
          return ListView(padding: const EdgeInsets.all(16), children: [
            if (iosGlass) ...[
              _iosHead(context, widget.demo),
              _iosSection(context, 'Account'),
            ] else ...[
              const Text('Choose an account type', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
            ],
            DropdownButtonFormField<int>(
              initialValue: type.id,
              decoration: portalField(ios: true, context, 'Account type'),
              items: [for (final t in d.types) DropdownMenuItem(value: t.id, child: Text(t.name))],
              onChanged: (v) => setState(() {
                _typeId = v;
                _leverage = null;
              }),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              initialValue: levValue,
              decoration: portalField(ios: true, context, 'Leverage'),
              items: [for (final l in lev) DropdownMenuItem(value: l, child: Text('1:$l'))],
              onChanged: (v) => setState(() => _leverage = v),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: d.currencies.contains(_currency) ? _currency : d.currencies.first,
              decoration: portalField(ios: true, context, 'Currency'),
              items: [for (final c in d.currencies) DropdownMenuItem(value: c, child: Text(c))],
              onChanged: (v) => setState(() => _currency = v ?? _currency),
            ),
            if (iosGlass) _iosSection(context, 'Passwords') else const SizedBox(height: 12),
            PasswordField(controller: _main, decoration: portalField(ios: true, context, 'Trading password')),
            const SizedBox(height: 12),
            PasswordField(controller: _investor, decoration: portalField(ios: true, context, 'Investor password')),
            const SizedBox(height: 6),
            Text('Trading and investor passwords must differ (min. 8 characters). The investor password gives read-only access.',
                style: TextStyle(fontSize: iosGlass ? 13 : 12, color: iosGlass ? IosPalette(context).grey : Theme.of(context).hintColor)),
            if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
            const SizedBox(height: 18),
            FilledButton(
              onPressed: _busy ? null : () => _submit(type),
              style: iosPageButton(),
              child: Text(_busy ? 'Opening…' : (widget.demo ? '+ Open Demo Account' : '+ Open Real Account')),
            ),
          ]);
        },
      ),
    );
  }
}

/// iOS: the round badge and title over the Open Account form.
Widget _iosHead(BuildContext context, bool demo) {
  final p = IosPalette(context);
  final c = demo ? const Color(0xFFFF9500) : const Color(0xFF34C759);
  return Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
    child: Column(children: [
      Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(18), boxShadow: [BoxShadow(color: c.withValues(alpha: 0.3), blurRadius: 16, offset: const Offset(0, 6))]),
        child: Icon(demo ? Icons.science_rounded : Icons.account_balance_wallet_rounded, color: Colors.white, size: 32),
      ),
      const SizedBox(height: 12),
      Text(demo ? 'New Demo Account' : 'New Real Account', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: p.ink)),
      const SizedBox(height: 4),
      Text(demo ? 'Practise with virtual money, no risk.' : 'Choose the type, leverage and passwords.',
          textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: p.grey)),
    ]),
  );
}

/// iOS grey section header inside a form.
Widget _iosSection(BuildContext context, String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(t.toUpperCase(), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.3, color: IosPalette(context).grey)),
    );

// ── Profile ─────────────────────────────────────────────────────────────────

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});
  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  final _cur = TextEditingController();
  final _next = TextEditingController();
  bool _busy = false;
  String? _msg;
  bool _ok = false;

  @override
  void dispose() {
    _cur.dispose();
    _next.dispose();
    super.dispose();
  }

  Future<void> _changePassword() async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final res = await ref.read(crmDioProvider).post('/auth/change-password/', data: {
        'current_password': _cur.text,
        'old_password': _cur.text,
        'new_password': _next.text,
        'confirm_password': _next.text,
      });
      _ok = true;
      _msg = crmMessage(res.data, 'Password updated.');
      _cur.clear();
      _next.clear();
    } on DioException catch (e) {
      _ok = false;
      _msg = crmMessage(e, 'Could not update the password.');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = ref.watch(crmProfileProvider);
    return PortalPage(
      title: 'My Data / Profile',
      child: p.when(
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Padding(padding: const EdgeInsets.all(16), child: ErrorBox(crmMessage(e))),
        data: (u) {
          Widget ro(String label, String v) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InputDecorator(
                  decoration: portalField(context, label),
                  child: Text(v.isEmpty ? '—' : v, style: const TextStyle(fontSize: 16)),
                ),
              );
          Widget chip(String t, Color bg, Color fg) => Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
                child: Text(t, style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 12)),
              );
          final approved = u.accountStatus.toUpperCase() == 'APPROVED';
          return ListView(padding: const EdgeInsets.all(16), children: [
            InfoCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(u.name, style: TextStyle(fontSize: 22, fontWeight: appW800)),
                const SizedBox(height: 4),
                Text(u.email, style: const TextStyle(fontSize: 15)),
                const SizedBox(height: 10),
                Row(children: [
                  chip(u.accountStatus.isEmpty ? 'PENDING' : u.accountStatus.toUpperCase(),
                      approved ? const Color(0xFFE3F5E9) : const Color(0xFFFFF1E0), approved ? const Color(0xFF1B7A3B) : const Color(0xFF9A5B00)),
                  chip(u.kycApproved ? 'KYC APPROVED' : 'KYC ${u.kycStatus.isEmpty ? 'PENDING' : u.kycStatus.toUpperCase()}',
                      u.kycApproved ? const Color(0xFFE3F5E9) : const Color(0xFFFFF1E0), u.kycApproved ? const Color(0xFF1B7A3B) : const Color(0xFF9A5B00)),
                ]),
                const SizedBox(height: 8),
                Text('Wallet: ${u.walletBalance.toStringAsFixed(2)} USD'),
              ]),
            ),
            const SizedBox(height: 14),
            ro('First name', u.firstName),
            ro('Last name', u.lastName),
            ro('Phone', u.phone),
            ro('Country', u.country),
            Text('Name, phone and country cannot be edited after account creation.',
                style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
            const SizedBox(height: 22),
            // Moved here from the side menu: 2FA, the account history and notifications.
            InfoCard(
              child: Column(children: [
                for (final (icon, label, route) in const [
                  (Icons.shield_outlined, 'Security / 2FA', '/p/security'),
                  (Icons.history, 'Account History', '/p/account-history'),
                  (Icons.notifications_none, 'Notifications', '/p/notifications'),
                ])
                  ListTile(
                    key: ValueKey('profile-link-$route'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(icon),
                    title: Text(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push(route),
                  ),
              ]),
            ),
            const SizedBox(height: 22),
            const SecuritySettingsCard(),
            const SizedBox(height: 22),
            const Text('Change password', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            PasswordField(controller: _cur, decoration: portalField(context, 'Current password')),
            const SizedBox(height: 12),
            PasswordField(controller: _next, decoration: portalField(context, 'New password')),
            if (_msg != null) ...[
              const SizedBox(height: 12),
              _ok ? Text(_msg!, style: const TextStyle(color: Color(0xFF1B7A3B), fontWeight: FontWeight.w600)) : ErrorBox(_msg!),
            ],
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy ? null : _changePassword, style: navyButton(), child: Text(_busy ? 'Updating…' : 'Update Password')),
            const SizedBox(height: 24),
            const Center(child: AppVersionText()),
            const SizedBox(height: 8),
          ]);
        },
      ),
    );
  }
}

// ── Wallet ──────────────────────────────────────────────────────────────────

class WalletScreen extends ConsumerWidget {
  const WalletScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = ref.watch(crmDashboardProvider);
    return PortalPage(
      title: 'My Wallet',
      child: d.when(
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Padding(padding: const EdgeInsets.all(16), child: ErrorBox(crmMessage(e))),
        data: (x) => ListView(padding: const EdgeInsets.all(16), children: [
          InfoCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('WALLET AVAILABLE', style: TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text('${x.walletBalance.toStringAsFixed(2)} USD', style: TextStyle(fontSize: 28, fontWeight: appW800, color: kNavy)),
            ]),
          ),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: FilledButton(onPressed: () => context.push('/deposit'), style: navyButton(), child: const Text('Deposit'))),
            const SizedBox(width: 12),
            Expanded(child: FilledButton(onPressed: () => context.push('/withdraw'), style: navyButton(color: const Color(0xFFD33F3A)), child: const Text('Withdraw'))),
          ]),
        ]),
      ),
    );
  }
}
