import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:local_auth/local_auth.dart';

import '../crm/crm.dart';
import '../security/app_lock.dart';
import '../main.dart' show kNavy;
import '../widgets/ios_glass.dart' show iosGlass;
import '../widgets/ios_indicators.dart' show IosPalette, IosRoundIcon;
import '../widgets/portal_ui.dart';
import '../state/start_route.dart';
import '../widgets/otp_code_field.dart';
import 'package:btrader_core/btrader_core.dart';

const _kGreen = Color(0xFF22C55E);

/// "Face ID" on an iPhone, "Face Lock" elsewhere (an Android phone uses whatever face / fingerprint it has enrolled).
String faceLockLabel() => defaultTargetPlatform == TargetPlatform.iOS ? 'Face ID' : 'Face Lock';

/// "Immediately", "30 seconds", "1 minute"... for an Auto-lock choice.
String lockAfterLabel(Duration d) {
  if (d == Duration.zero) return 'Immediately';
  if (d.inSeconds < 60) return '${d.inSeconds} seconds';
  final m = d.inMinutes;
  return m == 1 ? '1 minute' : '$m minutes';
}

/// What the enrolled biometrics are, in words.
String _biometricWords(List<BiometricType> t) {
  final face = t.contains(BiometricType.face);
  final finger = t.contains(BiometricType.fingerprint);
  if (face && finger) return 'face or fingerprint';
  if (face) return 'face';
  if (finger) return 'fingerprint';
  return 'device biometrics';
}

// ── PIN entry ───────────────────────────────────────────────────────────────

/// Dots + keypad. [onCompleted] gets the full PIN and returns the error to show, or null when it was accepted
/// (the caller then moves on). The entry clears itself after every attempt.
class PinEntryView extends StatefulWidget {
  const PinEntryView({super.key, required this.title, this.subtitle, required this.onCompleted, this.footer});
  final String title;
  final String? subtitle;
  final Future<String?> Function(String pin) onCompleted;
  final Widget? footer;

  @override
  State<PinEntryView> createState() => _PinEntryViewState();
}

class _PinEntryViewState extends State<PinEntryView> {
  String _pin = '';
  String? _error;
  bool _busy = false;

  Future<void> _digit(String d) async {
    if (_busy || _pin.length >= kPinLength) return;
    HapticFeedback.selectionClick();
    setState(() {
      _pin += d;
      _error = null;
    });
    if (_pin.length == kPinLength) {
      setState(() => _busy = true);
      final err = await widget.onCompleted(_pin);
      if (!mounted) return;
      setState(() {
        _pin = '';
        _error = err;
        _busy = false;
      });
    }
  }

  void _back() {
    if (_busy || _pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, box) {
      // The keypad follows the width (and the height on a short screen) instead of fixed sizes.
      final pad = box.maxWidth.clamp(0.0, 360.0);
      final key = ((pad - 32) / 3).clamp(52.0, 88.0);
      final byHeight = box.hasBoundedHeight ? (box.maxHeight - 230) / 4 : key;
      final k = key < byHeight ? key : byHeight.clamp(44.0, 88.0);
      Widget keyBtn(String label, {VoidCallback? onTap, IconData? icon}) => SizedBox(
            width: k,
            height: k,
            child: Material(
              color: label.isEmpty && icon == null ? Colors.transparent : cs.onSurface.withValues(alpha: 0.07),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: label.isEmpty && icon == null ? null : onTap,
                child: Center(
                  child: icon != null
                      ? Icon(icon, size: k * 0.34)
                      : Text(label, style: TextStyle(fontSize: k * 0.4, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          );
      Widget row(List<Widget> c) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [for (final w in c) Padding(padding: const EdgeInsets.symmetric(horizontal: 9), child: w)]),
          );
      return SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.hasBoundedHeight ? box.maxHeight : 0),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            const SizedBox(height: 12),
            Icon(Icons.lock_outline, size: 36, color: cs.primary),
            const SizedBox(height: 14),
            Text(widget.title, textAlign: TextAlign.center, style: TextStyle(fontSize: 20, fontWeight: appW800)),
            if (widget.subtitle != null) ...[
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(widget.subtitle!, textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, color: Theme.of(context).hintColor)),
              ),
            ],
            const SizedBox(height: 22),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (var i = 0; i < kPinLength; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  margin: const EdgeInsets.symmetric(horizontal: 7),
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < _pin.length ? cs.primary : Colors.transparent,
                    border: Border.all(color: _error != null ? const Color(0xFFE5484D) : cs.primary, width: 1.6),
                  ),
                ),
            ]),
            SizedBox(
              height: 40,
              child: Center(
                child: _error == null
                    ? null
                    : Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFE5484D), fontSize: 13, fontWeight: FontWeight.w600)),
              ),
            ),
            for (final r in const [
              ['1', '2', '3'],
              ['4', '5', '6'],
              ['7', '8', '9'],
            ])
              row([for (final d in r) keyBtn(d, onTap: () => _digit(d))]),
            row([keyBtn(''), keyBtn('0', onTap: () => _digit('0')), keyBtn('', icon: Icons.backspace_outlined, onTap: _back)]),
            if (widget.footer != null) ...[const SizedBox(height: 6), widget.footer!],
            const SizedBox(height: 12),
          ]),
        ),
      );
    });
  }
}

// ── Lock screen ─────────────────────────────────────────────────────────────

/// Covers the whole app while it is locked. It lives above the router's Navigator, so it uses no dialogs: the
/// "sign out" confirmation is inline.
class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});
  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  bool _confirmSignOut = false;
  bool _forgotPin = false;
  String? _pinNotice;
  String? _faceError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FocusManager.instance.primaryFocus?.unfocus();
      if (mounted && ref.read(appLockProvider).faceEnabled) _face();
    });
  }

  Future<void> _face() async {
    setState(() => _faceError = null);
    final ok = await ref.read(appLockProvider.notifier).unlockWithFace();
    if (mounted && !ok) setState(() => _faceError = '${faceLockLabel()} did not match. Try again.');
  }

  @override
  Widget build(BuildContext context) {
    final lock = ref.watch(appLockProvider);
    final ctrl = ref.read(appLockProvider.notifier);
    final face = lock.faceEnabled;
    Widget signOutPanel() => Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: InfoCard(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('Sign out?', style: TextStyle(fontWeight: appW800, fontSize: 15)),
              const SizedBox(height: 6),
              Text('You will be signed out and ${faceLockLabel()} turned off. Sign in again with your email and password to set it up again.',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Theme.of(context).hintColor)),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => setState(() => _confirmSignOut = false), child: const Text('Cancel'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(onPressed: ctrl.signOut, style: navyButton(), child: const Text('Sign out'))),
              ]),
            ]),
          ),
        );
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: _forgotPin
            ? ForgotPinFlow(
                onCancel: () => setState(() => _forgotPin = false),
                onDone: () => setState(() {
                  _forgotPin = false;
                  _pinNotice = 'PIN changed. Enter your new PIN to continue.';
                }),
              )
            : _confirmSignOut
            ? Center(child: signOutPanel())
            : lock.pinEnabled
                ? PinEntryView(
                    title: 'Enter your PIN',
                    subtitle: _pinNotice ?? (face ? 'Or use ${faceLockLabel()}' : 'Burjex Prime is locked'),
                    onCompleted: (pin) async {
                      final r = await ctrl.verifyPin(pin);
                      if (r.ok) {
                        ctrl.unlock();
                        return null;
                      }
                      if (r.signedOut) return 'Too many wrong attempts. Signing you out…';
                      return 'Wrong PIN. ${r.remaining} ${r.remaining == 1 ? 'attempt' : 'attempts'} left.';
                    },
                    footer: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      if (face) TextButton.icon(onPressed: _face, icon: const Icon(Icons.face_outlined, size: 20), label: Text('Use ${faceLockLabel()}')),
                      TextButton(onPressed: () => setState(() => _forgotPin = true), child: const Text('Forgot PIN?')),
                    ]),
                  )
                : Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Image.asset('assets/branding/logo_mark.png', height: 24, errorBuilder: (_, __, ___) => const SizedBox()),
                          const SizedBox(width: 8),
                          Text('Burjex Prime', style: TextStyle(fontSize: 15, fontWeight: appW800, color: kNavy)),
                        ]),
                        const SizedBox(height: 22),
                        const _FaceScanArt(key: ValueKey('lock-face-art')),
                        const SizedBox(height: 22),
                        Text('Burjex Prime is locked', style: TextStyle(fontSize: 20, fontWeight: appW800)),
                        const SizedBox(height: 6),
                        Text('Unlock with ${faceLockLabel()}.', style: TextStyle(color: Theme.of(context).hintColor)),
                        if (_faceError != null) ...[
                          const SizedBox(height: 10),
                          Text(_faceError!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFE5484D), fontWeight: FontWeight.w600)),
                        ],
                        const SizedBox(height: 22),
                        FilledButton.icon(onPressed: _face, style: navyButton(), icon: const Icon(Icons.face_outlined), label: Text('Unlock with ${faceLockLabel()}')),
                        TextButton(onPressed: () => setState(() => _confirmSignOut = true), child: const Text('Sign out')),
                      ]),
                    ),
                  ),
      ),
    );
  }
}

/// "Forgot PIN?" on the lock screen: an emailed code (checked by the CRM), then a new PIN. The client stays signed
/// in. The new-PIN steps appear only after the CRM accepted the code, and saving needs the CRM's one-time proof.
class ForgotPinFlow extends ConsumerStatefulWidget {
  const ForgotPinFlow({super.key, required this.onCancel, required this.onDone});
  final VoidCallback onCancel;
  final VoidCallback onDone;
  @override
  ConsumerState<ForgotPinFlow> createState() => _ForgotPinFlowState();
}

class _ForgotPinFlowState extends ConsumerState<ForgotPinFlow> {
  int _step = 0; // 0 send the code, 1 enter it, 2 new PIN, 3 confirm PIN
  bool _busy = false;
  String? _error;
  String? _notice;
  String _first = '';
  final _code = TextEditingController();
  late final AppLockController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = ref.read(appLockProvider.notifier);
  }

  @override
  void dispose() {
    _ctrl.cancelPinReset();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send({bool again = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await _ctrl.requestPinCode();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err != null) {
        _error = err;
      } else {
        _step = 1;
        _notice = again ? 'A new code was sent.' : null;
      }
    });
  }

  Future<void> _verify() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await _ctrl.verifyPinCode(_code.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err != null) {
        _error = err;
      } else {
        _code.clear();
        _notice = null;
        _step = 2;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    Widget message(String text, Color color) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w600)),
        );
    if (_step == 2) {
      return PinEntryView(
        key: const ValueKey('forgot-new'),
        title: 'Create a new PIN',
        subtitle: _notice ?? 'Choose $kPinLength digits',
        onCompleted: (pin) async {
          _first = pin;
          setState(() {
            _step = 3;
            _notice = null;
          });
          return null;
        },
        footer: TextButton(onPressed: widget.onCancel, child: const Text('Cancel')),
      );
    }
    if (_step == 3) {
      return PinEntryView(
        key: const ValueKey('forgot-confirm'),
        title: 'Confirm your new PIN',
        subtitle: 'Enter the same $kPinLength digits again',
        onCompleted: (pin) async {
          if (pin != _first) {
            setState(() {
              _step = 2;
              _notice = 'The two PINs did not match. Try again.';
            });
            return null;
          }
          final err = await _ctrl.resetPin(pin);
          if (!mounted) return err;
          if (err == null) {
            widget.onDone();
            return null;
          }
          // The CRM refused the proof (spent or expired): the whole check starts again.
          if (!_ctrl.canResetPin) {
            setState(() {
              _step = 0;
              _error = err;
            });
            return null;
          }
          return err;
        },
        footer: TextButton(onPressed: widget.onCancel, child: const Text('Cancel')),
      );
    }
    if (iosGlass) return _ios(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.mark_email_unread_outlined, size: 44, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 14),
          Text('Forgot your PIN?', style: TextStyle(fontSize: 20, fontWeight: appW800)),
          const SizedBox(height: 6),
          Text(
            _step == 0 ? 'We will email a 6-digit code to your registered address. You stay signed in.' : 'Enter the 6-digit code we emailed you.',
            textAlign: TextAlign.center,
            style: TextStyle(color: hint),
          ),
          const SizedBox(height: 18),
          if (_step == 0)
            FilledButton(onPressed: _busy ? null : _send, style: navyButton(), child: Text(_busy ? 'Sending…' : 'Send code'))
          else ...[
            OtpCodeField(controller: _code, fieldKey: const ValueKey('pin-otp-code'), onChanged: (_) => setState(() {})),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy || _code.text.length != 6 ? null : _verify, style: navyButton(), child: Text(_busy ? 'Checking…' : 'Verify')),
            TextButton(onPressed: _busy ? null : () => _send(again: true), child: const Text('Send a new code')),
          ],
          if (_notice != null) message(_notice!, _kGreen),
          if (_error != null) message(_error!, const Color(0xFFE5484D)),
          TextButton(onPressed: widget.onCancel, child: const Text('Cancel')),
        ]),
      ),
    );
  }

  /// iPhone / iPad: the send-code and enter-code steps on an iOS grey page, with a coloured badge, a big title,
  /// a white code field and a blue button. Same steps and checks as above.
  Widget _ios(BuildContext context) {
    final p = IosPalette(context);
    const blue = Color(0xFF007AFF);
    final button = FilledButton.styleFrom(
      backgroundColor: blue,
      foregroundColor: Colors.white,
      disabledBackgroundColor: blue.withValues(alpha: 0.35),
      disabledForegroundColor: Colors.white,
      minimumSize: const Size.fromHeight(52),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      textStyle: const TextStyle(fontFamily: kAppFontFamily, fontSize: 17, fontWeight: FontWeight.w600),
    );
    Widget message(String text, Color color) => Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w600)),
        );
    return ColoredBox(
      color: p.bg,
      child: Column(children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: IosRoundIcon(key: const ValueKey('forgot-pin-close'), icon: Icons.close_rounded, onTap: widget.onCancel),
          ),
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Center(
                    child: Container(
                      width: 68,
                      height: 68,
                      decoration: BoxDecoration(
                        color: _step == 0 ? const Color(0xFFFF9500) : blue,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [BoxShadow(color: (_step == 0 ? const Color(0xFFFF9500) : blue).withValues(alpha: 0.3), blurRadius: 18, offset: const Offset(0, 7))],
                      ),
                      child: Icon(_step == 0 ? Icons.pin_rounded : Icons.mark_email_read_rounded, color: Colors.white, size: 34),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(_step == 0 ? 'Forgot your PIN?' : 'Check your email',
                      textAlign: TextAlign.center, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: -0.4, color: p.ink)),
                  const SizedBox(height: 6),
                  Text(
                    _step == 0 ? 'We will email a 6-digit code to your registered address. You stay signed in.' : 'Enter the 6-digit code we emailed you.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15.5, height: 1.35, color: p.grey),
                  ),
                  const SizedBox(height: 26),
                  if (_step == 0)
                    FilledButton(onPressed: _busy ? null : _send, style: button, child: Text(_busy ? 'Sending…' : 'Send code'))
                  else ...[
                    OtpCodeField(controller: _code, fieldKey: const ValueKey('pin-otp-code'), onChanged: (_) => setState(() {})),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: _busy || _code.text.length != 6 ? null : _verify, style: button, child: Text(_busy ? 'Checking…' : 'Verify')),
                    const SizedBox(height: 6),
                    TextButton(
                      onPressed: _busy ? null : () => _send(again: true),
                      child: const Text('Send a new code', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: blue)),
                    ),
                  ],
                  if (_notice != null) message(_notice!, const Color(0xFF1F9D46)),
                  if (_error != null) message(_error!, const Color(0xFFFF3B30)),
                  const SizedBox(height: 4),
                  TextButton(onPressed: widget.onCancel, child: Text('Cancel', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: p.grey))),
                ]),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Puts [LockScreen] over the app while it is locked, and starts the "ask again after a minute away" clock.
class LockGate extends ConsumerStatefulWidget {
  const LockGate({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<LockGate> createState() => _LockGateState();
}

class _LockGateState extends ConsumerState<LockGate> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    final c = ref.read(appLockProvider.notifier);
    if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden) c.onBackground();
    if (s == AppLifecycleState.resumed) c.onForeground();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return widget.child;
    final lock = ref.watch(appLockProvider);
    final authed = ref.watch(crmSessionProvider.select((s) => s.authenticated));
    // Until the saved settings are read (a split second at start) the app is covered, so nothing flashes by.
    final cover = authed && !lock.loaded;
    return Stack(children: [
      widget.child,
      // The lock screen sits above the app's Navigator, so it gets its own Overlay: the "Forgot PIN?" code field
      // (text selection handles, magnifier) needs one, or every keystroke throws and the Verify button never enables.
      if (authed && lock.locked) Positioned.fill(child: Overlay.wrap(child: const LockScreen())),
      if (cover) Positioned.fill(child: ColoredBox(color: Theme.of(context).scaffoldBackgroundColor)),
    ]);
  }
}

// ── PIN set-up / identity check pages ───────────────────────────────────────

/// Set a new PIN (enter, then confirm). With [verifyFirst] the current PIN is asked for before anything else.
class PinSetupPage extends ConsumerStatefulWidget {
  const PinSetupPage({super.key, this.verifyFirst = false});
  final bool verifyFirst;
  @override
  ConsumerState<PinSetupPage> createState() => _PinSetupPageState();
}

class _PinSetupPageState extends ConsumerState<PinSetupPage> {
  late int _step = widget.verifyFirst ? 0 : 1; // 0 current, 1 new, 2 confirm
  String _first = '';
  String? _notice;

  @override
  Widget build(BuildContext context) {
    final ctrl = ref.read(appLockProvider.notifier);
    final changing = widget.verifyFirst;
    final Widget body;
    switch (_step) {
      case 0:
        body = PinEntryView(
          key: const ValueKey(0),
          title: 'Enter your current PIN',
          onCompleted: (pin) async {
            final r = await ctrl.verifyPin(pin);
            if (r.ok) {
              setState(() => _step = 1);
              return null;
            }
            return r.signedOut ? 'Too many wrong attempts. Signing you out…' : 'Wrong PIN. ${r.remaining} ${r.remaining == 1 ? 'attempt' : 'attempts'} left.';
          },
        );
      case 1:
        body = PinEntryView(
          key: const ValueKey(1),
          title: changing ? 'Enter a new PIN' : 'Create your PIN',
          subtitle: _notice ?? 'Choose $kPinLength digits',
          onCompleted: (pin) async {
            _first = pin;
            setState(() => _step = 2);
            return null;
          },
        );
      default:
        body = PinEntryView(
          key: const ValueKey(2),
          title: 'Confirm your PIN',
          subtitle: 'Enter the same $kPinLength digits again',
          onCompleted: (pin) async {
            if (pin != _first) {
              setState(() {
                _step = 1;
                _notice = 'The two PINs did not match. Try again.';
              });
              return null;
            }
            await ctrl.setPin(pin);
            if (mounted) Navigator.of(context).pop(true);
            return null;
          },
        );
    }
    return Scaffold(
      appBar: AppBar(title: Text(changing ? 'Change PIN' : 'PIN Lock')),
      body: SafeArea(child: body),
    );
  }
}

/// Asks for the PIN before a security setting is changed. True when it is right.
class _PinVerifyPage extends ConsumerWidget {
  const _PinVerifyPage();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctrl = ref.read(appLockProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: const Text('Confirm it is you')),
      body: SafeArea(
        child: PinEntryView(
          title: 'Enter your PIN',
          onCompleted: (pin) async {
            final r = await ctrl.verifyPin(pin);
            if (r.ok) {
              if (context.mounted) Navigator.of(context).pop(true);
              return null;
            }
            return r.signedOut ? 'Too many wrong attempts. Signing you out…' : 'Wrong PIN. ${r.remaining} ${r.remaining == 1 ? 'attempt' : 'attempts'} left.';
          },
        ),
      ),
    );
  }
}

/// Authenticate before changing or turning off a security method: the PIN when there is one, else the device's
/// face / fingerprint. True when the client passed (or there is nothing to pass). [reason] is the text the device's
/// own biometric prompt shows.
Future<bool> confirmIdentity(BuildContext context, WidgetRef ref, {String reason = 'Confirm it is you to change security settings'}) async {
  final lock = ref.read(appLockProvider);
  if (lock.pinEnabled) {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const _PinVerifyPage()));
    return ok == true;
  }
  if (lock.faceEnabled) return ref.read(appLockProvider.notifier).authenticateWithDevice(reason);
  return true;
}

// ── First sign-in prompt ────────────────────────────────────────────────────

/// Shown once after the first sign-in: Enable Face Lock, Enable PIN, or Skip (both can be done later in Profile).
class SecuritySetupScreen extends ConsumerStatefulWidget {
  const SecuritySetupScreen({super.key});
  @override
  ConsumerState<SecuritySetupScreen> createState() => _SecuritySetupScreenState();
}

class _SecuritySetupScreenState extends ConsumerState<SecuritySetupScreen> {
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    ref.read(appLockProvider.notifier).refreshDevice();
  }

  Future<void> _done() async {
    await ref.read(appLockProvider.notifier).markPromptDone();
    if (mounted) context.go(startRouteFor(context));
  }

  Future<void> _face() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await ref.read(appLockProvider.notifier).enableFace();
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      context.go(startRouteFor(context));
    } else {
      setState(() => _error = '${faceLockLabel()} was not turned on. Check that a face or fingerprint is set up on this phone.');
    }
  }

  Future<void> _pin() async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const PinSetupPage()));
    if (ok == true && mounted) context.go(startRouteFor(context));
  }

  @override
  Widget build(BuildContext context) {
    final lock = ref.watch(appLockProvider);
    final hint = Theme.of(context).hintColor;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              children: [
                // Brand line.
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Image.asset('assets/branding/logo_mark.png', height: 26, errorBuilder: (_, __, ___) => const SizedBox()),
                  const SizedBox(width: 8),
                  Text('Burjex Prime', style: TextStyle(fontSize: 16, fontWeight: appW800, color: kNavy, letterSpacing: 0.3)),
                ]),
                const SizedBox(height: 22),
                const Center(child: _FaceScanArt(key: ValueKey('security-setup-art'))),
                const SizedBox(height: 22),
                Text('Secure your account', textAlign: TextAlign.center, style: TextStyle(fontSize: 24, fontWeight: appW800)),
                const SizedBox(height: 8),
                Text('Add a quick lock so only you can open Burjex Prime and see your balance and trades.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 14.5, height: 1.4, color: hint)),
                const SizedBox(height: 24),
                if (lock.biometricsAvailable) ...[
                  _SetupOption(
                    key: const ValueKey('setup-face'),
                    icon: Icons.face_retouching_natural,
                    title: faceLockLabel(),
                    subtitle: 'Unlock in a second with your face or fingerprint',
                    badge: 'Recommended',
                    busy: _busy,
                    onTap: _busy ? null : _face,
                  ),
                  const SizedBox(height: 12),
                ],
                _SetupOption(
                  key: const ValueKey('setup-pin'),
                  icon: Icons.dialpad_rounded,
                  title: 'PIN code',
                  subtitle: 'A private $kPinLength-digit code to open the app',
                  onTap: _busy ? null : _pin,
                ),
                if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
                const SizedBox(height: 18),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.verified_user_outlined, size: 16, color: hint),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text('Your face and fingerprint data never leave this phone.',
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: hint)),
                  ),
                ]),
                const SizedBox(height: 10),
                TextButton(
                  key: const ValueKey('setup-skip'),
                  onPressed: _busy ? null : _done,
                  child: const Text('Skip for now', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
                Text('You can change this any time in Profile › Security.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: hint)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One choice on the "Secure your account" screen: icon tile, title (+ optional badge), one line of help, chevron.
class _SetupOption extends StatelessWidget {
  const _SetupOption({super.key, required this.icon, required this.title, required this.subtitle, this.badge, this.busy = false, this.onTap});
  final IconData icon;
  final String title;
  final String subtitle;
  final String? badge;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final featured = badge != null;
    return Material(
      color: featured ? kNavy.withValues(alpha: 0.06) : cs.surfaceContainerHighest.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: featured ? kNavy.withValues(alpha: 0.55) : cs.outlineVariant, width: featured ? 1.4 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
          child: Row(children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF0B4A86), kNavy]),
              ),
              child: Icon(icon, color: Colors.white, size: 26),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
                  Text(title, style: TextStyle(fontSize: 16, fontWeight: appW800)),
                  if (badge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: _kGreen.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
                      child: Text(badge!, style: TextStyle(fontSize: 11, fontWeight: appW800, color: Color(0xFF15803D))),
                    ),
                ]),
                const SizedBox(height: 3),
                Text(subtitle, style: TextStyle(fontSize: 13, height: 1.3, color: Theme.of(context).hintColor)),
              ]),
            ),
            const SizedBox(width: 6),
            busy
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.2))
                : Icon(Icons.chevron_right_rounded, color: Theme.of(context).hintColor),
          ]),
        ),
      ),
    );
  }
}

/// A face inside scanner brackets with a light sweeping over it, on a navy disc. Holds still when the phone
/// asks for reduced motion.
class _FaceScanArt extends StatefulWidget {
  const _FaceScanArt({super.key});
  @override
  State<_FaceScanArt> createState() => _FaceScanArtState();
}

class _FaceScanArtState extends State<_FaceScanArt> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) {
      _c
        ..stop()
        ..value = 0.5;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const size = 150.0;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(alignment: Alignment.center, children: [
        Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const RadialGradient(colors: [Color(0xFF0B4A86), kNavy]),
            boxShadow: [BoxShadow(color: const Color(0xFF4FC3F7).withValues(alpha: 0.35), blurRadius: 30, spreadRadius: 2)],
          ),
        ),
        const Icon(Icons.face_outlined, size: 70, color: Colors.white),
        AnimatedBuilder(
          animation: _c,
          builder: (_, __) => CustomPaint(size: const Size(96, 96), painter: _ScanPainter(Curves.easeInOut.transform(_c.value))),
        ),
      ]),
    );
  }
}

class _ScanPainter extends CustomPainter {
  _ScanPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    const cyan = Color(0xFF4FC3F7);
    final w = size.width, h = size.height;
    const k = 18.0; // bracket arm length
    final p = Paint()
      ..color = cyan
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    for (final (x, y, dx, dy) in [(0.0, 0.0, 1.0, 1.0), (w, 0.0, -1.0, 1.0), (0.0, h, 1.0, -1.0), (w, h, -1.0, -1.0)]) {
      canvas.drawLine(Offset(x, y), Offset(x + k * dx, y), p);
      canvas.drawLine(Offset(x, y), Offset(x, y + k * dy), p);
    }
    final yy = 8 + (h - 16) * t;
    final band = Rect.fromLTRB(6, yy - 14, w - 6, yy);
    canvas.drawRect(
        band,
        Paint()
          ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [cyan.withValues(alpha: 0), cyan.withValues(alpha: 0.35)])
              .createShader(band));
    canvas.drawLine(Offset(6, yy), Offset(w - 6, yy), Paint()
      ..color = cyan
      ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(covariant _ScanPainter old) => old.t != t;
}

// ── Profile ─────────────────────────────────────────────────────────────────

/// Profile → Security: PIN Lock and Face Lock, each with its status and Enable / Change / Disable.
class SecuritySettingsCard extends ConsumerStatefulWidget {
  const SecuritySettingsCard({super.key});
  @override
  ConsumerState<SecuritySettingsCard> createState() => _SecuritySettingsCardState();
}

class _SecuritySettingsCardState extends ConsumerState<SecuritySettingsCard> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    ref.read(appLockProvider.notifier).refreshDevice();
  }

  void _say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _enablePin() async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const PinSetupPage()));
    if (ok == true && mounted) _say('PIN Lock enabled');
  }

  Future<void> _changePin() async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const PinSetupPage(verifyFirst: true)));
    if (ok == true && mounted) _say('PIN changed');
  }

  Future<void> _disablePin() async {
    if (!await confirmIdentity(context, ref)) return;
    await ref.read(appLockProvider.notifier).disablePin();
    if (mounted) _say('PIN Lock disabled');
  }

  Future<void> _toggleFace(bool on) async {
    if (_busy) return;
    setState(() => _busy = true);
    final ctrl = ref.read(appLockProvider.notifier);
    if (on) {
      final ok = await ctrl.enableFace();
      if (mounted) _say(ok ? '${faceLockLabel()} enabled' : '${faceLockLabel()} was not turned on.');
    } else if (await confirmIdentity(context, ref)) {
      await ctrl.disableFace();
      if (mounted) _say('${faceLockLabel()} disabled');
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Auto-lock choices. A longer time weakens the lock, so it asks for the PIN / Face first (as turning a lock off does).
  Future<void> _pickLockAfter() async {
    final current = ref.read(appLockProvider).lockAfter;
    final picked = await showModalBottomSheet<Duration>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 4), child: Align(alignment: Alignment.centerLeft, child: Text('Auto-lock', style: TextStyle(fontSize: 18, fontWeight: appW800)))),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Lock the app after it has been in the background for:', style: TextStyle(fontSize: 13, color: Theme.of(ctx).hintColor)),
          ),
          for (final o in kLockAfterOptions)
            ListTile(
              key: ValueKey('autolock-${o.inSeconds}'),
              title: Text(lockAfterLabel(o)),
              trailing: o == current ? const Icon(Icons.check, color: _kGreen) : null,
              onTap: () => Navigator.of(ctx).pop(o),
            ),
        ]),
      ),
    );
    if (picked == null || picked == current || !mounted) return;
    if (picked > current && !await confirmIdentity(context, ref)) return;
    await ref.read(appLockProvider.notifier).setLockAfter(picked);
    if (mounted) _say('Auto-lock: ${lockAfterLabel(picked)}');
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return const SizedBox.shrink(); // the lock is an app feature (Keychain / Keystore / biometrics)
    final lock = ref.watch(appLockProvider);
    final hint = Theme.of(context).hintColor;
    Widget status(bool on, {String? off}) => Text(on ? 'Enabled' : (off ?? 'Disabled'),
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: on ? _kGreen : hint));
    return InfoCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Row(children: [
            Icon(Icons.shield_outlined, size: 20, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 8),
            Text('Security', style: TextStyle(fontSize: 18, fontWeight: appW800)),
          ]),
        ),
        const SizedBox(height: 10),
        // PIN Lock
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('PIN Lock', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              status(lock.pinEnabled),
            ]),
          ),
          if (!lock.pinEnabled)
            TextButton(onPressed: _enablePin, child: const Text('Enable'))
          else ...[
            TextButton(onPressed: _changePin, child: const Text('Change')),
            TextButton(onPressed: _disablePin, child: const Text('Disable')),
          ],
        ]),
        const Divider(height: 18),
        // Face Lock / Face ID
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(faceLockLabel(), style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              if (lock.biometricsAvailable || lock.faceEnabled)
                status(lock.faceEnabled)
              else
                Text('Not available on this device', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: hint)),
              if (lock.biometricsAvailable && !lock.faceEnabled)
                Text('Unlock with your ${_biometricWords(lock.biometrics)}', style: TextStyle(fontSize: 12, color: hint)),
            ]),
          ),
          Switch(
            value: lock.faceEnabled,
            onChanged: (lock.biometricsAvailable || lock.faceEnabled) && !_busy ? _toggleFace : null,
          ),
        ]),
        if (lock.enabled) ...[
          const Divider(height: 18),
          // Auto-lock: only when there is a lock to apply it to
          InkWell(
            key: const ValueKey('autolock-row'),
            onTap: _pickLockAfter,
            child: Padding(
              padding: const EdgeInsets.only(right: 8, top: 2, bottom: 2),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Auto-lock', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(lockAfterLabel(lock.lockAfter), key: const ValueKey('autolock-value'), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: hint)),
                  ]),
                ),
                Icon(Icons.chevron_right, color: hint),
              ]),
            ),
          ),
        ],
      ]),
    );
  }
}
