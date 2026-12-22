import 'dart:convert';
import 'dart:typed_data';

import 'package:burjex_portal/crm/crm.dart';
import 'package:burjex_portal/screens/ib_screens.dart';
import 'package:burjex_portal/screens/withdraw_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A CRM stand-in for the withdrawal flow with email OTP switched on.
class _FakeCrm implements HttpClientAdapter {
  final posts = <Map<String, String>>[];
  int created = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    Map<String, dynamic> ok(Object d, [String m = 'ok']) => {'success': true, 'message': m, 'data': d};
    var status = 200;
    Object out;
    if (o.path.endsWith('/withdrawals/methods/')) {
      out = ok({
        'allowed': true,
        'request_uid': 'uid-1',
        'methods': [
          {'key': 'bank', 'label': 'Bank transfer', 'gateway': 7, 'currency': 'USD', 'min_amount': '0', 'max_amount': '0', 'enabled': true, 'accounts': []},
        ],
        'gateways': [],
      });
    } else if (o.path.endsWith('/wallet/')) {
      out = ok({'available_balance': 500});
    } else if (o.path.endsWith('/withdrawals/') && o.method == 'POST') {
      final f = {for (final e in (o.data as FormData).fields) e.key: e.value};
      posts.add(f);
      final code = f['otp_code'];
      if (code == null) {
        out = ok({'otp_required': true, 'otp_destination': 'cl****@example.test', 'otp_resend_in': 60},
            'A verification code was sent to your email. Enter it to submit the withdrawal.');
      } else if (code == '123456') {
        created++;
        status = 201;
        out = ok({'transaction_id': 9}, 'Withdrawal request submitted.');
      } else {
        status = 400;
        out = {'success': false, 'message': 'Invalid verification code. 4 attempt(s) left.'};
      }
    } else if (o.path.endsWith('/ib/withdraw/') && o.method == 'GET') {
      out = ok({
        'available_balance': '250.00',
        'methods': {'internal': false, 'bank': false, 'crypto': false, 'manual': true},
        'banks': [],
        'cryptos': [],
        'history': [],
      });
    } else if (o.path.endsWith('/ib/withdraw/')) {
      final f = (o.data as Map).map((k, v) => MapEntry('$k', '$v'));
      posts.add(f);
      final code = f['otp_code'];
      if (code == null) {
        out = ok({'otp_required': true, 'otp_destination': 'ib****@example.test', 'otp_resend_in': 60}, 'Code sent.');
      } else if (code == '654321') {
        created++;
        status = 201;
        out = ok({'id': 3}, 'IB withdrawal request submitted.');
      } else {
        status = 400;
        out = {'success': false, 'message': 'Invalid verification code. 4 attempt(s) left.'};
      }
    } else if (o.path.endsWith('/kyc/status/')) {
      out = ok({});
    } else {
      status = 404;
      out = {'success': false, 'message': 'not here'};
    }
    return ResponseBody.fromString(jsonEncode(out), status, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }
}

Future<_FakeCrm> _pump(WidgetTester t) async {
  t.view.physicalSize = const Size(1000, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final fake = _FakeCrm();
  final dio = Dio(BaseOptions(baseUrl: 'http://crm.test'))..httpClientAdapter = fake;
  await t.pumpWidget(ProviderScope(
    overrides: [crmDioProvider.overrideWithValue(dio)],
    child: const MaterialApp(home: WithdrawScreen()),
  ));
  await t.pumpAndSettle();
  await t.enterText(find.byKey(const ValueKey('amount')), '100');
  await t.enterText(find.byKey(const ValueKey('bank-name')), 'Test Bank');
  await t.enterText(find.byKey(const ValueKey('acc-name')), 'Client One');
  await t.enterText(find.byKey(const ValueKey('acc-num')), '12345678');
  await t.pumpAndSettle();
  await t.tap(find.byKey(const ValueKey('submit')));
  await t.pumpAndSettle();
  return fake;
}

void main() {
  testWidgets('withdrawal asks for the emailed code, a wrong code stays in the dialog, the right one submits', (t) async {
    final fake = await _pump(t);
    expect(find.byKey(const ValueKey('withdraw-otp-dialog')), findsOneWidget);
    expect(find.textContaining('cl****@example.test'), findsOneWidget);
    expect(fake.created, 0);

    await t.enterText(find.byKey(const ValueKey('withdraw-otp-code')), '000000');
    await t.tap(find.byKey(const ValueKey('withdraw-otp-confirm')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('withdraw-otp-dialog')), findsOneWidget);
    expect(find.textContaining('Invalid verification code'), findsOneWidget);

    await t.enterText(find.byKey(const ValueKey('withdraw-otp-code')), '123456');
    await t.tap(find.byKey(const ValueKey('withdraw-otp-confirm')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('withdraw-otp-dialog')), findsNothing);
    expect(fake.created, 1);
    expect(find.text('Status: pending approval'), findsOneWidget);
    // Every call carried the same request; only the last carried the right code.
    expect(fake.posts.map((p) => p['amount']).toSet(), {'100.00'});
    expect(fake.posts.map((p) => p['request_uid']).toSet(), {'uid-1'});
    expect(fake.posts.last['otp_code'], '123456');
  });

  testWidgets('cancelling the code dialog submits nothing and says so', (t) async {
    final fake = await _pump(t);
    await t.tap(find.byKey(const ValueKey('withdraw-otp-cancel')));
    await t.pumpAndSettle();
    expect(fake.created, 0);
    expect(find.textContaining('Verification cancelled'), findsOneWidget);
    expect(find.text('Status: pending approval'), findsNothing);
  });

  testWidgets('a short code is refused in the dialog without calling the server', (t) async {
    final fake = await _pump(t);
    await t.enterText(find.byKey(const ValueKey('withdraw-otp-code')), '12');
    await t.tap(find.byKey(const ValueKey('withdraw-otp-confirm')));
    await t.pumpAndSettle();
    expect(find.text('Enter the 6-digit code from the email.'), findsOneWidget);
    expect(fake.posts.length, 1);
  });

  testWidgets('resend is offered after the countdown and asks the server again', (t) async {
    final fake = await _pump(t);
    expect(find.text('Resend code in 60s'), findsOneWidget);
    await t.pump(const Duration(seconds: 61));
    await t.tap(find.byKey(const ValueKey('withdraw-otp-resend')));
    await t.pumpAndSettle();
    expect(fake.posts.length, 2);
    expect(fake.posts.last.containsKey('otp_code'), isFalse);
    expect(find.byKey(const ValueKey('withdraw-otp-dialog')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('withdraw-otp-cancel')));
    await t.pumpAndSettle();
  });

  testWidgets('IB withdrawal also asks for the emailed code before it is submitted', (t) async {
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final fake = _FakeCrm();
    final dio = Dio(BaseOptions(baseUrl: 'http://crm.test'))..httpClientAdapter = fake;
    await t.pumpWidget(ProviderScope(
      overrides: [crmDioProvider.overrideWithValue(dio)],
      child: const MaterialApp(home: IbWithdrawScreen()),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Withdrawal method'));
    await t.pumpAndSettle();
    await t.tap(find.text('Manual request').last);
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Amount (USD)'), '100');
    await t.tap(find.text('Request withdrawal'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('withdraw-otp-dialog')), findsOneWidget);
    expect(fake.created, 0);
    await t.enterText(find.byKey(const ValueKey('withdraw-otp-code')), '654321');
    await t.tap(find.byKey(const ValueKey('withdraw-otp-confirm')));
    await t.pumpAndSettle();
    expect(fake.created, 1);
    expect(find.textContaining('IB withdrawal request submitted'), findsOneWidget);
    expect(fake.posts.last['otp_code'], '654321');
    expect(fake.posts.map((p) => p['amount']).toSet().length, 1);
  });
}
