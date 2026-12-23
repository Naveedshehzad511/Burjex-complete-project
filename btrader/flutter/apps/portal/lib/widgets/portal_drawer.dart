import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../crm/crm.dart';
import '../main.dart' show kNavy;
import '../state/crypto_policy.dart';
import '../screens/ib_screens.dart' show IbState, ibStateProvider;
import '../session/sessions.dart';
import 'app_version.dart';
import 'ios_glass.dart';
import 'ios_indicators.dart' show IosPalette;
import 'package:btrader_core/btrader_core.dart';

/// Side menu — same structure as the existing portal: expandable My Fund, IB
/// Programme, My Data and Account groups, then the single-page entries, the
/// support card and Logout.
///
/// Sized to about half the viewport (see [width] below) so the screen behind it stays
/// visible; the host Scaffold dims that screen with `drawerScrimColor`, and a tap on it closes
/// the menu.
class PortalDrawer extends ConsumerWidget {
  const PortalDrawer({super.key});

  /// About half the viewport, but never so narrow that a label has to shrink or clip, and never
  /// so wide that it behaves like a full-screen page. On a very small screen it can't exceed 90%.
  static double widthFor(double viewport) => (viewport * 0.5).clamp(math.min(236.0, viewport * 0.9), 320.0);

  /// Height of one menu row.
  static const double _rowHeight = 44;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(String route) {
      Navigator.of(context).pop();
      context.push(route);
    }

    final ib = ref.watch(ibStateProvider).valueOrNull;
    // iPhone / iPad: an iOS Settings-style menu (profile card, grouped cards, coloured icon tiles).
    if (iosGlass) return _IosMenu(ib: ib, go: go);
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Brand navy is unreadable on the dark surface, so icons / brand text switch to the theme's
    // light accent there; on the light theme they stay navy.
    final accent = dark ? cs.primary : kNavy;
    const titleStyle = TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.2);
    const childStyle = TextStyle(fontSize: 15, fontWeight: FontWeight.w500, height: 1.2);

    // One row layout for every entry (plain or expandable): icon, fixed gap, label. Both kinds
    // use it, so labels line up exactly and share the same row height.
    Widget row(IconData icon, String label, {Color? color}) => Row(children: [
          SizedBox(width: 24, child: Icon(icon, size: 24, color: color ?? accent)),
          const SizedBox(width: 14),
          Expanded(child: Text(label, style: titleStyle.copyWith(color: color))),
        ]);

    Widget item(IconData icon, String label, VoidCallback onTap, {bool selected = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
          child: Material(
            color: selected ? kNavy : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _rowHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: row(icon, label, color: selected ? Colors.white : null),
                  ),
                ),
              ),
            ),
          ),
        );

    Widget group(IconData icon, String label, List<(String, String)> children) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
          child: Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 14),
              minTileHeight: _rowHeight,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              collapsedShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              iconColor: accent,
              collapsedIconColor: cs.onSurface.withValues(alpha: 0.85),
              title: row(icon, label),
              // Sub-items start under their parent's label (24 icon + 14 gap).
              childrenPadding: const EdgeInsets.only(left: 38, bottom: 4),
              children: [
                for (final c in children)
                  ListTile(
                    dense: true,
                    minTileHeight: 40,
                    minVerticalPadding: 0,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    title: Text(c.$1, style: childStyle),
                    onTap: () => go(c.$2),
                  ),
              ],
            ),
          ),
        );

    return Drawer(
      width: widthFor(MediaQuery.sizeOf(context).width),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(20))),
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 6),
            child: Row(children: [
              // The mark is dark blue: a white tile keeps it readable on the navy drawer.
              Container(
                width: 38,
                height: 38,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(9)),
                child: Image.asset('assets/branding/logo_mark.png', errorBuilder: (_, __, ___) => const SizedBox()),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Burjex Prime', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 19, fontWeight: appW800, color: accent)),
              ),
              IconButton.filled(
                tooltip: 'Close menu',
                style: IconButton.styleFrom(
                  backgroundColor: kNavy,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(40, 40),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                icon: const Icon(Icons.keyboard_double_arrow_left, size: 22),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ]),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.only(bottom: 6), children: [
              item(Icons.home, 'Dashboard', () => Navigator.of(context).pop(), selected: true),
              // iPhone / iPad: no deposit, withdrawal, wallet, transfer or their history (see [hideFunding]).
              if (!hideFunding) ...[
                group(Icons.account_balance_outlined, 'My Fund', const [
                  ('Deposit', '/deposit'),
                  ('Withdraw', '/withdraw'),
                  ('Internal Transfer', '/transfer'),
                  ('Transactions', '/p/transactions'),
                ]),
                item(Icons.account_balance_wallet_outlined, 'My Wallet', () => go('/wallet')),
              ] else if (allowInternalTransfer)
                // iPhone / iPad: moving money between the client's own balances only (see [kInternalTransferOnIos]).
                item(Icons.swap_horiz, 'Internal Transfer', () => go('/transfer')),
              // Shown on iPhone too: there the page is the balance and history only (no transfer / withdraw).
              item(Icons.savings_outlined, 'Cashback', () => go('/cashback')),
              item(Icons.verified_user_outlined, 'KYC', () => go('/kyc')),
              // The IB menu follows where the client stands. An approved IB has the dashboard (which
              // carries clients, commission, tree, withdraw, team deposits / withdrawals and level
              // progress, so none of those are repeated here); anyone else only needs the request
              // page, and it goes away once the request is approved. While the state is unknown
              // (loading / offline) both entries are offered.
              if (ib == IbState.approved)
                item(Icons.groups_outlined, 'IB Dashboard', () => go('/ib/dashboard'))
              else if (ib == IbState.pending || ib == IbState.none)
                item(Icons.groups_outlined, 'IB Request', () => go('/ib/apply'))
              else
                group(Icons.groups_outlined, 'IB Programme', const [
                  ('IB Dashboard', '/ib/dashboard'),
                  ('IB Request', '/ib/apply'),
                ]),
              if (iosGlass) ...[
                // iPhone / iPad: the reports of "My Data", one entry each (funding reports stay hidden there).
                if (!hideFunding) ...[
                  item(Icons.south_west_rounded, 'Deposit Report', () => go('/p/report-deposits')),
                  item(Icons.north_east_rounded, 'Withdraw Report', () => go('/p/report-withdrawals')),
                ],
                if (allowInternalTransfer) item(Icons.receipt_long_outlined, 'Internal Transfers', () => go('/p/report-transfers')),
                item(Icons.candlestick_chart_outlined, 'Deal Report', () => go('/p/report-deals')),
                item(Icons.assessment_outlined, 'Summary Report', () => go('/p/report-summary')),
              ] else
                group(Icons.bar_chart, 'My Data', [
                  if (!hideFunding) ...const [
                    ('Deposit Report', '/p/report-deposits'),
                    ('Withdraw Report', '/p/report-withdrawals'),
                  ],
                  if (allowInternalTransfer) ('Internal Transfers', '/p/report-transfers'),
                  ('Deal Report', '/p/report-deals'),
                  ('Summary Report', '/p/report-summary'),
                ]),
              // Profile, Open Account, Security / 2FA, Account History and Notifications are reached from the
              // Home screen (profile button / "+ Open Account") and the Profile page, not from this menu.
              item(Icons.card_giftcard_outlined, 'Trade And Win', () => go('/soon/Trade%20And%20Win')),
              // Website only: install the terminal on a laptop / download the Windows / macOS app.
              if (kIsWeb) item(Icons.desktop_windows_outlined, 'Desktop Terminal', () => go('/desktop-terminal')),
              item(Icons.gavel_outlined, 'Legal Agreements', () => go('/legal')),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
            child: Material(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(14),
              child: ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                minLeadingWidth: 28,
                horizontalTitleGap: 12,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                leading: Icon(Icons.headset_mic_outlined, size: 26, color: accent),
                title: Text('Need Help?', style: TextStyle(fontWeight: appW800, fontSize: 15.5)),
                subtitle: Text('Live chat and support tickets.', style: TextStyle(fontSize: 13, height: 1.25, color: cs.onSurface.withValues(alpha: 0.72))),
                trailing: Icon(Icons.chevron_right, color: cs.onSurface.withValues(alpha: 0.85)),
                onTap: () => go('/support'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
            child: OutlinedButton.icon(
              onPressed: () async {
                Navigator.of(context).pop();
                ref.read(tradingSessionProvider.notifier).reset();
                await ref.read(managedAccountsProvider.notifier).clear();
                await ref.read(crmSessionProvider.notifier).logout();
              },
              icon: const Icon(Icons.logout, size: 22),
              label: const Text('Logout', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              style: OutlinedButton.styleFrom(
                foregroundColor: iosGlass ? kIosSystemRed : const Color(0xFFE5524D),
                side: BorderSide(color: iosGlass ? kIosSystemRed : const Color(0xFFE5524D), width: 1.5),
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Center(child: AppVersionText()),
          ),
        ]),
      ),
    );
  }
}

/// The iPhone / iPad side menu, laid out like iOS Settings: a profile card, then grouped white cards of rows
/// with a coloured icon tile, a label and a chevron, "Need Help?" and a red Log Out. Same entries and rules as
/// the menu above ([hideFunding], [allowInternalTransfer], the IB state).
class _IosMenu extends ConsumerWidget {
  const _IosMenu({required this.ib, required this.go});
  final IbState? ib;
  final void Function(String route) go;

  static const _blue = Color(0xFF007AFF);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = IosPalette(context);
    final profile = ref.watch(crmProfileProvider).valueOrNull;
    final w = MediaQuery.sizeOf(context).width;

    Widget tile(IconData icon, Color color) => Container(
          width: 27,
          height: 27,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(7)),
          child: Icon(icon, size: 16, color: Colors.white),
        );

    Widget row(IconData icon, Color color, String label, VoidCallback onTap, {Key? key, String? subtitle}) => InkWell(
          key: key,
          onTap: onTap,
          highlightColor: p.pressed,
          splashColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: subtitle == null ? 44 : 54),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 5, 10, 5),
              child: Row(children: [
                tile(icon, color),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(label,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15.5, height: 1.2, fontWeight: FontWeight.w500, color: p.ink)),
                    if (subtitle != null)
                      Text(subtitle,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: p.grey)),
                  ]),
                ),
                Icon(Icons.chevron_right_rounded, size: 19, color: p.grey.withValues(alpha: 0.6)),
              ]),
            ),
          ),
        );

    Widget card(List<Widget> rows) => Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 14),
          decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(22)),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) Padding(padding: const EdgeInsets.only(left: 51), child: Divider(height: 0.5, thickness: 0.5, color: p.sep)),
              rows[i],
            ],
          ]),
        );

    Widget header(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(26, 0, 16, 6),
          child: Text(t.toUpperCase(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.3, color: p.grey)),
        );

    final full = profile == null ? '' : '${profile.firstName} ${profile.lastName}'.trim();
    // Offline before the profile has loaded: the dashboard's saved name keeps the card filled.
    final dashName = ref.watch(crmDashboardProvider).valueOrNull?.userName ?? '';
    var name = profile == null ? '' : (full.isNotEmpty ? full : (profile.name.contains('@') ? '' : profile.name));
    if (name.isEmpty && !dashName.contains('@')) name = dashName.trim();
    // Not loaded yet (offline, first start): a person glyph, never a "?".
    final initials = name.trim().isEmpty ? '' : name.trim().split(RegExp(r'\s+')).take(2).map((e) => e.isEmpty ? '' : e[0].toUpperCase()).join();

    final profileCard = Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 14),
      decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('menu-profile'),
        onTap: () => go('/profile'),
        highlightColor: p.pressed,
        splashColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          child: Row(children: [
            Container(
              width: 46,
              height: 46,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(colors: [Color(0xFF3478F6), Color(0xFF8B5CF6)], begin: Alignment.topLeft, end: Alignment.bottomRight)),
              child: initials.isEmpty
                  ? const Icon(Icons.person_rounded, color: Colors.white, size: 26)
                  : Text(initials, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name.isEmpty ? 'My Profile' : name,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600, color: p.ink)),
                if (profile != null && profile.email.isNotEmpty)
                  Text(profile.email,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: p.grey)),
                if (profile != null) ...[
                  const SizedBox(height: 5),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration:
                        BoxDecoration(color: profile.kycApproved ? const Color(0x1F34C759) : const Color(0x1FFF9500), borderRadius: BorderRadius.circular(7)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (profile.kycApproved)
                        const Padding(padding: EdgeInsets.only(right: 3), child: Icon(Icons.check_rounded, size: 13, color: Color(0xFF1F9D46))),
                      Text(profile.kycApproved ? 'KYC VERIFIED' : 'KYC PENDING',
                          style: TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w700, color: profile.kycApproved ? const Color(0xFF1F9D46) : const Color(0xFFC77700))),
                    ]),
                  ),
                ],
              ]),
            ),
            Icon(Icons.chevron_right_rounded, size: 19, color: p.grey.withValues(alpha: 0.6)),
          ]),
        ),
      ),
    );

    final ibRows = <Widget>[
      if (ib == IbState.approved)
        row(Icons.groups_rounded, const Color(0xFFAF52DE), 'IB Dashboard', () => go('/ib/dashboard'))
      else if (ib == IbState.pending || ib == IbState.none)
        row(Icons.groups_rounded, const Color(0xFFAF52DE), 'IB Request', () => go('/ib/apply'))
      else ...[
        row(Icons.groups_rounded, const Color(0xFFAF52DE), 'IB Dashboard', () => go('/ib/dashboard')),
        row(Icons.person_add_alt_1_rounded, const Color(0xFFAF52DE), 'IB Request', () => go('/ib/apply')),
      ],
    ];

    return Drawer(
      width: math.min(w * 0.72, 320),
      backgroundColor: p.bg,
      // A light shadow (the default deep one is costly to animate over Home's glass tab bar).
      elevation: 4,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(28))),
      // Painted once and slid as a picture while the menu opens, so the slide stays smooth.
      child: RepaintBoundary(
        child: SafeArea(
          bottom: false,
          child: Column(children: [
            Expanded(
              // No title and no close button: a tap on the dimmed screen beside the menu, or a swipe, closes it.
              child: ListView(padding: EdgeInsets.only(top: 12, bottom: 20 + MediaQuery.paddingOf(context).bottom), children: [
                profileCard,
                card([
                  row(Icons.home_rounded, _blue, 'Dashboard', () => Navigator.of(context).pop()),
                  if (!hideFunding) row(Icons.account_balance_wallet_rounded, const Color(0xFF34C759), 'My Wallet', () => go('/wallet')),
                  row(Icons.savings_rounded, const Color(0xFFFF9500), 'Cashback', () => go('/cashback')),
                  row(Icons.verified_user_rounded, const Color(0xFF30B0C7), 'KYC', () => go('/kyc')),
                ]),
                if (!hideFunding) ...[
                  header('My Fund'),
                  card([
                    row(Icons.south_rounded, const Color(0xFF30B0C7), 'Deposit', () => go('/deposit')),
                    row(Icons.north_rounded, const Color(0xFFFF3B30), 'Withdraw', () => go('/withdraw')),
                    row(Icons.swap_horiz_rounded, const Color(0xFF5856D6), 'Internal Transfer', () => go('/transfer')),
                    row(Icons.receipt_long_rounded, const Color(0xFF8E8E93), 'Transactions', () => go('/p/transactions')),
                  ]),
                ] else if (allowInternalTransfer)
                  card([row(Icons.swap_horiz_rounded, const Color(0xFF5856D6), 'Internal Transfer', () => go('/transfer'))]),
                header('IB Programme'),
                card(ibRows),
                header('My Data'),
                card([
                  if (!hideFunding) ...[
                    row(Icons.south_west_rounded, const Color(0xFF30B0C7), 'Deposit Report', () => go('/p/report-deposits')),
                    row(Icons.north_east_rounded, const Color(0xFFFF3B30), 'Withdraw Report', () => go('/p/report-withdrawals')),
                  ],
                  if (allowInternalTransfer) row(Icons.receipt_long_rounded, const Color(0xFF5856D6), 'Internal Transfers', () => go('/p/report-transfers')),
                  row(Icons.candlestick_chart_rounded, _blue, 'Deal Report', () => go('/p/report-deals')),
                  row(Icons.assessment_rounded, const Color(0xFF34C759), 'Summary Report', () => go('/p/report-summary')),
                ]),
                card([
                  row(Icons.card_giftcard_rounded, const Color(0xFFFF2D55), 'Trade And Win', () => go('/soon/Trade%20And%20Win')),
                  if (kIsWeb) row(Icons.desktop_windows_rounded, const Color(0xFF636366), 'Desktop Terminal', () => go('/desktop-terminal')),
                  row(Icons.gavel_rounded, const Color(0xFF636366), 'Legal Agreements', () => go('/legal')),
                ]),
                card([row(Icons.headset_mic_rounded, const Color(0xFF34C759), 'Need Help?', () => go('/support'), subtitle: 'Live chat and support tickets')]),
                Container(
                  margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(22)),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: const ValueKey('menu-logout'),
                    highlightColor: p.pressed,
                    splashColor: Colors.transparent,
                    onTap: () async {
                      Navigator.of(context).pop();
                      ref.read(tradingSessionProvider.notifier).reset();
                      await ref.read(managedAccountsProvider.notifier).clear();
                      await ref.read(crmSessionProvider.notifier).logout();
                    },
                    child: const SizedBox(
                        height: 46, child: Center(child: Text('Log Out', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: kIosSystemRed)))),
                  ),
                ),
                const Center(child: AppVersionText()),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
