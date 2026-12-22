import 'package:burjex_portal/widgets/otp_code_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<TextEditingController> _pump(WidgetTester t, {String? clipboard, ValueChanged<String>? done}) async {
  final c = TextEditingController();
  addTearDown(c.dispose);
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.getData') return clipboard == null ? null : {'text': clipboard};
    return null;
  });
  addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  await t.pumpWidget(MaterialApp(
    home: Scaffold(body: Padding(padding: const EdgeInsets.all(24), child: OtpCodeField(controller: c, fieldKey: const ValueKey('f'), onCompleted: done))),
  ));
  return c;
}

void main() {
  test('digitsFrom finds the code in copied text', () {
    expect(OtpCodeField.digitsFrom('057256'), '057256');
    expect(OtpCodeField.digitsFrom('Your withdrawal code is 057 256'), '057256');
    expect(OtpCodeField.digitsFrom('12345'), isNull);
    expect(OtpCodeField.digitsFrom(null), isNull);
  });

  testWidgets('six boxes show the typed digits', (t) async {
    await _pump(t);
    expect(find.byKey(const ValueKey('otp-box-5')), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('f')), '12a34');
    await t.pump();
    final box0 = find.descendant(of: find.byKey(const ValueKey('otp-box-0')), matching: find.text('1'));
    expect(box0, findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('otp-box-3')), matching: find.text('4')), findsOneWidget);
  });

  testWidgets('a paste into a field that already has a digit replaces it', (t) async {
    final c = await _pump(t);
    await t.enterText(find.byKey(const ValueKey('f')), '0');
    await t.pump();
    // What the system Paste does: the copied text is inserted after the "0".
    t.testTextInput.updateEditingValue(const TextEditingValue(text: '0079643', selection: TextSelection.collapsed(offset: 7)));
    await t.pump();
    expect(c.text, '079643');
    t.testTextInput.updateEditingValue(const TextEditingValue(text: '079643 Code: 334830', selection: TextSelection.collapsed(offset: 19)));
    await t.pump();
    expect(c.text, '334830');
  });

  testWidgets('the hidden input uses a 16 px font (no Safari zoom)', (t) async {
    await _pump(t);
    final tf = t.widget<TextField>(find.byKey(const ValueKey('f')));
    expect(tf.style!.fontSize, greaterThanOrEqualTo(16));
  });

  testWidgets('Paste code fills every box from the clipboard', (t) async {
    String? completed;
    final c = await _pump(t, clipboard: 'Code: 057 256', done: (v) => completed = v);
    await t.tap(find.byKey(const ValueKey('otp-paste')));
    await t.pump();
    expect(c.text, '057256');
    expect(completed, '057256');
    expect(find.descendant(of: find.byKey(const ValueKey('otp-box-5')), matching: find.text('6')), findsOneWidget);
  });

  testWidgets('Paste with no code on the clipboard explains why', (t) async {
    final c = await _pump(t, clipboard: 'hello');
    await t.tap(find.byKey(const ValueKey('otp-paste')));
    await t.pump();
    expect(c.text, '');
    expect(find.textContaining('No 6-digit code found'), findsOneWidget);
  });
}
