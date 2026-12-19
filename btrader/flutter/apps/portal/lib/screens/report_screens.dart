import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../crm/crm.dart';
import '../state/crypto_policy.dart';
import '../state/trade_stats.dart';
import '../widgets/portal_ui.dart';

/// My Data reports: Deposit, Withdraw, Deal and Summary.
///
/// Deposit / Withdraw come from the CRM ledger (`/reports/<kind>/`), the same records the CRM website lists.
/// Deal / Summary come from the trading account's own history (`/history/deals`), the same deals the History
/// tab shows, so the figures always agree with it. Nothing here is invented or estimated: an empty period
/// shows as empty.

// ── Period ──────────────────────────────────────────────────────────────────

enum ReportPeriod { all, thisMonth, lastMonth, threeMonths, thisYear, custom }

extension ReportPeriodLabel on ReportPeriod {
  String get label => switch (this) {
        ReportPeriod.all => 'All time',
        ReportPeriod.thisMonth => 'This month',
        ReportPeriod.lastMonth => 'Last month',
        ReportPeriod.threeMonths => 'Last 3 months',
        ReportPeriod.thisYear => 'This year',
        ReportPeriod.custom => 'Custom',
      };
}

/// The first and last calendar day of [p] (local dates, inclusive). Null bounds are open.
(DateTime?, DateTime?) reportRange(ReportPeriod p, DateTimeRange? custom, {DateTime? now}) {
  final n = now ?? DateTime.now();
  return switch (p) {
    ReportPeriod.all => (null, null),
    ReportPeriod.thisMonth => (DateTime(n.year, n.month, 1), null),
    ReportPeriod.lastMonth => (DateTime(n.year, n.month - 1, 1), DateTime(n.year, n.month, 0)),
    ReportPeriod.threeMonths => (DateTime(n.year, n.month - 2, 1), null),
    ReportPeriod.thisYear => (DateTime(n.year, 1, 1), null),
    ReportPeriod.custom => custom == null
        ? (null, null)
        : (DateTime(custom.start.year, custom.start.month, custom.start.day), DateTime(custom.end.year, custom.end.month, custom.end.day)),
  };
}

final _ymd = DateFormat('yyyy-MM-dd');
final _dayFmt = DateFormat('d MMM yyyy');
final _dateTimeFmt = DateFormat('d MMM yyyy, HH:mm');
final _moneyFmt = NumberFormat('#,##0.00');

String reportMoney(num v) => _moneyFmt.format(v);
String _signed(num v) => '${v > 0 ? '+' : v < 0 ? '−' : ''}${_moneyFmt.format(v.abs())}';

String _rangeCaption(DateTime? from, DateTime? to) {
  if (from == null && to == null) return 'All records';
  final a = from == null ? 'Start' : _dayFmt.format(from);
  final b = to == null ? 'Today' : _dayFmt.format(to);
  return '$a  –  $b';
}

class _PeriodBar extends StatelessWidget {
  const _PeriodBar({required this.period, required this.custom, required this.onChanged});
  final ReportPeriod period;
  final DateTimeRange? custom;
  final void Function(ReportPeriod, DateTimeRange?) onChanged;

  Future<void> _pick(BuildContext context, ReportPeriod p) async {
    if (p != ReportPeriod.custom) return onChanged(p, custom);
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 10),
      lastDate: now,
      initialDateRange: custom,
    );
    if (r != null) onChanged(ReportPeriod.custom, r);
  }

  @override
  Widget build(BuildContext context) {
    final (from, to) = reportRange(period, custom);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 40,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            for (final p in ReportPeriod.values)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  key: ValueKey('report-period-${p.name}'),
                  label: Text(p.label),
                  selected: p == period,
                  onSelected: (_) => _pick(context, p),
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        Icon(Icons.date_range, size: 15, color: Theme.of(context).hintColor),
        const SizedBox(width: 6),
        Text(_rangeCaption(from, to), style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor, fontWeight: FontWeight.w600)),
      ]),
    ]);
  }
}

// ── Building blocks ─────────────────────────────────────────────────────────

class _Kpi extends StatelessWidget {
  const _Kpi(this.label, this.value, {this.color, this.sub});
  final String label;
  final String value;
  final Color? color;
  final String? sub;
  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor, fontWeight: FontWeight.w600)),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: color)),
          ),
          if (sub != null) Text(sub!, style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor)),
        ]),
      );
}

/// KPIs two to a row inside one card.
Widget _kpiCard(List<Widget> kpis, {Key? key}) {
  final rows = <Widget>[];
  for (var i = 0; i < kpis.length; i += 2) {
    if (i > 0) rows.add(const Divider(height: 22));
    rows.add(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      kpis[i],
      const SizedBox(width: 12),
      if (i + 1 < kpis.length) kpis[i + 1] else const Expanded(child: SizedBox()),
    ]));
  }
  return InfoCard(key: key, child: Column(children: rows));
}

Widget _section(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(2, 18, 2, 8),
      child: Text(t, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
    );

Widget _detailRow(BuildContext context, String k, String v, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: 4, child: Text(k, style: TextStyle(color: Theme.of(context).hintColor, fontSize: 13.5))),
        const SizedBox(width: 8),
        Expanded(flex: 6, child: Text(v, textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: color))),
      ]),
    );

void _showDetails(BuildContext context, String title, List<Widget> rows) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), children: [
          Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          ...rows,
        ]),
      ),
    ),
  );
}

Widget _empty(BuildContext context, IconData icon, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 36),
      child: Column(children: [
        Icon(icon, size: 44, color: Theme.of(context).hintColor),
        const SizedBox(height: 10),
        Text(text, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).hintColor, fontWeight: FontWeight.w600)),
      ]),
    );

const _kGreen = Color(0xFF178F45);
const _kRed = Color(0xFFD32F2F);
const _kAmber = Color(0xFFB7791F);

// ── Deposit / Withdraw ──────────────────────────────────────────────────────

/// Approved and completed requests are money that actually moved; pending is waiting; the rest did not happen.
enum FundingStatus { all, approved, pending, rejected }

String _statusOf(Map r) => '${r['status'] ?? ''}'.toUpperCase();
bool fundingDone(Map r) => const {'APPROVED', 'COMPLETED'}.contains(_statusOf(r));
bool fundingPending(Map r) => _statusOf(r) == 'PENDING';
bool fundingRejected(Map r) => const {'REJECTED', 'CANCELLED', 'CANCELED', 'FAILED'}.contains(_statusOf(r));
double _amt(Map r) => double.tryParse('${r['amount']}') ?? 0;

/// Totals of a funding report's rows.
typedef FundingTotals = ({double done, int doneCount, double pending, int pendingCount, int rejectedCount, int count});

FundingTotals fundingTotals(List<Map<String, dynamic>> rows) {
  double done = 0, pending = 0;
  var doneCount = 0, pendingCount = 0, rejected = 0;
  for (final r in rows) {
    if (fundingDone(r)) {
      done += _amt(r);
      doneCount++;
    } else if (fundingPending(r)) {
      pending += _amt(r);
      pendingCount++;
    } else if (fundingRejected(r)) {
      rejected++;
    }
  }
  return (done: done, doneCount: doneCount, pending: pending, pendingCount: pendingCount, rejectedCount: rejected, count: rows.length);
}

/// The CRM returns at most this many records per request.
const kFundingReportLimit = 200;

final _fundingProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, (String, String?, String?)>((ref, k) async {
  final (kind, from, to) = k;
  ref.watch(crmSessionProvider.select((s) => s.token));
  final res = await ref.watch(crmDioProvider).get('/reports/$kind/', queryParameters: {
    if (from != null) 'from': from,
    if (to != null) 'to': to,
  });
  final body = res.data;
  final data = body is Map && body.containsKey('data') ? body['data'] : body;
  final rows = data is Map ? data['rows'] : data;
  return [for (final r in (rows as List? ?? const [])) if (r is Map) r.cast<String, dynamic>()];
});

class FundingReportScreen extends ConsumerStatefulWidget {
  const FundingReportScreen({super.key, required this.kind});
  final String kind; // 'deposits' | 'withdrawals'
  @override
  ConsumerState<FundingReportScreen> createState() => _FundingReportScreenState();
}

class _FundingReportScreenState extends ConsumerState<FundingReportScreen> {
  ReportPeriod _period = ReportPeriod.all;
  DateTimeRange? _custom;
  FundingStatus _status = FundingStatus.all;

  bool get _deposit => widget.kind == 'deposits';

  (String, String?, String?) get _key {
    final (from, to) = reportRange(_period, _custom);
    return (widget.kind, from == null ? null : _ymd.format(from), to == null ? null : _ymd.format(to));
  }

  @override
  Widget build(BuildContext context) {
    final title = _deposit ? 'Deposit Report' : 'Withdraw Report';
    if (hideFunding) {
      return PortalPage(title: title, child: const Padding(padding: EdgeInsets.all(16), child: ErrorBox('This report is not available in this app.')));
    }
    final data = ref.watch(_fundingProvider(_key));
    final accent = _deposit ? _kGreen : _kRed;
    return PortalPage(
      title: title,
      actions: [IconButton(onPressed: () => ref.invalidate(_fundingProvider(_key)), icon: const Icon(Icons.refresh))],
      child: RefreshIndicator(
        onRefresh: () async => ref.invalidate(_fundingProvider(_key)),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            _PeriodBar(period: _period, custom: _custom, onChanged: (p, c) => setState(() {
                  _period = p;
                  _custom = c;
                })),
            const SizedBox(height: 12),
            ...data.when(
              skipLoadingOnReload: true,
              loading: () => const [Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))],
              error: (e, _) => [ErrorBox(crmMessage(e, 'Could not load this report.'))],
              data: (rows) {
                final t = fundingTotals(rows);
                final shown = rows.where((r) => switch (_status) {
                      FundingStatus.all => true,
                      FundingStatus.approved => fundingDone(r),
                      FundingStatus.pending => fundingPending(r),
                      FundingStatus.rejected => fundingRejected(r),
                    }).toList();
                return [
                  _kpiCard(key: const ValueKey('funding-summary'), [
                    _Kpi(_deposit ? 'Total deposited' : 'Total withdrawn', '${reportMoney(t.done)} USD', color: accent, sub: '${t.doneCount} approved'),
                    _Kpi('Pending', '${reportMoney(t.pending)} USD', color: t.pendingCount > 0 ? _kAmber : null, sub: '${t.pendingCount} request${t.pendingCount == 1 ? '' : 's'}'),
                    _Kpi('Requests', '${t.count}'),
                    _Kpi('Rejected', '${t.rejectedCount}', color: t.rejectedCount > 0 ? _kRed : null),
                  ]),
                  const SizedBox(height: 14),
                  Wrap(spacing: 8, children: [
                    for (final s in FundingStatus.values)
                      ChoiceChip(
                        key: ValueKey('funding-status-${s.name}'),
                        label: Text(switch (s) {
                          FundingStatus.all => 'All',
                          FundingStatus.approved => 'Approved',
                          FundingStatus.pending => 'Pending',
                          FundingStatus.rejected => 'Rejected',
                        }),
                        selected: _status == s,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _status = s),
                      ),
                  ]),
                  const SizedBox(height: 10),
                  if (shown.isEmpty)
                    _empty(context, _deposit ? Icons.south_west : Icons.north_east, 'No ${_deposit ? 'deposits' : 'withdrawals'} in this period.')
                  else
                    InfoCard(
                      padding: EdgeInsets.zero,
                      child: Column(children: [
                        for (var i = 0; i < shown.length; i++) ...[
                          if (i > 0) const Divider(height: 1, indent: 64),
                          _FundingRow(r: shown[i], deposit: _deposit),
                        ],
                      ]),
                    ),
                  if (rows.length >= kFundingReportLimit)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text('Showing the latest $kFundingReportLimit records. Choose a shorter period to see older ones.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
                    ),
                ];
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill(this.status);
  final String status;
  @override
  Widget build(BuildContext context) {
    final s = status.toUpperCase();
    final c = switch (s) {
      'APPROVED' || 'COMPLETED' => _kGreen,
      'PENDING' => _kAmber,
      'REJECTED' || 'CANCELLED' || 'CANCELED' || 'FAILED' => _kRed,
      _ => Theme.of(context).hintColor,
    };
    final label = s.isEmpty ? '—' : '${s[0]}${s.substring(1).toLowerCase()}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
      child: Text(label, style: TextStyle(color: c, fontSize: 11, fontWeight: FontWeight.w700)),
    );
  }
}

String _pretty(String s) => s
    .split('_')
    .where((w) => w.isNotEmpty)
    .map((w) => '${w[0]}${w.substring(1).toLowerCase()}')
    .join(' ');

class _FundingRow extends StatelessWidget {
  const _FundingRow({required this.r, required this.deposit});
  final Map<String, dynamic> r;
  final bool deposit;

  @override
  Widget build(BuildContext context) {
    final when = DateTime.tryParse('${r['created_at'] ?? ''}')?.toLocal();
    final method = '${r['gateway'] ?? ''}'.trim();
    final title = method.isNotEmpty ? method : (deposit ? 'Deposit' : 'Withdrawal');
    final accent = deposit ? _kGreen : _kRed;
    final done = fundingDone(r);
    final amountColor = done ? accent : (fundingRejected(r) ? Theme.of(context).hintColor : null);
    final ref = '${r['reference'] ?? ''}'.trim();
    return InkWell(
      key: ValueKey('funding-row-${r['id']}'),
      onTap: () => _showDetails(context, deposit ? 'Deposit details' : 'Withdrawal details', [
        _detailRow(context, 'Amount', '${reportMoney(_amt(r))} ${r['currency'] ?? 'USD'}', color: amountColor),
        _detailRow(context, 'Status', _pretty(_statusOf(r))),
        _detailRow(context, 'Type', _pretty('${r['tx_type'] ?? ''}')),
        if (method.isNotEmpty) _detailRow(context, 'Method', method),
        if (!deposit && '${r['source'] ?? ''}'.isNotEmpty) _detailRow(context, 'From', '${r['source']}'),
        if ('${r['account_details'] ?? ''}'.trim().isNotEmpty) _detailRow(context, 'Account details', '${r['account_details']}'),
        if (ref.isNotEmpty) _detailRow(context, 'Reference', ref),
        if ('${r['notes'] ?? ''}'.trim().isNotEmpty) _detailRow(context, 'Notes', '${r['notes']}'),
        _detailRow(context, 'Date', when == null ? '—' : _dateTimeFmt.format(when)),
        _detailRow(context, 'Request ID', '#${r['id'] ?? '—'}'),
      ]),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Row(children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: accent.withValues(alpha: 0.1),
            child: Icon(deposit ? Icons.south_west : Icons.north_east, size: 18, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
              const SizedBox(height: 2),
              Text(
                [if (when != null) _dateTimeFmt.format(when), if (ref.isNotEmpty) ref].join('  ·  '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
              ),
            ]),
          ),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${deposit ? '+' : '−'}${reportMoney(_amt(r))}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5, color: amountColor)),
            const SizedBox(height: 4),
            _StatusPill(_statusOf(r)),
          ]),
        ]),
      ),
    );
  }
}

// ── Deal / Summary (trading account history) ────────────────────────────────

final _reportDealsProvider = FutureProvider.autoDispose.family<List<Deal>, (String, DateTime?, DateTime?)>((ref, k) async {
  final (accountId, from, to) = k;
  final api = ref.watch(apiClientProvider);
  final data = await api.get('/history/deals', query: {
    'accountId': accountId,
    if (from != null) 'from': from.toUtc().toIso8601String(),
    if (to != null) 'to': DateTime(to.year, to.month, to.day, 23, 59, 59).toUtc().toIso8601String(),
  }) as List;
  return data.map((e) => Deal.fromJson((e as Map).cast<String, dynamic>())).toList();
});

/// Account picker + period, shared by the Deal and Summary reports.
mixin _AccountReport<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  ReportPeriod period = ReportPeriod.all;
  DateTimeRange? custom;
  String? accountId;

  String? resolvedAccount(List<Account> accounts) {
    if (accounts.isEmpty) return null;
    final want = accountId ?? ref.read(activeAccountIdProvider);
    return accounts.any((a) => a.id == want) ? want : accounts.first.id;
  }

  (String, DateTime?, DateTime?) keyFor(String id) {
    final (from, to) = reportRange(period, custom);
    return (id, from, to);
  }

  List<Widget> header(List<Account> accounts, String id) => [
        if (accounts.length > 1) ...[
          DropdownButtonFormField<String>(
            key: ValueKey('report-account-$id'),
            initialValue: id,
            isExpanded: true,
            decoration: portalField(context, 'Trading account'),
            items: [
              for (final a in accounts)
                DropdownMenuItem(value: a.id, child: Text('#${a.login} · ${_pretty(a.type)}', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => setState(() => accountId = v),
          ),
          const SizedBox(height: 12),
        ] else if (accounts.length == 1) ...[
          Text('Account #${accounts.first.login} · ${_pretty(accounts.first.type)}',
              style: TextStyle(fontWeight: FontWeight.w700, color: Theme.of(context).hintColor)),
          const SizedBox(height: 10),
        ],
        _PeriodBar(period: period, custom: custom, onChanged: (p, c) => setState(() {
              period = p;
              custom = c;
            })),
        const SizedBox(height: 12),
      ];

  Widget page(String title, List<Widget> Function(List<Deal> deals) body) {
    final accounts = ref.watch(accountsProvider);
    final list = accounts.valueOrNull ?? const <Account>[];
    final id = resolvedAccount(list);
    final key = id == null ? null : keyFor(id);
    final deals = key == null ? null : ref.watch(_reportDealsProvider(key));
    return PortalPage(
      title: title,
      actions: [
        IconButton(
          onPressed: () {
            if (key != null) ref.invalidate(_reportDealsProvider(key));
          },
          icon: const Icon(Icons.refresh),
        ),
      ],
      child: RefreshIndicator(
        onRefresh: () async {
          if (key != null) ref.invalidate(_reportDealsProvider(key));
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            if (accounts.isLoading && list.isEmpty)
              const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
            else if (id == null)
              _empty(context, Icons.account_balance_outlined, 'You have no trading account yet.')
            else ...[
              ...header(list, id),
              ...deals!.when(
                skipLoadingOnReload: true,
                loading: () => const [Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))],
                error: (e, _) => [const ErrorBox('Could not load the trading history. Pull down to try again.')],
                data: body,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class DealReportScreen extends ConsumerStatefulWidget {
  const DealReportScreen({super.key});
  @override
  ConsumerState<DealReportScreen> createState() => _DealReportScreenState();
}

class _DealReportScreenState extends ConsumerState<DealReportScreen> with _AccountReport {
  @override
  Widget build(BuildContext context) => page('Deal Report', (deals) {
        final tc = Theme.of(context).extension<TradeColors>()!;
        final closes = deals.where((d) => d.isTrade).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        final stats = computeTradeStats(deals);
        final volume = closes.fold<double>(0, (s, d) => s + (d.volume ?? 0));
        final net = stats?.net ?? 0;
        return [
          _kpiCard(key: const ValueKey('deal-summary'), [
            _Kpi('Net profit', _signed(net), color: net >= 0 ? tc.profit : tc.loss),
            _Kpi('Closed trades', '${closes.length}'),
            _Kpi('Win rate', stats == null ? '—' : '${(stats.winRate * 100).toStringAsFixed(1)}%', sub: stats == null ? null : '${stats.wins} won · ${stats.losses} lost'),
            _Kpi('Volume', '${volume.toStringAsFixed(2)} lots'),
          ]),
          _section('Closed trades'),
          if (closes.isEmpty)
            _empty(context, Icons.receipt_long_outlined, 'No closed trades in this period.')
          else
            InfoCard(
              padding: EdgeInsets.zero,
              child: Column(children: [
                for (var i = 0; i < closes.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _DealRow(d: closes[i]),
                ],
              ]),
            ),
        ];
      });
}

class _DealRow extends StatelessWidget {
  const _DealRow({required this.d});
  final Deal d;

  @override
  Widget build(BuildContext context) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    final side = (d.side ?? '').toLowerCase();
    final net = dealNet(d);
    final pl = net >= 0 ? tc.profit : tc.loss;
    String px(double? v) => v == null ? '—' : v.toStringAsFixed(d.digits);
    final opened = d.openedAt?.toLocal();
    final closed = d.createdAt.toLocal();
    return InkWell(
      key: ValueKey('deal-row-${d.id}'),
      onTap: () => _showDetails(context, '${d.symbol ?? ''}  ${side.isEmpty ? '' : '$side '}${d.volume?.toStringAsFixed(2) ?? ''}', [
        _detailRow(context, 'Ticket', d.ticket ?? d.positionId ?? d.id),
        if (opened != null) _detailRow(context, 'Open time', _dateTimeFmt.format(opened)),
        _detailRow(context, 'Close time', _dateTimeFmt.format(closed)),
        _detailRow(context, 'Open price', px(d.openPrice)),
        _detailRow(context, 'Close price', px(d.price)),
        if (d.slPrice != null) _detailRow(context, 'S / L', px(d.slPrice)),
        if (d.tpPrice != null) _detailRow(context, 'T / P', px(d.tpPrice)),
        _detailRow(context, 'Profit', _signed(d.profit), color: d.profit >= 0 ? tc.profit : tc.loss),
        _detailRow(context, 'Swap', _signed(d.swap)),
        _detailRow(context, 'Commission', _signed(tradeRowCommission(d))),
        const Divider(height: 18),
        _detailRow(context, 'Net result', _signed(net), color: pl),
      ]),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(TextSpan(children: [
                TextSpan(text: d.symbol ?? '—', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                TextSpan(text: '  $side ${d.volume?.toStringAsFixed(2) ?? ''}', style: TextStyle(color: side == 'buy' ? tc.up : tc.down, fontWeight: FontWeight.w600, fontSize: 13)),
              ])),
              const SizedBox(height: 2),
              Text('${px(d.openPrice)} → ${px(d.price)}', style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
              Text(_dateTimeFmt.format(closed), style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor)),
            ]),
          ),
          Text(_signed(net), style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: pl)),
        ]),
      ),
    );
  }
}

class SummaryReportScreen extends ConsumerStatefulWidget {
  const SummaryReportScreen({super.key});
  @override
  ConsumerState<SummaryReportScreen> createState() => _SummaryReportScreenState();
}

class _SummaryReportScreenState extends ConsumerState<SummaryReportScreen> with _AccountReport {
  @override
  Widget build(BuildContext context) => page('Summary Report', (deals) {
        final tc = Theme.of(context).extension<TradeColors>()!;
        Color plc(num v) => v >= 0 ? tc.profit : tc.loss;
        final s = computeTradeStats(deals);
        final totals = historyTotals(deals);
        final closes = deals.where((d) => d.isTrade);
        final volume = closes.fold<double>(0, (a, d) => a + (d.volume ?? 0));
        final pf = s?.profitFactor;
        return [
          _section('Trading performance'),
          _kpiCard(key: const ValueKey('summary-trading'), [
            _Kpi('Net profit', _signed(s?.net ?? 0), color: plc(s?.net ?? 0)),
            _Kpi('Closed trades', '${s?.trades ?? 0}', sub: s == null ? null : '${s.wins} won · ${s.losses} lost'),
            _Kpi('Win rate', s == null ? '—' : '${(s.winRate * 100).toStringAsFixed(1)}%'),
            _Kpi('Profit factor', pf == null ? '—' : pf.toStringAsFixed(2)),
            _Kpi('Gross profit', reportMoney(s?.grossProfit ?? 0), color: tc.profit),
            _Kpi('Gross loss', reportMoney(s?.grossLoss ?? 0), color: tc.loss),
            _Kpi('Largest win', reportMoney(s?.largestWin ?? 0)),
            _Kpi('Largest loss', reportMoney(s?.largestLoss ?? 0)),
            _Kpi('Max drawdown', reportMoney(s?.maxDrawdown ?? 0)),
            _Kpi('Volume', '${volume.toStringAsFixed(2)} lots'),
          ]),
          _section('Charges'),
          _kpiCard(key: const ValueKey('summary-charges'), [
            _Kpi('Swap', _signed(totals.swap)),
            _Kpi('Commission', _signed(totals.commission)),
          ]),
          if (!hideFunding) ...[
            // iPhone / iPad: no deposit / withdrawal figures
            _section('Account funding'),
            _kpiCard(key: const ValueKey('summary-funding'), [
              _Kpi('Deposits', reportMoney(totals.deposit), color: _kGreen),
              _Kpi('Withdrawals', reportMoney(totals.withdrawal.abs()), color: _kRed),
              _Kpi('Net funding', _signed(totals.deposit + totals.withdrawal)),
              _Kpi('Balance', deals.isEmpty ? '—' : reportMoney(totals.balance), sub: deals.isEmpty ? null : 'at the end of the period'),
            ]),
          ],
          if (s != null && s.bySymbol.isNotEmpty) ...[
            _section('By symbol'),
            InfoCard(
              child: Column(children: [
                for (final (sym, v) in s.bySymbol)
                  _detailRow(context, sym, _signed(v), color: plc(v)),
              ]),
            ),
          ],
        ];
      });
}
