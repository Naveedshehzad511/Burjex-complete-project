import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Six boxes for a 6-digit email code, with a "Paste code" button under them.
///
/// One hidden text field holds the code (so the controller works like a plain TextField, iOS / Android offer
/// the code from Mail or Messages as an autofill suggestion, and long-press paste works); the boxes only show
/// it. "Paste code" takes the first 6 digits from the clipboard, so "057 256" or "Code: 057256" both work.
class OtpCodeField extends StatefulWidget {
  const OtpCodeField({
    super.key,
    required this.controller,
    this.fieldKey,
    this.autofocus = true,
    this.errorText,
    this.onChanged,
    this.onCompleted,
  });

  static const length = 6;

  final TextEditingController controller;

  /// Key of the hidden text field (tests type into it).
  final Key? fieldKey;
  final bool autofocus;
  final String? errorText;
  final ValueChanged<String>? onChanged;

  /// Called when the 6th digit is entered or a code is pasted.
  final ValueChanged<String>? onCompleted;

  /// The first [length] digits in [text], or null when it has fewer.
  static String? digitsFrom(String? text) {
    final m = RegExp(r'\d').allMatches(text ?? '').map((m) => m.group(0)).join();
    return m.length >= length ? m.substring(0, length) : null;
  }

  @override
  State<OtpCodeField> createState() => _OtpCodeFieldState();
}

class _OtpCodeFieldState extends State<OtpCodeField> {
  final _focus = FocusNode();
  String? _pasteNote;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _focus.addListener(_changed);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _onText(String v) {
    if (_pasteNote != null) setState(() => _pasteNote = null);
    widget.onChanged?.call(v);
    if (v.length == OtpCodeField.length) widget.onCompleted?.call(v);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final code = OtpCodeField.digitsFrom(data?.text);
    if (!mounted) return;
    if (code == null) {
      setState(() => _pasteNote = 'No 6-digit code found. Copy the code from the email first.');
      return;
    }
    widget.controller.value = TextEditingValue(text: code, selection: TextSelection.collapsed(offset: code.length));
    setState(() => _pasteNote = null);
    _onText(code);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = widget.controller.text;
    final focused = _focus.hasFocus;
    final err = widget.errorText ?? _pasteNote;
    const navy = Color(0xFF002D58);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      LayoutBuilder(builder: (context, c) {
        const gap = 8.0;
        final box = ((c.maxWidth - gap * (OtpCodeField.length - 1)) / OtpCodeField.length).clamp(34.0, 52.0);
        final height = box * 1.18;
        return SizedBox(
          height: height,
          child: Stack(children: [
            // The real input, under the boxes: taps reach it, its text is invisible.
            Positioned.fill(
              child: TextField(
                key: widget.fieldKey,
                controller: widget.controller,
                focusNode: _focus,
                autofocus: widget.autofocus,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: const [_OtpInputFormatter()],
                showCursor: false,
                enableSuggestions: false,
                autocorrect: false,
                // 16 px, not smaller: iPhone Safari zooms the whole page into a text box with a smaller font.
                style: const TextStyle(color: Colors.transparent, fontSize: 16, height: 1),
                decoration: const InputDecoration(border: InputBorder.none, counterText: '', isCollapsed: true),
                onChanged: _onText,
              ),
            ),
            IgnorePointer(
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (var i = 0; i < OtpCodeField.length; i++) ...[
                  if (i > 0) const SizedBox(width: gap),
                  Container(
                    key: ValueKey('otp-box-$i'),
                    width: box,
                    height: height,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: cs.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: err != null
                            ? const Color(0xFFE5484D)
                            : (focused && i == text.length.clamp(0, OtpCodeField.length - 1))
                                ? navy
                                : (i < text.length ? navy.withValues(alpha: 0.45) : const Color(0xFFCBD2DC)),
                        width: focused && i == text.length.clamp(0, OtpCodeField.length - 1) ? 2 : 1.2,
                      ),
                    ),
                    child: Text(
                      i < text.length ? text[i] : '',
                      style: TextStyle(fontSize: box * 0.5, fontWeight: FontWeight.w700, color: cs.onSurface),
                    ),
                  ),
                ],
              ]),
            ),
          ]),
        );
      }),
      if (err != null) ...[
        const SizedBox(height: 8),
        Text(err, style: const TextStyle(color: Color(0xFFE5484D), fontSize: 13, height: 1.3)),
      ],
      const SizedBox(height: 4),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const ValueKey('otp-paste'),
          onPressed: _paste,
          icon: const Icon(Icons.content_paste_rounded, size: 18),
          label: const Text('Paste code'),
        ),
      ),
    ]);
  }
}

/// Digits only, at most 6. A paste replaces what was typed before, so pasting "079643" into a field that
/// already holds "0" gives "079643", not "007964".
class _OtpInputFormatter extends TextInputFormatter {
  const _OtpInputFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    String code;
    if (digits.length <= OtpCodeField.length) {
      code = digits;
    } else {
      // Find what was inserted: drop the part shared with the old text at the start and at the end.
      final a = oldValue.text, b = newValue.text;
      var start = 0;
      while (start < a.length && start < b.length && a[start] == b[start]) {
        start++;
      }
      var end = 0;
      while (end < a.length - start && end < b.length - start && a[a.length - 1 - end] == b[b.length - 1 - end]) {
        end++;
      }
      final inserted = OtpCodeField.digitsFrom(b.substring(start, b.length - end));
      code = inserted ?? digits.substring(0, OtpCodeField.length);
    }
    return TextEditingValue(text: code, selection: TextSelection.collapsed(offset: code.length));
  }
}
