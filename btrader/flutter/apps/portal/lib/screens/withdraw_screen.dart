import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../crm/crm.dart';
import '../state/crypto_policy.dart';
import '../main.dart' show kNavy;
import '../security/app_lock.dart' show appLockProvider;
import '../widgets/portal_ui.dart';
import '../widgets/state_views.dart';
import 'cashback_screen.dart' show CashbackSummary, cashbackSummaryProvider;
import 'deposit_screen.dart' show portalMoney;
import 'kyc_screen.dart' show kycStatusProvider;
import 'security_screens.dart' show confirmIdentity;
import 'package:btrader_core/btrader_core.dart';

// ── Validation (pure, so it is the same everywhere and testable) ─────────────────────────────────

/// A payout wallet address checked against the chosen network: TRC20 / TRON addresses start with T and have 34
/// characters; ERC20 / BEP20 (Ethereum, BNB Smart Chain) are 0x + 40 hex digits. A network that is not one of those
/// only needs a plausible length - the CRM, which pays out, has the last word.
String? withdrawAddressError(String? network, String address) {
  final a = address.trim();
  if (a.isEmpty) return 'Enter the wallet address.';
  final n = (network ?? '').toUpperCase();
  if (n.contains('TRC') || n.contains('TRON')) {
    return RegExp(r'^T[1-9A-HJ-NP-Za-km-z]{33}$').hasMatch(a) ? null : 'A TRC20 address starts with T and has 34 characters.';
  }
  if (n.contains('ERC') || n.contains('BEP') || n.contains('ETH') || n.contains('BSC')) {
    return RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(a) ? null : 'An ERC20 / BEP20 address starts with 0x and has 42 characters.';
  }
  return a.length >= 10 && !a.contains(RegExp(r'\s')) ? null : 'Enter a valid wallet address.';
}

/// IBAN shape: country code, two check digits, then up to 30 letters or digits (spaces allowed). Empty is fine.
String? withdrawIbanError(String iban) {
  final v = iban.replaceAll(' ', '').toUpperCase();
  if (v.isEmpty) return null;
  return RegExp(r'^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$').hasMatch(v) ? null : 'Enter a valid IBAN.';
}

// ── Models of what the CRM returns ───────────────────────────────────────────────────────────────

class _Account {
  const _Account(this.id, this.label, this.details);
  final int id;
  final String label;
  final String details;
}

/// A live trading account a withdrawal can be taken from (only offered when the CRM has direct
/// trading-account withdrawals switched on). [withdrawable] is null when the live balance could not be read.
class _TradingSource {
  const _TradingSource({required this.key, required this.label, required this.currency, required this.balance, required this.withdrawable, required this.error});
  final String key; // 'TRADING:<id>', exactly what the CRM expects back
  final String label;
  final String currency;
  final double balance;
  final double? withdrawable;
  final String error;
}

class _Method {
  const _Method({
    required this.key,
    required this.label,
    required this.gateway,
    required this.currency,
    required this.min,
    required this.max,
    required this.enabled,
    required this.accounts,
    required this.emptyHint,
    this.exchangeRate = 1,
  });
  final String key; // bank | crypto
  final String label;
  final int? gateway;
  final String currency;
  final double min, max;
  final bool enabled;
  final List<_Account> accounts;
  final String emptyHint;

  /// The admin's rate for this method's currency (CRM gateway `exchange_rate`): 1 USD = [exchangeRate] [currency].
  final double exchangeRate;

  /// What the client receives in the method's currency for [usd] taken from the wallet, or null when the method
  /// pays in dollars (or has no usable rate) and there is nothing to convert. Same rule as the deposit screen.
  double? localAmount(double usd) {
    if (currency.toUpperCase() == 'USD' || exchangeRate <= 0 || exchangeRate == 1) return null;
    return usd * exchangeRate;
  }
}

class _Withdrawal {
  const _Withdrawal({
    required this.allowed,
    required this.reason,
    required this.methods,
    required this.uid,
    required this.wallet,
    this.directEnabled = false,
    this.accounts = const [],
    this.cashback,
  });
  final bool allowed;
  final bool directEnabled;
  final List<_TradingSource> accounts;
  final String reason;
  final List<_Method> methods;
  final String uid;
  final double wallet;

  /// The client's cashback, offered as a source when the CRM has cashback (null when it has none, or on iPhone).
  final CashbackSummary? cashback;
}

final _withdrawProvider = FutureProvider.autoDispose<_Withdrawal>((ref) async {
  final dio = ref.watch(crmDioProvider);
  final res = await dio.get('/withdrawals/methods/');
  final d = ((res.data as Map)['data'] as Map).cast<String, dynamic>();
  final wallet = ((await dio.get('/wallet/')).data as Map)['data'] as Map;
  // Cashback is an extra source; a CRM without it (or a failed read) simply leaves it out.
  CashbackSummary? cashback;
  if (!hideFunding) {
    try {
      cashback = await ref.watch(cashbackSummaryProvider.future);
    } catch (_) {}
  }
  final methods = <_Method>[];
  // Each method's gateway carries the admin's exchange rate (the same serializer as the deposit methods).
  final rates = <int, double>{
    for (final g in (d['gateways'] as List? ?? const []))
      if (int.tryParse('${(g as Map)['id']}') != null) int.parse('${g['id']}'): double.tryParse('${g['exchange_rate']}') ?? 1,
  };
  for (final m in (d['methods'] as List? ?? const [])) {
    final j = (m as Map).cast<String, dynamic>();
    if (hideCryptoFunding && '${j['key']}' != 'bank') continue; // iPhone / iPad: bank transfer only
    methods.add(_Method(
      key: '${j['key']}',
      label: '${j['label'] ?? j['key']}',
      gateway: int.tryParse('${j['gateway']}'),
      currency: '${j['currency'] ?? 'USD'}',
      min: crmNum(j['min_amount']),
      max: crmNum(j['max_amount']),
      enabled: j['enabled'] == true,
      accounts: [
        for (final a in (j['accounts'] as List? ?? const []))
          _Account(int.tryParse('${(a as Map)['id']}') ?? 0, '${a['label'] ?? ''}', '${a['details'] ?? ''}'),
      ],
      emptyHint: '${j['empty_hint'] ?? ''}',
      exchangeRate: rates[int.tryParse('${j['gateway']}')] ?? 1,
    ));
  }
  final accounts = <_TradingSource>[
    for (final a in (d['trading_accounts'] as List? ?? const []))
      _TradingSource(
        key: '${(a as Map)['key']}',
        label: '${a['login_id'] ?? a['account_number']}',
        currency: '${a['currency'] ?? 'USD'}',
        balance: crmNum(a['balance']),
        withdrawable: a['withdrawable'] == null ? null : crmNum(a['withdrawable']),
        error: '${a['error'] ?? ''}',
      ),
  ];
  return _Withdrawal(
    allowed: d['allowed'] != false,
    reason: '${d['block_reason'] ?? ''}',
    methods: methods,
    uid: '${d['request_uid'] ?? ''}',
    wallet: crmNum(wallet['available_balance'] ?? wallet['wallet_balance']),
    directEnabled: d['direct_withdraw_enabled'] == true,
    accounts: accounts,
    cashback: cashback,
  );
});

/// Withdrawal request, dynamic like the deposit flow: the methods, the saved (KYC-verified) accounts and the
/// limits come from the CRM; the form shows only the fields of the selected method and starts clean when the
/// method changes; the request is checked here the way the CRM will check it, and sent once.
class WithdrawScreen extends ConsumerStatefulWidget {
  const WithdrawScreen({super.key, this.source});

  /// 'cashback' opens the form with the cashback balance as the source (Cashback page > Withdraw).
  final String? source;
  @override
  ConsumerState<WithdrawScreen> createState() => _WithdrawScreenState();
}

class _WithdrawScreenState extends ConsumerState<WithdrawScreen> {
  final _amount = TextEditingController();
  final _bankName = TextEditingController();
  final _accName = TextEditingController();
  final _accNum = TextEditingController();
  final _iban = TextEditingController();
  final _swift = TextEditingController();
  final _address = TextEditingController();

  late String _source = widget.source == 'cashback' ? 'cashback' : 'wallet'; // 'wallet', 'cashback' or 'TRADING:<id>'
  String? _method; // key of the selected method
  int? _savedId; // a verified account chosen from the list
  String? _network;
  bool _busy = false;
  bool _verifying = false;
  String? _error;
  String? _done;

  /// What the form held when the client passed the PIN / Face ID check. Any change makes it stale (see [_details]).
  String? _verifiedFor;

  @override
  void initState() {
    super.initState();
    for (final c in [_amount, _bankName, _accName, _accNum, _iban, _swift, _address]) {
      c.addListener(_onEdited);
    }
  }

  /// Typing after the check shows "Verify & Proceed" again.
  void _onEdited() {
    if (_verifiedFor != null && mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in [_amount, _bankName, _accName, _accNum, _iban, _swift, _address]) {
      c.dispose();
    }
    super.dispose();
  }

  void _clearDetails() {
    for (final c in [_bankName, _accName, _accNum, _iban, _swift, _address]) {
      c.clear();
    }
    _savedId = null;
    _network = null;
    _error = null;
  }

  /// The selected trading account, or null for the wallet (also when the account is no longer offered).
  _TradingSource? _account(_Withdrawal w) => w.directEnabled ? w.accounts.where((a) => a.key == _source).firstOrNull : null;

  /// True when the amount comes from the cashback balance.
  bool _fromCashback(_Withdrawal w) => _source == 'cashback' && w.cashback != null;

  /// What goes back to the CRM as `withdraw_from`.
  String _sourceKey(_Withdrawal w) => _account(w)?.key ?? (_fromCashback(w) ? 'cashback' : 'wallet');

  _Method? _selected(_Withdrawal w) {
    final enabled = w.methods.where((m) => m.enabled).toList();
    if (enabled.isEmpty) return null;
    return enabled.where((m) => m.key == _method).firstOrNull ?? enabled.first;
  }

  /// First problem with what was entered, or null. Mirrors the CRM's own rules; the CRM stays the authority.
  String? _validate(_Withdrawal w, _Method m, List<Map<String, dynamic>> networks) {
    final amt = double.tryParse(_amount.text.trim());
    if (amt == null || amt <= 0) return 'Enter a valid amount.';
    final acct = _account(w);
    if (acct != null) {
      if (acct.withdrawable == null) return 'The live balance of account ${acct.label} could not be read. Try again in a moment.';
      if (amt > acct.withdrawable!) {
        return 'The amount is more than the funds available to withdraw from account ${acct.label} (${acct.withdrawable!.toStringAsFixed(2)} ${acct.currency}).';
      }
    } else if (_fromCashback(w)) {
      final cb = w.cashback!;
      if (amt > cb.available) return 'The amount is more than your cashback available (${cb.available.toStringAsFixed(2)} ${cb.currency}).';
      if (amt < cb.minTransfer) return 'The minimum cashback withdrawal is ${cb.minTransfer.toStringAsFixed(2)} ${cb.currency}.';
    } else if (amt > w.wallet) {
      return 'The amount is more than your available wallet balance (${w.wallet.toStringAsFixed(2)} ${m.currency}).';
    }
    if (m.min > 0 && amt < m.min) return 'The minimum withdrawal for this method is ${m.min.toStringAsFixed(2)} ${m.currency}.';
    if (m.max > 0 && amt > m.max) return 'The maximum withdrawal for this method is ${m.max.toStringAsFixed(2)} ${m.currency}.';
    if (m.accounts.isNotEmpty) {
      return _savedId == null ? 'Select one of your verified ${m.key == 'bank' ? 'bank accounts' : 'wallets'}.' : null;
    }
    if (m.key == 'bank') {
      if (_bankName.text.trim().isEmpty) return 'Enter the bank name.';
      if (_accName.text.trim().isEmpty) return 'Enter the account holder name.';
      if (_accNum.text.trim().isEmpty && _iban.text.trim().isEmpty) return 'Enter the account number or the IBAN.';
      return withdrawIbanError(_iban.text);
    }
    if (_network == null || _network!.isEmpty) return 'Select the network.';
    return withdrawAddressError(_network, _address.text);
  }

  /// Everything the client can change in the form: source, method, amount, destination.
  String _details(_Withdrawal w, _Method m) => [
        _sourceKey(w),
        m.key,
        _amount.text.trim(),
        _savedId,
        _network,
        _bankName.text.trim(),
        _accName.text.trim(),
        _accNum.text.trim(),
        _iban.text.trim(),
        _swift.text.trim(),
        _address.text.trim(),
      ].join('|');

  /// "Verify & Proceed": check the form, then the client's own PIN (or, with only Face Lock on, the device's face /
  /// fingerprint) - the same check that guards the security settings. Nothing is sent yet.
  Future<void> _verify(_Withdrawal w, _Method m, List<Map<String, dynamic>> networks) async {
    if (_busy || _verifying) return;
    final problem = _validate(w, m, networks);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _verifying = true;
      _error = null;
    });
    final ok = await confirmIdentity(context, ref, reason: 'Confirm it is you to withdraw');
    if (!mounted) return;
    setState(() {
      _verifying = false;
      if (ok) {
        _verifiedFor = _details(w, m);
      } else {
        _verifiedFor = null;
        _error = 'Verification failed or was cancelled. The withdrawal was not submitted.';
      }
    });
  }

  Future<void> _submit(_Withdrawal w, _Method m, List<Map<String, dynamic>> networks) async {
    if (_busy) return; // never a second request for the same tap
    if (ref.read(appLockProvider).enabled && _verifiedFor != _details(w, m)) {
      setState(() {
        _verifiedFor = null;
        _error = 'Verify again before submitting.';
      });
      return;
    }
    final problem = _validate(w, m, networks);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final amt = double.parse(_amount.text.trim());
      final fields = <String, dynamic>{
        if (m.gateway != null) 'gateway': m.gateway,
        'method': m.key.toUpperCase(),
        'amount': amt.toStringAsFixed(2),
        'currency': m.currency,
        'withdraw_from': _sourceKey(w),
        if (w.uid.isNotEmpty) 'request_uid': w.uid, // the CRM ignores a repeat of the same request
        if (m.accounts.isNotEmpty)
          (m.key == 'bank' ? 'bank_account' : 'crypto_address'): _savedId
        else if (m.key == 'bank') ...{
          'manual_bank_name': _bankName.text.trim(),
          'manual_account_name': _accName.text.trim(),
          'manual_account_number': _accNum.text.trim(),
          'manual_iban': _iban.text.replaceAll(' ', '').toUpperCase(),
          'manual_swift_code': _swift.text.trim(),
        } else ...{
          'manual_crypto_address': _address.text.trim(),
          'manual_crypto_network': _network,
        },
      };
      Future<Response<dynamic>> send([String? code]) => ref
          .read(crmDioProvider)
          .post('/withdrawals/', data: FormData.fromMap({...fields, if (code != null) 'otp_code': code}));
      final res = await sendWithWithdrawOtp(context, send);
      if (res == null) {
        _error = 'Verification cancelled. The withdrawal was not submitted.';
        if (mounted) setState(() => _busy = false);
        return;
      }
      ref.invalidate(crmDashboardProvider);
      ref.invalidate(cashbackSummaryProvider);
      _done = crmMessage(res.data, 'Withdrawal request submitted. It is pending approval.');
    } on WithdrawOtpFailure catch (e) {
      _error = e.message;
    } on DioException catch (e) {
      _error = crmMessage(e, 'The withdrawal request failed. Please try again.');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(_withdrawProvider);
    final kyc = ref.watch(kycStatusProvider).valueOrNull;
    final networks = [if (!hideCryptoFunding) for (final n in (kyc?['crypto_network_options'] as List? ?? const [])) (n as Map).cast<String, dynamic>()];
    final fieldSettings = {for (final f in (kyc?['bank_field_settings'] as List? ?? const [])) '${(f as Map)['field_key']}': f.cast<String, dynamic>()};

    String label(String key, String fallback) => '${fieldSettings[key]?['label'] ?? fallback}';

    return PortalPage(
      title: 'Withdraw',
      child: data.when(
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => LoadErrorView(e, onRetry: () => ref.invalidate(_withdrawProvider)),
        data: (w) {
          if (_done != null) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                const SizedBox(height: 30),
                const Icon(Icons.check_circle, size: 64, color: Color(0xFF1B9E4B)),
                const SizedBox(height: 14),
                Text(_done!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Text('Status: pending approval', style: TextStyle(color: Theme.of(context).hintColor)),
                const SizedBox(height: 22),
                FilledButton(onPressed: () => context.go('/home'), style: navyButton(), child: const Text('Back to Home')),
              ]),
            );
          }
          final m = _selected(w);
          return ListView(padding: const EdgeInsets.all(16), children: [
            if (!w.allowed) ...[
              ErrorBox(w.reason.isEmpty ? 'Withdrawals are not available right now.' : w.reason),
              const SizedBox(height: 12)
            ],
            if ((w.directEnabled && w.accounts.isNotEmpty) || w.cashback != null) ...[
              DropdownButtonFormField<String>(
                key: const ValueKey('source'),
                initialValue: _sourceKey(w),
                isExpanded: true,
                decoration: portalField(context, 'Withdraw from'),
                items: [
                  DropdownMenuItem(value: 'wallet', child: Text('My Wallet — ${w.wallet.toStringAsFixed(2)} USD')),
                  if (w.cashback != null)
                    DropdownMenuItem(
                        value: 'cashback',
                        child: Text('Cashback — ${w.cashback!.available.toStringAsFixed(2)} ${w.cashback!.currency}')),
                  if (w.directEnabled)
                    for (final a in w.accounts)
                      DropdownMenuItem(
                          value: a.key,
                          child: Text('${a.label} — Balance ${a.balance.toStringAsFixed(2)}', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: _busy
                    ? null
                    : (v) => setState(() {
                          _source = v ?? 'wallet';
                          _error = null;
                        }),
              ),
              const SizedBox(height: 12),
            ],
            InfoCard(
              child: Builder(builder: (context) {
                final acct = _account(w);
                final cb = _fromCashback(w) ? w.cashback : null;
                final figure = cb != null
                    ? '${cb.available.toStringAsFixed(2)} ${cb.currency}'
                    : acct == null
                        ? '${w.wallet.toStringAsFixed(2)} USD'
                        : acct.withdrawable == null
                            ? 'Unavailable'
                            : '${acct.withdrawable!.toStringAsFixed(2)} ${acct.currency}';
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                      cb != null
                          ? 'CASHBACK AVAILABLE'
                          : acct == null
                              ? 'WALLET AVAILABLE'
                              : 'AVAILABLE TO WITHDRAW · ${acct.label}',
                      style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(figure, style: TextStyle(fontSize: 26, fontWeight: appW800, color: kNavy)),
                  if (acct != null) ...[
                    const SizedBox(height: 4),
                    Text('Balance ${acct.balance.toStringAsFixed(2)} ${acct.currency}. Open positions reduce what can be withdrawn.',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
                    if (acct.error.isNotEmpty) Text(acct.error, style: const TextStyle(fontSize: 12, color: Color(0xFFE5484D))),
                  ],
                ]);
              }),
            ),
            const SizedBox(height: 8),
            Text(
                _fromCashback(w)
                    ? 'Withdrawals are paid from your cashback balance. Admin approval completes the payout; a rejected request returns the amount. Minimum: ${w.cashback!.minTransfer.toStringAsFixed(2)} ${w.cashback!.currency}.'
                    : _account(w) == null
                        ? 'Withdrawals are paid from your wallet. Admin approval completes the payout.'
                        : 'The amount is taken from this trading account when the withdrawal is approved.',
                style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
            const SizedBox(height: 14),
            if (m == null)
              ErrorBox(w.methods.isEmpty ? 'No withdrawal methods are available right now.' : 'Withdrawal methods are temporarily unavailable.')
            else ...[
              Wrap(spacing: 8, children: [
                for (final x in w.methods)
                  ChoiceChip(
                    key: ValueKey('method-${x.key}'),
                    label: Text(x.label),
                    selected: x.key == m.key,
                    onSelected: x.enabled && !_busy
                        ? (_) => setState(() {
                              _method = x.key;
                              _clearDetails(); // nothing of the other method stays on screen
                            })
                        : null,
                  ),
              ]),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('amount'),
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: portalField(context, 'Amount (${m.currency})'),
              ),
              if (m.min > 0 || m.max > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 4),
                  child: Text(
                      [if (m.min > 0) 'Min ${m.min.toStringAsFixed(2)}', if (m.max > 0) 'Max ${m.max.toStringAsFixed(2)}'].join(' · '),
                      style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
                ),
              // Converted amount, as on the deposit screen: rebuilt as the amount is typed.
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _amount,
                builder: (context, v, _) {
                  final local = m.localAmount(double.tryParse(v.text.trim()) ?? 0);
                  if (local == null) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 8, left: 4),
                    child: Text.rich(TextSpan(children: [
                      const TextSpan(text: 'You will receive '),
                      TextSpan(text: '${portalMoney(local)} ${m.currency}', style: TextStyle(fontWeight: appW800)),
                      TextSpan(
                          text: '\nRate: 1 USD = ${portalMoney(m.exchangeRate)} ${m.currency}',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
                    ])),
                  );
                },
              ),
              const SizedBox(height: 12),
              if (m.accounts.isNotEmpty)
                DropdownButtonFormField<int>(
                  key: ValueKey('saved-${m.key}'),
                  initialValue: _savedId,
                  isExpanded: true,
                  decoration: portalField(context, m.key == 'bank' ? 'Verified bank account' : 'Verified wallet'),
                  items: [
                    for (final a in m.accounts)
                      DropdownMenuItem(value: a.id, child: Text(a.details.isEmpty ? a.label : '${a.label}\n${a.details}', overflow: TextOverflow.ellipsis, maxLines: 2)),
                  ],
                  onChanged: (v) => setState(() => _savedId = v),
                )
              else if (m.key == 'bank') ...[
                if (m.emptyHint.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(m.emptyHint, style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor))),
                TextField(key: const ValueKey('bank-name'), controller: _bankName, decoration: portalField(context, '${label('bank_name', 'Bank name')} *')),
                const SizedBox(height: 12),
                TextField(key: const ValueKey('acc-name'), controller: _accName, decoration: portalField(context, '${label('account_name', 'Account holder name')} *')),
                const SizedBox(height: 12),
                TextField(key: const ValueKey('acc-num'), controller: _accNum, decoration: portalField(context, label('account_number', 'Account number'))),
                const SizedBox(height: 12),
                TextField(key: const ValueKey('iban'), controller: _iban, textCapitalization: TextCapitalization.characters, decoration: portalField(context, label('iban', 'IBAN'))),
                const SizedBox(height: 12),
                TextField(key: const ValueKey('swift'), controller: _swift, textCapitalization: TextCapitalization.characters, decoration: portalField(context, label('swift_code', 'SWIFT code'))),
              ] else ...[
                if (m.emptyHint.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(m.emptyHint, style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor))),
                if (networks.isNotEmpty)
                  DropdownButtonFormField<String>(
                    key: const ValueKey('network'),
                    initialValue: _network,
                    decoration: portalField(context, 'Network *'),
                    items: [for (final n in networks) DropdownMenuItem(value: '${n['label']}', child: Text('${n['label']}'))],
                    onChanged: (v) => setState(() => _network = v),
                  )
                else
                  TextField(key: const ValueKey('network-text'), onChanged: (v) { _network = v.trim(); _onEdited(); }, decoration: portalField(context, 'Network * (e.g. TRC20)')),
                const SizedBox(height: 12),
                TextField(key: const ValueKey('address'), controller: _address, decoration: portalField(context, 'Wallet address *')),
              ],
            ],
            if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
            const SizedBox(height: 18),
            Builder(builder: (context) {
              // With a PIN or Face Lock on, the form must first pass "Verify & Proceed"; with neither, it submits directly.
              final needsCheck = ref.watch(appLockProvider.select((s) => s.enabled));
              final verified = !needsCheck || (m != null && _verifiedFor == _details(w, m));
              return FilledButton(
                key: ValueKey(verified ? 'submit' : 'verify'),
                onPressed: (_busy || _verifying || !w.allowed || m == null) ? null : () => verified ? _submit(w, m, networks) : _verify(w, m, networks),
                style: navyButton(),
                child: Text(_busy ? 'Submitting…' : verified ? 'Submit Withdrawal' : (_verifying ? 'Verifying…' : 'Verify & Proceed')),
              );
            }),
          ]);
        },
      ),
    );
  }
}

/// The code check ended without a request (the code ran out and no new one could be sent, for example).
class WithdrawOtpFailure implements Exception {
  WithdrawOtpFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Sends a withdrawal request. With withdrawal OTP on, the first call only emails a code (HTTP 200, otp_required);
/// this asks for it and sends the same request again with the code. Returns the final answer, or null when the
/// client cancelled. Throws [WithdrawOtpFailure] when no code can be used, and DioException for other failures.
Future<Response<dynamic>?> sendWithWithdrawOtp(BuildContext context, Future<Response<dynamic>> Function([String? code]) send) async {
  var res = await send();
  var otp = _otpInfo(res.data);
  String? otpError;
  while (otp != null) {
    if (!context.mounted) return null;
    final code = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => WithdrawOtpDialog(
        destination: '${otp!['otp_destination'] ?? ''}',
        message: crmMessage(res.data, 'A verification code was sent to your email.'),
        resendIn: (otp['otp_resend_in'] as num?)?.toInt() ?? 60,
        error: otpError,
      ),
    );
    if (code == null) return null;
    try {
      if (code == WithdrawOtpDialog.resend) {
        res = await send();
        otp = _otpInfo(res.data);
        otpError = null;
        continue;
      }
      res = await send(code);
      otp = _otpInfo(res.data);
    } on DioException catch (e) {
      if (e.response?.statusCode != 400) rethrow;
      otpError = crmMessage(e, 'Invalid verification code.');
      // The code is gone (expired, used, too many tries, details changed): the next try needs a new one.
      if (otpError.toLowerCase().contains('request a new code')) {
        res = await send();
        otp = _otpInfo(res.data);
      }
      if (otp == null) throw WithdrawOtpFailure(otpError);
    }
  }
  return res;
}

/// The OTP part of a `/withdrawals/` answer, or null when the request went through without one.
Map<String, dynamic>? _otpInfo(Object? body) {
  final data = body is Map ? body['data'] : null;
  return data is Map && data['otp_required'] == true ? data.cast<String, dynamic>() : null;
}

/// Asks for the 6-digit code emailed for a withdrawal. Pops the code, [resend] for a new code, or null to cancel.
class WithdrawOtpDialog extends StatefulWidget {
  const WithdrawOtpDialog(
      {super.key, required this.destination, required this.message, this.resendIn = 60, this.error});

  static const resend = '__resend__';

  final String destination;
  final String message;
  final int resendIn;
  final String? error;

  @override
  State<WithdrawOtpDialog> createState() => _WithdrawOtpDialogState();
}

class _WithdrawOtpDialogState extends State<WithdrawOtpDialog> {
  final _code = TextEditingController();
  Timer? _timer;
  late int _wait = widget.resendIn;
  String? _local;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_wait <= 0) {
        t.cancel();
        return;
      }
      setState(() => _wait--);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    super.dispose();
  }

  void _confirm() {
    final v = _code.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(v)) {
      setState(() => _local = 'Enter the 6-digit code from the email.');
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final err = _local ?? widget.error;
    return AlertDialog(
      key: const ValueKey('withdraw-otp-dialog'),
      title: const Text('Email verification'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.destination.isEmpty ? widget.message : 'Enter the 6-digit code we sent to ${widget.destination}.'),
        const SizedBox(height: 14),
        TextField(
          key: const ValueKey('withdraw-otp-code'),
          controller: _code,
          autofocus: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 8),
          decoration: InputDecoration(counterText: '', hintText: '000000', errorText: err, errorMaxLines: 3),
          onChanged: (_) {
            if (_local != null) setState(() => _local = null);
          },
          onSubmitted: (_) => _confirm(),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('withdraw-otp-resend'),
            onPressed: _wait > 0 ? null : () => Navigator.of(context).pop(WithdrawOtpDialog.resend),
            child: Text(_wait > 0 ? 'Resend code in ${_wait}s' : 'Resend code'),
          ),
        ),
      ]),
      actions: [
        TextButton(
            key: const ValueKey('withdraw-otp-cancel'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel')),
        FilledButton(
            key: const ValueKey('withdraw-otp-confirm'),
            onPressed: _confirm,
            style: navyButton(),
            child: const Text('Confirm')),
      ],
    );
  }
}
