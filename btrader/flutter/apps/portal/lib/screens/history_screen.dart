import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:btrader_core/btrader_core.dart';

import '../state/crypto_policy.dart';
import '../widgets/state_views.dart';
import '../widgets/trade_stats_view.dart';
import '../session/sessions.dart';
import '../widgets/account_panel.dart';
import '../widgets/ios_glass.dart';
import '../widgets/ios_ui.dart';
import 'trade_screen.dart' show kMt5TitleFont, kIosMt5Blue, kIosMt5Red, mt5PlColor;

/// MT5-style account history: closed trades (entry → exit, profit) and balance
/// operations (deposits/withdrawals) in one list, with a totals summary footer.
/// MT5 colour convention: profit/credit = blue, loss/debit = red.
enum _Period { today, week, month, threeMonths, year, all, custom }

extension on _Period {
  String get label => switch (this) {
        _Period.today => 'Today',
        _Period.week => iosText('Last Week', 'Last week'),
        _Period.month => iosText('Last Month', 'Last month'),
        _Period.threeMonths => iosText('Last 3 Months', 'Last 3 months'),
        _Period.year => iosText('Last Year', 'Last year'),
        _Period.all => iosText('All Time', 'All time'),
        _Period.custom => iosText('Custom Period', 'Custom period'),
      };
}

/// The selected history window. `custom` uses [_customRangeProvider].
final _periodProvider = StateProvider<_Period>((_) => _Period.all);
final _customRangeProvider = StateProvider<DateTimeRange?>((_) => null);

/// (from, to) for the current selection, evaluated at fetch time so "Today" /
/// "Last week" are relative to now. Null bounds = unbounded.
(DateTime?, DateTime?) _window(_Period p, DateTimeRange? custom) {
  final now = DateTime.now();
  final midnight = DateTime(now.year, now.month, now.day);
  return switch (p) {
    _Period.today => (midnight, null),
    _Period.week => (now.subtract(const Duration(days: 7)), null),
    _Period.month => (DateTime(now.year, now.month - 1, now.day, now.hour, now.minute), null),
    _Period.threeMonths => (DateTime(now.year, now.month - 3, now.day, now.hour, now.minute), null),
    _Period.year => (DateTime(now.year - 1, now.month, now.day, now.hour, now.minute), null),
    _Period.all => (null, null),
    _Period.custom => custom == null
        ? (null, null)
        : (custom.start, DateTime(custom.end.year, custom.end.month, custom.end.day, 23, 59, 59)),
  };
}

/// The last history loaded for each (account, period window), kept OUTSIDE [historyProvider].
/// A provider that is rebuilt because a trade closed while nobody was listening (History not on
/// screen) loses its previous value, so reopening History would show a loader although the rows were
/// already known. This cache lets the screen show them at once while the refetch runs behind them.
final _historyCacheProvider = StateProvider<Map<String, List<Deal>>>((_) => const {});

String _historyKey(String? account, _Period p, DateTimeRange? custom) =>
    '$account|${p.name}|${p == _Period.custom ? '${custom?.start.millisecondsSinceEpoch}-${custom?.end.millisecondsSinceEpoch}' : ''}';

/// A history fetch tagged with the account it was made for: on an account switch Riverpod keeps the previous
/// answer as the loading value, and the screen must be able to tell it is not this account's.
typedef AccountDeals = ({String? account, List<Deal> deals});

final historyProvider = FutureProvider.autoDispose<AccountDeals>((ref) async {
  ref.keepAlive(); // reopen on the last history instantly; trade events refetch it behind the list
  final id = ref.watch(activeAccountIdProvider);
  final period = ref.watch(_periodProvider);
  final custom = ref.watch(_customRangeProvider);
  // New fills / closes are pushed over the socket; refetch when one happens.
  ref.watch(tradeEventEpochProvider);
  if (id == null) return (account: null, deals: <Deal>[]);
  final api = ref.watch(apiClientProvider);
  final (from, to) = _window(period, custom);
  final data = await api.get('/history/deals', query: {
    'accountId': id,
    if (from != null) 'from': from.toUtc().toIso8601String(),
    if (to != null) 'to': to.toUtc().toIso8601String(),
  }) as List;
  final deals = data.map((e) => Deal.fromJson(e)).toList();
  final cache = ref.read(_historyCacheProvider);
  ref.read(_historyCacheProvider.notifier).state = {...cache, _historyKey(id, period, custom): deals};
  // The account may have changed while the request was in flight: this answer is then not for it.
  return (account: id, deals: deals);
});

const _balanceTypes = historyBalanceTypes;

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  // Which trade's MT5-style detail box is open — at most one, per the app's
  // existing single-panel pattern (e.g. the chart's order ticket).
  String? _expandedId;

  /// Trades list (MT5) or the Stats page for the same period.
  bool _stats = false;

  // MT5: oldest trade at the top, newest at the bottom, and the list opens at the bottom (the latest trades and the
  // totals). It goes to the bottom again for another account or period, and when a new trade arrives while the user
  // is already at the bottom; a user reading older trades is left where they are.
  final _scroll = ScrollController();
  String? _shownKey;
  int _shownCount = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _keepAtBottom(String key, int count) {
    final atBottom = !_scroll.hasClients || _scroll.position.extentAfter < 80;
    final jump = key != _shownKey || (count > _shownCount && atBottom);
    _shownKey = key;
    _shownCount = count;
    if (!jump) return;
    _jumpToEnd(0);
  }

  /// Jump to the newest deals and the totals at the bottom. The list builds its rows lazily, so the
  /// first end is only an estimate: after a jump the rows near the end get laid out and the real end
  /// moves further down. Jump again on the next frames until the end stops moving, so History never
  /// opens half way up the list.
  void _jumpToEnd(int tries) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final end = _scroll.position.maxScrollExtent;
      if (_scroll.position.pixels != end) _scroll.jumpTo(end);
      if (tries < 8) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients && _scroll.position.maxScrollExtent != end) _jumpToEnd(tries + 1);
        });
      }
    });
  }

  Future<void> _pickPeriod(_Period p) async {
    if (p == _Period.custom) {
      final now = DateTime.now();
      // iPhone: Apple's date wheel (From | To). Android / web: the Material range picker.
      final r = iosGlass
          ? await showIosDateRange(context, first: DateTime(now.year - 10), last: now, initial: ref.read(_customRangeProvider))
          : await showDateRangePicker(
              context: context,
              firstDate: DateTime(now.year - 10),
              lastDate: now,
              initialDateRange: ref.read(_customRangeProvider),
            );
      if (r == null || !mounted) return;
      ref.read(_customRangeProvider.notifier).state = r;
    }
    ref.read(_periodProvider.notifier).state = p;
  }

  String _periodText(_Period p, DateTimeRange? custom) {
    if (p == _Period.custom && custom != null) {
      String d(DateTime x) => '${x.year}.${x.month.toString().padLeft(2, '0')}.${x.day.toString().padLeft(2, '0')}';
      return '${d(custom.start)} – ${d(custom.end)}';
    }
    return p.label;
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(tradingAccountStatusProvider) == TradingAccountStatus.none) {
      return Scaffold(appBar: AppBar(title: const Text('History')), body: const NoTradingAccountView(what: 'your history'));
    }
    final fetched = ref.watch(historyProvider);
    final period = ref.watch(_periodProvider);
    final customRange = ref.watch(_customRangeProvider);
    // Loading with nothing to show yet, but this account / period was loaded before: show those rows
    // (the refetch lands behind them). A loader is only for a genuine first load, and an error is
    // never replaced by old rows.
    final activeId = ref.watch(activeAccountIdProvider);
    final cached = ref.watch(_historyCacheProvider)[_historyKey(activeId, period, customRange)];
    // Only a fetch made for the ACTIVE account is shown. While the other account's answer is still the
    // current value (a switch in progress) show this account's cached rows, or a loader - never the
    // previous account's trades.
    final mine = fetched.valueOrNull;
    final switching = ref.watch(tradingSessionProvider.select((s) => s.loading));
    final history = switching
        ? const AsyncLoading<List<Deal>>()
        // An error is shown as an error, never hidden behind the previous rows.
        : (fetched.hasError && !fetched.isLoading)
            ? AsyncError<List<Deal>>(fetched.error!, fetched.stackTrace ?? StackTrace.empty)
            : (mine != null && mine.account == activeId)
                ? AsyncData<List<Deal>>(mine.deals)
                : cached != null
                    ? AsyncData<List<Deal>>(cached)
                    : const AsyncLoading<List<Deal>>();
    final tc = Theme.of(context).extension<TradeColors>()!;

    // iPhone (MT5 iOS): no title. Deals / Stats and the period button float over the list, which scrolls
    // under them and stays visible behind them.
    final PreferredSizeWidget? iosBar = !iosGlass
        ? null
        : IosScrollUnderBar(
            height: 58,
            child: Row(children: [
              const SizedBox(width: 17 + 44),
              Expanded(
                child: Center(
                  child: SizedBox(
                    width: 230,
                    child: IosSegmented<bool>(
                      value: _stats,
                      items: const {false: 'Deals', true: 'Stats'},
                      onChanged: (v) => setState(() => _stats = v),
                    ),
                  ),
                ),
              ),
              Builder(
                builder: (anchor) => Container(
                  width: 44,
                  height: 44,
                  decoration: ShapeDecoration(
                    shape: CircleBorder(side: BorderSide(color: Colors.black.withValues(alpha: 0.06), width: 0.8)),
                    color: Theme.of(context).brightness == Brightness.light ? Colors.white : const Color(0xFF2A2D35),
                    shadows: [BoxShadow(color: Colors.black.withValues(alpha: 0.10), blurRadius: 8, offset: const Offset(0, 2))],
                  ),
                  child: IconButton(
                    key: const ValueKey('history-period'),
                    tooltip: 'Period',
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.calendar_month_outlined, size: 23),
                    onPressed: () async {
                      final cur = ref.read(_periodProvider);
                      final p = await showIosPullDown<_Period>(anchor, [
                        for (final p in _Period.values)
                          IosMenuItem(p, p == _Period.custom ? '${p.label}…' : p.label, checked: p == cur, key: ValueKey('period-${p.name}')),
                      ]);
                      if (p != null && mounted) _pickPeriod(p);
                    },
                  ),
                ),
              ),
              const SizedBox(width: 17),
            ]),
          );

    return Scaffold(
      extendBodyBehindAppBar: iosGlass,
      appBar: iosBar ?? AppBar(
        // iPhone (MT5 iOS): the title in the narrow condensed font, as on the Trade tab.
        title: Text('History', style: iosGlass ? const TextStyle(fontFamily: kMt5TitleFont, fontSize: 23, fontWeight: FontWeight.w500) : null),
        // Period filter (MT5's calendar menu). History itself refetches on trade events.
        actions: [
          if (iosGlass)
            Builder(
              builder: (anchor) => IconButton(
                key: const ValueKey('history-period'),
                tooltip: 'Period',
                icon: const Icon(Icons.calendar_month_outlined),
                onPressed: () async {
                  final cur = ref.read(_periodProvider);
                  final p = await showIosPullDown<_Period>(anchor, [
                    for (final p in _Period.values) IosMenuItem(p, p == _Period.custom ? '${p.label}…' : p.label, checked: p == cur, key: ValueKey('period-${p.name}')),
                  ]);
                  if (p != null && mounted) _pickPeriod(p);
                },
              ),
            )
          else
          PopupMenuButton<_Period>(
            tooltip: 'Period',
            icon: const Icon(Icons.calendar_month_outlined),
            initialValue: ref.watch(_periodProvider),
            onSelected: _pickPeriod,
            itemBuilder: (_) => [
              for (final p in _Period.values)
                CheckedPopupMenuItem(value: p, checked: p == ref.watch(_periodProvider), child: Text(p.label)),
            ],
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            // iPhone: Apple's segmented control. Android / web: the two chips.
            child: iosGlass
                ? IosSegmented<bool>(
                    value: _stats,
                    items: const {false: 'Deals', true: 'Stats'},
                    onChanged: (v) => setState(() => _stats = v),
                  )
                : Row(children: [
              for (final (stats, label) in [(false, iosText('Deals', 'Trades')), (true, 'Stats')])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    key: ValueKey(stats ? 'history-tab-stats' : 'history-tab-trades'),
                    label: Text(label),
                    selected: _stats == stats,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _stats = stats),
                  ),
                ),
            ]),
          ),
        ),
      ),
      body: history.when(
        // A refetch (every closed trade triggers one) keeps the current rows on screen and swaps
        // the new list in; the loader is only for the very first load.
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => LoadErrorView(e, onRetry: () => ref.invalidate(historyProvider)),
        data: (all) {
          if (_stats) {
            return TradeStatsView(
              deals: all,
              periodText: _periodText(period, customRange),
              currency: ref.watch(activeAccountCurrencyProvider) ?? 'USD',
              symbolName: ref.watch(symbolNameProvider),
            );
          }
          // The server sends newest first; MT5 lists oldest first, newest at the bottom.
          final rows = all.where((d) => d.isTrade || _balanceTypes.contains(d.type)).toList().reversed.toList();
          if (rows.isEmpty) {
            return Center(
                child: Text(period == _Period.all ? iosText('No history', 'No history yet.') : iosText('No history for this period', 'No history for this period.'),
                    style: TextStyle(color: Theme.of(context).hintColor)));
          }

          // Shared with the admin Trade Journal (btrader_core), so both show the same totals.
          final (:deposit, :withdrawal, :profit, :swap, :commission, :balance) = historyTotals(all);

          final symbolName = ref.watch(symbolNameProvider);
          _keepAtBottom('$activeId|$period|${customRange?.start}|${customRange?.end}', rows.length);
          return ListView(controller: _scroll, children: [
            Container(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(_periodText(period, customRange),
                  style: iosGlass
                      ? TextStyle(fontFamily: kMt5TitleFont, fontSize: 15.5, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface)
                      : TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Theme.of(context).hintColor)),
            ),
            for (final d in rows)
              _HistoryRow(
                d: d,
                commission: d.isTrade ? tradeRowCommission(d) : 0,
                tc: tc,
                symbolName: symbolName,
                expanded: d.isTrade && _expandedId == d.id,
                onTap: d.isTrade ? () => setState(() => _expandedId = _expandedId == d.id ? null : d.id) : null,
              ),
            // iPhone (MT5): no line above the totals, just a little space.
            if (iosGlass) const SizedBox(height: 14) else const Divider(height: 24),
            Padding(
              padding: EdgeInsets.fromLTRB(iosGlass ? 20 : 16, 0, iosGlass ? 20 : 16, 24),
              child: Column(children: [
                // MT5's words on every platform. Only the totals: the app itself still has no deposit or
                // withdrawal on iPhone / iPad ([hideFunding]).
                _sumRow(context, 'Deposit', mt5Money(deposit), tc.up),
                _sumRow(context, 'Withdrawal', mt5Money(withdrawal), withdrawal < 0 ? tc.down : null),
                _sumRow(context, 'Profit', mt5Money(profit), profit >= 0 ? tc.up : tc.down),
                _sumRow(context, 'Swap', mt5Money(swap), null),
                _sumRow(context, 'Commission', mt5Money(commission), commission < 0 ? tc.down : null),
                if (!iosGlass) const SizedBox(height: 4),
                _sumRow(context, 'Balance', mt5Money(balance), null, bold: true),
              ]),
            ),
          ]);
        },
      ),
    );
  }

  Widget _sumRow(BuildContext context, String k, String v, Color? color, {bool bold = false}) {
    // iPhone: the Trade tab's Balance / Equity rows (regular font, 17 semibold, tight rows).
    // Android / web keep the Trade-summary type they had.
    final ios = iosGlass;
    final ink = Theme.of(context).brightness == Brightness.light ? Colors.black : Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: ios ? 1.5 : 1.5),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(k,
            style: ios
                ? TextStyle(fontSize: 17.5, height: 1.2, letterSpacing: 0, fontWeight: FontWeight.w600, color: ink)
                : TextStyle(fontWeight: bold ? appW800 : FontWeight.w600, fontSize: 16, height: 1.2)),
        Text(v,
            style: ios
                ? TextStyle(fontSize: 17.5, height: 1.2, letterSpacing: 0, fontWeight: FontWeight.w600, color: ink, fontFeatures: const [FontFeature.tabularFigures()]) // black, as MT5
                : TextStyle(fontSize: 16, height: 1.2, fontWeight: appW800, color: color, fontFeatures: const [FontFeature.tabularFigures()])),
      ]),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.d, required this.tc, required this.symbolName, this.commission = 0, this.expanded = false, this.onTap});
  final Deal d;

  /// Commission for a closed-trade row: the close deal's own plus the one debited at execution.
  final double commission;
  final String Function(String) symbolName;
  final TradeColors tc;

  /// Whether this trade's MT5-style detail box is currently open.
  final bool expanded;

  /// Toggles [expanded] for this row. Null for non-trade (balance) rows,
  /// which aren't expandable.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final faint = Theme.of(context).hintColor;
    // iPhone: MT5's own date form, 2026.12.21 17:18:29 (server time).
    final ts = iosGlass ? mt5DateTime(d.createdAt) : dateTime(d.createdAt);
    // iPhone: exactly the Trade tab's open-position row (its _IosRow): the title line in the narrow font,
    // the price line plain grey, the P/L large in the narrow font and MT5's P/L colour; the date small grey.
    final ios = iosGlass;
    final light = Theme.of(context).brightness == Brightness.light;
    final grey = ios && light ? const Color(0xFF555557) : faint;
    final titleStyle = ios
        ? const TextStyle(fontFamily: kMt5TitleFont, fontSize: 17.5, height: 1.15, letterSpacing: -0.7, fontWeight: FontWeight.w600)
        : const TextStyle(fontSize: 16);
    final line2Style = ios
        ? TextStyle(fontSize: 15.5, height: 1.2, letterSpacing: 0, fontWeight: FontWeight.w400, color: light ? const Color(0xFF4C4B51) : grey, fontFeatures: const [FontFeature.tabularFigures()])
        : TextStyle(fontSize: 14, color: faint, fontFeatures: const [FontFeature.tabularFigures()]);
    TextStyle moneyStyle(double v) => ios
        ? TextStyle(fontFamily: kMt5TitleFont, fontSize: 17, height: 1.15, letterSpacing: -0.2, fontWeight: FontWeight.w500, color: mt5PlColor(context, v), fontFeatures: const [FontFeature.tabularFigures()])
        : TextStyle(fontSize: 14, color: v >= 0 ? tc.up : tc.down, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]);
    final dateStyle = ios
        ? TextStyle(fontSize: 15, height: 1.245, letterSpacing: 0, fontWeight: FontWeight.w400, color: light ? const Color(0xFF4C4B51) : grey, fontFeatures: const [FontFeature.tabularFigures()])
        : TextStyle(fontSize: 12.5, color: faint, fontFeatures: const [FontFeature.tabularFigures()]);
    final pad = ios ? const EdgeInsets.fromLTRB(20, 8, 20, 8) : const EdgeInsets.fromLTRB(16, 3, 16, 3);

    if (d.isTrade) {
      final side = (d.side ?? '').toLowerCase();
      final pl = d.profit;
      final entryExit =
          '${d.openPrice != null ? price(d.openPrice!, d.digits) : '—'} → ${d.price != null ? price(d.price!, d.digits) : '—'}';
      return InkWell(
        onTap: onTap,
        child: Column(children: [
          Padding(
            padding: pad,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(text: d.symbol == null ? '—' : symbolName(d.symbol!), style: TextStyle(fontWeight: ios ? FontWeight.w500 : appW800, color: ios && light ? Colors.black : null)),
                      const TextSpan(text: ' '),
                      TextSpan(
                          text: '$side ${d.volume?.toStringAsFixed(2) ?? ''}',
                          style: TextStyle(
                              color: ios ? (side == 'buy' ? kIosMt5Blue : kIosMt5Red) : (side == 'buy' ? tc.up : tc.down),
                              fontWeight: ios ? FontWeight.w500 : FontWeight.w600)),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                  if (ios) const SizedBox(height: 3),
                  Text(entryExit, maxLines: 1, overflow: TextOverflow.ellipsis, style: line2Style),
                ]),
              ),
              const SizedBox(width: 8),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(mt5Money(pl), style: moneyStyle(pl)),
                if (ios) const SizedBox(height: 3),
                Text(ts, style: dateStyle),
              ]),
            ]),
          ),
          AnimatedCrossFade(
            firstChild: const SizedBox(width: double.infinity),
            secondChild: _DealDetails(d: d, commission: commission),
            crossFadeState: expanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
            duration: const Duration(milliseconds: 160),
            sizeCurve: Curves.easeInOut,
          ),
        ]),
      );
    }

    final amt = d.amount;
    return Padding(
      padding: pad,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Balance', style: ios ? titleStyle.copyWith(color: light ? Colors.black : null) : TextStyle(fontWeight: appW800, fontSize: 16)),
            if (ios) const SizedBox(height: 3),
            // iPhone / iPad: Deposit or Withdrawal by direction (as MT5), not the payment comment.
            Text(hideFunding ? (amt >= 0 ? 'Deposit' : 'Withdrawal') : (displayComment(d.comment).isEmpty ? d.type : displayComment(d.comment)), maxLines: 1, overflow: TextOverflow.ellipsis, style: ios ? line2Style : TextStyle(fontSize: 14, color: faint)),
          ]),
        ),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(mt5Money(amt), style: moneyStyle(amt)),
          if (ios) const SizedBox(height: 3),
                Text(ts, style: dateStyle),
        ]),
      ]),
    );
  }
}

/// MT5-style expanded trade detail: a compact two-column box —
/// ticket/open time, S-L/swap, T-P/commission — plus a comment line only when
/// the API actually returned one. Every value comes straight off [Deal];
/// nothing here is invented when the backend didn't provide it.
class _DealDetails extends StatelessWidget {
  const _DealDetails({required this.d, required this.commission});
  final Deal d;
  final double commission;

  /// The real position/deal id, shortened for display the same way the rest
  /// of the app shortens ids for on-screen tickets (never a fabricated number).
  String _ticket() {
    final raw = d.ticket ?? d.positionId ?? d.id;
    final compact = raw.replaceAll('-', '');
    return '#${(compact.length > 8 ? compact.substring(0, 8) : compact).toUpperCase()}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final labelStyle = TextStyle(fontSize: 11, color: Theme.of(context).hintColor, fontWeight: FontWeight.w600);
    final valueStyle = TextStyle(fontSize: 12, color: cs.onSurface, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]);

    // Fixed-width columns (not two Expanded halves) so a value sits right next
    // to its own label instead of being stretched across half the box, while
    // the second label/value pair still lines up the same way on every row.
    const labelW = 48.0, valueW = 78.0, label2W = 84.0;
    Widget line(String l1, String v1, String l2, String v2, {bool boldV1 = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 1.5),
          child: Row(children: [
            SizedBox(width: labelW, child: Text(l1, style: labelStyle, maxLines: 1, overflow: TextOverflow.ellipsis)),
            SizedBox(
              width: valueW,
              child: Text(v1,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: boldV1 ? valueStyle.copyWith(fontWeight: appW800) : valueStyle),
            ),
            SizedBox(width: label2W, child: Text(l2, style: labelStyle, maxLines: 1, overflow: TextOverflow.ellipsis)),
            Expanded(child: Text(v2, maxLines: 1, overflow: TextOverflow.ellipsis, style: valueStyle)),
          ]),
        );

    final sl = d.slPrice != null ? price(d.slPrice!, d.digits) : '—';
    final tp = d.tpPrice != null ? price(d.tpPrice!, d.digits) : '—';
    final open = d.openedAt != null ? dateTime(d.openedAt!) : '—';
    final comment = _displayComment(d.comment);

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        // Ticket starts at the far left (same edge as "S / L:"); "Open:" keeps the
        // same column as Swap / Commission below.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 1.5),
          child: Row(children: [
            SizedBox(
              width: labelW + valueW,
              child: Text(_ticket(), maxLines: 1, overflow: TextOverflow.ellipsis, style: valueStyle.copyWith(fontWeight: appW800)),
            ),
            SizedBox(width: label2W, child: Text('Open:', style: labelStyle, maxLines: 1, overflow: TextOverflow.ellipsis)),
            Expanded(child: Text(open, maxLines: 1, overflow: TextOverflow.ellipsis, style: valueStyle)),
          ]),
        ),
        line('S / L:', sl, 'Swap:', money(d.swap)),
        line('T / P:', tp, 'Commission:', money(commission)),
        if (comment != null) ...[
          const SizedBox(height: 2),
          Text(comment, style: labelStyle.copyWith(fontStyle: FontStyle.italic)),
        ],
      ]),
    );
  }

  /// The engine writes machine-readable execution metadata (a JSON blob —
  /// fill price, trigger, exec kind, etc.) into the same `comment` field a
  /// human-authored note would use. Only the latter belongs in this MT5-style
  /// detail box, so anything that looks like serialized data is suppressed.
  static String? _displayComment(String? raw) {
    final c = raw?.trim() ?? '';
    if (c.isEmpty) return null;
    if (c.startsWith('{') || c.startsWith('[')) return null;
    return c;
  }
}
