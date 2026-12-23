import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../crm/crm.dart';
import '../main.dart' show kNavy;
import '../session/sessions.dart';
import 'portal_ui.dart';
import 'password_field.dart';
import 'package:btrader_core/btrader_core.dart';
import 'ios_glass.dart';

const _kInvestorBg = Color(0xFFFFF1E0);
const _kInvestorFg = Color(0xFF9A5B00);

class InvestorChip extends StatelessWidget {
  const InvestorChip({super.key});
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(left: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: _kInvestorBg, borderRadius: BorderRadius.circular(8)),
        child: Text('Investor', style: TextStyle(color: _kInvestorFg, fontSize: 11, fontWeight: appW800)),
      );
}

/// "+" on the Trade screen: sign into another trading account (trading password =
/// full trading, investor password = read-only) and pick from saved accounts.
Future<void> showManageAccountDialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => const _ManageAccountDialog(),
    );

class _ManageAccountDialog extends ConsumerStatefulWidget {
  const _ManageAccountDialog();
  @override
  ConsumerState<_ManageAccountDialog> createState() => _ManageAccountDialogState();
}

class _ManageAccountDialogState extends ConsumerState<_ManageAccountDialog> {
  final _id = TextEditingController();
  final _pw = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _id.dispose();
    _pw.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_id.text.trim().isEmpty || _pw.text.isEmpty) {
      setState(() => _error = 'Enter the account ID and password.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await ref.read(tradingSessionProvider.notifier).addManaged(_id.text, _pw.text);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _busy = false;
        _error = err;
      });
    }
  }

  Future<void> _openOwn(String login) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    await ref.read(tradingSessionProvider.notifier).openOwn(login);
    if (!mounted) return;
    final s = ref.read(tradingSessionProvider);
    if (s.error == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _busy = false;
        _error = s.error;
      });
    }
  }

  Future<void> _openSaved(ManagedAccount a) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await ref.read(tradingSessionProvider.notifier).openManaged(a);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _busy = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = ref.watch(managedAccountsProvider);
    final active = ref.watch(tradingSessionProvider);
    final own = (ref.watch(crmDashboardProvider).valueOrNull?.accounts ?? const <CrmAccount>[]).where((a) => a.tradingEnabled).toList();
    return Dialog(
      backgroundColor: Theme.of(context).brightness == Brightness.dark ? null : const Color(0xFFEFF1F6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(iosText('Manage Account', 'Manage account'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Text('Sign in with a trading account ID to manage it here. Use the trading password for full access or the investor password for read-only.',
                style: TextStyle(fontSize: 13, color: Theme.of(context).hintColor, height: 1.35)),
            const SizedBox(height: 16),
            TextField(
              controller: _id,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              decoration: portalField(context, 'Account ID'),
            ),
            const SizedBox(height: 12),
            PasswordField(
              controller: _pw,
              onSubmitted: (_) => _login(),
              decoration: portalField(context, 'Password'),
            ),
            if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy ? null : _login, style: navyButton(), child: Text(_busy ? 'Signing in…' : iosText('Log In', 'Login'))),
            // The user's own accounts: one tap back to full trading access.
            if (own.isNotEmpty) ...[
              const SizedBox(height: 22),
              Text(iosText('My Accounts', 'My accounts'), style: TextStyle(fontSize: 16, fontWeight: appW800)),
              const SizedBox(height: 8),
              for (final a in own)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: active.login == a.login && !active.managed ? kNavy : Theme.of(context).dividerColor, width: active.login == a.login && !active.managed ? 1.6 : 1),
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      key: ValueKey('own-${a.login}'),
                      dense: true,
                      onTap: _busy ? null : () => _openOwn(a.login),
                      title: Text('My account #${a.login}', style: TextStyle(fontWeight: appW800, fontSize: 15)),
                      subtitle: Text('${a.isDemo ? 'Demo' : 'Real'}  ·  Full access'),
                      trailing: active.login == a.login && !active.managed ? const Icon(Icons.check, color: kNavy) : null,
                    ),
                  ),
                ),
            ],
            if (saved.isNotEmpty) ...[
              const SizedBox(height: 22),
              Text(iosText('Saved Accounts', 'Saved accounts'), style: TextStyle(fontSize: 16, fontWeight: appW800)),
              const SizedBox(height: 8),
              for (final a in saved)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: active.login == a.login && active.managed ? kNavy : Theme.of(context).dividerColor, width: active.login == a.login && active.managed ? 1.6 : 1),
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      dense: true,
                      onTap: _busy ? null : () => _openSaved(a),
                      title: Row(children: [
                        Flexible(child: Text(a.holderName.isEmpty ? 'Account' : a.holderName, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: appW800, fontSize: 15))),
                        if (a.readonly) const InvestorChip(),
                      ]),
                      subtitle: Text('Account: ${a.login}  ·  Balance: ${a.balance.toStringAsFixed(2)}${a.isDemo ? '  ·  Demo' : ''}'),
                      trailing: IconButton(
                        tooltip: 'Remove',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: _busy ? null : () => ref.read(managedAccountsProvider.notifier).remove(a.login),
                      ),
                    ),
                  ),
                ),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Shows which account Quotes / Chart / Trade / History are working on and flags
/// investor (read-only) sessions clearly.
class ActiveAccountBar extends ConsumerWidget {
  const ActiveAccountBar({super.key, this.compact = false, this.onlyWhenSpecial = false});
  final bool compact;

  /// Only show for managed / read-only / loading / error states (keeps the chart clean).
  final bool onlyWhenSpecial;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(tradingSessionProvider);
    final own = ref.watch(crmDashboardProvider).valueOrNull?.accounts ?? const <CrmAccount>[];
    if (s.login == null && !s.loading && s.error == null) return const SizedBox.shrink();
    // The "Opening account…" loading state is deliberately not shown in the compact bar (chart /
    // dashboard): after a refresh it flashed over the chart while the session restored. Errors,
    // read-only and managed sessions still show.
    if (onlyWhenSpecial && !(s.managed || s.readonly || s.error != null)) return const SizedBox.shrink();
    // A dropped connection that the app is already retrying by itself: no red Retry bar over the chart
    // (the prices are usually still streaming). It clears itself once the account opens.
    if (onlyWhenSpecial && s.reconnecting && !s.managed && !s.readonly) return const SizedBox.shrink();
    return Container(
      margin: EdgeInsets.fromLTRB(16, compact ? 4 : 8, 16, compact ? 2 : 4),
      // The compact bar (over the chart) takes only the room its one line needs.
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: compact ? 4 : 8),
      decoration: BoxDecoration(
        color: s.readonly ? _kInvestorBg : Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        Icon(s.readonly ? Icons.visibility_outlined : Icons.account_circle_outlined, size: 18, color: s.readonly ? _kInvestorFg : kNavy),
        const SizedBox(width: 8),
        Expanded(
          child: s.loading
              ? const Text('Opening account…', style: TextStyle(fontSize: 13))
              : s.error != null
                  ? Text(s.error!, style: const TextStyle(fontSize: 13, color: Color(0xFFC62828)))
                  : Row(children: [
                      Flexible(
                        child: Text(
                          '#${s.login}${s.holderName.isNotEmpty && s.managed ? ' · ${s.holderName}' : ''}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (s.readonly) const InvestorChip(),
                      if (s.readonly)
                        const Padding(padding: EdgeInsets.only(left: 8), child: Text('Read-only', style: TextStyle(fontSize: 12, color: _kInvestorFg))),
                    ]),
        ),
        if (s.error != null && s.login != null)
          TextButton(
            onPressed: () => ref.read(tradingSessionProvider.notifier).openOwn(s.login!),
            // No 48 px tap-target padding in the compact bar: it would make the row taller than its text.
            style: compact ? TextButton.styleFrom(minimumSize: const Size(0, 32), tapTargetSize: MaterialTapTargetSize.shrinkWrap, padding: const EdgeInsets.symmetric(horizontal: 8)) : null,
            child: const Text('Retry'),
          ),
        if (own.length > 1 || ref.watch(managedAccountsProvider).isNotEmpty || s.managed)
          // The menu button's default 48 px minimum size is what made this bar ~70 px tall for one line of text:
          // a 32 px box keeps the icon (and a usable tap target) while the bar fits its content.
          SizedBox(
            width: 32,
            height: 32,
            child: PopupMenuButton<String>(
              padding: EdgeInsets.zero,
              tooltip: iosText('Switch Account', 'Switch account'),
              icon: const Icon(Icons.swap_vert, size: 20),
              onSelected: (v) {
                if (v == '__manage') {
                  showManageAccountDialog(context);
                } else {
                  ref.read(tradingSessionProvider.notifier).openOwn(v);
                }
              },
              itemBuilder: (_) => [
                for (final a in own.where((a) => a.tradingEnabled))
                  PopupMenuItem(value: a.login, child: Text('My account #${a.login} · ${a.isDemo ? 'Demo' : 'Real'}')),
                PopupMenuItem(value: '__manage', child: Text(iosText('Managed Accounts…', 'Managed accounts…'))),
              ],
            ),
          ),
      ]),
    );
  }
}

/// Home: while Quotes / Chart / Trade / History are on another client's account,
/// say which one — Home itself always stays the signed-in user's own dashboard.
class ViewingOtherAccountNotice extends ConsumerWidget {
  const ViewingOtherAccountNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(tradingSessionProvider);
    if (!s.managed || s.login == null) return const SizedBox.shrink();
    final who = '#${s.login}${s.holderName.isNotEmpty ? ' · ${s.holderName}' : ''}';
    final text = s.readonly
        ? 'Quotes, Chart, Trade and History are showing $who (Investor, read-only). Tap Trade on your account below to trade.'
        : 'Quotes, Chart, Trade and History are showing $who. Tap Trade on your account below to switch back.';
    return Container(
      key: const ValueKey('viewing-other-account'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(color: s.readonly ? _kInvestorBg : const Color(0x141652F0), borderRadius: BorderRadius.circular(12)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(s.readonly ? Icons.visibility_outlined : Icons.swap_horiz, size: 18, color: s.readonly ? _kInvestorFg : kNavy),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(fontSize: 13, height: 1.35, color: s.readonly ? _kInvestorFg : kNavy))),
      ]),
    );
  }
}

/// Trade screen ☰ (MT5's account menu): the account signed in right now - number, holder, Real / Demo - the user's
/// other accounts to switch to, and "Manage accounts" (sign in to another account with its password).
Future<void> showAccountMenuSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const _AccountMenuSheet(),
    );

class _AccountMenuSheet extends ConsumerWidget {
  const _AccountMenuSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(tradingSessionProvider);
    final dash = ref.watch(crmDashboardProvider).valueOrNull;
    final own = dash?.accounts ?? const <CrmAccount>[];
    final hint = Theme.of(context).hintColor;
    CrmAccount? cur;
    for (final a in own) {
      if (a.login == s.login) cur = a;
    }
    final name = s.managed ? s.holderName : (dash?.userName ?? '');
    final kind = cur == null ? null : '${cur.isDemo ? 'Demo' : 'Real'} · ${cur.plan}';
    final others = [
      for (final a in own)
        if (a.tradingEnabled && a.login != s.login) a,
    ];
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          // The account in use now.
          Container(
            key: const ValueKey('account-menu-current'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: kNavy,
                child: Icon(s.readonly ? Icons.visibility_outlined : Icons.person_outline, color: Colors.white),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (name.isNotEmpty)
                    Text(name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  Row(children: [
                    Text(s.login == null ? iosText('No Account Open', 'No account open') : '#${s.login}',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: name.isEmpty ? null : hint)),
                    if (s.readonly) const InvestorChip(),
                  ]),
                  if (kind != null) Text(kind, style: TextStyle(fontSize: 12.5, color: hint)),
                  if (s.managed) Text(iosText('Managed Account', 'Managed account'), style: TextStyle(fontSize: 12.5, color: hint)),
                ]),
              ),
            ]),
          ),
          if (others.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
              child: Text('MY ACCOUNTS', style: TextStyle(fontSize: 11, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: hint)),
            ),
            for (final a in others)
              ListTile(
                key: ValueKey('account-menu-${a.login}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: const Icon(Icons.account_balance_wallet_outlined),
                title: Text('#${a.login}', style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${a.isDemo ? 'Demo' : 'Real'} · ${a.plan}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pop(context);
                  ref.read(tradingSessionProvider.notifier).openOwn(a.login);
                },
              ),
          ],
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            key: const ValueKey('account-menu-manage'),
            onPressed: () {
              Navigator.pop(context);
              showManageAccountDialog(context);
            },
            icon: const Icon(Icons.manage_accounts_outlined),
            label: Text(iosText('Manage Accounts', 'Manage accounts')),
          ),
        ]),
      ),
    );
  }
}
