import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/widgets/trailing_stop_sheet.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends ApiClient {
  _Api({this.fail}) : super(AuthStore());
  final String? fail;
  final patches = <(String, Map<String, dynamic>)>[];

  @override
  Future<dynamic> patch(String path, [dynamic body]) async {
    patches.add((path, Map<String, dynamic>.from(body as Map)));
    if (fail != null) {
      throw DioException(
        requestOptions: RequestOptions(path: path),
        response: Response(requestOptions: RequestOptions(path: path), statusCode: 400, data: {'message': fail}),
      );
    }
    return {'ok': true};
  }
}

Position _pos({int? tr, int? be}) => Position.fromJson({
      'id': 'P1',
      'accountId': 'A1',
      'side': 'BUY',
      'volume': 0.5,
      'openPrice': 1.1,
      'slPrice': 1.095,
      'symbol': {'symbol': 'EURUSD', 'digits': 5},
      'openedAt': '2026-12-01T10:00:00Z',
      if (tr != null) 'trailingPoints': tr,
      if (be != null) 'breakEvenPoints': be,
    });

Future<_Api> _pump(WidgetTester t, Position p, {String? fail, void Function()? saved}) async {
  final api = _Api(fail: fail);
  await t.pumpWidget(ProviderScope(
    overrides: [apiClientProvider.overrideWithValue(api)],
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () => showTrailingStopSheet(c, p, digits: 5, onSaved: () async => saved?.call()),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await t.tap(find.text('open'));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  return api;
}

void main() {
  test('model and summary', () {
    expect(trailingSummary(_pos()), 'Off');
    expect(trailingSummary(_pos(tr: 200, be: 100)), 'Trailing 200 pts · Break-even 100 pts');
    expect(_pos(tr: 0).trailingPoints, isNull);
    expect(_pos(tr: 150).copyWith(profit: 3).trailingPoints, 150);
  });

  testWidgets('switch on trailing and save sends points; break-even stays off', (t) async {
    var saved = 0;
    final api = await _pump(t, _pos(), saved: () => saved++);
    expect(find.byKey(const Key('trailing-points')), findsNothing);
    await t.tap(find.byKey(const Key('trailing-switch')));
    await t.pump();
    await t.enterText(find.byKey(const Key('trailing-points')), '250');
    await t.pump();
    expect(find.text('= 0.00250'), findsOneWidget);
    await t.tap(find.byKey(const Key('trailing-save')));
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(api.patches.single.$1, '/positions/P1/trailing');
    expect(api.patches.single.$2, {'trailingPoints': 250, 'breakEvenPoints': null});
    expect(saved, 1);
    expect(find.byKey(const Key('trailing-sheet')), findsNothing);
  });

  testWidgets('too small a distance is refused before sending', (t) async {
    final api = await _pump(t, _pos());
    await t.tap(find.byKey(const Key('breakeven-switch')));
    await t.pump();
    await t.enterText(find.byKey(const Key('breakeven-points')), '5');
    await t.tap(find.byKey(const Key('trailing-save')));
    await t.pump();
    expect(find.text('Break-even: at least 10 points'), findsOneWidget);
    expect(api.patches, isEmpty);
  });

  testWidgets('existing settings start on; switching both off clears them', (t) async {
    final api = await _pump(t, _pos(tr: 200, be: 100));
    expect(find.byKey(const Key('trailing-points')), findsOneWidget);
    expect(find.byKey(const Key('breakeven-points')), findsOneWidget);
    await t.tap(find.byKey(const Key('trailing-switch')));
    await t.tap(find.byKey(const Key('breakeven-switch')));
    await t.pump();
    await t.tap(find.byKey(const Key('trailing-save')));
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(api.patches.single.$2, {'trailingPoints': null, 'breakEvenPoints': null});
  });

  testWidgets('a server refusal is shown and the sheet stays open', (t) async {
    await _pump(t, _pos(be: 100), fail: 'market closed');
    await t.tap(find.byKey(const Key('trailing-save')));
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('market closed'), findsOneWidget);
    expect(find.byKey(const Key('trailing-sheet')), findsOneWidget);
  });
}
