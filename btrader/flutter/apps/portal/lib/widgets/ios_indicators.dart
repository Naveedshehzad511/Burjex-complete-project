import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'color_picker.dart';
import 'ios_glass.dart';

/// iPhone: MT5 iOS "Indicators" → "Add Indicator" → indicator properties, as full iOS pages (grouped white cards on
/// the system grey). Same indicator list and settings as the sheet used elsewhere ([chartIndicatorsProvider]).

const _kIndicatorsRoute = 'ios-indicators';
const _blue = Color(0xFF007AFF);

/// Colours of an iOS grouped page in the current brightness.
class IosPalette {
  IosPalette(BuildContext context) : light = Theme.of(context).brightness == Brightness.light;
  final bool light;
  Color get bg => light ? const Color(0xFFF2F2F7) : Colors.black;
  Color get card => light ? Colors.white : const Color(0xFF1C1C1E);
  Color get ink => light ? Colors.black : Colors.white;
  Color get grey => light ? const Color(0xFF8A8A8E) : const Color(0xFF98989F);
  Color get sep => light ? const Color(0xFFE5E5EA) : const Color(0xFF38383A);
  Color get pressed => light ? const Color(0xFFE5E5EA) : const Color(0xFF2C2C2E);
}

/// MT5 iOS page header: round back button, centred title, optional round action on the right.
class IosPageHeader extends StatelessWidget implements PreferredSizeWidget {
  const IosPageHeader({super.key, required this.title, this.trailing, this.backKey, this.onBack});
  final String title;
  final Widget? trailing;
  final Key? backKey;

  /// What the back button does; by default the page is popped.
  final VoidCallback? onBack;

  @override
  Size get preferredSize => const Size.fromHeight(56);

  @override
  Widget build(BuildContext context) {
    final p = IosPalette(context);
    return SafeArea(
      bottom: false,
      child: SizedBox(
        height: 56,
        child: Stack(alignment: Alignment.center, children: [
          Text(title, style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700, color: p.ink)),
          Positioned(
            left: 12,
            child: IosRoundIcon(key: backKey ?? const ValueKey('ios-page-back'), icon: Icons.arrow_back_ios_new, onTap: onBack ?? () => Navigator.of(context).maybePop()),
          ),
          if (trailing != null) Positioned(right: 12, child: trailing!),
        ]),
      ),
    );
  }
}

/// A 40 pt round button: white with a dark glyph, or [filled] blue with a white glyph (MT5's ✓ / trash).
class IosRoundIcon extends StatelessWidget {
  const IosRoundIcon({super.key, required this.icon, required this.onTap, this.filled = false, this.size = 20});
  final IconData icon;
  final VoidCallback? onTap;
  final bool filled;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = IosPalette(context);
    return Material(
      color: filled ? _blue : p.card,
      shape: const CircleBorder(),
      elevation: filled ? 0 : 1,
      shadowColor: Colors.black26,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(width: 40, height: 40, child: Icon(icon, size: size, color: filled ? Colors.white : p.ink)),
      ),
    );
  }
}

/// A grouped white card with hairlines between its rows.
class IosGroup extends StatelessWidget {
  const IosGroup({super.key, required this.children, this.margin = const EdgeInsets.symmetric(horizontal: 16)});
  final List<Widget> children;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final p = IosPalette(context);
    return Padding(
      padding: margin,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ColoredBox(
          color: p.card,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) Divider(height: 0.5, thickness: 0.5, indent: 16, color: p.sep),
              children[i],
            ],
          ]),
        ),
      ),
    );
  }
}

/// Section title over a group ("Trend", "Parameters", …).
class IosSectionTitle extends StatelessWidget {
  const IosSectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(32, 22, 16, 7),
        child: Text(text, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IosPalette(context).grey)),
      );
}

/// One row of a group: title, optional value / trailing widget, optional chevron.
class IosRow extends StatelessWidget {
  const IosRow({super.key, required this.title, this.value, this.trailing, this.onTap, this.chevron = false, this.titleColor, this.leading, this.subtitle});
  final String title;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool chevron;
  final Color? titleColor;
  final Widget? leading;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final p = IosPalette(context);
    return InkWell(
      onTap: onTap,
      highlightColor: p.pressed,
      splashColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: subtitle == null ? 46 : 60),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(children: [
            if (leading != null) ...[leading!, const SizedBox(width: 12)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, style: TextStyle(fontSize: 17.5, height: 1.2, fontWeight: FontWeight.w500, color: titleColor ?? p.ink)),
                if (subtitle != null) Text(subtitle!, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: p.grey)),
              ]),
            ),
            if (value != null) Text(value!, style: TextStyle(fontSize: 17.5, height: 1.2, fontWeight: FontWeight.w500, color: p.grey)),
            if (trailing != null) trailing!,
            if (chevron) Padding(padding: const EdgeInsets.only(left: 4), child: Icon(Icons.chevron_right, size: 20, color: p.grey)),
          ]),
        ),
      ),
    );
  }
}

// --- names and grouping, as MT5 iOS lists them ---------------------------------------------------------------

const _maTypes = [IndicatorType.sma, IndicatorType.ema, IndicatorType.smma, IndicatorType.wma];
String _maMethod(IndicatorType t) => switch (t) {
      IndicatorType.ema => 'Exponential',
      IndicatorType.smma => 'Smoothed',
      IndicatorType.wma => 'Linear Weighted',
      _ => 'Simple',
    };

/// MT5's full name of an indicator type ("Moving Average" for all four MA methods).
String mt5IndicatorName(IndicatorType t) => switch (t) {
      IndicatorType.sma || IndicatorType.ema || IndicatorType.wma || IndicatorType.smma => 'Moving Average',
      IndicatorType.rsi => 'Relative Strength Index',
      IndicatorType.atr => 'Average True Range',
      IndicatorType.cci => 'Commodity Channel Index',
      IndicatorType.stochastic => 'Stochastic Oscillator',
      IndicatorType.adx => 'Average Directional Movement Index Wilder',
      IndicatorType.ichimoku => 'Ichimoku Kinko Hyo',
      IndicatorType.volume => 'Volumes',
      IndicatorType.dema => 'Double Exponential Moving Average',
      IndicatorType.tema => 'Triple Exponential Moving Average',
      IndicatorType.frama => 'Fractal Adaptive Moving Average',
      _ => t.displayName,
    };

/// One entry of the Add Indicator list per MT5 indicator, grouped, alphabetical within each group.
Map<IndicatorCategory, List<IndicatorType>> _addList() => {
      for (final c in IndicatorCategory.values)
        c: IndicatorType.values.where((t) => t.category == c && !(_maTypes.contains(t) && t != IndicatorType.sma)).toList()
          ..sort((a, b) => mt5IndicatorName(a).compareTo(mt5IndicatorName(b))),
    };

/// Short line under an added indicator: its settings, e.g. "20, Exponential, Close".
String _settingsText(IndicatorConfig c) {
  final t = c.type;
  final parts = <String>[
    for (final f in t.paramFields) f.isInt ? '${c.paramInt(f.key)}' : _fmt(c.paramDouble(f.key)),
    if (_maTypes.contains(t)) _maMethod(t),
    if (t.usesSource) c.source.label,
  ];
  return parts.join(', ');
}

String _fmt(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : double.parse(v.toStringAsFixed(3)).toString();

// --- pages ----------------------------------------------------------------------------------------------------

/// Opens MT5's Indicators page.
Future<void> showIosIndicators(BuildContext context) => Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
      settings: const RouteSettings(name: _kIndicatorsRoute),
      builder: (_) => const IosIndicatorsScreen(),
    ));

class IosIndicatorsScreen extends ConsumerWidget {
  const IosIndicatorsScreen({super.key});

  void _add(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const IosAddIndicatorScreen()));

  void _edit(BuildContext context, IndicatorConfig c) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => IosIndicatorPropertiesScreen(config: c, isNew: false)));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = IosPalette(context);
    final list = ref.watch(chartIndicatorsProvider);
    final ctrl = ref.read(chartIndicatorsProvider.notifier);
    final main = list.where((c) => c.type.isOverlay).toList();
    final panes = list.where((c) => !c.type.isOverlay).toList();

    Widget row(IndicatorConfig c) => Dismissible(
          key: ValueKey('ios-ind-${c.id}'),
          direction: DismissDirection.endToStart,
          background: Container(
            color: kIosSystemRed,
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            child: const Text('Delete', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
          ),
          onDismissed: (_) => ctrl.remove(c.id),
          child: IosRow(
            key: ValueKey('ios-ind-row-${c.id}'),
            title: mt5IndicatorName(c.type),
            subtitle: _settingsText(c).isEmpty ? null : _settingsText(c),
            titleColor: c.enabled ? null : p.grey,
            leading: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(color: Color(c.colors.isNotEmpty ? c.colors.first : c.type.defaultColors.first), shape: BoxShape.circle),
            ),
            chevron: true,
            onTap: () => _edit(context, c),
          ),
        );

    Widget windowTitle(String t, Key key) => InkWell(
          key: key,
          onTap: () => _add(context),
          highlightColor: p.pressed,
          splashColor: Colors.transparent,
          child: SizedBox(
            height: 50,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Expanded(child: Text(t, style: const TextStyle(fontSize: 17.5, fontWeight: FontWeight.w600, color: _blue))),
                const Icon(Icons.add_circle_outline, size: 22, color: _blue),
              ]),
            ),
          ),
        );

    return Scaffold(
      backgroundColor: p.bg,
      appBar: const IosPageHeader(title: 'Indicators', backKey: ValueKey('ios-indicators-back')),
      body: ListView(padding: const EdgeInsets.only(top: 12, bottom: 32), children: [
        IosGroup(children: [
          windowTitle('Main window', const ValueKey('ios-ind-main-window')),
          for (final c in main) row(c),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 7, 16, 0),
          child: Text('To add an indicator tap window title', style: TextStyle(fontSize: 13, color: p.grey)),
        ),
        for (var i = 0; i < panes.length; i++) ...[
          const SizedBox(height: 18),
          IosGroup(children: [
            windowTitle('Indicator window ${i + 1}', ValueKey('ios-ind-window-${i + 1}')),
            row(panes[i]),
          ]),
        ],
        if (list.isNotEmpty) ...[
          const SizedBox(height: 26),
          IosGroup(children: [
            InkWell(
              key: const ValueKey('ios-ind-delete-all'),
              onTap: () => _confirmDeleteAll(context, ctrl),
              child: const SizedBox(height: 46, child: Center(child: Text('Delete All', style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w500, color: kIosSystemRed)))),
            ),
          ]),
        ],
      ]),
    );
  }

  void _confirmDeleteAll(BuildContext context, ChartIndicatorsController ctrl) {
    showGlassMenu(context, title: 'Delete all indicators?', actions: [
      GlassMenuAction('Delete All', ctrl.clear, destructive: true, key: const ValueKey('ios-ind-delete-all-confirm')),
    ]);
  }
}

class IosAddIndicatorScreen extends StatelessWidget {
  const IosAddIndicatorScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = IosPalette(context);
    final groups = _addList();
    return Scaffold(
      backgroundColor: p.bg,
      appBar: const IosPageHeader(title: 'Add Indicator'),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        for (final e in groups.entries) ...[
          IosSectionTitle(e.key.label),
          IosGroup(children: [
            for (final t in e.value)
              IosRow(
                key: ValueKey('ios-add-ind-${t.name}'),
                title: mt5IndicatorName(t),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => IosIndicatorPropertiesScreen(config: IndicatorConfig.defaults(t, 'new-${t.name}'), isNew: true),
                )),
              ),
          ]),
        ],
      ]),
    );
  }
}

/// MT5 indicator properties: Parameters (periods, MA method, Apply to), Style (a colour per line), then for an
/// indicator already on the chart Show on chart and Delete. ✓ saves (adds a new one); back discards.
class IosIndicatorPropertiesScreen extends ConsumerStatefulWidget {
  const IosIndicatorPropertiesScreen({super.key, required this.config, required this.isNew});
  final IndicatorConfig config;
  final bool isNew;

  @override
  ConsumerState<IosIndicatorPropertiesScreen> createState() => _IosIndicatorPropertiesScreenState();
}

class _IosIndicatorPropertiesScreenState extends ConsumerState<IosIndicatorPropertiesScreen> {
  late IndicatorType _type = widget.config.type;
  late final Map<String, double> _params = {...widget.config.type.defaultParams, ...widget.config.params};
  late IndicatorSource _source = widget.config.source;
  late final List<int> _colors = [...widget.config.colors];
  late bool _enabled = widget.config.enabled;

  int _color(int i) => i < _colors.length ? _colors[i] : (_type.defaultColors.isNotEmpty ? _type.defaultColors[i % _type.defaultColors.length] : 0xFF2196F3);

  /// Back to the Indicators page (past Add Indicator when this one was new).
  void _close() {
    final nav = Navigator.of(context);
    if (!widget.isNew) {
      nav.pop();
      return;
    }
    nav.popUntil((r) => r.settings.name == _kIndicatorsRoute || r.isFirst);
  }

  void _save() {
    final ctrl = ref.read(chartIndicatorsProvider.notifier);
    final colors = [for (var i = 0; i < _type.lineLabels.length; i++) _color(i)];
    final cfg = IndicatorConfig(
      id: widget.isNew ? '${_type.name}-${DateTime.now().microsecondsSinceEpoch}' : widget.config.id,
      type: _type,
      enabled: widget.isNew ? true : _enabled,
      source: _source,
      params: {for (final f in _type.paramFields) f.key: _params[f.key] ?? _type.defaultParams[f.key] ?? f.min},
      colors: colors,
    );
    widget.isNew ? ctrl.addConfig(cfg) : ctrl.update(cfg);
    HapticFeedback.selectionClick();
    _close();
  }

  Future<void> _typeValue(IndicatorParamField f) async {
    final cur = _params[f.key] ?? f.min;
    final ctl = TextEditingController(text: f.isInt ? cur.round().toString() : _fmt(cur));
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(f.label),
        content: TextField(
          key: const ValueKey('ios-ind-value-field'),
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.numberWithOptions(decimal: !f.isInt),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(f.isInt ? r'[0-9]' : r'[0-9.]'))],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(key: const ValueKey('ios-ind-value-ok'), onPressed: () => Navigator.pop(ctx, double.tryParse(ctl.text)), child: const Text('OK')),
        ],
      ),
    );
    if (v != null) _setParam(f, v);
  }

  void _setParam(IndicatorParamField f, double v) {
    final c = v.clamp(f.min, f.max).toDouble();
    setState(() => _params[f.key] = f.isInt ? c.roundToDouble() : double.parse(c.toStringAsFixed(3)));
  }

  @override
  Widget build(BuildContext context) {
    final p = IosPalette(context);
    final ctrl = ref.read(chartIndicatorsProvider.notifier);

    Widget stepper(IndicatorParamField f) {
      final v = _params[f.key] ?? f.min;
      final step = f.step ?? (f.isInt ? 1.0 : 0.1);
      Widget b(String t, double d, String k) => GestureDetector(
            key: ValueKey('ios-ind-${f.key}-$k'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _setParam(f, (_params[f.key] ?? f.min) + d), // the current value, so quick taps all count
            child: SizedBox(width: 40, height: 40, child: Center(child: Text(t, style: const TextStyle(fontSize: 24, color: _blue, fontWeight: FontWeight.w300)))),
          );
      return Row(mainAxisSize: MainAxisSize.min, children: [
        b('−', -step, 'minus'),
        GestureDetector(
          onTap: () => _typeValue(f),
          child: SizedBox(
            width: 64,
            child: Text(f.isInt ? v.round().toString() : _fmt(v),
                key: ValueKey('ios-ind-${f.key}-value'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 17.5, fontWeight: FontWeight.w500, color: _blue, fontFeatures: [FontFeature.tabularFigures()])),
          ),
        ),
        b('+', step, 'plus'),
      ]);
    }

    final labels = _type.lineLabels;
    return Scaffold(
      backgroundColor: p.bg,
      appBar: IosPageHeader(
        title: mt5IndicatorName(_type),
        trailing: IosRoundIcon(key: const ValueKey('ios-ind-save'), icon: Icons.check, filled: true, size: 24, onTap: _save),
      ),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        if (_type.paramFields.isNotEmpty || _maTypes.contains(_type) || _type.usesSource) ...[
          const IosSectionTitle('Parameters'),
          IosGroup(children: [
            for (final f in _type.paramFields) IosRow(title: f.label, trailing: stepper(f)),
            if (_maTypes.contains(_type))
              IosRow(
                key: const ValueKey('ios-ind-method'),
                title: 'Method',
                value: _maMethod(_type),
                chevron: true,
                onTap: () => showGlassMenu(context, title: 'Method', actions: [
                  for (final t in _maTypes)
                    GlassMenuAction(_maMethod(t), () => setState(() => _type = t), key: ValueKey('ios-ind-method-${t.name}')),
                ]),
              ),
            if (_type.usesSource)
              IosRow(
                key: const ValueKey('ios-ind-source'),
                title: 'Apply to',
                value: _source.label,
                chevron: true,
                onTap: () => showGlassMenu(context, title: 'Apply to', actions: [
                  for (final s in IndicatorSource.values) GlassMenuAction(s.label, () => setState(() => _source = s), key: ValueKey('ios-ind-source-${s.name}')),
                ]),
              ),
          ]),
        ],
        if (labels.isNotEmpty) ...[
          const IosSectionTitle('Style'),
          IosGroup(children: [
            for (var i = 0; i < labels.length; i++)
              IosRow(
                key: ValueKey('ios-ind-color-$i'),
                title: labels[i],
                trailing: Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(color: Color(_color(i)), shape: BoxShape.circle, border: Border.all(color: p.sep)),
                ),
                onTap: () async {
                  final c = await showChartColorPicker(context, title: labels[i], initial: Color(_color(i)));
                  if (c == null) return;
                  setState(() {
                    while (_colors.length <= i) {
                      _colors.add(_color(_colors.length));
                    }
                    _colors[i] = c.toARGB32();
                  });
                },
              ),
          ]),
        ],
        if (!widget.isNew) ...[
          const SizedBox(height: 26),
          IosGroup(children: [
            IosRow(
              title: 'Show on chart',
              trailing: Switch.adaptive(
                key: const ValueKey('ios-ind-enabled'),
                value: _enabled,
                activeTrackColor: const Color(0xFF34C759),
                onChanged: (v) => setState(() => _enabled = v),
              ),
            ),
          ]),
          const SizedBox(height: 26),
          IosGroup(children: [
            InkWell(
              key: const ValueKey('ios-ind-delete'),
              onTap: () {
                ctrl.remove(widget.config.id);
                Navigator.of(context).pop();
              },
              child: const SizedBox(height: 46, child: Center(child: Text('Delete', style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w500, color: kIosSystemRed)))),
            ),
          ]),
        ],
      ]),
    );
  }
}
