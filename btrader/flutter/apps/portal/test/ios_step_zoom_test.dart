import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/widgets/candle_chart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chart_history_scroll_test.dart' show bars;

// iPhone: pinch zoom moves through MT5 iOS's nine fixed candle spacings, one step per 12% spread / pinch, with a light haptic tap on every step.

Widget _host(Widget chart) => MaterialApp(
      theme: AppTheme.dark(Branding.fallback),
      home: Scaffold(body: Align(alignment: Alignment.topLeft, child: SizedBox(width: 420, height: 600, child: chart))),
    );

Future<void> _pinch(WidgetTester t, double from, double to) async {
  const c = Offset(200, 300);
  final a = await t.startGesture(c - Offset(from / 2, 0), pointer: 1);
  final b = await t.startGesture(c + Offset(from / 2, 0), pointer: 2);
  await t.pump();
  const n = 40;
  for (var i = 1; i <= n; i++) {
    final d = from + (to - from) * i / n;
    await a.moveTo(c - Offset(d / 2, 0));
    await b.moveTo(c + Offset(d / 2, 0));
    await t.pump(const Duration(milliseconds: 16));
  }
  await a.up();
  await b.up();
  await t.pump(const Duration(seconds: 1));
}

void main() {
  test('nine steps, closer in the middle', () {
    expect(kIosZoomSlots.length, 9);
    final ratios = [for (var i = 1; i < kIosZoomSlots.length; i++) kIosZoomSlots[i] / kIosZoomSlots[i - 1]];
    expect(ratios.first, 2);
    expect(ratios.last, 2);
    expect(ratios.sublist(2, 6).every((r) => r < 2), isTrue);
    expect(iosZoomIndexFor(4.4), 3);
    expect(iosZoomIndexFor(100), 8);
  });

  testWidgets('iPhone: the chart sits on a step and a pinch moves whole steps', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final vp = ValueNotifier<({double offset, double slot})>((offset: 0, slot: 1));
    await t.pumpWidget(_host(CandleChart(candles: bars(2000), digits: 5, tf: Timeframe.m5, viewKey: 'z', debugViewport: vp)));
    await t.pump();
    await t.pump();
    int step() {
      final i = iosZoomIndexFor(vp.value.slot);
      // Within 5%: the price axis width (and so the plot width) can shift slightly after the step is set.
      expect(vp.value.slot, closeTo(kIosZoomSlots[i], kIosZoomSlots[i] * 0.05), reason: 'on a step, slot ${vp.value.slot}');
      return i;
    }

    var haptics = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'HapticFeedback.vibrate') haptics++;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final start = step();
    await _pinch(t, 100, 140); // a short 40% spread already takes steps
    final zin = step();
    expect(zin, greaterThan(start), reason: 'a short spread is enough');
    expect(zin - start, lessThanOrEqualTo(3), reason: 'one step per 12%, not a free zoom');
    expect(haptics, zin - start, reason: 'one light haptic per step');
    expect(vp.value.offset, closeTo(0, 0.01), reason: 'the zoom keeps the newest bar at the right edge: no sideways slide');
    await _pinch(t, 140, 100); // pinch: back out by whole steps
    expect(step(), lessThan(zin));
    for (var i = 0; i < 6; i++) {
      await _pinch(t, 300, 60);
    }
    expect(step(), 0, reason: 'stops at full zoom out');
    for (var i = 0; i < 8; i++) {
      await _pinch(t, 60, 300);
    }
    expect(step(), 8, reason: 'stops at full zoom in');
    debugDefaultTargetPlatformOverride = null;
  });
}
