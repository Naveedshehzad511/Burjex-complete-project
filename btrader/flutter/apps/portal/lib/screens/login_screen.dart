import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:btrader_core/btrader_core.dart';

import '../crm/crm.dart';
import '../security/geo_gate.dart';
import '../widgets/auth_page.dart';
import '../widgets/ios_glass.dart' show iosGlass;

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});
  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _hide = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    // iPhone / iPad: ask for the location now, so signing in does not wait on it (and the user knows why).
    WidgetsBinding.instance.addPostFrameCallback((_) => GeoGate.instance.warmUp());
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await ref.read(crmSessionProvider.notifier).login(_email.text.trim(), _password.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AuthPage(
      iosStyle: true,
      onBack: () => context.canPop() ? context.pop() : context.go('/'),
      children: [
        if (iosGlass)
          const AuthIosHero(badge: AuthIosBrandTile(), title: 'Welcome to Burjex Prime', subtitle: 'Sign in to your client account')
        else ...[
        const Text(
          'Welcome to Burjex Prime',
          style: TextStyle(
            color: authNavy,
            fontSize: 26,
            fontWeight: FontWeight.w700,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Sign in to your client account',
          style: TextStyle(color: Colors.grey.shade600, fontSize: 15, height: 1.4),
        ),
        const SizedBox(height: 28),
        ],
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: authField('Email', ios: true),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _password,
          obscureText: _hide,
          decoration: authField(
            'Password',
            ios: true,
            suffix: IconButton(
              onPressed: () => setState(() => _hide = !_hide),
              icon: Icon(_hide ? Icons.visibility_off_outlined : Icons.visibility_outlined),
            ),
          ),
          onSubmitted: (_) => _submit(),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: _busy ? null : () => context.push('/forgot-password'),
            child: Text('Forgot password?',
                style: iosGlass ? const TextStyle(color: Color(0xFF007AFF), fontSize: 15, fontWeight: FontWeight.w600) : null),
          ),
        ),
        if (_error != null) ...[
          Text(_error!, style: const TextStyle(color: Color(0xFFE5484D), height: 1.35)),
          const SizedBox(height: 12),
        ],
        FilledButton(
          onPressed: _busy ? null : _submit,
          style: authIosButton(),
          child: Text(_busy ? 'Signing in…' : (iosGlass ? 'Sign In' : 'LOGIN'), style: TextStyle(fontWeight: iosGlass ? FontWeight.w600 : FontWeight.w700)),
        ),
        // "Create Account" is hidden for now (registration starts from the landing page's Register):
        // const SizedBox(height: 12),
        // OutlinedButton(
        //   onPressed: _busy ? null : () => context.push('/register'),
        //   style: authOutlineButton(),
        //   child: const Text('Create Account', style: TextStyle(fontWeight: FontWeight.w600)),
        // ),
      ],
    );
  }
}
