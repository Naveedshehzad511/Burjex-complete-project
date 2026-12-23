import 'package:btrader_core/btrader_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'drawing_style.dart';
import 'ios_glass.dart';
import 'ios_indicators.dart' show IosPalette, IosPageHeader, IosGroup, IosRow, IosSectionTitle;
import 'radial_chart_menu.dart' show radialToolIcon;

/// iPhone: MT5 iOS "Objects" → "Add Object" → Properties, as full iOS pages. Picking a tool goes back to the chart
/// with that tool armed (the same [onSelectTool] the drawing sheet uses); objects already on the symbol can be
/// hidden, edited or deleted here.

const _kObjectsRoute = 'ios-objects';
const _blue = Color(0xFF007AFF);

/// MT5's name of an object type.
String mt5ObjectName(DrawingType t) => switch (t) {
      DrawingType.horizontalLine => 'Horizontal Line',
      DrawingType.verticalLine => 'Vertical Line',
      DrawingType.trendline => 'Trendline',
      DrawingType.ray => 'Ray',
      DrawingType.arrow => 'Arrowed Line',
      DrawingType.cycleLines => 'Cycle Lines',
      DrawingType.equidistantChannel => 'Equidistant Channel',
      DrawingType.regressionChannel => 'Regression Channel',
      DrawingType.stdDevChannel => 'StdDev Channel',
      DrawingType.pitchfork => 'Andrews Pitchfork',
      DrawingType.gannLine => 'Gann Line',
      DrawingType.gannFan => 'Gann Fan',
      DrawingType.gannGrid => 'Gann Grid',
      DrawingType.fibRetracement => 'Fibonacci Retracement',
      DrawingType.fibTimeZones => 'Fibonacci Time Zones',
      DrawingType.fibFan => 'Fibonacci Fan',
      DrawingType.fibArcs => 'Fibonacci Arcs',
      DrawingType.fibChannel => 'Fibonacci Channel',
      DrawingType.fibExpansion => 'Fibonacci Expansion',
      DrawingType.elliottImpulse => 'Elliott Motive Wave',
      DrawingType.elliottCorrection => 'Elliott Corrective Wave',
      DrawingType.rectangle => 'Rectangle',
      DrawingType.triangle => 'Triangle',
      DrawingType.ellipse => 'Ellipse',
      DrawingType.text => 'Text',
      DrawingType.arrowUp => 'Arrow Up',
      DrawingType.arrowDown => 'Arrow Down',
      DrawingType.thumbsUp => 'Thumbs Up',
      DrawingType.thumbsDown => 'Thumbs Down',
      DrawingType.checkSign => 'Check Sign',
      DrawingType.stopSign => 'Stop Sign',
    };

/// MT5's order inside each group of the Add Object list.
const _order = [
  DrawingType.verticalLine, DrawingType.horizontalLine, DrawingType.trendline, DrawingType.ray, DrawingType.cycleLines, DrawingType.arrow,
  DrawingType.equidistantChannel, DrawingType.stdDevChannel, DrawingType.regressionChannel, DrawingType.pitchfork,
  DrawingType.gannLine, DrawingType.gannFan, DrawingType.gannGrid,
  DrawingType.fibRetracement, DrawingType.fibTimeZones, DrawingType.fibFan, DrawingType.fibArcs, DrawingType.fibChannel, DrawingType.fibExpansion,
  DrawingType.elliottImpulse, DrawingType.elliottCorrection,
  DrawingType.rectangle, DrawingType.triangle, DrawingType.ellipse,
  DrawingType.arrowUp, DrawingType.arrowDown, DrawingType.thumbsUp, DrawingType.thumbsDown, DrawingType.checkSign, DrawingType.stopSign,
];

/// The quick row under Add Object / Add Text (MT5: rectangle, horizontal, trendline, vertical, ellipse, arrowed line).
const _quick = [DrawingType.rectangle, DrawingType.horizontalLine, DrawingType.trendline, DrawingType.verticalLine, DrawingType.ellipse, DrawingType.arrow];

/// How to place [t] on the chart, for the hint shown while it is armed.
String placingHint(DrawingType t) {
  final name = mt5ObjectName(t);
  if (t == DrawingType.text) return '$name: tap where it goes';
  if (t.singlePoint) return '$name: tap the chart';
  if (t.anchorCount > 2) return '$name: touch and drag, then move its points';
  return '$name: touch and drag on the chart';
}

Future<void> showIosObjects(BuildContext context,
        {required String symbol, required int digits, required void Function(DrawingType) onSelectTool}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
      settings: const RouteSettings(name: _kObjectsRoute),
      builder: (_) => IosObjectsScreen(symbol: symbol, digits: digits, onSelectTool: onSelectTool),
    ));

/// Leaves the Objects pages (back to the chart) and arms [t].
void _arm(BuildContext context, DrawingType t, void Function(DrawingType) onSelectTool) {
  final nav = Navigator.of(context);
  nav.popUntil((r) => r.settings.name == _kObjectsRoute || r.isFirst);
  if (nav.canPop()) nav.pop();
  onSelectTool(t);
}

class IosObjectsScreen extends ConsumerWidget {
  const IosObjectsScreen({super.key, required this.symbol, required this.digits, required this.onSelectTool});
  final String symbol;
  final int digits;
  final void Function(DrawingType) onSelectTool;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = IosPalette(context);
    final ctrl = ref.read(chartDrawingsProvider.notifier);
    final mine = ref.watch(chartDrawingsProvider).where((d) => d.symbol == symbol).toList();
    final allHidden = mine.isNotEmpty && mine.every((d) => d.hidden);

    Widget topButton({required Key key, required IconData icon, required String label, required bool filled, required VoidCallback? onTap, Color? color}) =>
        Expanded(
          child: Material(
            color: filled ? _blue : p.card,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: key,
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: SizedBox(
                height: 44,
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(icon, size: 20, color: filled ? Colors.white : (color ?? p.ink)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500, color: filled ? Colors.white : (color ?? p.ink))),
                  ),
                ]),
              ),
            ),
          ),
        );

    return Scaffold(
      backgroundColor: p.bg,
      appBar: const IosPageHeader(title: 'Objects', backKey: ValueKey('ios-objects-back')),
      body: ListView(padding: const EdgeInsets.only(top: 12, bottom: 32), children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            topButton(
              key: const ValueKey('ios-objects-hide-all'),
              icon: allHidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
              label: allHidden ? 'Show all' : 'Hide all',
              filled: true,
              onTap: mine.isEmpty
                  ? null
                  : () {
                      for (final d in mine) {
                        ctrl.setHidden(d.id, !allHidden);
                      }
                    },
            ),
            const SizedBox(width: 10),
            topButton(
              key: const ValueKey('ios-objects-delete-all'),
              icon: Icons.delete_outline,
              label: 'Delete all',
              filled: false,
              color: mine.isEmpty ? p.grey : kIosSystemRed,
              onTap: mine.isEmpty
                  ? null
                  : () => showGlassMenu(context, title: 'Delete all objects on $symbol?', actions: [
                        GlassMenuAction('Delete All', () => ctrl.clearSymbol(symbol), destructive: true, key: const ValueKey('ios-objects-delete-all-confirm')),
                      ]),
            ),
          ]),
        ),
        const SizedBox(height: 14),
        IosGroup(children: [
          IosRow(
            key: const ValueKey('ios-objects-add'),
            title: 'Add Object',
            chevron: true,
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => IosAddObjectScreen(onSelectTool: onSelectTool))),
          ),
          IosRow(key: const ValueKey('ios-objects-add-text'), title: 'Add Text', chevron: true, onTap: () => _arm(context, DrawingType.text, onSelectTool)),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            for (final t in _quick)
              InkResponse(
                key: ValueKey('ios-objects-quick-${t.name}'),
                radius: 24,
                onTap: () => _arm(context, t, onSelectTool),
                child: SizedBox(width: 44, height: 40, child: Icon(radialToolIcon(t), size: 24, color: _blue)),
              ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 2, 16, 0),
          child: Text('Long tap the object on the chart to edit or delete it', style: TextStyle(fontSize: 13, color: p.grey)),
        ),
        if (mine.isNotEmpty) ...[
          const IosSectionTitle('Current symbol'),
          IosGroup(children: [
            for (final d in mine)
              Dismissible(
                key: ValueKey('ios-obj-${d.id}'),
                direction: DismissDirection.endToStart,
                background: Container(
                  color: kIosSystemRed,
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  child: const Text('Delete', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
                ),
                onDismissed: (_) => ctrl.remove(d.id),
                child: IosRow(
                  key: ValueKey('ios-obj-row-${d.id}'),
                  leading: Icon(radialToolIcon(d.type), size: 22, color: Color(d.colorArgb)),
                  title: d.displayName,
                  subtitle: d.type == DrawingType.text && (d.text ?? '').isNotEmpty ? '"${d.text}"' : mt5ObjectName(d.type),
                  titleColor: d.hidden ? p.grey : null,
                  trailing: IconButton(
                    key: ValueKey('ios-obj-eye-${d.id}'),
                    tooltip: d.hidden ? 'Show' : 'Hide',
                    icon: Icon(d.hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 21, color: d.hidden ? p.grey : _blue),
                    onPressed: () => ctrl.setHidden(d.id, !d.hidden),
                  ),
                  chevron: true,
                  onTap: () async {
                    final out = await showDrawingProperties(context, d, digits: digits, onDelete: () => ctrl.remove(d.id));
                    if (out != null) ctrl.replace(out);
                  },
                ),
              ),
          ]),
        ],
      ]),
    );
  }
}

class IosAddObjectScreen extends StatelessWidget {
  const IosAddObjectScreen({super.key, required this.onSelectTool});
  final void Function(DrawingType) onSelectTool;

  @override
  Widget build(BuildContext context) {
    final p = IosPalette(context);
    return Scaffold(
      backgroundColor: p.bg,
      appBar: const IosPageHeader(title: 'Add Object'),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        for (final g in DrawingGroup.values) ...[
          IosSectionTitle(g == DrawingGroup.arrows ? 'Arrows' : g.label),
          IosGroup(children: [
            for (final t in _order)
              if (t.group == g)
                IosRow(
                  key: ValueKey('ios-add-obj-${t.name}'),
                  leading: Icon(radialToolIcon(t), size: 22, color: _blue),
                  title: mt5ObjectName(t),
                  onTap: () => _arm(context, t, onSelectTool),
                ),
          ]),
        ],
      ]),
    );
  }
}
