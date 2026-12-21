import 'package:btrader_core/btrader_core.dart';
import 'package:burjex_portal/widgets/candle_chart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chart_history_scroll_test.dart' show bars;

// iPhone: pinch zoom follows the fingers smoothly (no big jumps that shake the chart), within MT5's limits.

Widget _host(Widget chart) => MaterialApp(
      theme: AppTheme.dark(Branding.fallback),
      home: Scaffold(body: Align(alignment: Alignment.topLeft, child: SizedBox(width: 420, height: 600, child: chart))),
    );

/// Pinches from [from] to [to] px finger spread; returns the candle spacing after every frame.
Future<List<double>> _pinch(WidgetTester t, ValueNotifier<({double offset, double slot})> vp, double from, double to) async {
  const c = Offset(200, 300);
  final a = await t.startGesture(c - Offset(from / 2, 0), pointer: 1);
  final b = await t.startGesture(c + Offset(from / 2, 0), pointer: 2);
  await t.pump();
  final seen = <double>[vp.value.slot];
  const n = 40;
  for (var i = 1; i <= n; i++) {
    final d = from + (to - from) * i / n;
    await a.moveTo(c - Offset(d / 2, 0));
    await b.moveTo(c + Offset(d / 2, 0));
    await t.pump(const Duration(milliseconds: 16));
    seen.add(vp.value.slot);
  }
  await a.up();
  await b.up();
  await t.pump(const Duration(seconds: 1));
  return seen;
}

void main() {
  testWidgets('iPhone: pinch zoom is smooth, with no jumps, and stops at the limits', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final vp = ValueNotifier<({double offset, double slot})>((offset: 0, slot: 1));
    await t.pumpWidget(_host(CandleChart(candles: bars(2000), digits: 5, tf: Timeframe.m5, viewKey: 'z', debugViewport: vp)));
    await t.pump();
    await t.pump();

    final start = vp.value.slot;
    final zin = await _pinch(t, vp, 100, 200); // spread: zoom in
    expect(vp.value.slot, greaterThan(start * 1.3), reason: 'zoomed in');
    for (var i = 1; i < zin.length; i++) {
      expect(zin[i] / zin[i - 1], lessThan(1.15), reason: 'frame $i jumped ${zin[i - 1]} -> ${zin[i]}');
    }
    final mid = vp.value.slot;
    final zout = await _pinch(t, vp, 200, 100); // pinch: zoom out
    expect(vp.value.slot, lessThan(mid), reason: 'zoomed out');
    for (var i = 1; i < zout.length; i++) {
      expect(zout[i - 1] / zout[i], lessThan(1.15), reason: 'frame $i jumped ${zout[i - 1]} -> ${zout[i]}');
    }
    for (var i = 0; i < 8; i++) {
      await _pinch(t, vp, 60, 300);
    }
    expect(vp.value.slot, closeTo(kIosMaxSlotPx, kIosMaxSlotPx * 0.05), reason: 'stops at full zoom in');
    for (var i = 0; i < 10; i++) {
      await _pinch(t, vp, 300, 60);
    }
    expect(vp.value.slot, lessThan(1.2), reason: 'zooms all the way out');
    debugDefaultTargetPlatformOverride = null;
  });
}
