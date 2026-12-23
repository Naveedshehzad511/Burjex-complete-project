import 'package:btrader_core/btrader_core.dart' show kAppFontFamily;
import 'package:flutter/material.dart';

import 'ios_glass.dart' show iosGlass;
import 'ios_indicators.dart' show IosPageHeader;

const authNavy = Color(0xFF002D58);
const _fieldFill = Color(0xFFF4F6FA);

/// [ios]: on an iOS-style [AuthPage] (grey page) the field is white with a blue focus ring.
InputDecoration authField(String label, {Widget? suffix, String? helper, String? counterText, bool ios = false}) {
  if (ios && iosGlass) {
    UnderlineInputBorder b([BorderSide side = BorderSide.none]) => UnderlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: side);
    return InputDecoration(
      labelText: label,
      helperText: helper,
      counterText: counterText,
      filled: true,
      fillColor: Colors.white,
      suffixIcon: suffix,
      labelStyle: const TextStyle(color: Color(0xFF8A8A8E), fontWeight: FontWeight.w500),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      border: b(),
      enabledBorder: b(),
      disabledBorder: b(),
      focusedBorder: b(const BorderSide(color: Color(0xFF007AFF), width: 1.5)),
    );
  }
  return InputDecoration(
    labelText: label,
    helperText: helper,
    counterText: counterText,
    filled: true,
    fillColor: _fieldFill,
    suffixIcon: suffix,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide.none,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide.none,
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: authNavy, width: 1.4),
    ),
  );
}

/// Main button of an iOS-style [AuthPage]: system blue, rounded; elsewhere [authPrimaryButton].
ButtonStyle authIosButton() => iosGlass
    ? FilledButton.styleFrom(
        backgroundColor: const Color(0xFF007AFF),
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontFamily: kAppFontFamily, fontSize: 17, fontWeight: FontWeight.w600),
      )
    : authPrimaryButton();

/// The round coloured badge, big title and grey line at the top of an iOS-style [AuthPage].
class AuthIosHero extends StatelessWidget {
  const AuthIosHero({super.key, this.icon, required this.title, required this.subtitle, this.color = const Color(0xFF007AFF), this.badge});
  final IconData? icon;
  final String title, subtitle;
  final Color color;

  /// Replaces the coloured icon tile (e.g. the brand mark on a white tile).
  final Widget? badge;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 22),
        child: Column(children: [
          badge ??
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                    color: color, borderRadius: BorderRadius.circular(20), boxShadow: [BoxShadow(color: color.withValues(alpha: 0.3), blurRadius: 18, offset: const Offset(0, 7))]),
                child: Icon(icon, color: Colors.white, size: 34),
              ),
          const SizedBox(height: 16),
          Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: -0.4, color: Colors.black)),
          const SizedBox(height: 6),
          Text(subtitle, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15.5, height: 1.35, color: Color(0xFF8A8A8E))),
        ]),
      );
}

ButtonStyle authPrimaryButton() => FilledButton.styleFrom(
      backgroundColor: authNavy,
      foregroundColor: Colors.white,
      minimumSize: const Size.fromHeight(52),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );

ButtonStyle authOutlineButton() => OutlinedButton.styleFrom(
      foregroundColor: authNavy,
      minimumSize: const Size.fromHeight(52),
      side: const BorderSide(color: Color(0xFFC9CED8)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );

class AuthPage extends StatelessWidget {
  const AuthPage({
    super.key,
    required this.children,
    this.title,
    this.onBack,
    this.iosStyle = false,
  });

  final List<Widget> children;
  final String? title;
  final VoidCallback? onBack;

  /// On iPhone / iPad: iOS grey page, round back button and centred title. Off by default (login stays as is).
  final bool iosStyle;

  @override
  Widget build(BuildContext context) {
    // These pages are always white, so pin a light theme under them: in the app's
    // dark mode the typed text / labels / links would otherwise be light-on-white.
    final light = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(seedColor: authNavy, brightness: Brightness.light).copyWith(primary: authNavy),
      textSelectionTheme: const TextSelectionThemeData(cursorColor: authNavy),
      fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
    );
    if (iosStyle && iosGlass) {
      return Theme(
        data: light,
        child: Scaffold(
          backgroundColor: const Color(0xFFF2F2F7),
          appBar: IosPageHeader(title: title ?? '', onBack: onBack),
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: children),
              ),
            ),
          ),
        ),
      );
    }
    return Theme(
      data: light,
      child: Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: authNavy,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          onPressed: onBack,
        ),
        title: title == null ? null : Text(title!),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
              children: children,
            ),
          ),
        ),
      ),
      ),
    );
  }
}

/// The brand mark on a white rounded tile with a soft iOS shadow (top of the iOS sign-in pages).
class AuthIosBrandTile extends StatelessWidget {
  const AuthIosBrandTile({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 76,
        height: 76,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: const [
            BoxShadow(color: Color(0x1A000000), blurRadius: 20, offset: Offset(0, 8)),
            BoxShadow(color: Color(0x0D000000), blurRadius: 3, offset: Offset(0, 1)),
          ],
        ),
        child: Image.asset('assets/branding/logo_mark.png', errorBuilder: (_, __, ___) => const Icon(Icons.show_chart_rounded, color: authNavy, size: 36)),
      );
}

/// Grey upper-case section header on an iOS-style form.
class AuthIosSection extends StatelessWidget {
  const AuthIosSection(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 18, 14, 8),
        child: Text(text.toUpperCase(), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.3, color: Color(0xFF8A8A8E))),
      );
}
