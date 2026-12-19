import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:burjex_portal/widgets/candle_chart.dart';

// Every bar the same: open 1.1000, high 1.1010, low 1.0990, close 1.1004.
List<Candle> bars(int n) {
  const end = 1700000000 ~/ 300 * 300;
  return [for (var i = n - 1; i >= 0; i--) Candle(t: end - i * 300, o: 1.1000, h: 1.1010, l: 1.0990, c: 1.1004, v: 1)];
}

void main() {
  testWidgets('magnet: a point placed near a bar high / low lands exactly on it, elsewhere stays free', (t) async {
    t.view
      ..physicalSize = const Size(420, 700)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final got = <double>[];
    await t.pumpWidget(MaterialApp(
      theme: AppTheme.dark(Branding.fallback, fontFamily: kClientFontFamily),
      home: Scaffold(
        body: SizedBox(
          width: 420,
          height: 700,
          child: CandleChart(
            candles: bars(40),
            digits: 5,
            tf: Timeframe.m5,
            activeTool: DrawingType.horizontalLine,
            onAnchor: (a) => got.add(a.price),
          ),
        ),
      ),
    ));
    await t.pump();
    // Tap down the middle of the plot, 3 px apart, from top to bottom.
    for (var y = 40.0; y < 640; y += 3) {
      await t.tapAt(Offset(200, y));
      await t.pump(const Duration(milliseconds: 400)); // past the double-tap window
    }
    expect(got, isNotEmpty);
    final onHigh = got.where((p) => p == 1.1010).length;
    final onLow = got.where((p) => p == 1.0990).length;
    final free = got.where((p) => p != 1.1010 && p != 1.0990 && p != 1.1000 && p != 1.1004).length;
    expect(onHigh, greaterThanOrEqualTo(3), reason: 'taps within the magnet band snap onto the high');
    expect(onLow, greaterThanOrEqualTo(3), reason: 'and onto the low');
    expect(free, greaterThan(onHigh + onLow), reason: 'away from the bar the price stays where the finger is');
  });
}
