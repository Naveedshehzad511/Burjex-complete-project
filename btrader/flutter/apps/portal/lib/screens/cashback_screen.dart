import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../crm/crm.dart';
import '../main.dart' show kNavy;
import '../state/crypto_policy.dart' show allowInternalTransfer, hideFunding;
import '../widgets/ios_glass.dart' show iosGlass;
import '../widgets/ios_indicators.dart' show IosPalette;
import '../widgets/portal_ui.dart';
import '../widgets/state_views.dart';
import 'package:btrader_core/btrader_core.dart';

/// Cashback: what the client earned back on the trading cost (spread and / or commission) of their closed trades on
/// real accounts. The CRM works out and credits every amount; this app only shows the balance and history and, on
/// Android and the website, moves the balance to the wallet, to a trading account or into a withdrawal request.
/// iPhone / iPad show the balance and history only ([hideFunding]).
///
/// CRM API (see `btrader/docs/14-cashback-plan.md`):
/// - `GET /cashback/summary/` -> `{enabled, available, total_earned, transferred, withdrawn, pending, min_transfer, currency}`
/// - `GET /cashback/history/?type=&login=&days=&page=` -> `{results: [...], next: bool}`
/// - `POST /cashback/transfer/` `{destination: wallet|account, login?, amount, request_uid}`
///
/// `--dart-define=CASHBACK_PREVIEW=true` fills the screens with example data instead of calling the CRM, so the
/// design can be checked on a phone before the CRM side exists. Never set in a release build.
const bool kCashbackPreview = bool.fromEnvironment('CASHBACK_PREVIEW');

// ── Models ───────────────────────────────────────────────────────────────────────────────────────

class CashbackSummary {
  const CashbackSummary({
    required this.enabled,
    required this.available,
    required this.totalEarned,
    required this.transferred,
    required this.withdrawn,
    required this.pending,
    required this.minTransfer,
    this.currency = 'USD',
  });
  final bool enabled;
  final double available, totalEarned, transferred, withdrawn, pending, minTransfer;
  final String currency;

  factory CashbackSummary.fromJson(Map<String, dynamic> j) => CashbackSummary(
        enabled: j['enabled'] != false,
        available: crmNum(j['available']),
        totalEarned: crmNum(j['total_earned']),
        transferred: crmNum(j['transferred']),
        withdrawn: crmNum(j['withdrawn']),
        pending: crmNum(j['pending']),
        minTransfer: crmNum(j['min_transfer'] ?? 1),
        currency: '${j['currency'] ?? 'USD'}',
      );
}

enum CashbackKind { earn, toWallet, toAccount, withdraw, reversal }

class CashbackEntry {
  const CashbackEntry({
    required this.id,
    required this.kind,
    required this.amount,
    required this.status,
    required this.at,
    this.login = '',
    this.accountType = '',
    this.symbol = '',
    this.ticket = '',
    this.lots,
    this.spread,
    this.commission,
    this.percent,
    this.openedAt,
    this.closedAt,
    this.method = '',
    this.note = '',
  });
  final String id;
  final CashbackKind kind;

  /// Signed: an earning is positive, money moved out is negative.
  final double amount;
  final String status; // COMPLETED | PENDING | FAILED | REJECTED
  final DateTime at;
  final String login, accountType, symbol, ticket, method, note;
  final double? lots, spread, commission, percent;
  final DateTime? openedAt, closedAt;

  double get cost => (spread ?? 0) + (commission ?? 0);
  bool get isEarn => kind == CashbackKind.earn;
  String get account => login.isEmpty ? '' : '${accountType.isEmpty ? '' : '${accountType.toUpperCase()} '}#$login';

  static CashbackKind _kind(String t) => switch (t.toUpperCase()) {
        'EARN' => CashbackKind.earn,
        'TO_WALLET' => CashbackKind.toWallet,
        'TO_ACCOUNT' => CashbackKind.toAccount,
        'WITHDRAW' => CashbackKind.withdraw,
        _ => CashbackKind.reversal,
      };

  factory CashbackEntry.fromJson(Map<String, dynamic> j) {
    double? n(Object? v) => v == null || '$v'.isEmpty ? null : crmNum(v);
    DateTime? d(Object? v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();
    return CashbackEntry(
      id: '${j['id'] ?? j['reference'] ?? ''}',
      kind: _kind('${j['type'] ?? ''}'),
      amount: crmNum(j['amount']),
      status: '${j['status'] ?? 'COMPLETED'}'.toUpperCase(),
      at: d(j['created_at']) ?? DateTime.now(),
      login: '${j['login'] ?? ''}',
      accountType: '${j['account_type'] ?? ''}',
      symbol: '${j['symbol'] ?? ''}',
      ticket: '${j['ticket'] ?? ''}',
      lots: n(j['lots']),
      spread: n(j['spread']),
      commission: n(j['commission']),
      percent: n(j['percent']),
      openedAt: d(j['opened_at']),
      closedAt: d(j['closed_at']),
      method: '${j['method'] ?? ''}',
      note: '${j['note'] ?? ''}',
    );
  }

  String get title => switch (kind) {
        CashbackKind.earn => '$symbol · ${(lots ?? 0).toStringAsFixed(2)} lot',
        CashbackKind.toWallet => 'Transfer to Wallet',
        CashbackKind.toAccount => 'Transfer to $account',
        CashbackKind.withdraw => method.isEmpty ? 'Withdrawal' : 'Withdrawal · $method',
        CashbackKind.reversal => note.isEmpty ? 'Adjustment' : note,
      };

  /// "spread 20.00 × 8%" - how an earning was worked out, in one short line.
  String get formula {
    if (!isEarn || percent == null) return '';
    final p = '${_pct(percent!)}%';
    final s = spread ?? 0, c = commission ?? 0;
    if (s > 0 && c > 0) return 'cost ${cost.toStringAsFixed(2)} × $p';
    if (c > 0) return 'commission ${c.toStringAsFixed(2)} × $p';
    return 'spread ${s.toStringAsFixed(2)} × $p';
  }
}

String _pct(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');

String cashbackStatusLabel(CashbackEntry e) => switch (e.status) {
      'PENDING' => e.kind == CashbackKind.withdraw ? 'Pending approval' : 'Processing',
      'FAILED' => 'Failed - amount returned',
      'REJECTED' => 'Rejected - amount returned',
      _ => e.isEarn ? 'Credited' : 'Completed',
    };

// ── Data ─────────────────────────────────────────────────────────────────────────────────────────

final cashbackSummaryProvider = FutureProvider.autoDispose<CashbackSummary>((ref) async {
  if (kCashbackPreview) return _CashbackPreview.summary;
  final res = await ref.watch(crmDioProvider).get('/cashback/summary/');
  return CashbackSummary.fromJson((((res.data as Map)['data'] ?? res.data) as Map).cast<String, dynamic>());
});

/// One page of history. [type] is all | earn | transfer | withdraw; [days] 0 = all time.
Future<({List<CashbackEntry> items, bool more})> fetchCashbackHistory(
  Dio dio, {
  String type = 'all',
  String login = '',
  int days = 0,
  int page = 1,
}) async {
  if (kCashbackPreview) return _CashbackPreview.page(type: type, login: login, days: days, page: page);
  final res = await dio.get('/cashback/history/', queryParameters: {
    'type': type,
    if (login.isNotEmpty) 'login': login,
    if (days > 0) 'days': days,
    'page': page,
  });
  final d = (((res.data as Map)['data'] ?? res.data) as Map).cast<String, dynamic>();
  return (
    items: [for (final r in (d['results'] as List? ?? const [])) CashbackEntry.fromJson((r as Map).cast<String, dynamic>())],
    more: d['next'] == true || (d['next'] is String && '${d['next']}'.isNotEmpty),
  );
}

final _recentProvider = FutureProvider.autoDispose<List<CashbackEntry>>((ref) async {
  final page = await fetchCashbackHistory(ref.watch(crmDioProvider));
  return page.items.take(5).toList();
});

/// The client's real trading accounts (cashback is never earned on, or sent to, a demo account).
List<CrmAccount> _realAccounts(WidgetRef ref) => [
      for (final a in ref.watch(crmDashboardProvider).valueOrNull?.accounts ?? const <CrmAccount>[])
        if (!a.isDemo) a
    ];

String _accLabel(CrmAccount a) => '${a.plan.toUpperCase()} #${a.login}';

// ── Look ─────────────────────────────────────────────────────────────────────────────────────────

const _kGain = Color(0xFF1B9E4B);
const _kGainDark = Color(0xFF4ADE80);
const _kWarn = Color(0xFFB7791F);
const _kBad = Color(0xFFD33F3A);

Color _gain(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? _kGainDark : _kGain;
String _money(double v, [String cur = 'USD']) => '${v.toStringAsFixed(2)} $cur';
String _signed(double v) => '${v > 0 ? '+' : v < 0 ? '−' : ''}${v.abs().toStringAsFixed(2)}';

Color _statusColor(BuildContext c, CashbackEntry e) => switch (e.status) {
      'PENDING' => _kWarn,
      'FAILED' || 'REJECTED' => _kBad,
      _ => Theme.of(c).hintColor,
    };

/// A white iOS grouped card with hairlines (inset past the row icon) between [rows].
Widget _iosGroup(BuildContext context, List<Widget> rows) {
  final p = IosPalette(context);
  return Container(
    decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(22)),
    clipBehavior: Clip.antiAlias,
    child: Column(children: [
      for (var i = 0; i < rows.length; i++) ...[
        if (i > 0) Padding(padding: const EdgeInsets.only(left: 64), child: Divider(height: 0.5, thickness: 0.5, color: p.sep)),
        rows[i],
      ],
    ]),
  );
}

/// Grey upper-case iOS section header.
Widget _iosHeader(BuildContext context, String t, {Widget? trailing}) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 6, 6),
      child: Row(children: [
        Expanded(
            child: Text(t.toUpperCase(),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.3, color: IosPalette(context).grey))),
        if (trailing != null) trailing,
      ]),
    );

// ── Cashback page ────────────────────────────────────────────────────────────────────────────────

class CashbackScreen extends ConsumerWidget {
  const CashbackScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(cashbackSummaryProvider);
    final recent = ref.watch(_recentProvider);
    Future<void> refresh() async {
      ref.invalidate(cashbackSummaryProvider);
      ref.invalidate(_recentProvider);
      try {
        await ref.read(cashbackSummaryProvider.future);
      } catch (_) {} // the page shows the error with a retry
    }

    return PortalPage(
      iosStyle: true,
      title: 'Cashback',
      child: s.when(
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => LoadErrorView(e, onRetry: refresh),
        data: (x) => RefreshIndicator(
          onRefresh: refresh,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            _BalanceCard(summary: x),
            if (iosGlass)
              _iosHeader(context, hideFunding ? 'History' : 'Recent',
                  trailing: TextButton(
                      onPressed: () => context.push('/cashback/history'),
                      child: const Text('See all', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Color(0xFF007AFF)))))
            else ...[
              const SizedBox(height: 18),
              Row(children: [
                Text(hideFunding ? 'History' : 'Recent', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                const Spacer(),
                TextButton(onPressed: () => context.push('/cashback/history'), child: const Text('See all ›')),
              ]),
            ],
            recent.when(
              loading: () =>
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
              error: (e, _) => Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: ErrorBox(crmMessage(e))),
              data: (items) => items.isEmpty
                  ? const _EmptyHistory()
                  : iosGlass
                      ? _iosGroup(context, [for (final e in items) CashbackRow(entry: e, compact: true)])
                      : Column(children: [for (final e in items) CashbackRow(entry: e, compact: true)]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _BalanceCard extends ConsumerWidget {
  const _BalanceCard({required this.summary});
  final CashbackSummary summary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final x = summary;
    final sub = TextStyle(color: iosGlass ? const Color(0xE6FFFFFF) : const Color(0xFFB9C7E0), fontSize: 12, fontWeight: FontWeight.w600);
    Widget stat(String label, double v) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: iosGlass ? 0.16 : 0.08), borderRadius: BorderRadius.circular(iosGlass ? 14 : 12)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: sub.copyWith(fontSize: 11, fontWeight: FontWeight.w500)),
              const SizedBox(height: 2),
              FittedBox(
                child: Text(v.toStringAsFixed(2),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14)),
              ),
            ]),
          ),
        );
    Widget action(String label, VoidCallback? onTap, {bool solid = true}) => Expanded(
          child: FilledButton(
            onPressed: onTap,
            style: FilledButton.styleFrom(
              backgroundColor: solid ? Colors.white : Colors.white.withValues(alpha: 0.16),
              foregroundColor: solid ? (iosGlass ? const Color(0xFF047857) : const Color(0xFF0B2346)) : Colors.white,
              disabledBackgroundColor: Colors.white.withValues(alpha: 0.10),
              disabledForegroundColor: Colors.white38,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(iosGlass ? 14 : 22)),
              textStyle: TextStyle(fontFamily: kAppFontFamily, fontWeight: iosGlass ? FontWeight.w600 : FontWeight.w700, fontSize: iosGlass ? 15 : 13),
            ),
            child: FittedBox(child: Text(label)),
          ),
        );
    final canMove = x.available >= x.minTransfer && x.available > 0;
    void whyNot() => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(x.available <= 0
              ? 'You have no cashback to transfer yet.'
              : 'The minimum transfer is ${_money(x.minTransfer, x.currency)}. Your cashback available is ${_money(x.available, x.currency)}.'),
        ));

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: iosGlass
          ? const BoxDecoration(
              borderRadius: BorderRadius.all(Radius.circular(28)),
              gradient: LinearGradient(
                  colors: [Color(0xFF047857), Color(0xFF10B981), Color(0xFF4ADE9F)], begin: Alignment.topLeft, end: Alignment.bottomRight),
              boxShadow: [BoxShadow(color: Color(0x2610B981), blurRadius: 24, offset: Offset(0, 10))],
            )
          : BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: const LinearGradient(
                  colors: [Color(0xFF0B2F5C), Color(0xFF0B4A8F)], begin: Alignment.topLeft, end: Alignment.bottomRight),
            ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('CASHBACK AVAILABLE', style: sub.copyWith(fontSize: iosGlass ? 13 : 12, letterSpacing: iosGlass ? 0.4 : 1)),
        const SizedBox(height: 6),
        FittedBox(
          child: Text(_money(x.available, x.currency),
              style: TextStyle(
                  color: Colors.white, fontSize: iosGlass ? 38 : 32, fontWeight: iosGlass ? FontWeight.w700 : appW800, letterSpacing: iosGlass ? -1 : 0)),
        ),
        const SizedBox(height: 12),
        // Two rows of two, so the labels fit on narrow phones too.
        Row(children: [stat('Total earned', x.totalEarned), const SizedBox(width: 6), stat('Transferred', x.transferred)]),
        const SizedBox(height: 6),
        Row(children: [stat('Withdrawn', x.withdrawn), const SizedBox(width: 6), stat('Pending', x.pending)]),
        // iPhone / iPad: the transfers to the client's own balances, no Withdraw ([kInternalTransferOnIos]).
        if (allowInternalTransfer) ...[
          const SizedBox(height: 14),
          Row(children: [
            // Always tappable: with too little cashback the tap says why, instead of a dead button.
            action('To Wallet', canMove ? () => showCashbackTransfer(context, ref, x, toWallet: true) : () => whyNot()),
            const SizedBox(width: 8),
            action('To Account', canMove ? () => showCashbackTransfer(context, ref, x, toWallet: false) : () => whyNot()),
            if (!hideFunding) ...[
              const SizedBox(width: 8),
              action('Withdraw', canMove ? () => context.push('/withdraw?source=cashback') : null, solid: false),
            ],
          ]),
          const SizedBox(height: 10),
          Text('Minimum transfer: ${_money(x.minTransfer, x.currency)}', style: sub.copyWith(fontWeight: FontWeight.w500)),
        ],
        if (!x.enabled) ...[
          const SizedBox(height: 10),
          Text('Cashback is paused. Your balance and history are kept.', style: sub.copyWith(color: iosGlass ? Colors.white : const Color(0xFFFACC15))),
        ],
      ]),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Column(children: [
          Icon(Icons.savings_outlined, size: 40, color: Theme.of(context).hintColor),
          const SizedBox(height: 8),
          Text('No cashback yet', style: TextStyle(color: Theme.of(context).hintColor, fontWeight: FontWeight.w600)),
        ]),
      );
}

/// One history line: what it was, the account, ticket and time, and the signed amount.
class CashbackRow extends StatelessWidget {
  const CashbackRow({super.key, required this.entry, this.compact = false});
  final CashbackEntry entry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final hint = TextStyle(color: Theme.of(context).hintColor, fontSize: 12);
    final time = compact ? DateFormat('d MMM, HH:mm').format(e.at) : DateFormat('HH:mm').format(e.at);
    final line2 = e.isEarn
        ? [e.account, if (!compact && e.ticket.isNotEmpty) 'Ticket ${e.ticket}', time].where((s) => s.isNotEmpty).join(' · ')
        : time;
    final amountColor = e.isEarn ? _gain(context) : null;
    if (iosGlass) return _iosRow(context, e, line2, amountColor);
    return InkWell(
      key: ValueKey('cashback-row-${e.id}'),
      onTap: () => context.push('/cashback/entry', extra: e),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(e.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
              const SizedBox(height: 3),
              Text.rich(TextSpan(style: hint, children: [
                TextSpan(text: line2),
                if (!e.isEarn) ...[
                  const TextSpan(text: ' · '),
                  TextSpan(text: cashbackStatusLabel(e), style: TextStyle(color: _statusColor(context, e))),
                ],
              ])),
              if (!compact && e.formula.isNotEmpty) ...[const SizedBox(height: 2), Text(e.formula, style: hint)],
            ]),
          ),
          const SizedBox(width: 10),
          Text(
            e.status == 'FAILED' || e.status == 'REJECTED' ? '0.00' : _signed(e.amount),
            style: TextStyle(fontWeight: appW800, fontSize: 14.5, color: amountColor),
          ),
        ]),
      ),
    );
  }
}

extension on CashbackRow {
  /// iOS: a round tinted icon for the kind / status, title, grey details, and the amount on the right.
  Widget _iosRow(BuildContext context, CashbackEntry e, String line2, Color? amountColor) {
    final p = IosPalette(context);
    final failed = e.status == 'FAILED' || e.status == 'REJECTED';
    final (IconData icon, Color tint) = failed
        ? (Icons.close_rounded, const Color(0xFFFF3B30))
        : e.status == 'PENDING'
            ? (Icons.schedule_rounded, const Color(0xFFFF9500))
            : switch (e.kind) {
                CashbackKind.earn => (Icons.add_rounded, const Color(0xFF34C759)),
                CashbackKind.toWallet || CashbackKind.toAccount => (Icons.swap_horiz_rounded, const Color(0xFF007AFF)),
                CashbackKind.withdraw => (Icons.north_rounded, const Color(0xFFFF3B30)),
                CashbackKind.reversal => (Icons.tune_rounded, const Color(0xFF8E8E93)),
              };
    final details = [
      line2,
      if (!e.isEarn) cashbackStatusLabel(e) else if (!compact) '',
    ].where((x) => x.isNotEmpty).join(' · ');
    return InkWell(
      key: ValueKey('cashback-row-${e.id}'),
      onTap: () => context.push('/cashback/entry', extra: e),
      highlightColor: p.pressed,
      splashColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 16, 11),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: tint.withValues(alpha: 0.14), shape: BoxShape.circle),
            child: Icon(icon, size: 20, color: tint),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: p.ink)),
              const SizedBox(height: 2),
              Text(details,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: e.isEarn ? p.grey : _statusColorIos(context, e))),
              if (!compact && e.formula.isNotEmpty) Text(e.formula, style: TextStyle(fontSize: 13, color: p.grey)),
            ]),
          ),
          const SizedBox(width: 10),
          Text(
            failed ? '0.00' : _signed(e.amount),
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: amountColor ?? p.ink),
          ),
        ]),
      ),
    );
  }
}

Color _statusColorIos(BuildContext c, CashbackEntry e) => switch (e.status) {
      'PENDING' => const Color(0xFFC77700),
      'FAILED' || 'REJECTED' => const Color(0xFFFF3B30),
      _ => IosPalette(c).grey,
    };

// ── History ──────────────────────────────────────────────────────────────────────────────────────

class CashbackHistoryScreen extends ConsumerStatefulWidget {
  const CashbackHistoryScreen({super.key});
  @override
  ConsumerState<CashbackHistoryScreen> createState() => _CashbackHistoryScreenState();
}

class _CashbackHistoryScreenState extends ConsumerState<CashbackHistoryScreen> {
  static const _tabs = [('all', 'All'), ('earn', 'Earned'), ('transfer', 'Transfers'), ('withdraw', 'Withdrawals')];
  static const _periods = [(0, 'All time'), (7, 'Last 7 days'), (30, 'Last 30 days'), (90, 'Last 90 days')];

  String _type = 'all';
  String _login = '';
  int _days = 0;
  final _items = <CashbackEntry>[];
  int _page = 0;
  bool _more = true;
  bool _loading = false;
  Object? _error;
  int _gen = 0; // a newer filter makes an older, slower page answer stale
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 400) _next();
    });
    _reload();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reload() {
    _gen++;
    _items.clear();
    _page = 0;
    _more = true;
    _error = null;
    _loading = false;
    _next();
  }

  Future<void> _next() async {
    if (_loading || !_more) return;
    final gen = _gen;
    setState(() => _loading = true);
    try {
      final r = await fetchCashbackHistory(ref.read(crmDioProvider), type: _type, login: _login, days: _days, page: _page + 1);
      if (!mounted || gen != _gen) return;
      setState(() {
        _items.addAll(r.items);
        _page++;
        _more = r.more;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = _realAccounts(ref);
    final hint = TextStyle(color: Theme.of(context).hintColor, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.4);
    final today = DateUtils.dateOnly(DateTime.now());
    String day(DateTime d) {
      final x = DateUtils.dateOnly(d);
      if (x == today) return 'TODAY';
      if (x == today.subtract(const Duration(days: 1))) return 'YESTERDAY';
      return DateFormat('d MMM yyyy').format(x).toUpperCase();
    }

    final rows = <Widget>[];
    String? lastDay;
    if (iosGlass) {
      // iOS: one white card per day under a grey day header.
      final byDay = <String, List<CashbackEntry>>{};
      for (final e in _items) {
        byDay.putIfAbsent(day(e.at), () => []).add(e);
      }
      for (final d in byDay.entries) {
        rows.add(_iosHeader(context, d.key));
        rows.add(_iosGroup(context, [for (final e in d.value) CashbackRow(entry: e)]));
      }
    } else {
      for (final e in _items) {
        final d = day(e.at);
        if (d != lastDay) {
          rows.add(Padding(padding: const EdgeInsets.only(top: 14, bottom: 2), child: Text(d, style: hint)));
          lastDay = d;
        }
        rows.add(CashbackRow(entry: e));
      }
    }

    return PortalPage(
      iosStyle: true,
      title: 'Cashback History',
      child: Column(children: [
        SizedBox(
          height: 52,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), children: [
            for (final t in _tabs)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(t.$2),
                  selected: _type == t.$1,
                  showCheckmark: false,
                  selectedColor: iosGlass ? const Color(0xFF007AFF) : kNavy,
                  shape: iosGlass ? const StadiumBorder(side: BorderSide.none) : null,
                  backgroundColor: iosGlass ? IosPalette(context).card : null,
                  labelStyle: TextStyle(color: _type == t.$1 ? Colors.white : null, fontWeight: FontWeight.w600),
                  onSelected: (_) => setState(() {
                    _type = t.$1;
                    _reload();
                  }),
                ),
              ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                key: const ValueKey('cashback-filter-account'),
                initialValue: _login,
                isExpanded: true,
                decoration: portalField(ios: true, context, 'Account'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('All accounts')),
                  for (final a in accounts)
                    DropdownMenuItem(value: a.login, child: Text(_accLabel(a), overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setState(() {
                  _login = v ?? '';
                  _reload();
                }),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<int>(
                key: const ValueKey('cashback-filter-period'),
                initialValue: _days,
                isExpanded: true,
                decoration: portalField(ios: true, context, 'Period'),
                items: [for (final p in _periods) DropdownMenuItem(value: p.$1, child: Text(p.$2))],
                onChanged: (v) => setState(() {
                  _days = v ?? 0;
                  _reload();
                }),
              ),
            ),
          ]),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async => setState(_reload),
            child: ListView(controller: _scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
              ...rows,
              if (_loading)
                const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Column(children: [
                    ErrorBox(crmMessage(_error)),
                    TextButton(
                        onPressed: () => setState(() {
                              _error = null;
                              _next();
                            }),
                        child: const Text('Retry')),
                  ]),
                ),
              if (!_loading && _error == null && _items.isEmpty) const _EmptyHistory(),
              if (!_loading && !_more && _items.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Center(
                      child: Text('That is everything', style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12))),
                ),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ── Details ──────────────────────────────────────────────────────────────────────────────────────

class CashbackEntryScreen extends StatelessWidget {
  const CashbackEntryScreen({super.key, required this.entry});
  final CashbackEntry entry;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final failed = e.status == 'FAILED' || e.status == 'REJECTED';
    final hm = DateFormat('d MMM yyyy, HH:mm');
    final rows = <(String, String)>[
      if (e.account.isNotEmpty) ('Account', e.account),
      if (e.isEarn) ...[
        ('Symbol', e.symbol),
        if (e.ticket.isNotEmpty) ('Ticket', e.ticket),
        if (e.lots != null) ('Lots', e.lots!.toStringAsFixed(2)),
        if (e.openedAt != null && e.closedAt != null) ('Opened / closed', '${hm.format(e.openedAt!)}\n${hm.format(e.closedAt!)}'),
        if (e.spread != null) ('Spread', _money(e.spread!)),
        if (e.commission != null) ('Commission', _money(e.commission!)),
        if (e.percent != null) ('Cashback rate', '${_pct(e.percent!)}%'),
        if (e.percent != null)
          ('Cashback', '${e.cost.toStringAsFixed(2)} × ${_pct(e.percent!)}% = ${e.amount.toStringAsFixed(2)}'),
      ] else ...[
        ('Type', e.title),
        ('Status', cashbackStatusLabel(e)),
        if (e.note.isNotEmpty && e.kind != CashbackKind.reversal) ('Note', e.note),
      ],
      if (e.id.isNotEmpty) ('Reference', e.id),
    ];
    return PortalPage(
      iosStyle: true,
      title: 'Cashback details',
      child: ListView(padding: const EdgeInsets.all(16), children: [
        const SizedBox(height: 8),
        Center(
          child: Text(
            '${failed ? '0.00' : _signed(e.amount)} USD',
            style: TextStyle(fontSize: 34, fontWeight: appW800, color: e.isEarn ? _gain(context) : null),
          ),
        ),
        const SizedBox(height: 4),
        Center(
          child: Text('${cashbackStatusLabel(e)} · ${hm.format(e.at)}',
              style: TextStyle(color: failed ? _kBad : Theme.of(context).hintColor, fontSize: 13)),
        ),
        const SizedBox(height: 18),
        InfoCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(children: [
            for (var i = 0; i < rows.length; i++)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  border: i == rows.length - 1 ? null : Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(rows[i].$1, style: TextStyle(color: Theme.of(context).hintColor)),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(rows[i].$2, textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600))),
                ]),
              ),
          ]),
        ),
      ]),
    );
  }
}

// ── Transfer sheet ───────────────────────────────────────────────────────────────────────────────

Future<void> showCashbackTransfer(BuildContext context, WidgetRef ref, CashbackSummary s, {required bool toWallet}) async {
  final done = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _TransferSheet(summary: s, toWallet: toWallet),
  );
  if (done == null || !context.mounted) return;
  ref.invalidate(cashbackSummaryProvider);
  ref.invalidate(_recentProvider);
  ref.invalidate(crmDashboardProvider);
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
}

class _TransferSheet extends ConsumerStatefulWidget {
  const _TransferSheet({required this.summary, required this.toWallet});
  final CashbackSummary summary;
  final bool toWallet;
  @override
  ConsumerState<_TransferSheet> createState() => _TransferSheetState();
}

class _TransferSheetState extends ConsumerState<_TransferSheet> {
  late bool _toWallet = widget.toWallet;
  String? _login;
  final _amount = TextEditingController();
  bool _busy = false;
  String? _error;

  /// Sent with the request so a repeated tap or a retry after a lost answer moves the money once.
  final _uid = '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}';

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// First problem with the form, or null. The CRM checks the same and has the last word.
  String? _problem(List<CrmAccount> accounts) {
    final s = widget.summary;
    final a = double.tryParse(_amount.text.trim());
    if (a == null || a <= 0) return 'Enter a valid amount.';
    if (a < s.minTransfer) return 'The minimum transfer is ${_money(s.minTransfer, s.currency)}.';
    if (a > s.available) return 'The amount is more than your cashback available (${_money(s.available, s.currency)}).';
    if (!_toWallet && (_login == null || !accounts.any((x) => x.login == _login))) return 'Select a trading account.';
    return null;
  }

  Future<void> _send(List<CrmAccount> accounts) async {
    if (_busy) return;
    final p = _problem(accounts);
    if (p != null) {
      setState(() => _error = p);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final amount = double.parse(_amount.text.trim());
    final where = _toWallet ? 'your wallet' : 'account #$_login';
    try {
      if (kCashbackPreview) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
      } else {
        await ref.read(crmDioProvider).post('/cashback/transfer/', data: {
          'destination': _toWallet ? 'wallet' : 'account',
          if (!_toWallet) 'login': _login,
          'amount': amount.toStringAsFixed(2),
          'request_uid': _uid,
        });
      }
      if (mounted) {
        Navigator.of(context).pop('${amount.toStringAsFixed(2)} USD moved to $where.${kCashbackPreview ? ' (preview - nothing sent)' : ''}');
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = crmMessage(e, 'The transfer failed. Nothing was moved.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.summary;
    final accounts = _realAccounts(ref);
    final amount = double.tryParse(_amount.text.trim()) ?? 0;
    Widget seg(String label, bool wallet) {
      final on = _toWallet == wallet;
      return Expanded(
        child: OutlinedButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                    _toWallet = wallet;
                    _error = null;
                  }),
          style: OutlinedButton.styleFrom(
            backgroundColor: on ? (iosGlass ? const Color(0xFF007AFF) : kNavy) : null,
            foregroundColor: on ? Colors.white : null,
            minimumSize: const Size.fromHeight(46),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Transfer cashback', style: TextStyle(fontSize: 19, fontWeight: appW800)),
        const SizedBox(height: 14),
        Row(children: [seg('To Wallet', true), const SizedBox(width: 8), seg('To Account', false)]),
        const SizedBox(height: 14),
        if (!_toWallet) ...[
          if (accounts.isEmpty)
            const ErrorBox('You have no real trading account to transfer to.')
          else
            DropdownButtonFormField<String>(
              key: const ValueKey('cashback-transfer-account'),
              initialValue: _login,
              isExpanded: true,
              decoration: portalField(ios: true, context, 'Trading account'),
              items: [
                for (final a in accounts)
                  DropdownMenuItem(
                      value: a.login,
                      child: Text('${_accLabel(a)} — Balance ${a.balance.toStringAsFixed(2)}', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: _busy ? null : (v) => setState(() => _login = v),
            ),
          const SizedBox(height: 12),
        ],
        TextField(
          key: const ValueKey('cashback-transfer-amount'),
          controller: _amount,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: portalField(ios: true, context, 'Amount (${s.currency})',
              suffix: TextButton(
                onPressed: _busy ? null : () => setState(() => _amount.text = s.available.toStringAsFixed(2)),
                child: const Text('Max'),
              )),
          onChanged: (_) => setState(() => _error = null),
        ),
        const SizedBox(height: 8),
        Text('Available ${_money(s.available, s.currency)} · Minimum ${_money(s.minTransfer, s.currency)} · No fee',
            style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12.5)),
        if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
        const SizedBox(height: 16),
        FilledButton(
          key: const ValueKey('cashback-transfer-send'),
          onPressed: _busy ? null : () => _send(accounts),
          style: iosPageButton(),
          child: Text(_busy
              ? 'Transferring…'
              : amount > 0
                  ? 'Transfer ${amount.toStringAsFixed(2)} ${s.currency}'
                  : 'Transfer'),
        ),
      ]),
    );
  }
}

// ── Preview data (CASHBACK_PREVIEW builds only) ───────────────────────────────────────────────────

class _CashbackPreview {
  static const summary = CashbackSummary(
    enabled: true,
    available: 24.60,
    totalEarned: 31.85,
    transferred: 5.00,
    withdrawn: 0,
    pending: 2.25,
    minTransfer: 1,
  );

  static List<CashbackEntry> _all() {
    final now = DateTime.now();
    DateTime at(int daysAgo, int h, int m) => DateTime(now.year, now.month, now.day - daysAgo, h, m);
    CashbackEntry earn(String id, int d, int h, int m, String login, String type, String sym, double lots, double spread,
            double comm, double pct) =>
        CashbackEntry(
          id: id,
          kind: CashbackKind.earn,
          amount: double.parse(((spread + comm) * pct / 100).toStringAsFixed(2)),
          status: 'COMPLETED',
          at: at(d, h, m),
          login: login,
          accountType: type,
          symbol: sym,
          ticket: id.replaceAll('CB-', ''),
          lots: lots,
          spread: spread,
          commission: comm,
          percent: pct,
          openedAt: at(d, h - 2 < 0 ? 0 : h - 2, m),
          closedAt: at(d, h, m),
        );
    return [
      earn('CB-88231', 0, 14, 5, '500241', 'pro', 'XAUUSD.p', 0.10, 1.80, 0.70, 3),
      earn('CB-88190', 0, 12, 41, '500299', 'std', 'EURUSD', 1.00, 20.00, 0, 8),
      CashbackEntry(id: 'TR-1031', kind: CashbackKind.toWallet, amount: -5, status: 'COMPLETED', at: at(0, 11, 2)),
      CashbackEntry(
          id: 'WD-552', kind: CashbackKind.withdraw, amount: -2.25, status: 'PENDING', at: at(1, 9, 30), method: 'Bank'),
      earn('CB-87990', 1, 8, 15, '500241', 'pro', 'BTCUSD.p', 0.50, 10.00, 0, 3),
      CashbackEntry(
          id: 'TR-1019',
          kind: CashbackKind.toAccount,
          amount: -3,
          status: 'FAILED',
          at: at(2, 16, 40),
          login: '500299',
          accountType: 'std'),
      earn('CB-87954', 2, 16, 22, '500299', 'std', 'GBPUSD', 2.00, 36.00, 0, 8),
      earn('CB-87801', 4, 10, 12, '500310', 'ecn', 'US30.e', 0.50, 0, 6.00, 5),
      for (var i = 0; i < 24; i++)
        earn('CB-8${7700 - i}', 5 + i, 9 + i % 8, 5 * (i % 11), '500299', 'std', 'EURUSD', 0.10 * (1 + i % 5), 2.0 * (1 + i % 5),
            0, 8),
    ];
  }

  static ({List<CashbackEntry> items, bool more}) page({String type = 'all', String login = '', int days = 0, int page = 1}) {
    final since = days > 0 ? DateTime.now().subtract(Duration(days: days)) : null;
    final rows = _all().where((e) {
      final typeOk = switch (type) {
        'earn' => e.isEarn,
        'transfer' => e.kind == CashbackKind.toWallet || e.kind == CashbackKind.toAccount,
        'withdraw' => e.kind == CashbackKind.withdraw,
        _ => true,
      };
      return typeOk && (login.isEmpty || e.login == login) && (since == null || e.at.isAfter(since));
    }).toList();
    const size = 15;
    final start = (page - 1) * size;
    return (items: rows.skip(start).take(size).toList(), more: start + size < rows.length);
  }
}
