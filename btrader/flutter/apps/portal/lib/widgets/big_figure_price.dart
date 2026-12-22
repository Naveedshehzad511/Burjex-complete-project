import 'package:flutter/material.dart';
import 'package:btrader_core/btrader_core.dart';

/// MT5-style price: the bulk normal-size, the two pip digits enlarged, and the
/// fractional-pip digit as a small superscript — all in one color.
class BigFigurePrice extends StatelessWidget {
  const BigFigurePrice({
    super.key,
    required this.value,
    required this.digits,
    required this.color,
    this.baseSize = 15,
    this.fontFamily,
    this.weight = FontWeight.w600,
    this.bigWeight = FontWeight.w700,
    this.raisedSup = false,
  });
  final FontWeight weight, bigWeight;

  /// MT5 iOS: the last digit as a true superscript, its top level with the big digits' top.
  final bool raisedSup;
  final double value;
  final int digits;
  final Color color;
  final double baseSize;

  /// Null: the platform's default font (as before).
  final String? fontFamily;

  @override
  Widget build(BuildContext context) {
    final f = mt5Price(value, digits);
    final base = TextStyle(
      fontFamily: fontFamily,
      color: color,
      fontWeight: weight,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return RichText(
      text: TextSpan(
        style: base.copyWith(fontSize: baseSize),
        children: [
          TextSpan(text: f.normal),
          TextSpan(text: f.big, style: base.copyWith(fontSize: baseSize * 1.6, fontWeight: bigWeight)),
          if (f.sup.isNotEmpty && raisedSup)
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: Transform.translate(
                // Lift it by the big digits' cap height less its own: 0.71 em of each.
                offset: Offset(0, -baseSize * (1.6 - 0.8) * 0.71),
                child: Text(f.sup, style: base.copyWith(fontSize: baseSize * 0.8)),
              ),
            )
          else if (f.sup.isNotEmpty)
            WidgetSpan(
              alignment: PlaceholderAlignment.top,
              child: Transform.translate(
                offset: Offset(0, baseSize * 0.05),
                child: Text(f.sup, style: base.copyWith(fontSize: baseSize * 0.8)),
              ),
            ),
        ],
      ),
    );
  }
}
