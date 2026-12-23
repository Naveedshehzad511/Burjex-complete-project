import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:btrader_core/btrader_core.dart';

/// iPhone / iPad "Liquid Glass" look, drawn by Flutter.
///
/// Only the iOS app uses it. Android and the website never do: every widget here returns the
/// plain child there, and callers keep their current widgets ([iosGlass] is false).
///
/// This is Flutter-drawn glass (blur + translucent fill + light edge), not Apple's native
/// Liquid Glass. Everything glass goes through [GlassSurface] / [showGlassMenu] and the values
/// in [GlassTheme], so native iOS 26 glass can later replace them in one place.
/// Tests switch it with `debugDefaultTargetPlatformOverride`.
bool get iosGlass => appIsIos;

/// Home's white cards on iPhone: the soft, two-layer iOS shadow (a wide light glow plus a tight contact
/// shadow). Android and the website keep the faint single shadow they had.
List<BoxShadow> get homeCardShadow => iosGlass
    ? const [
        BoxShadow(color: Color(0x12000000), blurRadius: 18, offset: Offset(0, 6)),
        BoxShadow(color: Color(0x0A000000), blurRadius: 3, offset: Offset(0, 1)),
      ]
    : const [BoxShadow(color: Color(0x0D000000), blurRadius: 6, offset: Offset(0, 1))];

/// iPhone Home in light mode: "liquid glass" cards over a soft tinted background (as WhatsApp on iOS 26).
/// Home wraps its page in [HomeGlass]; the cards inside ask [HomeGlass.on] and draw [homeGlassDecoration].
/// Dark mode, Increase Contrast, Android and the website keep the solid white cards.
class HomeGlass extends InheritedWidget {
  const HomeGlass({super.key, required super.child});

  static bool on(BuildContext c) =>
      iosGlass &&
      c.dependOnInheritedWidgetOfExactType<HomeGlass>() != null &&
      Theme.of(c).brightness == Brightness.light &&
      !(MediaQuery.maybeHighContrastOf(c) ?? false);

  @override
  bool updateShouldNotify(HomeGlass oldWidget) => false;
}

/// A glass card: translucent white, brighter at the top-left (the shine), a bright edge and a soft blue-grey
/// shadow. No live blur (a list of blurred cards is costly while scrolling); the background behind is
/// already soft, so the see-through tint reads as glass.
BoxDecoration homeGlassDecoration(double radius) => BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Colors.white.withValues(alpha: 0.82), Colors.white.withValues(alpha: 0.54), Colors.white.withValues(alpha: 0.40)],
        stops: const [0, 0.45, 1],
      ),
      border: Border.all(color: Colors.white.withValues(alpha: 0.95), width: 1),
      boxShadow: const [
        BoxShadow(color: Color(0x1A2B3C6E), blurRadius: 24, offset: Offset(0, 8)),
        BoxShadow(color: Color(0x0A000000), blurRadius: 2, offset: Offset(0, 1)),
      ],
    );

/// A Home card's box: glass under [HomeGlass] (iPhone, light), else the solid surface with [homeCardShadow].
BoxDecoration homeCardDecoration(BuildContext c, {double radius = 20}) => HomeGlass.on(c)
    ? homeGlassDecoration(radius)
    : BoxDecoration(color: Theme.of(c).colorScheme.surface, borderRadius: BorderRadius.circular(radius), boxShadow: homeCardShadow);

/// The soft background behind Home's glass cards: a pale blue-lilac-mint wash with two blurred colour glows.
/// Fixed to the screen (the cards scroll over it).
class HomeGlassBackground extends StatelessWidget {
  const HomeGlassBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!HomeGlass.on(context)) return child;
    Widget glow(Color c, double size) => IgnorePointer(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [c, c.withValues(alpha: 0)])),
          ),
        );
    return Stack(children: [
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(-0.6, -1),
              end: Alignment(0.6, 1),
              colors: [Color(0xFFE8EFFF), Color(0xFFF3ECFF), Color(0xFFE3F4EC)],
            ),
          ),
        ),
      ),
      Positioned(left: -170, top: 220, child: glow(const Color(0xFF8FAAFF).withValues(alpha: 0.75), 480)),
      Positioned(right: -150, bottom: 60, child: glow(const Color(0xFFFFB994).withValues(alpha: 0.65), 460)),
      Positioned.fill(child: child),
    ]);
  }
}

/// iOS shadow for a small round / pill control (header buttons, Real / Demo switch, "+ Open Account").
const List<BoxShadow> kIosControlShadow = [
  BoxShadow(color: Color(0x14000000), blurRadius: 10, offset: Offset(0, 3)),
  BoxShadow(color: Color(0x0A000000), blurRadius: 2, offset: Offset(0, 0.5)),
];

/// A coloured iOS shadow under a filled [c] button or card: the colour glows softly beneath it.
List<BoxShadow> iosTintShadow(Color c, {double strength = 0.35, double blur = 12, double y = 5}) =>
    [BoxShadow(color: c.withValues(alpha: strength), blurRadius: blur, offset: Offset(0, y))];

/// iPhone wording: [ios] is MT5's term / capitalisation, shown on iPhone only; Android and the website keep [other].
String iosText(String ios, String other) => iosGlass ? ios : other;

/// Lot size as shown on screen: MT5 iOS drops trailing zeros ("0.2", "1"); Android and web keep two decimals.
String lotText(double v) {
  final t = v.toStringAsFixed(2);
  if (!iosGlass || !t.contains('.')) return t;
  return t.replaceFirst(RegExp(r'\.?0+$'), '');
}

/// Apple's system red (iOS light / dark). The iPhone app uses it for every red: Sell, loss, down ticks, SL,
/// falling candles, the one-click blink and destructive actions. Android and the website keep their own red.
const Color kIosSystemRed = Color(0xFFFF3B30);
const Color kIosSystemRedDark = Color(0xFFFF453A);

/// All glass look values in one place (never in screens).
class GlassTheme {
  static const double blur = 22;
  static const double barRadius = 30;
  static const double menuRadius = 26;
  static const double buttonRadius = 22;

  /// Fill over the blurred content: light enough to see through, strong enough to read.
  static Color fill(BuildContext c) =>
      _dark(c) ? const Color(0xFF1C1F26).withValues(alpha: 0.62) : Colors.white.withValues(alpha: 0.66);

  /// The glass "edge light".
  static Color edge(BuildContext c) =>
      _dark(c) ? Colors.white.withValues(alpha: 0.14) : Colors.white.withValues(alpha: 0.85);

  /// Pill buttons inside a glass menu (MT5's grey capsules).
  static Color pill(BuildContext c) =>
      _dark(c) ? Colors.white.withValues(alpha: 0.10) : Colors.black.withValues(alpha: 0.07);

  static List<BoxShadow> shadow(BuildContext c) => [
        BoxShadow(color: Colors.black.withValues(alpha: _dark(c) ? 0.45 : 0.12), blurRadius: 24, offset: const Offset(0, 8)),
      ];

  static bool _dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
}

/// A glass panel: the content behind it is blurred and tinted, with a light edge and soft shadow.
/// With Increase Contrast on (or off iOS) it is the plain solid surface.
class GlassSurface extends StatelessWidget {
  const GlassSurface({super.key, required this.child, this.radius = GlassTheme.barRadius, this.padding, this.shadow = true});

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final solid = MediaQuery.maybeHighContrastOf(context) ?? false;
    final box = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: solid ? Theme.of(context).colorScheme.surface : GlassTheme.fill(context),
        borderRadius: r,
        border: Border.all(color: solid ? Theme.of(context).dividerColor : GlassTheme.edge(context), width: 0.8),
      ),
      child: child,
    );
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: r, boxShadow: shadow ? GlassTheme.shadow(context) : null),
      child: ClipRRect(
        borderRadius: r,
        child: solid ? box : BackdropFilter(filter: ImageFilter.blur(sigmaX: GlassTheme.blur, sigmaY: GlassTheme.blur), child: box),
      ),
    );
  }
}

/// One choice in a [showGlassMenu].
class GlassMenuAction {
  const GlassMenuAction(this.label, this.onTap, {this.destructive = false, this.key});
  final String label;
  final VoidCallback onTap;
  final bool destructive;
  final Key? key;
}

/// MT5 iOS-style centred popup: a title, one capsule button per action, and (optionally) Cancel.
/// Tapping outside or Cancel just closes it. An action closes the popup first, then runs.
Future<void> showGlassMenu(
  BuildContext context, {
  String? title,
  required List<GlassMenuAction> actions,
  bool cancel = true,
  Color? destructiveColor,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: 0.18),
    transitionDuration: const Duration(milliseconds: 180),
    transitionBuilder: (_, a, __, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(scale: Tween(begin: 0.94, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)), child: child),
    ),
    pageBuilder: (ctx, _, __) {
      final cs = Theme.of(ctx).colorScheme;
      final red = destructiveColor ?? kIosSystemRed;
      Widget pill(String label, VoidCallback onTap, {Color? color, Key? key, FontWeight weight = FontWeight.w600}) => Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Material(
              color: GlassTheme.pill(ctx),
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: key,
                onTap: onTap,
                child: SizedBox(
                  height: 50,
                  width: double.infinity,
                  child: Center(child: Text(label, style: TextStyle(fontSize: 17, fontWeight: weight, color: color ?? cs.onSurface))),
                ),
              ),
            ),
          );
      return SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 36),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Material(
                type: MaterialType.transparency,
                child: GlassSurface(
                  radius: GlassTheme.menuRadius,
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (title != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: cs.onSurface)),
                      ),
                    for (final a in actions)
                      pill(a.label, () {
                        Navigator.of(ctx).pop();
                        a.onTap();
                      }, color: a.destructive ? red : null, key: a.key),
                    if (cancel) pill('Cancel', () => Navigator.of(ctx).pop(), key: const ValueKey('glass-cancel')),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// The iOS bottom tab bar: a floating glass capsule (MT5 / iOS 26 style) with the same tabs.
///
/// As in MT5 iOS, a finger can slide along the bar: the highlight follows it (a light tick on each tab it
/// crosses) and the tab under the finger opens when it lifts. A plain tap still opens a tab at once.
class GlassTabBar extends StatefulWidget {
  const GlassTabBar({super.key, required this.items, required this.selectedIndex, required this.onSelect});

  /// (icon, selected icon, label) per tab, in order.
  final List<(IconData, IconData, String)> items;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  State<GlassTabBar> createState() => _GlassTabBarState();
}

class _GlassTabBarState extends State<GlassTabBar> {
  /// The tab under a sliding finger, or null when no slide is in progress.
  int? _drag;
  double _width = 0;

  int _indexAt(double x) => (x / (_width / widget.items.length)).floor().clamp(0, widget.items.length - 1);

  void _slideTo(double x) {
    final i = _indexAt(x);
    if (i == _drag) return;
    if (_drag != null) HapticFeedback.selectionClick();
    setState(() => _drag = i);
  }

  void _release() {
    final i = _drag;
    setState(() => _drag = null);
    if (i != null && i != widget.selectedIndex) widget.onSelect(i);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final light = Theme.of(context).brightness == Brightness.light;
    final sel = light ? const Color(0xFF006BEF) : const Color(0xFF3D8BFF);
    final ink = light ? Colors.black : cs.onSurface;
    final items = widget.items;
    final shown = _drag ?? widget.selectedIndex; // the highlighted tab
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
        child: GlassSurface(
          padding: const EdgeInsets.all(4),
          child: SizedBox(
            height: 54, // MT5 iOS: taller bar for the larger icons
            child: LayoutBuilder(builder: (context, box) {
              _width = box.maxWidth;
              final w = box.maxWidth / items.length;
              return GestureDetector(
                key: const ValueKey('glass-tab-bar'),
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (d) {
                  setState(() => _drag = _indexAt(d.localPosition.dx));
                  HapticFeedback.selectionClick();
                },
                onHorizontalDragUpdate: (d) => _slideTo(d.localPosition.dx),
                onHorizontalDragEnd: (_) => _release(),
                onHorizontalDragCancel: () => setState(() => _drag = null),
                child: Stack(children: [
                  // The highlight slides from tab to tab; a little larger while a finger drags it.
                  AnimatedPositioned(
                    duration: Duration(milliseconds: _drag == null ? 240 : 140),
                    curve: Curves.easeOutCubic,
                    left: shown * w,
                    top: 0,
                    bottom: 0,
                    width: w,
                    child: AnimatedScale(
                      duration: const Duration(milliseconds: 160),
                      scale: _drag == null ? 1 : 1.06,
                      child: DecoratedBox(
                        key: const ValueKey('glass-tab-pill'),
                        decoration: BoxDecoration(
                          color: GlassTheme.pill(context),
                          borderRadius: BorderRadius.circular(GlassTheme.barRadius),
                        ),
                      ),
                    ),
                  ),
                  Row(children: [
                    for (var i = 0; i < items.length; i++)
                      Expanded(
                        child: Semantics(
                          selected: i == widget.selectedIndex,
                          button: true,
                          label: items[i].$3,
                          child: GestureDetector(
                            key: ValueKey('glass-tab-$i'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () => widget.onSelect(i),
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Icon(i == shown ? items[i].$2 : items[i].$1,
                                  size: 28, color: i == shown ? sel : ink), // MT5 iOS icon size (was 23)
                              const SizedBox(height: 1),
                              // MT5 iOS: small semibold labels, black, the selected tab in iOS blue.
                              Text(items[i].$3,
                                  maxLines: 1,
                                  overflow: TextOverflow.fade,
                                  softWrap: false,
                                  style: TextStyle(fontSize: 10.5, letterSpacing: 0, fontWeight: FontWeight.w600, color: i == shown ? sel : ink)),
                            ]),
                          ),
                        ),
                      ),
                  ]),
                ]),
              );
            }),
          ),
        ),
      ),
    );
  }
}

/// iPhone app theme on top of the normal one: bottom sheets, popup menus and alerts get the glass
/// shape and a slightly see-through fill. Off iOS the theme is returned unchanged.
ThemeData withIosGlass(ThemeData t) {
  if (!iosGlass) return t;
  final dark = t.brightness == Brightness.dark;
  final fill = (dark ? const Color(0xFF1C1F26) : Colors.white).withValues(alpha: 0.94);
  const top = RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(GlassTheme.menuRadius + 2)));
  final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(GlassTheme.menuRadius));
  return t.copyWith(
    // MT5 typography on iPhone: Roboto, weights 400 / 500 / 600 / 700, tabular digits.
    textTheme: iosTextTheme(t.textTheme),
    primaryTextTheme: iosTextTheme(t.primaryTextTheme),
    bottomSheetTheme: t.bottomSheetTheme.copyWith(
      backgroundColor: fill,
      modalBackgroundColor: fill,
      surfaceTintColor: Colors.transparent,
      shape: top,
      clipBehavior: Clip.antiAlias,
    ),
    popupMenuTheme: t.popupMenuTheme.copyWith(
      color: fill,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 10,
    ),
    dialogTheme: t.dialogTheme.copyWith(backgroundColor: fill, surfaceTintColor: Colors.transparent, shape: round),
    // Every red of the trading colours (Sell, loss, down) is Apple's system red on iPhone.
    extensions: [
      for (final e in t.extensions.values)
        if (e is TradeColors) e.copyWith(sell: dark ? kIosSystemRedDark : kIosSystemRed, loss: dark ? kIosSystemRedDark : kIosSystemRed, down: dark ? kIosSystemRedDark : kIosSystemRed) else e,
    ],
  );
}

/// iPhone page header that the list scrolls UNDER, as in MT5 iOS: no solid bar, the rows stay visible
/// behind the floating buttons. The status-bar strip is frosted so the clock stays readable, and the
/// page colour fades out over the header so its title still reads over the rows.
///
/// Use with `Scaffold(extendBodyBehindAppBar: true)`; a ListView then starts below the header by itself
/// (it takes the header's height from MediaQuery padding) and scrolls behind it.
class IosScrollUnderBar extends StatelessWidget implements PreferredSizeWidget {
  const IosScrollUnderBar({super.key, required this.height, required this.child});
  final double height;
  final Widget child;

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final total = top + height;
    return SizedBox(
      height: total,
      child: Stack(children: [
        // Page colour: almost solid behind the clock, gone by the bottom of the header.
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [bg.withValues(alpha: 0.92), bg.withValues(alpha: 0.78), bg.withValues(alpha: 0)],
                  stops: [0, total == 0 ? 0 : (top / total).clamp(0.0, 1.0), 1],
                ),
              ),
            ),
          ),
        ),
        // Frosted status bar.
        if (top > 0)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: top,
            child: IgnorePointer(
              child: ClipRect(child: BackdropFilter(filter: ImageFilter.blur(sigmaX: 6, sigmaY: 6), child: const SizedBox.expand())),
            ),
          ),
        Positioned(left: 0, right: 0, top: top, height: height, child: child),
      ]),
    );
  }
}
