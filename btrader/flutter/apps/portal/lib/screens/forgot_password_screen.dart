import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:btrader_core/btrader_core.dart';

import '../crm/crm.dart';
import '../widgets/auth_page.dart';
import '../widgets/ios_glass.dart' show iosGlass;
import '../widgets/otp_code_field.dart';
import '../widgets/password_field.dart';

class ForgotPasswordScreen extends ConsumerStatefulWidget {
  const ForgotPasswordScreen({super.key});
  @override
  ConsumerState<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends ConsumerState<ForgotPasswordScreen> {
  final _email = TextEditingController();
  final _otp = TextEditingController();
  final _pass = TextEditingController();
  final _confirm = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  String? _error;
  String? _ok;

  @override
  void dispose() {
    _email.dispose();
    _otp.dispose();
    _pass.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
      _ok = null;
    });
    try {
      final msg = await ref.read(authControllerProvider.notifier).forgotPassword(_email.text.trim());
      if (mounted) {
        setState(() {
          _ok = msg;
          _codeSent = true;
        });
      }
    } catch (e) {
      setState(() {
        _codeSent = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_pass.text != _confirm.text) {
      setState(() => _error = 'Passwords do not match');
      return;
    }
    if (_pass.text.length < 8) {
      setState(() => _error = 'Use at least 8 characters.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _ok = null;
    });
    try {
      await ref.read(authControllerProvider.notifier).resetPasswordOtp(
            email: _email.text.trim(),
            otp: _otp.text.trim(),
            password: _pass.text,
            confirm: _confirm.text,
          );
      // The router opens Home on the CRM session (as the login screen does); the gateway login alone leaves the
      // user here with a spent code.
      final err = await ref.read(crmSessionProvider.notifier).login(_email.text.trim(), _pass.text);
      if (err != null && mounted) context.go('/login');
    } catch (e) {
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthPage(
      title: 'Forgot password',
      iosStyle: true,
      onBack: () => context.canPop() ? context.pop() : context.go('/login'),
      children: [
        if (iosGlass)
          AuthIosHero(
            icon: _codeSent ? Icons.mark_email_read_rounded : Icons.lock_reset_rounded,
            title: _codeSent ? 'Check your email' : 'Reset password',
            subtitle: _codeSent
                ? 'Enter the 6-digit code we emailed you, then choose a new password.'
                : 'Enter the email on your account. We will send a 6-digit code.',
          )
        else
        Text(
          _codeSent
              ? 'Enter the 6-digit code we emailed you, then choose a new password.'
              : 'Enter the email on your account. We will send a 6-digit code.',
          style: TextStyle(color: Colors.grey.shade700, fontSize: 15, height: 1.4),
        ),
        if (!iosGlass) const SizedBox(height: 22),
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          enabled: !_codeSent,
          decoration: authField('Email', ios: true),
        ),
        if (!_codeSent) ...[
          const SizedBox(height: 16),
          if (_ok != null) Text(_ok!, style: const TextStyle(color: Color(0xFF0B7A4B), height: 1.35)),
          if (_error != null) Text(_error!, style: const TextStyle(color: Color(0xFFE5484D), height: 1.35)),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _send,
            style: authIosButton(),
            child: Text(_busy ? 'Sending…' : 'Send code', style: TextStyle(fontWeight: iosGlass ? FontWeight.w600 : FontWeight.w700)),
          ),
        ] else ...[
          const SizedBox(height: 14),
          OtpCodeField(controller: _otp, fieldKey: const ValueKey('reset-otp-code')),
          const SizedBox(height: 12),
          PasswordField(
            controller: _pass,
            decoration: authField('New password', helper: 'At least 8 characters', ios: true),
          ),
          const SizedBox(height: 12),
          PasswordField(
            controller: _confirm,
            decoration: authField('Confirm password', ios: true),
          ),
          const SizedBox(height: 16),
          if (_ok != null) Text(_ok!, style: const TextStyle(color: Color(0xFF0B7A4B), height: 1.35)),
          if (_error != null) Text(_error!, style: const TextStyle(color: Color(0xFFE5484D), height: 1.35)),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _save,
            style: authIosButton(),
            child: Text(_busy ? 'Saving…' : 'Set new password', style: TextStyle(fontWeight: iosGlass ? FontWeight.w600 : FontWeight.w700)),
          ),
          TextButton(
            onPressed: _busy ? null : _send,
            child: const Text('Resend code'),
          ),
        ],
      ],
    );
  }
}
