import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/chart_settings.dart';
import '../widgets/ios_glass.dart';
import 'chart_colors_screen.dart';

String chartLineTypeLabel(ChartLineType t) => switch (t) {
      ChartLineType.bar => 'Bar chart',
      ChartLineType.candles => 'Candlestick',
      ChartLineType.line => 'Line chart',
    };

/// MT5-style chart settings (phase 1: the screen and its saved state; see [ChartSettingsState]).
class ChartSettingsScreen extends ConsumerWidget {
  const ChartSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(chartSettingsProvider);
    final c = ref.read(chartSettingsProvider.notifier);
    if (iosGlass) return _IosChartSettings(s: s, c: c);

    Widget check(Key key, String title, String subtitle, bool value, ValueChanged<bool> onChanged) =>
        _SettingTile(
          key: key,
          title: title,
          subtitle: subtitle,
          onTap: () => onChanged(!value),
          trailing: Checkbox(value: value, onChanged: (v) => onChanged(v ?? false)),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        child: ListView(
          key: const ValueKey('chart-settings-list'),
          children: [
            _SettingTile(
              key: const ValueKey('cs-line-type'),
              title: 'Line type',
              subtitle: chartLineTypeLabel(s.lineType),
              onTap: () => _pick<ChartLineType>(
                context,
                title: 'Line type',
                values: ChartLineType.values,
                selected: s.lineType,
                label: chartLineTypeLabel,
                onPick: c.setLineType,
              ),
            ),
            check(const ValueKey('cs-trade-positions'), 'Trade positions',
                'Show position open prices on the chart', s.tradePositions, c.setTradePositions),
            check(const ValueKey('cs-trade-orders'), 'Trade orders',
                'Show pending order prices on the chart', s.tradeOrders, c.setTradeOrders),
            check(const ValueKey('cs-trade-history'), 'Trade history',
                'Show trade operations history on the chart', s.tradeHistory, c.setTradeHistory),
            check(const ValueKey('cs-grid'), 'Show grid', 'Show grid lines on the chart', s.showGrid, c.setShowGrid),
            check(const ValueKey('cs-profit-loss'), 'Profit/loss',
                'Show profit/loss for open positions', s.profitLoss, c.setProfitLoss),
            check(const ValueKey('cs-sl-tp'), 'SL/TP levels',
                'Show Stop Loss and Take Profit values on the chart', s.slTpLevels, c.setSlTpLevels),
            check(
                const ValueKey('cs-period-separators'),
                'Show period separators',
                'Show additional vertical lines on the chart indicating the higher timeframe borders',
                s.periodSeparators,
                c.setPeriodSeparators),
            check(const ValueKey('cs-ask-line'), 'Ask price line', 'Show Ask line', s.askLine, c.setAskLine),
            check(const ValueKey('cs-trade-notifications'), 'Trade notifications', 'Show trade notifications on the chart',
                s.tradeNotifications, c.setTradeNotifications),
            check(const ValueKey('cs-panel-bottom'), 'Trading panel at the bottom',
                'Show the trading panel at the bottom of the chart', s.tradingPanelAtBottom, c.setTradingPanelAtBottom),
            check(const ValueKey('cs-countdown'), 'Countdown to bar close', 'Show the remaining time until the current bar closes',
                s.countdown, c.setCountdown),
            check(const ValueKey('cs-free-movement'), 'Free chart movement', 'Free chart movement',
                s.freeChartMovement, c.setFreeChartMovement),
            _SettingTile(
              key: const ValueKey('cs-colors'),
              title: 'Colors',
              subtitle: 'Customize color scheme',
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChartColorsScreen())),
              last: true,
            ),
          ],
        ),
      ),
    );
  }

  /// MT5-style radio dialog: title, one radio row per value, Cancel.
  Future<void> _pick<T>(
    BuildContext context, {
    required String title,
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required ValueChanged<T> onPick,
  }) {
    return showDialog<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: Text(title),
          contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final v in values)
                InkWell(
                  key: ValueKey('cs-option-${label(v)}'),
                  onTap: () {
                    onPick(v);
                    Navigator.pop(ctx);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    child: Row(children: [
                      Icon(v == selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                          color: v == selected ? cs.primary : cs.onSurfaceVariant),
                      const SizedBox(width: 24),
                      Expanded(child: Text(label(v), style: Theme.of(ctx).textTheme.titleMedium)),
                    ]),
                  ),
                ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
        );
      },
    );
  }
}

class _SettingTile extends StatelessWidget {
  const _SettingTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.trailing,
    this.last = false,
  });
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: last ? Colors.transparent : t.dividerColor.withValues(alpha: 0.5))),
        ),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: t.textTheme.titleMedium),
              const SizedBox(height: 2),
              Text(subtitle, style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ]),
          ),
          if (trailing != null) trailing!,
        ]),
      ),
    );
  }
}

/// iPhone (MT5 iOS): grouped white cards on a grey page, a circular back button and a centred "Charts" title, the line
/// type picked in place with a check mark, and a green switch per setting. Same settings as the list above, nothing new.
class _IosChartSettings extends StatelessWidget {
  const _IosChartSettings({required this.s, required this.c});
  final ChartSettingsState s;
  final ChartSettingsController c;

  static const _green = Color(0xFF65C466);
  static const _blue = Color(0xFF2F7CF6);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final page = dark ? Colors.black : const Color(0xFFF2F2F7);
    final card = dark ? const Color(0xFF1C1C1E) : Colors.white;
    final ink = dark ? Colors.white : Colors.black;
    final line = dark ? const Color(0xFF38383A) : const Color(0xFFE3E3E8);
    final label = TextStyle(fontSize: 17.5, height: 1.2, fontWeight: FontWeight.w500, letterSpacing: 0, color: ink);

    Widget group(List<Widget> rows, {double inset = 20}) => Container(
          margin: const EdgeInsets.fromLTRB(14, 0, 14, 24),
          decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(26)),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) Padding(padding: EdgeInsets.only(left: inset, right: 14), child: Divider(height: 0.6, thickness: 0.6, color: line)),
              rows[i],
            ],
          ]),
        );

    Widget row({Key? key, Widget? leading, required String title, Widget? trailing, VoidCallback? onTap}) => InkWell(
          key: key,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44.5),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 14, 6),
              child: Row(children: [
                if (leading != null) ...[SizedBox(width: 26, child: Center(child: leading)), const SizedBox(width: 14)],
                Expanded(child: Text(title, style: label, maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (trailing != null) trailing,
              ]),
            ),
          ),
        );

    Widget toggle(Key key, String title, bool value, ValueChanged<bool> onChanged) => row(
          key: key,
          title: title,
          onTap: () => onChanged(!value),
          trailing: SizedBox(
            width: 51,
            height: 31,
            child: FittedBox(child: CupertinoSwitch(value: value, activeTrackColor: _green, onChanged: onChanged)),
          ),
        );

    Widget type(ChartLineType t, IconData? icon, String title) => row(
          key: ValueKey('cs-type-${t.name}'),
          leading: icon == null
              ? const CustomPaint(size: Size(22, 22), painter: _OhlcIconPainter(_blue))
              : Icon(icon, size: 22, color: _blue),
          title: title,
          onTap: () => c.setLineType(t),
          trailing: s.lineType == t ? const Icon(Icons.check_rounded, size: 26, color: _blue) : null,
        );

    final back = Material(
      color: card,
      shape: const CircleBorder(),
      elevation: 1.5,
      shadowColor: Colors.black26,
      child: InkWell(
        key: const ValueKey('cs-back'),
        customBorder: const CircleBorder(),
        onTap: () => Navigator.of(context).maybePop(),
        child: SizedBox(width: 44, height: 44, child: Icon(Icons.arrow_back_ios_new_rounded, size: 20, color: ink)),
      ),
    );

    return Scaffold(
      backgroundColor: page,
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          SizedBox(
            height: 52,
            width: double.infinity,
            child: Stack(alignment: Alignment.center, children: [
              Text('Charts', style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700, letterSpacing: 0, color: ink)),
              Positioned(left: 14, child: back),
            ]),
          ),
          Expanded(
            child: ListView(
              key: const ValueKey('chart-settings-list'),
              padding: const EdgeInsets.only(top: 20, bottom: 40),
              children: [
                group([
                  type(ChartLineType.bar, null, 'Bar Chart'),
                  type(ChartLineType.candles, Icons.candlestick_chart, 'Candlesticks'),
                  type(ChartLineType.line, Icons.show_chart_rounded, 'Line Chart'),
                ], inset: 60),
                group([
                  toggle(const ValueKey('cs-period-separators'), 'Period Separators', s.periodSeparators, c.setPeriodSeparators),
                  toggle(const ValueKey('cs-ask-line'), 'Ask Price Line', s.askLine, c.setAskLine),
                  toggle(const ValueKey('cs-countdown'), 'Countdown to Bar Close', s.countdown, c.setCountdown),
                  toggle(const ValueKey('cs-free-movement'), 'Free chart movement', s.freeChartMovement, c.setFreeChartMovement),
                  toggle(const ValueKey('cs-grid'), 'Show Grid', s.showGrid, c.setShowGrid),
                ]),
                group([
                  toggle(const ValueKey('cs-trade-orders'), 'Trade Orders', s.tradeOrders, c.setTradeOrders),
                  toggle(const ValueKey('cs-trade-positions'), 'Trade Positions', s.tradePositions, c.setTradePositions),
                  toggle(const ValueKey('cs-sl-tp'), 'SL/TP Levels', s.slTpLevels, c.setSlTpLevels),
                  toggle(const ValueKey('cs-profit-loss'), 'Profit/Loss', s.profitLoss, c.setProfitLoss),
                  toggle(const ValueKey('cs-trade-history'), 'Trade History', s.tradeHistory, c.setTradeHistory),
                  toggle(const ValueKey('cs-trade-notifications'), 'Trade Notifications', s.tradeNotifications, c.setTradeNotifications),
                  toggle(const ValueKey('cs-panel-bottom'), 'Trading Panel at the Bottom', s.tradingPanelAtBottom, c.setTradingPanelAtBottom),
                ]),
                group([
                  row(
                    key: const ValueKey('cs-colors'),
                    leading: Container(
                      width: 26,
                      height: 26,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: SweepGradient(colors: [
                          Color(0xFFFF3B30), Color(0xFFFFCC00), Color(0xFF34C759), Color(0xFF00C7FF),
                          Color(0xFF007AFF), Color(0xFFAF52DE), Color(0xFFFF3B30),
                        ]),
                      ),
                    ),
                    title: 'Colors',
                    trailing: Icon(Icons.chevron_right_rounded, size: 26, color: ink.withValues(alpha: 0.3)),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChartColorsScreen())),
                  ),
                ], inset: 60),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

/// MT5's Bar Chart icon: two OHLC bars (open tick left, close tick right).
class _OhlcIconPainter extends CustomPainter {
  const _OhlcIconPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    final w = size.width, h = size.height;
    void bar(double x, double top, double bottom, double open, double close) {
      canvas.drawLine(Offset(x, h * top), Offset(x, h * bottom), p);
      canvas.drawLine(Offset(x - w * 0.16, h * open), Offset(x, h * open), p);
      canvas.drawLine(Offset(x, h * close), Offset(x + w * 0.16, h * close), p);
    }
    bar(w * 0.3, 0.3, 0.9, 0.75, 0.42);
    bar(w * 0.7, 0.1, 0.72, 0.55, 0.22);
  }

  @override
  bool shouldRepaint(_OhlcIconPainter old) => old.color != color;
}
