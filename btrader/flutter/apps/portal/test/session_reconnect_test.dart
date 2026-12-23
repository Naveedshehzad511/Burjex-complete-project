import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/crm/crm.dart';
import 'package:burjex_portal/session/sessions.dart';
import 'package:burjex_portal/shell.dart';
import 'package:burjex_portal/widgets/manage_accounts.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User A owns account 1001. Account 2002 belongs to client B; "inv" is its
/// investor password (read-only), "trade" its trading password.
class _Gateway extends ApiClient {
  _Gateway() : super(AuthStore());
  final logins = <String>[];

  Map<String, dynamic> _tokens(String login, {required bool readonly}) => {
        'accessToken': 'at-$login',
        'refreshToken': 'rt-$login',
        'accountId': 'acc-$login',
        'login': login,
        'readonly': readonly,
        'holderName': login == '2002' ? 'Client B' : 'User A',
        'balance': 1000,
      };

  @override
  Future<dynamic> post(String path, [dynamic body]) async {
    final b = (body as Map?)?.cast<String, dynamic>() ?? const {};
    if (path == '/auth/account-login') {
      final login = '${b['login']}';
      logins.add(login);
      if (login == '1001' && b['password'] == 'pwA') return _tokens('1001', readonly: false);
      if (login == '2002' && b['password'] == 'inv') return _tokens('2002', readonly: true);
      throw DioException(
        requestOptions: RequestOptions(path: path),
        response: Response(requestOptions: RequestOptions(path: path), statusCode: 401, data: {'message': 'Invalid'}),
      );
    }
    if (path == '/auth/refresh') {
      final login = '${b['refreshToken']}'.replaceFirst('rt-', '');
      logins.add('refresh:$login');
      return _tokens(login, readonly: login == '2002');
    }
    return <String, dynamic>{};
  }

  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async => <dynamic>[];
}

/// CRM: hands out account 1001's trading password to its owner.
Dio _crm() {
  final dio = Dio();
  dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
    if (o.path == '/accounts/1001/trading-session/') {
      return h.resolve(Response(requestOptions: o, statusCode: 200, data: {
        'data': {'password': 'pwA'}
      }));
    }
    return h.reject(DioException(requestOptions: o, response: Response(requestOptions: o, statusCode: 404)));
  }));
  return dio;
}

const _accountA = CrmAccount(
  login: '1001',
  type: 'Real (BTrader) — Standard',
  isDemo: false,
  balance: 500,
  equity: 500,
  leverage: 100,
  currency: 'USD',
  status: 'ACTIVE',
  tradingEnabled: true,
  depositEnabled: true,
  withdrawEnabled: true,
  platform: 'BTrader',
);

const _dash = CrmDashboard(real: CrmMetrics(), demo: CrmMetrics(), accounts: [_accountA], userName: 'User A', walletBalance: 0);

ProviderContainer _container(_Gateway api) => ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      crmDioProvider.overrideWithValue(_crm()),
      crmDashboardProvider.overrideWith((_) async => _dash),
      marketSocketProvider.overrideWith((_) => null),
      quotesSeedProvider.overrideWith((_) async {}),
      feedSubscriptionProvider.overrideWith((_) {}),
      accountsProvider.overrideWith((_) async => const <Account>[]),
    ]);

Future<void> _flush() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}


/// CRM that gives no answer at all (a dropped connection) for the first [drops] calls, then works.
Dio _flakyCrm(int drops, List<String> calls) {
  final dio = Dio();
  dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
    calls.add(o.path);
    if (calls.length <= drops) {
      return h.reject(DioException(requestOptions: o, type: DioExceptionType.connectionError));
    }
    if (o.path == '/accounts/1001/trading-session/') {
      return h.resolve(Response(requestOptions: o, statusCode: 200, data: {
        'data': {'password': 'pwA'}
      }));
    }
    return h.reject(DioException(requestOptions: o, response: Response(requestOptions: o, statusCode: 404)));
  }));
  return dio;
}

ProviderContainer _flaky(_Gateway api, Dio crm) => ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(api),
      crmDioProvider.overrideWithValue(crm),
      crmDashboardProvider.overrideWith((_) async => _dash),
      marketSocketProvider.overrideWith((_) => null),
      quotesSeedProvider.overrideWith((_) async {}),
      feedSubscriptionProvider.overrideWith((_) {}),
      accountsProvider.overrideWith((_) async => const <Account>[]),
    ]);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('a dropped connection while opening the account is retried by itself; no Retry bar meanwhile', () {
    fakeAsync((fa) {
      final calls = <String>[];
      final api = _Gateway();
      final c = _flaky(api, _flakyCrm(2, calls));
      final session = c.read(tradingSessionProvider.notifier);
      session.openOwn('1001');
      fa.elapse(const Duration(milliseconds: 200));
      var s = c.read(tradingSessionProvider);
      expect(s.error, isNotNull);
      expect(s.reconnecting, isTrue);
      fa.elapse(const Duration(milliseconds: 1600)); // 1st retry (2 s after the failure): drops again
      fa.elapse(const Duration(milliseconds: 200));
      expect(c.read(tradingSessionProvider).reconnecting, isTrue);
      fa.elapse(const Duration(milliseconds: 3800)); // 2nd retry (4 s later): opens
      fa.elapse(const Duration(milliseconds: 200));
      s = c.read(tradingSessionProvider);
      expect([s.accountId, s.error, s.reconnecting, s.ready], ['acc-1001', null, false, true]);
      expect(calls, hasLength(3));
      fa.elapse(const Duration(minutes: 2));
      fa.elapse(const Duration(milliseconds: 200));
      expect(calls, hasLength(3), reason: 'no more tries once it is open');
      c.dispose();
    });
  });

  test('a real refusal (wrong password) is shown and not retried', () {
    fakeAsync((fa) {
      final calls = <String>[];
      final api = _Gateway();
      final c = _flaky(api, _flakyCrm(0, calls));
      c.read(tradingSessionProvider.notifier).openOwn('9999'); // CRM answers 404
      fa.elapse(const Duration(milliseconds: 200));
      final s = c.read(tradingSessionProvider);
      expect(s.error, isNotNull);
      expect(s.reconnecting, isFalse);
      fa.elapse(const Duration(minutes: 1));
      fa.elapse(const Duration(milliseconds: 200));
      expect(calls, hasLength(1));
      c.dispose();
    });
  });
}
