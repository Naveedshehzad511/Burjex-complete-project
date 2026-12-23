import 'package:btrader_core/btrader_core.dart' show kAppFontFamily;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../main.dart' show kNavy;
import 'ios_glass.dart' show HomeGlass, homeGlassDecoration, iosGlass;
import 'ios_indicators.dart' show IosPageHeader, IosPalette, IosRoundIcon;

/// Set by a [PortalPage] drawn in the iOS style, so the cards and fields inside it ([InfoCard], [portalField])
/// follow: white grouped cards without an outline and filled fields, on the iOS grey page.
class IosPortalScope extends InheritedWidget {
  const IosPortalScope({super.key, required super.child});
  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<IosPortalScope>() != null;
  @override
  bool updateShouldNotify(IosPortalScope oldWidget) => false;
}

/// An iOS round header button for a [PortalPage] action ([icon], [onTap], [tooltip]).
class IosHeaderAction extends StatelessWidget {
  const IosHeaderAction({super.key, required this.icon, required this.onTap, this.tooltip});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  @override
  Widget build(BuildContext context) {
    final b = IosRoundIcon(icon: icon, onTap: onTap);
    return tooltip == null ? b : Tooltip(message: tooltip!, child: b);
  }
}

/// Outlined, rounded field used on the CRM-backed pages (matches the client's
/// white fields with a dark outline).
InputDecoration portalField(BuildContext context, String label, {Widget? suffix, String? helper, bool ios = false}) {
  if ((ios && iosGlass) || IosPortalScope.of(context)) {
    final p = IosPalette(context);
    // Underline-style borders keep the floating label inside the white box (an outline would lift it onto the edge).
    UnderlineInputBorder b(Color c, [double w = 0]) => UnderlineInputBorder(
        borderRadius: BorderRadius.circular(14), borderSide: w == 0 ? BorderSide.none : BorderSide(color: c, width: w));
    return InputDecoration(
      labelText: label,
      helperText: helper,
      suffixIcon: suffix,
      filled: true,
      fillColor: p.card,
      labelStyle: TextStyle(color: p.grey, fontWeight: FontWeight.w500),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      border: b(p.sep),
      enabledBorder: b(p.sep),
      focusedBorder: b(const Color(0xFF007AFF), 1.5),
      errorBorder: b(const Color(0xFFFF3B30), 1),
      focusedErrorBorder: b(const Color(0xFFFF3B30), 1.5),
    );
  }
  final line = Theme.of(context).brightness == Brightness.dark ? Colors.white54 : const Color(0xFF11141A);
  OutlineInputBorder b(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: c, width: w));
  return InputDecoration(
    labelText: label,
    helperText: helper,
    suffixIcon: suffix,
    filled: true,
    fillColor: Theme.of(context).colorScheme.surface,
    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
    border: b(line),
    enabledBorder: b(line),
    focusedBorder: b(kNavy, 2),
  );
}

/// The main button of a page drawn in the iOS style ([PortalPage.iosStyle]): system blue, rounded; elsewhere
/// the navy button.
ButtonStyle iosPageButton({Color color = const Color(0xFF007AFF)}) => iosGlass
    ? FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontFamily: kAppFontFamily, fontWeight: FontWeight.w600, fontSize: 17),
      )
    : navyButton();

/// A page action: a round iOS button on an iOS-style page, an [IconButton] elsewhere.
Widget portalAction(IconData icon, VoidCallback? onTap, {String? tooltip}) =>
    iosGlass ? IosHeaderAction(icon: icon, onTap: onTap, tooltip: tooltip) : IconButton(onPressed: onTap, tooltip: tooltip, icon: Icon(icon));

ButtonStyle navyButton({Color color = kNavy}) => FilledButton.styleFrom(
      backgroundColor: color,
      foregroundColor: Colors.white,
      minimumSize: const Size.fromHeight(52),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
      textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
    );

/// Page chrome for the full-screen CRM pages: back arrow + bold title.
class PortalPage extends StatelessWidget {
  const PortalPage({super.key, required this.title, required this.child, this.actions, this.iosStyle = false});
  final String title;
  final Widget child;
  final List<Widget>? actions;

  /// On iPhone / iPad, draw the page in the iOS style: grey grouped background, a round back button and a
  /// centred title, white cards ([IosPortalScope]). Only the pages that ask for it change; elsewhere, and on
  /// Android and the web, the page is as before.
  final bool iosStyle;

  @override
  Widget build(BuildContext context) {
    if (iosStyle && iosGlass) {
      final p = IosPalette(context);
      final acts = actions ?? const <Widget>[];
      return Scaffold(
        backgroundColor: p.bg,
        appBar: IosPageHeader(
          title: title,
          onBack: () => context.canPop() ? context.pop() : context.go('/home'),
          trailing: acts.isEmpty ? null : Row(mainAxisSize: MainAxisSize.min, children: [for (final a in acts) Padding(padding: const EdgeInsets.only(left: 8), child: a)]),
        ),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: IosPortalScope(child: child)),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(onPressed: () => context.canPop() ? context.pop() : context.go('/home')),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 22)),
        actions: actions,
      ),
      backgroundColor: Theme.of(context).brightness == Brightness.dark ? null : const Color(0xFFF6F7FA),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: child),
        ),
      ),
    );
  }
}

class ErrorBox extends StatelessWidget {
  const ErrorBox(this.message, {super.key});
  final String message;
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: const Color(0xFFFDE8EA), borderRadius: BorderRadius.circular(12)),
        child: Text(message, style: const TextStyle(color: Color(0xFFC62828), fontWeight: FontWeight.w600)),
      );
}

class InfoCard extends StatelessWidget {
  const InfoCard({super.key, required this.child, this.padding = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) => HomeGlass.on(context)
      ? Container(width: double.infinity, padding: padding, decoration: homeGlassDecoration(22), child: child)
      : IosPortalScope.of(context)
      ? Container(
          width: double.infinity,
          padding: padding,
          decoration: BoxDecoration(color: IosPalette(context).card, borderRadius: BorderRadius.circular(22)),
          child: child,
        )
      : Container(
        width: double.infinity,
        padding: padding,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: child,
      );
}
