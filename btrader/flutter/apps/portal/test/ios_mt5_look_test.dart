import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/screens/trade_screen.dart';
import 'package:burjex_portal/widgets/ios_glass.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// iPhone only: the Trade tab in MT5 iOS's layout. Android keeps its own (covered by the other Trade tests).
class _Api extends ApiClient {
  _Api(this.withPosition) : super(AuthStore());
  final bool withPosition;

  @override
  Future<dynamic> get(String path, {Map<String, dynamic>? query}) async {
    if (path == '/accounts/me') {
      return [
        {'id': 'A1', 'login': '500001', 'type': 'LIVE', 'status': 'ACTIVE', 'currency': 'USD', 'leverage': 100, 'balance': 1000, 'equity': 1000, 'margin': 50, 'freeMargin': 950, 'marginLevel': 0, 'floatingPL': 0}
      ];
    }
    if (path == '/positions') {
      return withPosition
          ? [
              {'id': 'p1', 'accountId': 'A1', 'side': 'BUY', 'volume': 0.2, 'openPrice': 46371.89, 'profit': 13.13, 'symbol': {'symbol': 'BTCUSD', 'digits': 2}, 'openedAt': DateTime.now().toIso8601String()}
            ]
          : <dynamic>[];
    }
    if (path == '/orders') {
      return [
        {'id': 'o1', 'accountId': 'A1', 'side': 'BUY', 'type': 'LIMIT', 'status': 'PENDING', 'volume': 0.2, 'price': 46371.89, 'symbol': {'symbol': 'BTCUSD', 'digits': 2}, 'createdAt': DateTime.now().toIso8601String()}
      ];
    }
    return <dynamic>[];
  }
}

Future<void> _open(WidgetTester t, {required bool withPosition}) async {
  SharedPreferences.setMockInitialValues({});
  t.view.physicalSize = const Size(393, 852);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final c = ProviderContainer(overrides: [
    apiClientProvider.overrideWithValue(_Api(withPosition)),
    marketSocketProvider.overrideWith((_) => null),
    openPositionsTickProvider.overrideWith((_) => const Stream<int>.empty()),
    symbolsProvider.overrideWith((_) async => const <TradeSymbol>[]),
  ]);
  addTearDown(c.dispose);
  await t.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: MaterialApp(theme: AppTheme.light(Branding.fallback), home: const TradeScreen()),
  ));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  test('lot sizes: two decimals off iPhone, trailing zeros dropped on iPhone', () {
    expect(lotText(0.2), '0.20');
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      expect(lotText(0.2), '0.2');
      expect(lotText(1), '1');
      expect(lotText(0.05), '0.05');
      expect(lotText(10.5), '10.5');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('MT5 wording on iPhone only', () {
    expect(iosText('Close Position', 'Close trade'), 'Close trade');
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      expect(iosText('Close Position', 'Close trade'), 'Close Position');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('iPhone, pending order only: currency title, three rows, no Positions bar, MT5 order row', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await _open(t, withPosition: false);
      expect(find.text('USD'), findsOneWidget);
      expect(find.text('Balance:'), findsOneWidget);
      expect(find.text('Free Margin:'), findsOneWidget);
      expect(find.text('Margin:'), findsNothing);
      expect(find.text('Positions'), findsNothing);
      expect(find.text('No open positions.'), findsNothing);
      expect(find.text('Orders'), findsOneWidget);
      expect(find.text('0.2 / 0 at 46371.89'), findsOneWidget);
      expect(find.text('placed'), findsOneWidget);
      // + opens the accounts menu (Android's ☰), the card opens a new order.
      expect(find.byKey(const ValueKey('trade-account-menu')), findsOneWidget);
      expect(find.byKey(const ValueKey('trade-new-order')), findsOneWidget);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('iPhone, with an open trade: margin rows and the Positions bar come back', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await _open(t, withPosition: true);
      expect(find.text('Margin:'), findsOneWidget);
      expect(find.text('Margin Level (%):'), findsOneWidget);
      expect(find.text('Positions'), findsOneWidget);
      expect(find.textContaining('buy 0.2'), findsWidgets);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
