import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../crm/crm.dart';
import '../session/sessions.dart';
import '../state/movers.dart';
import 'portal_ui.dart';

/// Which carousel.
enum MoversSide { gainers, losers }

String _categoryLabel(String c) {
  switch (c) {
    case 'COMMODITIES':
      return 'Commodities';
    case 'CRYPTO':
      return 'Crypto';
    case 'INDICES':
      return 'Indices';
    case 'STOCKS':
      return 'Stocks';
    case 'FOREX':
      return 'Forex';
    default:
      return c;
  }
}

/// "Top Gainers" / "Top Losers" on Home: a horizontally swipeable row of up to five cards (the strongest mover of
/// each of Commodities, Crypto, Indices, Stocks and Forex, then the next strongest). It loads on its own, apart from the
/// rest of the screen, and says so when it is loading, stale, empty or cannot be reached.
class MoversSection extends ConsumerWidget {
  const MoversSection({super.key, required this.side});
  final MoversSide side;

  bool get _gainers => side == MoversSide.gainers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A client with no trading account has no instruments to rank: nothing to show (never a spinner that never ends).
    final hasAccounts = ref.watch(crmDashboardProvider.select((d) => d.valueOrNull?.accounts.isNotEmpty ?? true));
    if (!hasAccounts) return const SizedBox.shrink();
    final state = ref.watch(moversProvider);
    final sessionError = ref.watch(tradingSessionProvider.select((s) => s.error));
    final hint = Theme.of(context).hintColor;

    final data = state.data;
    final cards = data == null ? const <Mover>[] : (_gainers ? data.gainers : data.losers);

    Widget body;
    if (data == null && (state.failed || sessionError != null)) {
      body = InfoCard(
        child: Row(children: [
          Icon(Icons.cloud_off_outlined, size: 20, color: hint),
          const SizedBox(width: 10),
          Expanded(child: Text('Market movers are unavailable right now.', style: TextStyle(color: hint, fontSize: 13.5))),
          TextButton(onPressed: () => ref.read(moversProvider.notifier).refresh(), child: const Text('Retry')),
        ]),
      );
    } else if (data == null) {
      body = const _SkeletonRow();
    } else if (cards.isEmpty) {
      body = InfoCard(
        child: Text(_gainers ? 'No gainers yet today.' : 'No losers yet today.', style: TextStyle(color: hint, fontSize: 13.5)),
      );
    } else {
      body = _CardsRow(cards: cards, gainers: _gainers);
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 22),
      Row(children: [
        Expanded(child: Text(_gainers ? 'Top Gainers' : 'Top Losers', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        // A failed refresh, or a side the server sent empty: these are the last good cards, from then.
        if (data != null && (state.stale || (_gainers ? data.gainersAsOf : data.losersAsOf) != data.asOf))
          _StaleNote(asOf: _gainers ? data.gainersAsOf : data.losersAsOf)
        else if (cards.isNotEmpty && cards.every((m) => !m.live))
          const _LastSessionNote(),
      ]),
      const SizedBox(height: 12),
      body,
    ]);
  }
}

/// "Updated 14:32" while the latest refresh has failed: the cards on screen are the last good ones.
class _StaleNote extends StatelessWidget {
  const _StaleNote({required this.asOf});
  final DateTime asOf;
  @override
  Widget build(BuildContext context) {
    final t = TimeOfDay.fromDateTime(serverTime(asOf));
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return Row(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.history, size: 15, color: Color(0xFFB7791F)),
      const SizedBox(width: 4),
      Text('Updated $hh:$mm', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
    ]);
  }
}

/// The market is closed for every card shown: they are each symbol's last trading day, not live moves.
class _LastSessionNote extends StatelessWidget {
  const _LastSessionNote();
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.history, size: 15, color: Theme.of(context).hintColor),
        const SizedBox(width: 4),
        Text('Last session', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
      ]);
}

/// The cards, side by side, scrolling sideways. The card width follows the screen width, the height follows the content.
class _CardsRow extends StatelessWidget {
  const _CardsRow({required this.cards, required this.gainers});
  final List<Mover> cards;
  final bool gainers;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth * 0.46).clamp(132.0, 240.0);
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          child: IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final m in cards)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: SizedBox(width: w, child: _MoverCard(mover: m, scale: (w / 190).clamp(0.88, 1.0))),
                ),
            ]),
          ),
        );
      });
}

class _MoverCard extends StatelessWidget {
  const _MoverCard({required this.mover, this.scale = 1.0});
  final Mover mover;

  /// Text scale from the card's width (a narrow phone gets slightly smaller text, never larger than the base sizes).
  final double scale;

  @override
  Widget build(BuildContext context) {
    final tc = Theme.of(context).extension<TradeColors>()!;
    final up = mover.changePct >= 0;
    // Gainers green, losers red (the theme's profit colour is blue, which is not what a mover should read as).
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = up ? (dark ? const Color(0xFF2ECC71) : const Color(0xFF16A34A)) : tc.loss;
    final hint = Theme.of(context).hintColor;
    final pct = '${up ? '+' : ''}${mover.changePct.toStringAsFixed(2)}%';
    // A white card: a round badge (the symbol's first letters, coloured by category) and the symbol, the price large,
    // the day's change underneath in green or red.
    final badge = _badgeColor(mover.category, mover.symbol);
    final letters = mover.symbol.replaceAll(RegExp(r'[^A-Za-z]'), '');
    return Container(
      padding: EdgeInsets.fromLTRB(14 * scale, 12, 14 * scale, 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [BoxShadow(color: Color(0x0D000000), blurRadius: 6, offset: Offset(0, 1))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Tooltip(
            message: _categoryLabel(mover.category),
            child: Container(
              width: 30 * scale,
              height: 30 * scale,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: badge, shape: BoxShape.circle),
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: FittedBox(
                  child: Text(letters.length >= 3 ? letters.substring(0, 3).toUpperCase() : (letters.isEmpty ? '•' : letters.toUpperCase()),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 11)),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(mover.symbol, maxLines: 1, style: TextStyle(fontSize: 14.5 * scale, fontWeight: FontWeight.w800)),
            ),
          ),
        ]),
        const SizedBox(height: 4),
        Text(mover.name.isEmpty ? ' ' : mover.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11 * scale, color: hint)),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(mover.price.toStringAsFixed(mover.digits), maxLines: 1, style: TextStyle(fontSize: 17 * scale, fontWeight: FontWeight.w800)),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text('${up ? '▲' : '▼'} $pct', maxLines: 1, style: TextStyle(fontSize: 12.5 * scale, fontWeight: FontWeight.w800, color: color)),
        ),
      ]),
    );
  }
}

/// Badge colour of a mover: gold for metals, orange for crypto, a fixed colour per symbol otherwise.
Color _badgeColor(String category, String symbol) {
  final c = category.toUpperCase();
  final s = symbol.toUpperCase();
  if (s.startsWith('XAU') || s.startsWith('XAG') || c.contains('METAL') || c == 'COMMODITIES') return const Color(0xFFB8860B);
  if (c.contains('CRYPTO') || s.startsWith('BTC') || s.startsWith('ETH')) return const Color(0xFFE8850C);
  const palette = [Color(0xFF1E40AF), Color(0xFF0F766E), Color(0xFF7C3AED), Color(0xFFBE185D), Color(0xFF0369A1), Color(0xFF15803D)];
  return palette[s.codeUnits.fold<int>(0, (a, b) => a + b) % palette.length];
}

/// Placeholder cards while the first answer is on its way (the rest of Home is already usable).
class _SkeletonRow extends StatefulWidget {
  const _SkeletonRow();
  @override
  State<_SkeletonRow> createState() => _SkeletonRowState();
}

class _SkeletonRowState extends State<_SkeletonRow> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).colorScheme.onSurface;
    return LayoutBuilder(builder: (context, box) {
      final w = (box.maxWidth * 0.46).clamp(132.0, 240.0);
      return AnimatedBuilder(
        animation: _c,
        builder: (_, __) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          child: Row(children: [
            for (var i = 0; i < 3; i++)
              Container(
                width: w,
                height: 138,
                margin: const EdgeInsets.only(right: 10),
                decoration: BoxDecoration(color: base.withValues(alpha: 0.05 + 0.06 * _c.value), borderRadius: BorderRadius.circular(16)),
              ),
          ]),
        ),
      );
    });
  }
}
