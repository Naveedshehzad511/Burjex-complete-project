import 'dart:async';

import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../crm/crm.dart';
import '../main.dart' show kNavy;
import '../session/sessions.dart';
import '../state/live_figures.dart';
import '../state/movers.dart';
import '../widgets/market_sessions_card.dart';
import '../widgets/account_actions.dart';
import '../widgets/market_info.dart';
import '../widgets/manage_accounts.dart';
import '../widgets/market_movers.dart';
import '../widgets/portal_drawer.dart';
import 'ib_screens.dart' show ibStateProvider;
import '../state/crypto_policy.dart';
import '../widgets/portal_ui.dart';
import '../widgets/ios_glass.dart';

const _kHideBalanceKey = 'bx_hide_balance';
const _kHomeTabKey = 'bx_home_tab';

/// Dashboard. Built only from the CRM's own account list, so signing into another
/// client's account through Trade → "+" can never change what is shown here.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _scaffold = GlobalKey<ScaffoldState>();
  bool _demo = false;
  bool _hidden = false;
  Timer? _poll;
  Timer? _eventRefresh;

  /// The account each category's slider is on (kept while the 12 s refresh rebuilds the page).
  final _selected = <bool, String?>{};

  @override
  void initState() {
    super.initState();
    _restorePrefs();
    // The CRM ledger has no push channel; a light refresh keeps balances current. Until KYC is approved the
    // profile is re-read on the same beat, so an approval / rejection by the administrator shows on this
    // screen without leaving it (it used to wait for the app to come back to the foreground).
    _poll = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!mounted) return;
      ref.invalidate(crmDashboardProvider);
      _refreshKycIfPending();
      ref.read(moversProvider.notifier).refresh(); // Top Gainers / Losers ride the same beat
      ref.invalidate(_tradingLeverageProvider); // a leverage changed on the trading side shows on the card
    });
    // Home is rebuilt every time the user comes back from another tab, and its dashboard is kept from before: what is
    // shown is as old as the last time Home was on screen. Fetch once on arrival. Silent: the dashboard below keeps
    // showing the old figures while the new ones load. Skipped on the very first load (a fetch is already running).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final d = ref.read(crmDashboardProvider);
      if (d.hasValue && !d.isLoading) ref.invalidate(crmDashboardProvider);
    });
  }

  /// A trade opened, closed or filled: the balance changed. Fetch the dashboard once, shortly after the last event of a
  /// burst (Close All is many events), in the background - no loader, the figures simply change when it answers.
  void _refreshSoon() {
    _eventRefresh?.cancel();
    _eventRefresh = Timer(const Duration(milliseconds: 800), () {
      if (mounted) ref.invalidate(crmDashboardProvider);
    });
  }

  void _refreshKycIfPending() {
    final profile = ref.read(crmProfileProvider).valueOrNull;
    if (profile == null || !profile.kycApproved) refreshCrmProfile(ref);
  }

  @override
  void dispose() {
    _poll?.cancel();
    _eventRefresh?.cancel();
    super.dispose();
  }

  Future<void> _restorePrefs() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _hidden = p.getBool(_kHideBalanceKey) ?? false;
      _demo = p.getString(_kHomeTabKey) == 'demo';
    });
  }

  Future<void> _setDemo(bool v) async {
    setState(() => _demo = v);
    (await SharedPreferences.getInstance()).setString(_kHomeTabKey, v ? 'demo' : 'real');
  }

  /// Choose any account, Real or Demo, from one list: the category and the slider both follow it.
  Future<void> _pickAccount(List<CrmAccount> all) async {
    final picked = await showModalBottomSheet<CrmAccount>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => Consumer(builder: (ctx, ref, _) {
        // The balances follow the dashboard while the sheet is open (a trade, the 12 s beat), not the list captured at
        // the moment it was opened.
        final current = ref.watch(crmDashboardProvider).valueOrNull?.accounts ?? all;
        final groups = [for (final demo in const [false, true]) (demo, current.where((a) => a.isDemo == demo).toList())];
        return SafeArea(
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
            for (final (demo, list) in groups)
              if (list.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                  child: Text(demo ? 'Demo' : 'Real', style: TextStyle(fontSize: 13, fontWeight: appW800)),
                ),
                for (final a in list)
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    title: Text('${a.plan} #${a.login}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: a.platform.isEmpty ? null : Text(a.platform),
                    trailing: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Text(_hidden ? '••••' : '${_net(a.balance, _pendingOf(ref, a)).toStringAsFixed(2)} ${a.currency}', style: const TextStyle(fontWeight: FontWeight.w700)),
                      if (!_hidden && _pendingOf(ref, a) > 0)
                        Text(iosText('Pending Withdrawal ${_pendingOf(ref, a).toStringAsFixed(2)}', 'Pending withdrawal ${_pendingOf(ref, a).toStringAsFixed(2)}'), style: TextStyle(fontSize: 11, color: Theme.of(ctx).hintColor)),
                    ]),
                    selected: a.isDemo == _demo && a.login == (_selected[_demo] ?? list.first.login),
                    onTap: () => Navigator.pop(ctx, a),
                  ),
              ],
          ]),
        );
      }),
    );
    if (picked == null || !mounted) return;
    _selected[picked.isDemo] = picked.login;
    if (picked.isDemo != _demo) {
      await _setDemo(picked.isDemo);
    } else {
      setState(() {});
    }
  }

  Future<void> _toggleHidden() async {
    setState(() => _hidden = !_hidden);
    (await SharedPreferences.getInstance()).setBool(_kHideBalanceKey, _hidden);
  }

  @override
  Widget build(BuildContext context) {
    final dash = ref.watch(crmDashboardProvider);
    // Opens, fills, closes (manual, SL / TP, other devices) and partial closes all bump this one counter.
    ref.listen<int>(tradeEventEpochProvider, (_, __) => _refreshSoon());
    final profile = ref.watch(crmProfileProvider).valueOrNull;
    // Load the IB standing with Home, so the side menu has it ready and opens at once (it used to wait for it).
    ref.listen(ibStateProvider, (_, __) {});
    final dark = Theme.of(context).brightness == Brightness.dark;

    // Header scales with screen width: compact on phones, roomier on tablet/desktop.
    final sw = MediaQuery.sizeOf(context).width;
    final btn = (sw * 0.095).clamp(34.0, 44.0);
    final titleSize = (sw * 0.058).clamp(20.0, 30.0);

    Widget iconBtn(IconData i, VoidCallback onTap, String tip) => Padding(
          padding: EdgeInsets.only(left: sw < 400 ? 6 : 8),
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            shape: const CircleBorder(),
            elevation: iosGlass ? 0 : 1,
            shadowColor: Colors.black26,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                if (iosGlass) HapticFeedback.selectionClick();
                onTap();
              },
              child: Tooltip(message: tip, child: SizedBox(width: btn, height: btn, child: Icon(i, size: btn * 0.5))),
            ),
          ).iosShadow(const CircleBorder()),
        );

    // iPhone, light mode: liquid-glass cards over a soft tinted background (see HomeGlass).
    return HomeGlass(child: Builder(builder: (context) => Scaffold(
      key: _scaffold,
      drawer: const PortalDrawer(),
      // The rest of the screen stays visible, just dimmed enough to give the menu focus.
      drawerScrimColor: Colors.black.withValues(alpha: 0.45),
      backgroundColor: dark ? null : const Color(0xFFF4F6F9),
      body: HomeGlassBackground(child: SafeArea(
        // iPhone: the list runs on under the glass tab bar (its last card still ends above it).
        bottom: !iosGlass,
        // iPhone: Apple's spinner when pulled, and the list bounces at the ends. Same refresh.
        child: RefreshIndicator.adaptive(
          onRefresh: () async {
            if (iosGlass) HapticFeedback.mediumImpact();
            ref.invalidate(crmDashboardProvider);
            _refreshKycIfPending();
            await ref.read(crmDashboardProvider.future).catchError((_) => const CrmDashboard(real: CrmMetrics(), demo: CrmMetrics(), accounts: [], userName: '', walletBalance: 0));
          },
          child: ListView(
            physics: iosGlass ? const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()) : const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(16, 12, 16, 24 + (iosGlass ? MediaQuery.paddingOf(context).bottom : 0)),
            children: [
              Row(children: [
                // "Welcome back" + the client's name (from the CRM dashboard); "Dashboard" until the name is known.
                Expanded(
                  child: Builder(builder: (context) {
                    final name = dash.valueOrNull?.userName.trim() ?? '';
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      if (name.isNotEmpty)
                        Text('Welcome back', maxLines: 1, style: TextStyle(fontSize: 13.5, color: Theme.of(context).hintColor, fontWeight: FontWeight.w500)),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(name.isEmpty ? 'Dashboard' : name,
                            maxLines: 1, style: TextStyle(fontSize: titleSize, fontWeight: appW800, height: 1.1, letterSpacing: -0.4)),
                      ),
                    ]);
                  }),
                ),
                // iPhone: the profile is at the top of the side menu, so Home shows only the menu button.
                if (!iosGlass) iconBtn(Icons.person_outline, () => context.push('/profile'), 'Profile'),
                iconBtn(Icons.menu, () => _scaffold.currentState?.openDrawer(), 'Menu'),
              ]),
              const SizedBox(height: 14),
              dash.when(
                // The 12s poll and pull-to-refresh reload in the background: keep the
                // dashboard on screen instead of flashing a loader.
                skipLoadingOnReload: true,
                skipLoadingOnRefresh: true,
                loading: () => const _HomeSkeleton(),
                error: (e, _) => _OfflineCard(onRetry: () => ref.invalidate(crmDashboardProvider)),
                data: (d) {
                  final accounts = d.accounts.where((a) => a.isDemo == _demo).toList();
                  // The CRM figures refresh every ~12 s. Overlay the live trading-account
                  // values (pushed over the socket) so Equity / Open PnL / Margin move
                  // with the market; fall back to the CRM numbers for any account the
                  // trading side does not know.
                  final base = _demo ? d.demo : d.real;
                  final tAccts = [for (final a in accounts) _tradingByLogin(ref, a.login)];
                  final known = tAccts.whereType<Account>().toList();
                  final allLive = accounts.isNotEmpty && known.length == accounts.length;
                  final metrics = CrmMetrics(
                    balance: base.balance,
                    equity: allLive ? known.fold<double>(0, (s, t) => s + t.liveEquity) : base.equity,
                    openPnl: allLive ? known.fold<double>(0, (s, t) => s + t.floatingPL) : base.openPnl,
                    withdrawable: base.withdrawable,
                    margin: known.fold<double>(0, (s, t) => s + t.margin),
                    pendingWithdraw: allLive ? known.fold<double>(0, (s, t) => s + t.reservedWithdraw) : base.pendingWithdraw,
                  );
                  // The active account's floating P/L moves with the market (as on the Trade tab), not with the
                  // engine's 5 s snapshot: it is folded in by the stats row itself, so only those three figures
                  // rebuild on a price change, not this whole page.
                  // Whether the other accounts are known to the trading side or not (the CRM lists every account, the
                  // trading session may hold just the one in use), the active account is carried to the tick: what
                  // the card holds for it now is swapped for its live figures.
                  final activeId = ref.watch(activeAccountIdProvider);
                  _LiveSwap? liveSwap;
                  for (var i = 0; i < accounts.length; i++) {
                    final t = tAccts[i];
                    if (t == null || t.id != activeId) continue;
                    liveSwap = allLive
                        ? _LiveSwap(t.id, t.liveEquity, t.floatingPL) // the snapshot is what the sums hold
                        : _LiveSwap(t.id, accounts[i].equity, accounts[i].equity - accounts[i].balance); // the CRM row is
                    break;
                  }
                  // The account the slider is on (its actions sit in the panel under the card).
                  final current = accounts.isEmpty
                      ? null
                      : accounts.firstWhere((a) => a.login == _selected[_demo], orElse: () => accounts.first);
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (ref.watch(crmDashboardOfflineProvider)) const _OfflineBanner(),
                    _ModeSwitch(demo: _demo, onChanged: _setDemo),
                    const SizedBox(height: 14),
                    _TotalLine(demo: _demo, metrics: metrics, hidden: _hidden, onToggleHidden: _toggleHidden, liveSwap: liveSwap),
                    const ViewingOtherAccountNotice(),
                    const SizedBox(height: 14),
                    if (accounts.isEmpty)
                      InfoCard(
                        child: Column(children: [
                          Text(_demo ? 'No demo accounts yet.' : 'No real accounts yet.', style: const TextStyle(fontWeight: FontWeight.w600)),
                          const SizedBox(height: 10),
                          FilledButton(
                            onPressed: () => context.push('/open-account?type=${_demo ? 'demo' : 'real'}'),
                            style: navyButton(),
                            child: Text(_demo ? '+ Open Demo Account' : '+ Open Real Account'),
                          ),
                        ]),
                      )
                    else ...[
                      // Real / Demo each slide through their own accounts; the card on screen is the selected one.
                      // With more than one account, the next cards peek out behind it like a wallet.
                      _WalletStack(
                        layers: accounts.length > 1 ? (accounts.length > 2 ? 2 : 1) : 0,
                        demo: _demo,
                        child: _AccountSlider(
                          key: ValueKey(_demo),
                          accounts: accounts,
                          selected: _selected[_demo],
                          // The action panel follows the card on screen.
                          onSelected: (login) => setState(() => _selected[_demo] = login),
                          cardBuilder: (a) => _WalletCard(
                            account: a,
                            hidden: _hidden,
                            onPick: d.accounts.length > 1 ? () => _pickAccount(d.accounts) : null,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      _ActionPanel(account: current!),
                    ],
                    if (profile != null && !profile.kycApproved) ...[const SizedBox(height: 12), _KycBanner(profile.kycStatus)],
                  ]);
                },
              ),
              // Market sections load on their own: a slow or failed dashboard never hides them, and they never
              // wait for it. (Order: account list, Top Gainers, Top Losers, Major News / Events calendar, Market news.)
              // Which forex sessions are open + the next high-impact event (from the calendar loaded below).
              const MarketSessionsCard(),
              const MoversSection(side: MoversSide.gainers),
              const MoversSection(side: MoversSide.losers),
              // Drawn by the app from the platform's own hourly copy; each falls back to TradingView's widget
              // only when there is no copy at all.
              const CalendarFeedSection(),
              const NewsFeedSection(),
            ],
          ),
        ),
      )),
    )));
  }
}

/// The live trading account behind a CRM account (matched by login): the socket-pushed
/// snapshot when there is one, else the last REST one. Null when the trading side has no
/// such account.
/// Held by the engine for pending withdrawal requests: the trading side's live figure when it knows the account, else
/// the CRM's. Still part of the balance, but not available.
double _pendingOf(WidgetRef ref, CrmAccount a) => _tradingByLogin(ref, a.login)?.reservedWithdraw ?? a.pendingWithdraw;

/// A balance less what is held for pending withdrawals (never below zero).
double _net(double balance, double held) => balance > held ? balance - held : 0.0;

Account? _tradingByLogin(WidgetRef ref, String login) {
  final accts = ref.watch(accountsProvider).valueOrNull ?? const <Account>[];
  final live = ref.watch(liveAccountProvider);
  for (final t in accts) {
    if (t.login == login) return live[t.id] ?? t;
  }
  return null;
}

/// Equity of one account card. The active account's is the live one (balance + credit + floating P/L as on the Trade
/// tab); any other account's is its last engine snapshot, or the CRM's figure when the trading side has none.
double _accountEquity(WidgetRef ref, CrmAccount a) {
  final t = _tradingByLogin(ref, a.login);
  if (t == null) return a.equity;
  if (t.id != ref.watch(activeAccountIdProvider)) return t.liveEquity; // only the active account follows the ticks
  final f = ref.watch(activeLiveFiguresProvider);
  return f != null && f.accountId == t.id ? f.equity : t.liveEquity;
}

/// What the card's sums currently hold for the active account, to be replaced by its live figures.
class _LiveSwap {
  const _LiveSwap(this.accountId, this.equity, this.floating);
  final String accountId;
  final double equity, floating;
}

/// Shown (instead of a spinner) while the very first dashboard load is in flight.
class _HomeSkeleton extends StatefulWidget {
  const _HomeSkeleton();
  @override
  State<_HomeSkeleton> createState() => _HomeSkeletonState();
}

class _HomeSkeletonState extends State<_HomeSkeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).colorScheme.onSurface;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final a = 0.05 + 0.06 * _c.value;
        Widget block(double h, {double? w, double r = 12}) => Container(
              height: h,
              width: w,
              decoration: BoxDecoration(color: base.withValues(alpha: a), borderRadius: BorderRadius.circular(r)),
            );
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          block(230, r: 24),
          const SizedBox(height: 22),
          Row(children: [block(24, w: 130), const Spacer(), block(34, w: 58), const SizedBox(width: 8), block(34, w: 58)]),
          const SizedBox(height: 14),
          block(150, r: 16),
        ]);
      },
    );
  }
}

/// Small pill above the dashboard while it is showing the last saved copy.
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0x1AF59E0B),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0x66F59E0B)),
        ),
        child: Row(children: [
          const Icon(Icons.cloud_off_outlined, size: 16, color: Color(0xFFF59E0B)),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Connection is slow or offline \u2014 showing your last saved data. Reconnecting\u2026',
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.85))),
          ),
        ]),
      );
}

/// First-ever load with no network and nothing saved yet: a calm card + retry
/// (the screen keeps retrying on its own every few seconds too).
class _OfflineCard extends StatelessWidget {
  const _OfflineCard({required this.onRetry});
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => InfoCard(
        child: Column(children: [
          Icon(Icons.wifi_off_rounded, size: 34, color: Theme.of(context).hintColor),
          const SizedBox(height: 10),
          Text('Waiting for connection', style: TextStyle(fontSize: 16, fontWeight: appW800)),
          const SizedBox(height: 4),
          Text('Your dashboard will load automatically as soon as the network is back.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh, size: 18), label: const Text('Retry')),
        ]),
      );
}

/// The accounts of one category as a horizontal swipe slider (one card each, dots under it). Keeps the card the
/// client is on when the list refreshes, and follows [selected] when it is changed from outside (the picker).
class _AccountSlider extends StatefulWidget {
  const _AccountSlider({super.key, required this.accounts, required this.selected, required this.onSelected, required this.cardBuilder});
  final List<CrmAccount> accounts;
  final String? selected;
  final ValueChanged<String> onSelected;
  final Widget Function(CrmAccount) cardBuilder;

  @override
  State<_AccountSlider> createState() => _AccountSliderState();
}

class _AccountSliderState extends State<_AccountSlider> {
  late int _i = _indexOf(widget.selected);
  late String _login = widget.accounts[_i].login;
  late final PageController _c = PageController(initialPage: _i);

  int _indexOf(String? login) {
    final i = widget.accounts.indexWhere((a) => a.login == login);
    return i < 0 ? 0 : i;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_AccountSlider old) {
    super.didUpdateWidget(old);
    if (widget.selected != old.selected && widget.selected != _login) {
      // Chosen elsewhere (the account picker): slide to it.
      final to = _indexOf(widget.selected);
      _i = to;
      _login = widget.accounts[to].login;
      if (_c.hasClients) _c.animateToPage(to, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
      return;
    }
    // A refresh: stay on the same account even if the list changed around it.
    final at = widget.accounts.indexWhere((a) => a.login == _login);
    final to = at >= 0 ? at : _i.clamp(0, widget.accounts.length - 1);
    if (to != _i || at < 0) {
      _i = to;
      _login = widget.accounts[to].login;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _c.hasClients) _c.jumpToPage(to);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = widget.accounts;
    final n = accounts.length;
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      // The invisible card gives the slider its height (it follows the text size and the width); the pages fill it.
      Stack(children: [
        Visibility(
          visible: false,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: widget.cardBuilder(accounts[_i.clamp(0, n - 1)]),
        ),
        // iPhone: a soft shadow under the card, drawn behind the pages (the page view clips its pages, so the
        // card itself cannot carry one).
        if (iosGlass)
          Positioned.fill(
            left: n > 1 ? 2 : 0,
            right: n > 1 ? 2 : 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                      color: (accounts[_i.clamp(0, n - 1)].isDemo ? const Color(0xFF4C1D95) : kNavy).withValues(alpha: 0.32),
                      blurRadius: 22,
                      spreadRadius: -4,
                      offset: const Offset(0, 12)),
                ],
              ),
            ),
          ),
        Positioned.fill(
          child: PageView.builder(
            controller: _c,
            itemCount: n,
            onPageChanged: (i) {
              _login = accounts[i].login;
              widget.onSelected(_login);
              setState(() => _i = i);
            },
            itemBuilder: (_, i) => Padding(
              padding: EdgeInsets.symmetric(horizontal: n > 1 ? 2 : 0),
              child: widget.cardBuilder(accounts[i]),
            ),
          ),
        ),
      ]),
      if (n > 1)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < n; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == _i ? 18 : 7,
                height: 7,
                decoration: BoxDecoration(
                  color: i == _i ? kNavy : cs.onSurface.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
          ]),
        ),
    ]);
  }
}

void _noop() {}

/// The amount held for a withdrawal request (made on the website): "On hold" on the iPhone / iPad app, which has no
/// withdrawals ([hideFunding]).
String _pendingLabel() => hideFunding ? 'On hold' : 'Pending withdrawal';

// ─────────────────────────────────────────────────────────────────────────────
// Wallet-style dashboard pieces
// ─────────────────────────────────────────────────────────────────────────────

const _kGold = Color(0xFFD4A93A);

/// Leverage as the trading side holds it, by account number. An administrator can change an account's leverage on
/// the trading side (Trading Admin); the CRM's copy only follows when the change was made in the CRM. Home re-reads
/// this list on its 12 s beat, so a changed leverage shows on the card without leaving the screen. Kept separate from
/// [accountsProvider] on purpose: re-reading that one would reset the account the Trade tab is on.
final _tradingLeverageProvider = FutureProvider.autoDispose<Map<String, int>>((ref) async {
  ref.watch(authControllerProvider);
  final api = ref.watch(apiClientProvider);
  final list = await api.get('/accounts/me') as List;
  return {
    for (final e in list.cast<Map<String, dynamic>>())
      if (e['login'] != null && e['leverage'] != null) '${e['login']}': int.tryParse('${e['leverage']}') ?? 0,
  }..removeWhere((_, v) => v <= 0);
});

/// The leverage shown for a CRM account: the trading side's when it knows the account, else the CRM's.
int _leverageOf(WidgetRef ref, CrmAccount a) => ref.watch(_tradingLeverageProvider).valueOrNull?[a.login] ?? a.leverage;

String _signed(double v) => '${v > 0 ? '+' : ''}${v.toStringAsFixed(2)}';

/// Full-width Real / Demo switch.
class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({required this.demo, required this.onChanged});
  final bool demo;
  final ValueChanged<bool> onChanged;

  // A slim, left-aligned pill: the chosen side is a soft tint with a small status dot (green for Real, violet for Demo).
  static const _realDot = Color(0xFF16A34A);
  static const _demoDot = Color(0xFF7C3AED);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final border = dark ? const Color(0xFF2A3A52) : const Color(0xFFDDE3EC);
    Widget seg(String label, bool value) {
      final on = demo == value;
      final dot = value ? _demoDot : _realDot;
      return Semantics(
        button: true,
        selected: on,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (iosGlass && demo != value) HapticFeedback.selectionClick();
            onChanged(value);
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: on ? dot.withValues(alpha: dark ? 0.22 : 0.10) : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (on) ...[
                Container(width: 6, height: 6, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 6),
              ],
              Text(label,
                  style: TextStyle(
                    fontSize: 12.5,
                    letterSpacing: 0.2,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                    color: on ? (dark ? Colors.white : dot) : theme.hintColor,
                  )),
            ]),
          ),
        ),
      );
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: iosGlass && !dark
            ? BoxDecoration(color: theme.colorScheme.surface, borderRadius: BorderRadius.circular(999), boxShadow: kIosControlShadow)
            : BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: border),
              ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [seg('Real', false), seg('Demo', true)]),
      ),
    );
  }
}

/// "All real accounts  12,540.75  ▲ +320.75": the category's balance (less what is held for withdrawals) and its open
/// P/L, with the hide / show button and "+ Open Account". The active account's P/L is carried to the latest tick.
class _TotalLine extends ConsumerWidget {
  const _TotalLine({required this.demo, required this.metrics, required this.hidden, required this.onToggleHidden, required this.liveSwap});
  final bool demo;
  final CrmMetrics metrics;
  final bool hidden;
  final VoidCallback onToggleHidden;
  final _LiveSwap? liveSwap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final swap = liveSwap;
    final f = swap == null ? null : ref.watch(activeLiveFiguresProvider);
    final live = f != null && swap != null && f.accountId == swap.accountId;
    final openPnl = live ? metrics.openPnl - swap.floating + f.floating : metrics.openPnl;
    final up = openPnl >= 0;
    final pnlColor = openPnl == 0 ? Theme.of(context).hintColor : (up ? const Color(0xFF16A34A) : const Color(0xFFDC2626));
    final hint = Theme.of(context).hintColor;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text('Total Balance', style: TextStyle(fontSize: 13, color: hint, fontWeight: FontWeight.w600)),
        InkWell(
          onTap: onToggleHidden,
          customBorder: const CircleBorder(),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 17, color: hint),
          ),
        ),
        const Spacer(),
        // A light shadow round "+ Open Account" so it reads as a button.
        Material(
          key: const ValueKey('home-open-account'),
          color: Theme.of(context).colorScheme.surface,
          elevation: iosGlass ? 0 : 2,
          shadowColor: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => context.push('/open-account?type=${demo ? 'demo' : 'real'}'),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text('+ Open Account', style: TextStyle(fontSize: 13, fontWeight: appW800, color: Theme.of(context).colorScheme.primary)),
            ),
          ),
        ).iosShadow(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
      ]),
      Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(hidden ? '••••••' : '\$${money(_net(metrics.balance, metrics.pendingWithdraw))}',
                style: TextStyle(fontSize: 26, fontWeight: appW800, letterSpacing: -0.6)),
          ),
        ),
        const SizedBox(width: 10),
        if (!hidden)
          Text('${up ? '▲' : '▼'} ${_signed(openPnl)}', style: TextStyle(fontSize: 14, fontWeight: appW800, color: pnlColor)),
      ]),
      if (metrics.pendingWithdraw > 0)
        Text('${_pendingLabel()} ${hidden ? '••••' : money(metrics.pendingWithdraw)}', style: TextStyle(fontSize: 12, color: hint)),
    ]);
  }
}

/// Cards peeking out behind the slider, like a wallet: [layers] of them (0 = a single account, nothing behind).
class _WalletStack extends StatelessWidget {
  const _WalletStack({required this.layers, required this.demo, required this.child});
  final int layers;
  final bool demo;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (layers == 0) return child;
    const step = 14.0;
    final colors = demo
        ? const [Color(0xFF0B6A8F), Color(0xFF14397A)]
        : const [Color(0xFF6D28D9), Color(0xFFB8892B)];
    return Padding(
      padding: EdgeInsets.only(top: step * layers),
      child: Stack(clipBehavior: Clip.none, children: [
        for (var i = layers; i >= 1; i--)
          Positioned(
            left: 14.0 * i,
            right: 14.0 * i,
            top: -step * i,
            height: 60,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [colors[layers - i], Color.lerp(colors[layers - i], Colors.white, 0.18)!]),
                borderRadius: BorderRadius.circular(24),
              ),
            ),
          ),
        child,
      ]),
    );
  }
}

/// One trading account as a bank card: chip, number, plan; the balance large; Equity, Margin and Leverage
/// along the bottom. Every figure is live: balance and equity follow the engine, the active account's P/L follows the
/// ticks, and leverage is the trading side's own. Amounts follow Home's hide / show button.
class _WalletCard extends ConsumerWidget {
  const _WalletCard({required this.account, required this.hidden, this.onPick});
  final CrmAccount account;
  final bool hidden;

  /// Opens the account picker; null when there is only one account (nothing to choose).
  final VoidCallback? onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = account;
    final live = a.status.toUpperCase() == 'ACTIVE' && a.tradingEnabled;
    final t = _tradingByLogin(ref, a.login);
    final pending = _pendingOf(ref, a);
    String v(double x) => hidden ? '••••' : money(x);
    final faint = Colors.white.withValues(alpha: 0.7);

    Widget stat(String label, String value, {Color? color}) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(label, maxLines: 1, style: TextStyle(color: faint, fontSize: 11.5, fontWeight: FontWeight.w600))),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, maxLines: 1, style: TextStyle(color: color ?? Colors.white, fontSize: 15, fontWeight: appW800)),
            ),
          ]),
        );

    return MediaQuery.withClampedTextScaling(
      minScaleFactor: 1.0,
      maxScaleFactor: 1.12,
      child: Container(
        width: double.infinity,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: a.isDemo ? const [Color(0xFF2A1F5C), Color(0xFF4C1D95), Color(0xFF7C3AED)] : const [Color(0xFF00152E), kNavy, Color(0xFF0B5FA8)],
          ),
          // No shadow: the slider clips its pages, which would cut a shadow into a box around the card.
          borderRadius: BorderRadius.circular(24),
        ),
        child: Stack(children: [
          // Soft rings, as on a card.
          Positioned(right: -90, top: -120, child: _ring(260, 0.07)),
          Positioned(right: -40, bottom: -130, child: _ring(200, 0.05)),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                  width: 34,
                  height: 25,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    gradient: const LinearGradient(colors: [Color(0xFFF7E19A), Color(0xFFC9A646)]),
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: onPick,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(child: Text('#${a.login}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: appW800))),
                      if (onPick != null) const Icon(Icons.keyboard_arrow_down, size: 18, color: Colors.white),
                    ]),
                  ),
                ),
                const SizedBox(width: 6),
                Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: live ? const Color(0xFF34D399) : const Color(0xFFF5A524))),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(8)),
                  child: Text(a.plan.isEmpty ? (a.isDemo ? 'DEMO' : 'REAL') : a.plan.toUpperCase(),
                      maxLines: 1, style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: appW800, letterSpacing: 1)),
                ),
              ]),
              if (!live) ...[
                const SizedBox(height: 6),
                Text(a.status.toUpperCase() == 'ACTIVE' ? iosText('Trading Disabled', 'Trading disabled') : 'Account ${a.status.toLowerCase()}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFF5A524), fontSize: 12, fontWeight: FontWeight.w700)),
              ],
              const SizedBox(height: 16),
              Text('BALANCE', style: TextStyle(color: faint, fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
              Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(v(_net(a.balance, pending)), style: TextStyle(color: Colors.white, fontSize: 26, fontWeight: appW800, letterSpacing: -0.6)),
                  ),
                ),
                const SizedBox(width: 6),
                Text(a.currency, style: TextStyle(color: faint, fontSize: 14, fontWeight: FontWeight.w600)),
              ]),
              if (pending > 0) Text('${_pendingLabel()} ${v(pending)}', style: TextStyle(color: faint, fontSize: 12)),
              const SizedBox(height: 14),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                stat('Equity', v(_accountEquity(ref, a))),
                stat('Margin', t == null ? '—' : v(t.margin)),
                stat('Leverage', '1:${_leverageOf(ref, a)}'),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }

  static Widget _ring(double size, double alpha) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: alpha)),
      );
}

/// Deposit, Withdraw, Manage and Trade for the card on screen. Trade signs that account in for trading (the
/// CRM supplies its credentials) and opens the Trade tab. Deposit / Withdraw are real-account only and off on the
/// iPhone / iPad app ([hideFunding]); a switched-off action fades rather than disappearing.
class _ActionPanel extends ConsumerWidget {
  const _ActionPanel({required this.account});
  final CrmAccount account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = account;
    final live = a.status.toUpperCase() == 'ACTIVE' && a.tradingEnabled;
    final funding = !a.isDemo && !hideFunding;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final soft = dark ? const Color(0xFF1E3A5F) : const Color(0xFFE0ECFA);
    final softFg = dark ? const Color(0xFF93C5FD) : const Color(0xFF0B5FA8);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
      decoration: homeCardDecoration(context),
      child: Row(children: [
        if (funding) ...[
          _RoundAction(label: 'Deposit', icon: Icons.arrow_downward, bg: kNavy, fg: Colors.white,
              onTap: a.depositEnabled ? () => context.push('/deposit?account=${a.login}') : null),
          _RoundAction(label: 'Withdraw', icon: Icons.arrow_upward, bg: soft, fg: softFg,
              onTap: a.withdrawEnabled ? () => context.push('/withdraw') : null),
        ],
        Expanded(
          child: AccountMenuButton(
            account: a,
            child: IgnorePointer(
              child: _RoundAction(label: 'Manage', icon: Icons.settings_outlined, bg: soft, fg: softFg, onTap: _noop, expand: false),
            ),
          ),
        ),
        _RoundAction(
          label: 'Trade',
          icon: Icons.trending_up,
          bg: const Color(0xFF16A34A),
          fg: Colors.white,
          onTap: live
              ? () async {
                  // Open this account for trading (credentials come from the CRM), then go to Trade.
                  unawaited(ref.read(tradingSessionProvider.notifier).openOwn(a.login));
                  context.go('/trade');
                }
              : null,
        ),
      ]),
    );
  }
}

class _RoundAction extends StatelessWidget {
  const _RoundAction({required this.label, required this.icon, required this.bg, required this.fg, required this.onTap, this.expand = true});
  final String label;
  final IconData icon;
  final Color bg, fg;
  final VoidCallback? onTap;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final body = Opacity(
      opacity: enabled ? 1 : 0.4,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap == null
            ? null
            : () {
                if (iosGlass) HapticFeedback.lightImpact();
                onTap!();
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: bg,
                  shape: BoxShape.circle,
                  // iPhone: a filled button glows in its own colour; a light one gets a soft grey shadow.
                  boxShadow: iosGlass && enabled
                      ? (bg.computeLuminance() < 0.5 ? iosTintShadow(bg, strength: 0.38) : kIosControlShadow)
                      : null,
                ),
                child: Icon(icon, size: 21, color: fg)),
            const SizedBox(height: 7),
            FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700))),
          ]),
        ),
      ),
    );
    return expand ? Expanded(child: body) : body;
  }
}

/// KYC reminder: a navy strip with a gold Verify button, under the account actions.
class _KycBanner extends StatelessWidget {
  const _KycBanner(this.status);
  final String status;

  (String, String) get _text {
    final s = status.toUpperCase();
    final unlock = hideFunding ? '' : ' to unlock withdrawals';
    if (s == 'REJECTED') return ('KYC was rejected', 'Resubmit your documents$unlock');
    if (s == 'EXPIRED') return ('KYC has expired', 'Renew your verification$unlock');
    return ('Verify your identity', hideFunding ? 'Complete your verification' : 'Complete KYC$unlock');
  }

  @override
  Widget build(BuildContext context) {
    final (title, sub) = _text;
    final banner = Material(
      color: kNavy,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => context.push('/kyc'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(children: [
            const Icon(Icons.badge_outlined, color: Colors.white, size: 24),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: appW800)),
                const SizedBox(height: 2),
                Text(sub, style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 12)),
              ]),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                  color: _kGold, borderRadius: BorderRadius.circular(10), boxShadow: iosGlass ? iosTintShadow(_kGold, strength: 0.45, blur: 8, y: 3) : null),
              child: Text('Verify', style: TextStyle(color: Color(0xFF1F1300), fontWeight: appW800, fontSize: 13)),
            ),
          ]),
        ),
      ),
    );
    if (!iosGlass) return banner;
    // iPhone: the navy strip glows softly in its own colour.
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), boxShadow: iosTintShadow(kNavy, strength: 0.28, blur: 18, y: 8)),
      child: banner,
    );
  }
}

extension on Widget {
  /// iPhone: wraps a control in the soft iOS shadow of [shape]; elsewhere returns it unchanged.
  Widget iosShadow(ShapeBorder shape) => iosGlass
      ? DecoratedBox(decoration: ShapeDecoration(shape: shape, shadows: kIosControlShadow), child: this)
      : this;
}
