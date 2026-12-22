import 'package:btrader_core/btrader_core.dart';
import 'package:flutter_test/flutter_test.dart';

Candle _k(int i, double v) => Candle(t: i * 60, o: 1, h: 1, l: 1, c: 1, v: v);

void main() {
  test('Volume is MT5 Volumes: thin bars by default, an up and a down colour', () {
    final cfg = IndicatorConfig.defaults(IndicatorType.volume, 'v1');
    expect(cfg.colors, [0xFF26A69A, 0xFFEF5350]);
    expect(cfg.summary, 'Volumes');
    final ind = computeIndicator(cfg, [_k(0, 10), _k(1, 20), _k(2, 5)]);
    expect(ind.volumeBars, isTrue);
    expect(ind.lines.first.values, [10, 20, 5]);
    expect(ind.lines.first.width, 1);
    expect(ind.lines.first.colorArgb, 0xFF26A69A);
    expect(ind.lines[1].colorArgb, 0xFFEF5350);
    expect(ind.lines[1].values, [null, null, null]);
    expect(ind.allValues.toList(), [10, 20, 5]);
  });

  test('the Width setting makes the bars thicker', () {
    final cfg = IndicatorConfig.defaults(IndicatorType.volume, 'v1').copyWith(params: {'width': 3});
    expect(computeIndicator(cfg, [_k(0, 1)]).lines.first.width, 3);
    expect(IndicatorType.volume.paramFields.single.key, 'width');
  });

  test('a Volume saved with the old single grey colour gets MT5 green / red; other saved colours are kept', () {
    final old = IndicatorConfig.fromJson({'id': 'v1', 'type': 'volume', 'params': <String, dynamic>{}, 'colors': [0xFF78909C]});
    expect(old.colors, [0xFF26A69A, 0xFFEF5350]);
    expect(computeIndicator(old, [_k(0, 1)]).lines.first.width, 1);
    final custom = IndicatorConfig.fromJson({'id': 'v2', 'type': 'volume', 'params': {'width': 2}, 'colors': [1, 2]});
    expect(custom.colors, [1, 2]);
  });
}
