import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../state/crypto_policy.dart';
import 'ios_glass.dart';

/// How close an account is to its margin call / stop-out, from the account's own levels (the engine's).
enum MarginRisk { none, near, call }

/// "Near" starts at 1.5x the margin-call level (150% for a 100% call), so the client is told before the call.
const kMarginNearFactor = 1.5;

MarginRisk marginRisk({required double margin, required double marginLevel, required int callLevel}) {
  // No open margin (no positions) or no figure yet: nothing to warn about.
  if (!(margin > 0) || !(marginLevel > 0) || !marginLevel.isFinite) return MarginRisk.none;
  if (marginLevel <= callLevel) return MarginRisk.call;
  if (marginLevel <= callLevel * kMarginNearFactor) return MarginRisk.near;
  return MarginRisk.none;
}

/// Margin-level points above the stop-out at which the Trade screen shows Margin, Free Margin and Margin Level in red
/// (5% when the stop-out is at 0: the last stretch before every position is closed).
const kMarginRedPoints = 5;

/// Whether the Trade screen's Margin / Free Margin / Margin Level are shown red.
bool marginInDanger({required double margin, required double marginLevel, required int stopOutLevel}) =>
    margin > 0 && marginLevel.isFinite && marginLevel <= stopOutLevel + kMarginRedPoints;

/// Banner on the Trade screen while the margin level is near or below the margin call. Information only: it moves
/// no money and closes nothing (closing stays in the Positions menu, with its own confirmation).
///
/// The client can close it with the ✕ in its corner. It stays closed while the Trade screen is open, but comes
/// back when the risk gets worse (near -> margin call), when the account changes, once the level has recovered
/// and drops again, and the next time the Trade screen is opened.
class MarginWarningBanner extends StatefulWidget {
  const MarginWarningBanner({
    super.key,
    required this.margin,
    required this.marginLevel,
    required this.callLevel,
    required this.stopOutLevel,
    this.accountLogin,
  });

  final double margin;
  final double marginLevel;
  final int callLevel;
  final int stopOutLevel;
  final String? accountLogin;

  @override
  State<MarginWarningBanner> createState() => _MarginWarningBannerState();
}

class _MarginWarningBannerState extends State<MarginWarningBanner> {
  /// The account and risk the client closed the banner for; null = not closed.
  (String?, MarginRisk)? _dismissed;

  MarginRisk get _risk => marginRisk(margin: widget.margin, marginLevel: widget.marginLevel, callLevel: widget.callLevel);

  @override
  void didUpdateWidget(covariant MarginWarningBanner old) {
    super.didUpdateWidget(old);
    final d = _dismissed;
    if (d == null) return;
    final risk = _risk;
    // Recovered, a different account, or a worse risk than the one closed: show it again next time.
    if (risk == MarginRisk.none || d.$1 != widget.accountLogin || risk.index > d.$2.index) _dismissed = null;
  }

  @override
  Widget build(BuildContext context) {
    final marginLevel = widget.marginLevel, callLevel = widget.callLevel;
    final stopOutLevel = widget.stopOutLevel, accountLogin = widget.accountLogin;
    final risk = _risk;
    if (risk == MarginRisk.none) return const SizedBox.shrink();
    if (_dismissed != null) return const SizedBox.shrink();
    final call = risk == MarginRisk.call;
    final fg = call ? const Color(0xFFB42318) : const Color(0xFFB45309);
    final bg = call ? const Color(0x1AE5484D) : const Color(0x1FF5B301);
    final border = call ? const Color(0x66E5484D) : const Color(0x99F5B301);
    final level = marginLevel.toStringAsFixed(marginLevel < 1000 ? 1 : 0);
    final title = call ? iosText('Margin Call — Margin Level $level%', 'Margin call — margin level $level%') : iosText('Margin Level $level% — close to Margin Call', 'Margin level $level% — close to margin call');
    // The iPhone app carries no deposit wording or button (App Store 3.2.2, see crypto_policy.dart).
    final advice = hideFunding ? 'Close or reduce positions to free margin.' : 'Add funds or reduce positions to free margin.';
    // A stop-out level of 0: every position is closed when the equity reaches 0.
    final body = stopOutLevel <= 0
        ? iosText('Margin Call at $callLevel%. All positions are closed automatically when Equity reaches 0. $advice',
            'Margin call at $callLevel%. All positions are closed automatically when equity reaches 0. $advice')
        : iosText('Margin Call at $callLevel%. At $stopOutLevel% positions are closed automatically (Stop Out). $advice', 'Margin call at $callLevel%. At $stopOutLevel% positions are closed automatically (stop-out). $advice');
    return Container(
      key: const ValueKey('margin-warning'),
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      padding: const EdgeInsets.fromLTRB(12, 10, 2, 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: border)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.warning_amber_rounded, color: fg, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontWeight: FontWeight.w700, color: fg, fontSize: 14)),
            const SizedBox(height: 2),
            Text(body, style: TextStyle(color: fg.withValues(alpha: 0.9), fontSize: 12.5, height: 1.3)),
            if (!hideFunding) ...[
              const SizedBox(height: 6),
              SizedBox(
                height: 30,
                child: FilledButton.tonal(
                  key: const ValueKey('margin-warning-deposit'),
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 14), visualDensity: VisualDensity.compact),
                  onPressed: () => context.push(accountLogin == null ? '/deposit' : '/deposit?account=$accountLogin'),
                  child: const Text('Deposit'),
                ),
              ),
            ],
          ]),
        ),
        // ✕: close the warning (it returns if the risk gets worse - see the class comment).
        SizedBox(
          width: 32,
          height: 28,
          child: IconButton(
            key: const ValueKey('margin-warning-close'),
            tooltip: 'Close',
            padding: EdgeInsets.zero,
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            color: fg,
            icon: const Icon(Icons.close),
            onPressed: () => setState(() => _dismissed = (accountLogin, risk)),
          ),
        ),
      ]),
    );
  }
}
