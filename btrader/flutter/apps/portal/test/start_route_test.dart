import 'package:burjex_portal/state/start_route.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<String> _startFor(WidgetTester t, TargetPlatform platform, double width) async {
  debugDefaultTargetPlatformOverride = platform;
  t.view.physicalSize = Size(width, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late String route;
  await t.pumpWidget(Builder(builder: (context) {
    route = startRouteFor(context);
    return const SizedBox();
  }));
  debugDefaultTargetPlatformOverride = null;
  return route;
}

void main() {
  test('the phone app opens on Quotes once signed in', () {
    expect(kAppStartRoute, '/quotes');
  });

  testWidgets('the desktop app opens on the Trading Terminal on a laptop-size window', (t) async {
    expect(await _startFor(t, TargetPlatform.windows, 1280), '/terminal');
    expect(await _startFor(t, TargetPlatform.macOS, 1024), '/terminal');
  });

  testWidgets('the Windows / Mac app is the terminal only, even in a narrow window', (t) async {
    expect(await _startFor(t, TargetPlatform.windows, 900), '/terminal');
    expect(await _startFor(t, TargetPlatform.macOS, 900), '/terminal');
  });

  testWidgets('phones keep the normal start page', (t) async {
    expect(await _startFor(t, TargetPlatform.android, 1280), '/quotes');
    expect(await _startFor(t, TargetPlatform.iOS, 1366), '/quotes');
  });
}
