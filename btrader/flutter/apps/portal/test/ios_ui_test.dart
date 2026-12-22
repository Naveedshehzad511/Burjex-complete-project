import 'package:burjex_portal/widgets/ios_ui.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<BuildContext> _host(WidgetTester t) async {
  late BuildContext ctx;
  await t.pumpWidget(MaterialApp(
    home: Scaffold(body: Builder(builder: (c) {
      ctx = c;
      return const SizedBox.expand();
    })),
  ));
  return ctx;
}

/// Runs [body] as on iPhone; the platform is put back before the test ends (Flutter checks it).
void iosTest(String name, Future<void> Function(WidgetTester) body) => testWidgets(name, (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await body(t);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

void main() {
  group('iPhone', () {

    iosTest('action sheet: an action runs once, Cancel runs nothing', (t) async {
      final ctx = await _host(t);
      var a = 0, b = 0;
      showIosActionSheet(ctx, title: 'LTCUSD', actions: [
        IosSheetAction('Chart', () => a++),
        IosSheetAction('Hide Symbol', () => b++, destructive: true),
      ]);
      await t.pumpAndSettle();
      expect(find.byType(CupertinoActionSheet), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect((a, b), (0, 0));

      showIosActionSheet(ctx, title: 'LTCUSD', actions: [
        IosSheetAction('Chart', () => a++),
        IosSheetAction('Hide Symbol', () => b++, destructive: true),
      ]);
      await t.pumpAndSettle();
      await t.tap(find.text('Chart'));
      await t.pumpAndSettle();
      expect((a, b), (1, 0));
      expect(find.byType(CupertinoActionSheet), findsNothing);
    });

    iosTest('confirm: only the action button says yes', (t) async {
      final ctx = await _host(t);
      final f1 = showIosConfirm(ctx, title: 'Close All Positions?', confirm: 'Close All', destructive: true);
      await t.pumpAndSettle();
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(await f1, isFalse);

      final f2 = showIosConfirm(ctx, title: 'Close All Positions?', confirm: 'Close All', destructive: true);
      await t.pumpAndSettle();
      await t.tap(find.text('Close All'));
      await t.pumpAndSettle();
      expect(await f2, isTrue);
    });

    iosTest('notice is a top banner that goes by itself', (t) async {
      final ctx = await _host(t);
      Notice.of(ctx).show('Price Alert Set', subtitle: 'LTCUSD Bid ≥ 42.50', kind: NoticeKind.alert);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('ios-banner')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      await t.pump(const Duration(seconds: 4));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('ios-banner')), findsNothing);
    });

    iosTest('pull-down returns the picked row', (t) async {
      late BuildContext anchor;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: Builder(builder: (c) {
        anchor = c;
        return const Text('btn');
      })))));
      final f = showIosPullDown<int>(anchor, const [IosMenuItem(1, 'Order'), IosMenuItem(2, 'Time', checked: true)]);
      await t.pumpAndSettle();
      await t.tap(find.text('Order'));
      await t.pumpAndSettle();
      expect(await f, 1);
    });

    iosTest('date range: Done gives the range, Cancel gives null', (t) async {
      final ctx = await _host(t);
      final init = DateTimeRange(start: DateTime(2026, 12, 1), end: DateTime(2026, 12, 20));
      final f1 = showIosDateRange(ctx, first: DateTime(2016), last: DateTime(2026, 12, 22), initial: init);
      await t.pumpAndSettle();
      expect(find.byType(CupertinoDatePicker), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('ios-range-done')));
      await t.pumpAndSettle();
      expect(await f1, init);

      final f2 = showIosDateRange(ctx, first: DateTime(2016), last: DateTime(2026, 12, 22), initial: init);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('ios-range-cancel')));
      await t.pumpAndSettle();
      expect(await f2, isNull);
    });

    iosTest('swipe row: swipe left shows the buttons, a button runs once', (t) async {
      var hidden = 0;
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: IosSwipeRow(
            actions: [IosSwipeAction('Hide', kIosRed, () => hidden++, key: const ValueKey('hide'))],
            child: const SizedBox(height: 60, child: Center(child: Text('LTCUSD'))),
          ),
        ),
      ));
      await t.drag(find.text('LTCUSD'), const Offset(-200, 0));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('hide')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('hide')));
      await t.pumpAndSettle();
      expect(hidden, 1);
      expect(find.byKey(const ValueKey('hide')), findsNothing);
    });
  });

  testWidgets('Android / web: the same helpers keep the Material widgets', (t) async {
    final ctx = await _host(t);
    Notice.of(ctx).show('Saved');
    await t.pump();
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.byKey(const ValueKey('ios-banner')), findsNothing);

    var a = 0;
    showIosActionSheet(ctx, title: 'LTCUSD', actions: [IosSheetAction('Chart', () => a++)]);
    await t.pumpAndSettle();
    expect(find.byType(CupertinoActionSheet), findsNothing);
    expect(find.byType(ListTile), findsWidgets);
    await t.tap(find.text('Chart'));
    await t.pumpAndSettle();
    expect(a, 1);
  });
}
