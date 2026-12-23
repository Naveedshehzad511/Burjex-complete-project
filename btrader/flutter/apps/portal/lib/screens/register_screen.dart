import 'dart:async';

import '../widgets/auth_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:btrader_core/btrader_core.dart';

import '../pending_signup.dart';
import '../security/geo_gate.dart';
import 'signup_countries.dart';
import '../widgets/password_field.dart';
import '../widgets/ios_glass.dart' show iosGlass;
import '../widgets/ios_indicators.dart' show IosPageHeader;

const _navy = Color(0xFF002D58);

/// How long typing must pause before the Partner Code is checked.
const kPartnerCodeDebounce = Duration(milliseconds: 600);

enum _RefCheck { idle, checking, valid, invalid }

class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key, this.initialIbId = ''});
  final String initialIbId;
  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _first = TextEditingController();
  final _last = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();
  final _pass = TextEditingController();
  final _confirm = TextEditingController();
  final _refCode = TextEditingController();
  SignupCountry? _country;
  Timer? _refTimer;
  int _refSeq = 0; // answers for an older text are ignored
  _RefCheck _refCheck = _RefCheck.idle;
  bool _busy = false;
  String? _error;
  String? _ok;

  @override
  void initState() {
    super.initState();
    final q = Uri.base.queryParameters;
    final fromUrl = (q['ref'] ?? q['ib'] ?? '').trim();
    final seed = widget.initialIbId.trim().isNotEmpty ? widget.initialIbId.trim() : fromUrl;
    if (seed.isNotEmpty) {
      _refCode.text = seed;
      // a code from the referral link is checked as the page opens
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runRefCheck();
      });
    }
    // iPhone / iPad: registration is location-checked; ask for the location when the form opens.
    WidgetsBinding.instance.addPostFrameCallback((_) => GeoGate.instance.warmUp());
  }

  /// The Partner Code text changed: clear the old answer and check again once typing pauses.
  void _onRefChanged(String _) {
    _refTimer?.cancel();
    _refSeq++;
    setState(() => _refCheck = _RefCheck.idle);
    if (_refCode.text.trim().isEmpty) return; // an empty field says nothing
    _refTimer = Timer(kPartnerCodeDebounce, _runRefCheck);
  }

  Future<void> _runRefCheck() async {
    final seq = ++_refSeq;
    final code = _refCode.text.trim();
    if (code.isEmpty) return;
    if (!mounted) return;
    setState(() => _refCheck = _RefCheck.checking);
    final valid = await ref.read(authControllerProvider.notifier).checkPartnerCode(code);
    if (!mounted || seq != _refSeq) return;
    setState(() => _refCheck = valid == null ? _RefCheck.idle : (valid ? _RefCheck.valid : _RefCheck.invalid));
  }

  @override
  void dispose() {
    _first.dispose();
    _last.dispose();
    _email.dispose();
    _phone.dispose();
    _pass.dispose();
    _confirm.dispose();
    _refTimer?.cancel();
    _refCode.dispose();
    super.dispose();
  }

  Future<void> _pickCountry() async {
    final picked = await showModalBottomSheet<SignupCountry>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => const _CountryPicker(),
    );
    if (picked != null && mounted) setState(() => _country = picked);
  }

  Future<void> _submit() async {
    if (_first.text.trim().isEmpty) {
      setState(() => _error = 'First name is required');
      return;
    }
    if (_last.text.trim().isEmpty) {
      setState(() => _error = 'Last name is required');
      return;
    }
    if (_email.text.trim().isEmpty) {
      setState(() => _error = 'Email is required');
      return;
    }
    if (_country == null) {
      setState(() => _error = 'Select country');
      return;
    }
    if (_phone.text.trim().isEmpty) {
      setState(() => _error = 'Phone is required');
      return;
    }
    if (_pass.text.isEmpty) {
      setState(() => _error = 'Password is required');
      return;
    }
    if (_pass.text != _confirm.text) {
      setState(() => _error = 'Passwords do not match');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _ok = null;
    });
    try {
      final local = _phone.text.trim().replaceAll(RegExp(r'\D'), '');
      final phone = '+${_country!.dial}$local';
      final msg = await ref.read(authControllerProvider.notifier).signupCrm({
        'first_name': _first.text.trim(),
        'last_name': _last.text.trim(),
        'full_name': '${_first.text.trim()} ${_last.text.trim()}',
        'email': _email.text.trim(),
        'phone': phone,
        'country': _country!.name,
        'password': _pass.text,
        'confirm_password': _confirm.text,
        // The Partner Code, whether it came from the referral link or was typed: the server checks it and refuses a wrong one.
        if (_refCode.text.trim().isNotEmpty) 'signup_ref': _refCode.text.trim(),
      });
      if (!mounted) return;
      setState(() => _ok = msg);
      final email = _email.text.trim();
      ref.read(pendingSignupProvider.notifier).state = PendingSignup(email: email, password: _pass.text);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (mounted) context.go('/verify-otp?email=${Uri.encodeComponent(email)}');
    } catch (e) {
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // Same light, filled field style as the Login page.
  InputDecoration _dec(String label) => authField(label, ios: true);

  @override
  Widget build(BuildContext context) {
    final countryLabel = _country == null
        ? 'Select country'
        : '${_country!.flag}  ${_country!.name}';
    // Always-white page: pin a light theme so typed text / labels / links stay
    // readable when the app itself is in dark mode.
    final light = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(seedColor: _navy, brightness: Brightness.light).copyWith(primary: _navy),
      textSelectionTheme: const TextSelectionThemeData(cursorColor: _navy),
      fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
    );
    return Theme(
      data: light,
      child: Scaffold(
      // iPhone: the iOS grey page with a round back button; elsewhere the white page as before.
      backgroundColor: iosGlass ? const Color(0xFFF2F2F7) : Colors.white,
      appBar: iosGlass
          ? IosPageHeader(title: 'Create Account', onBack: () => context.canPop() ? context.pop() : context.go('/')) as PreferredSizeWidget
          : AppBar(
              backgroundColor: Colors.white,
              foregroundColor: _navy,
              elevation: 0,
              title: const Text('Register'),
            ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              padding: EdgeInsets.fromLTRB(iosGlass ? 20 : 24, 8, iosGlass ? 20 : 24, 24),
              children: [
                if (iosGlass) const AuthIosSection('Your details'),
                TextField(controller: _first, textCapitalization: TextCapitalization.words, decoration: _dec('First name *')),
                const SizedBox(height: 10),
                TextField(controller: _last, textCapitalization: TextCapitalization.words, decoration: _dec('Last name *')),
                const SizedBox(height: 10),
                TextField(controller: _email, keyboardType: TextInputType.emailAddress, decoration: _dec('Email *')),
                const SizedBox(height: 10),
                InkWell(
                  onTap: _pickCountry,
                  child: InputDecorator(
                    decoration: authField('Country *', ios: true).copyWith(suffixIcon: const Icon(Icons.arrow_drop_down, color: Color(0xFF6B7280))),
                    child: Text(
                      countryLabel,
                      // A fixed grey placeholder: readable on this always-white page whatever the app theme is.
                      style: TextStyle(color: _country == null ? const Color(0xFF6B7280) : const Color(0xFF111827)),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  SizedBox(
                    width: 78,
                    child: InputDecorator(
                      decoration: authField(' ', ios: true),
                      child: Text(_country == null ? '+—' : '+${_country!.dial}', textAlign: TextAlign.center),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _phone,
                      keyboardType: TextInputType.phone,
                      decoration: _dec('Phone *'),
                    ),
                  ),
                ]),
                if (iosGlass) const AuthIosSection('Password') else const SizedBox(height: 10),
                PasswordField(controller: _pass, decoration: _dec('Password *')),
                const SizedBox(height: 10),
                PasswordField(controller: _confirm, decoration: _dec('Confirm password *')),
                if (iosGlass) const AuthIosSection('Partner') else const SizedBox(height: 10),
                TextField(
                  controller: _refCode,
                  textCapitalization: TextCapitalization.characters,
                  autocorrect: false,
                  onChanged: _onRefChanged,
                  decoration: authField(
                    'Partner Code (optional)',
                    ios: true,
                    suffix: switch (_refCheck) {
                      _RefCheck.checking => const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                      _RefCheck.valid => const Icon(Icons.check_circle, color: Color(0xFF0B7A4B)),
                      _RefCheck.invalid => const Icon(Icons.error_outline, color: Color(0xFFE5484D)),
                      _RefCheck.idle => null,
                    },
                  ),
                ),
                if (_refCheck == _RefCheck.valid)
                  const Padding(padding: EdgeInsets.only(top: 6), child: Text('Valid Partner Code', key: ValueKey('ref-valid'), style: TextStyle(color: Color(0xFF0B7A4B), fontSize: 13)))
                else if (_refCheck == _RefCheck.invalid)
                  const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text('This Partner Code is not valid. Check it, or clear the field to register without one.',
                          key: ValueKey('ref-invalid'), style: TextStyle(color: Color(0xFFE5484D), fontSize: 13))),
                const SizedBox(height: 8),
                if (_ok != null) Text(_ok!, style: const TextStyle(color: Color(0xFF0B7A4B))),
                if (_error != null) Text(_error!, style: const TextStyle(color: Color(0xFFE5484D))),
                const SizedBox(height: 12),
                SizedBox(
                  height: 52,
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    style: iosGlass ? authIosButton() : FilledButton.styleFrom(backgroundColor: _navy),
                    child: Text(_busy ? 'Creating…' : 'Create Account'),
                  ),
                ),
                if (!iosGlass) // iPhone: the round back button in the header
                  TextButton(
                    onPressed: () => context.go('/'),
                    child: const Text('Back'),
                  ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class _CountryPicker extends StatefulWidget {
  const _CountryPicker();
  @override
  State<_CountryPicker> createState() => _CountryPickerState();
}

class _CountryPickerState extends State<_CountryPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final rows = signupCountries.where((c) {
      if (q.isEmpty) return true;
      return c.name.toLowerCase().contains(q) || c.iso.toLowerCase().contains(q) || c.dial.contains(q);
    }).toList();
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.75,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Search country', hintText: 'Name or dial code'),
              onChanged: (v) => setState(() => _q = v),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final c = rows[i];
                return ListTile(
                  leading: Text(c.flag, style: const TextStyle(fontSize: 22)),
                  title: Text(c.name),
                  trailing: Text('+${c.dial}'),
                  onTap: () => Navigator.pop(context, c),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
