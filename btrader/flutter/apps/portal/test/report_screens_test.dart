import 'dart:convert';
import 'dart:typed_data';

import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/crm/crm.dart';
import 'package:burjex_portal/screens/report_screens.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCrm implements HttpClientAdapter {
  final queries = <Map<String, dynamic>>[];
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    queries.add(Map.of(o.queryParameters));
    final rows = [
      {'id': 1, 'tx_type': 'CLIENT_DEPOSIT', 'status': 'APPROVED', 'amount': '1000.00', 'currency': 'USD', 'reference': 'R-1', 'gateway': 'UBL Bank', 'created_at': '2026-12-02T10:00:00Z'},
      {'id': 2, 'tx_type': 'WALLET_DEPOSIT', 'status': 'COMPLETED', 'amount': '250.50', 'currency': 'USD', 'reference': '', 'gateway': null, 'created_at': '2026-12-03T10:00:00Z'},
      {'id': 3, 'tx_type': 'PENDING_DEPOSIT', 'status': 'PENDING', 'amount': '75.00', 'currency': 'USD', 'reference': 'R-3', 'gateway': 'USDT', 'created_at': '2026-12-04T10:00:00Z'},
      {'id': 4, 'tx_type': 'CLIENT_DEPOSIT', 'status': 'REJECTED', 'amount': '40.00', 'currency': 'USD', 'reference': '', 'gateway': 'USDT', 'created_at': '2026-12-05T10:00:00Z'},
    ];
    return ResponseBody.fromString(jsonEncode({'success': true, 'data': {'title': 'Deposit Report', 'kind': 'deposits', 'rows': rows}}), 200, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }
}

class _FakeApi extends ApiClient {
  _FakeApi() : super(AuthStore());
  final queries = <Map<String, dynamic>?>[];
  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async {
    if (path == '/history/deals') {
      queries.add(query);
      Map<String, dynamic> close(String id, String sym, String side, double profit, double comm) => {
            'id': id, 'type': 'CLOSE', 'side': side, 'volume': 0.1, 'price': 1.2, 'profit': profit, 'swap': 0, 'commission': comm,
            'balanceAfter': 0, 'createdAt': '2026-12-10T10:00:00Z', 'symbol': sym, 'digits': 5, 'openPrice': 1.1, 'amount': profit,
          };
      return [
        close('c2', 'XAUUSD', 'SELL', -20, 0),
        close('c1', 'EURUSD', 'BUY', 50, -1),
        {'id': 'w1', 'type': 'WITHDRAWAL', 'profit': 0, 'balanceAfter': 0, 'createdAt': '2026-12-05T10:00:00Z', 'amount': -100},
        {'id': 'd1', 'type': 'DEPOSIT', 'profit': 0, 'balanceAfter': 0, 'createdAt': '2026-12-01T10:00:00Z', 'amount': 500},
      ];
    }
    return <dynamic>[];
  }
}

final _acct = Account.fromJson({'id': 'A1', 'login': '500001', 'type': 'LIVE', 'status': 'ACTIVE', 'currency': 'USD', 'leverage': 100});

Future<void> _pump(WidgetTester t, Widget screen, {Dio? crm, ApiClient? api}) async {
  SharedPreferences.setMockInitialValues({});
  t.view
    ..physicalSize = const Size(400, 1600)
    ..devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(ProviderScope(overrides: [
    if (crm != null) crmDioProvider.overrideWithValue(crm),
    if (api != null) apiClientProvider.overrideWithValue(api),
    accountsProvider.overrideWith((_) async => [_acct]),
  ], child: MaterialApp(theme: AppTheme.light(Branding.fallback), home: screen)));
  await t.pumpAndSettle();
}

void main() {
  test('report periods are whole calendar days, month boundaries included', () {
    final now = DateTime(2026, 3, 19, 15);
    expect(reportRange(ReportPeriod.thisMonth, null, now: now), (DateTime(2026, 3, 1), null));
    expect(reportRange(ReportPeriod.lastMonth, null, now: now), (DateTime(2026, 2, 1), DateTime(2026, 2, 28)));
    expect(reportRange(ReportPeriod.lastMonth, null, now: DateTime(2026, 1, 5)), (DateTime(2025, 12, 1), DateTime(2025, 12, 31)));
    expect(reportRange(ReportPeriod.threeMonths, null, now: now), (DateTime(2026, 1, 1), null));
    expect(reportRange(ReportPeriod.thisYear, null, now: now), (DateTime(2026, 1, 1), null));
    expect(reportRange(ReportPeriod.all, null, now: now), (null, null));
  });

  test('only approved / completed requests count as money moved', () {
    final t = fundingTotals([
      {'status': 'APPROVED', 'amount': '10'},
      {'status': 'COMPLETED', 'amount': '5.5'},
      {'status': 'PENDING', 'amount': '3'},
      {'status': 'REJECTED', 'amount': '100'},
    ]);
    expect(t.done, 15.5);
    expect(t.doneCount, 2);
    expect(t.pending, 3);
    expect(t.pendingCount, 1);
    expect(t.rejectedCount, 1);
    expect(t.count, 4);
  });

  testWidgets('Deposit report: totals, status filter, period sent to the CRM, details sheet', (t) async {
    final fake = _FakeCrm();
    final dio = Dio(BaseOptions(baseUrl: 'http://crm.test'))..httpClientAdapter = fake;
    await _pump(t, const FundingReportScreen(kind: 'deposits'), crm: dio);
    final sum = find.byKey(const ValueKey('funding-summary'));
    expect(find.descendant(of: sum, matching: find.text('1,250.50 USD')), findsOneWidget);
    expect(find.descendant(of: sum, matching: find.text('75.00 USD')), findsOneWidget);
    expect(find.byKey(const ValueKey('funding-row-4')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('funding-status-approved')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('funding-row-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('funding-row-3')), findsNothing);
    expect(find.byKey(const ValueKey('funding-row-4')), findsNothing);

    await t.tap(find.byKey(const ValueKey('report-period-thisMonth')));
    await t.pumpAndSettle();
    final n = DateTime.now();
    expect(fake.queries.last['from'], '${n.year}-${n.month.toString().padLeft(2, '0')}-01');
    expect(fake.queries.last.containsKey('to'), isFalse);

    await t.tap(find.byKey(const ValueKey('funding-row-1')));
    await t.pumpAndSettle();
    expect(find.text('Deposit details'), findsOneWidget);
    expect(find.text('R-1'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets('Deal report lists closed trades only, newest first, with net results', (t) async {
    final api = _FakeApi();
    await _pump(t, const DealReportScreen(), api: api);
    expect(api.queries.single!['accountId'], 'A1');
    expect(find.byKey(const ValueKey('deal-row-c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('deal-row-c2')), findsOneWidget);
    expect(find.byKey(const ValueKey('deal-row-w1')), findsNothing);
    final sum = find.byKey(const ValueKey('deal-summary'));
    expect(find.descendant(of: sum, matching: find.text('+29.00')), findsOneWidget); // 50 - 1 - 20
    expect(find.descendant(of: sum, matching: find.text('2')), findsOneWidget);
    expect(find.descendant(of: sum, matching: find.text('50.0%')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Summary report: trading performance and the account funding from the same history', (t) async {
    await _pump(t, const SummaryReportScreen(), api: _FakeApi());
    final trading = find.byKey(const ValueKey('summary-trading'));
    expect(find.descendant(of: trading, matching: find.text('+29.00')), findsOneWidget);
    expect(find.descendant(of: trading, matching: find.text('2.45')), findsOneWidget); // 49 / 20
    final funding = find.byKey(const ValueKey('summary-funding'));
    expect(find.descendant(of: funding, matching: find.text('500.00')), findsOneWidget);
    expect(find.descendant(of: funding, matching: find.text('100.00')), findsOneWidget);
    expect(find.descendant(of: funding, matching: find.text('+400.00')), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
