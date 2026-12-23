import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:btrader_core/btrader_core.dart';

import 'ios_glass.dart';
import 'ios_objects.dart';
import 'radial_chart_menu.dart';

/// Drawing-tools sheet: pick a tool to place (lines, ray, arrow, rectangle,
/// ellipse, Fibonacci) and manage the drawings already on the current symbol.
void showDrawingsSheet(
  BuildContext context, {
  required String symbol,
  required int digits,
  required void Function(DrawingType) onSelectTool,
}) {
  // iPhone: MT5's Objects pages.
  if (iosGlass) {
    showIosObjects(context, symbol: symbol, digits: digits, onSelectTool: onSelectTool);
    return;
  }
  showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _DrawingsSheet(symbol: symbol, digits: digits, onSelectTool: onSelectTool),
  );
}

/// A compact preset palette (shared look with the indicator color picker).
const List<int> _palette = [
  0xFF2196F3,
  0xFF42A5F5,
  0xFF26C6DA,
  0xFF26A69A,
  0xFF66BB6A,
  0xFF9CCC65,
  0xFFFFCA28,
  0xFFFFA726,
  0xFFFF7043,
  0xFFEF5350,
  0xFFEC407A,
  0xFFAB47BC,
  0xFF7E57C2,
  0xFF5C6BC0,
  0xFF90A4AE,
  0xFFECEFF1,
];

class _DrawingsSheet extends ConsumerWidget {
  const _DrawingsSheet({required this.symbol, required this.digits, required this.onSelectTool});
  final String symbol;
  final int digits;
  final void Function(DrawingType) onSelectTool;

  void _pickColor(BuildContext context, void Function(int) onPick) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pick a color'),
        content: SizedBox(
          width: 280,
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final c in _palette)
                InkWell(
                  onTap: () {
                    onPick(c);
                    Navigator.pop(ctx);
                  },
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Color(c),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Theme.of(ctx).dividerColor),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mine = ref.watch(chartDrawingsProvider).where((d) => d.symbol == symbol).toList();
    final ctrl = ref.read(chartDrawingsProvider.notifier);

    // MT5's object groups, each a row of tool chips.
    Widget toolChip(DrawingType t) => ActionChip(
          key: ValueKey('draw-tool-${t.name}'),
          avatar: Icon(radialToolIcon(t), size: 18, color: Color(t.defaultColor)),
          label: Text(t.label),
          visualDensity: VisualDensity.compact,
          onPressed: () {
            Navigator.pop(context);
            onSelectTool(t);
          },
        );

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Pinned header with a back arrow (MT5 style) so the sheet can be left without swiping.
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 16, 4),
            child: Row(children: [
              IconButton(
                key: const ValueKey('drawings-back'),
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.pop(context),
              ),
              const SizedBox(width: 4),
              const Expanded(child: Text('Drawing tools', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final g in DrawingGroup.values) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Text(g.label.toUpperCase(),
                        style:
                            TextStyle(fontSize: 11, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: Theme.of(context).hintColor)),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final t in DrawingType.values)
                        if (t.group == g) toolChip(t),
                    ]),
                  ),
                ],
                const SizedBox(height: 10),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
                  child: Row(children: [
                    Text('On $symbol', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Theme.of(context).hintColor)),
                    const Spacer(),
                    if (mine.isNotEmpty)
                      TextButton.icon(
                        onPressed: () => ctrl.clearSymbol(symbol),
                        icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                        label: const Text('Clear'),
                      ),
                  ]),
                ),
                if (mine.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
                    child: Text('No drawings yet. Pick a tool above, then tap or drag on the chart to place it.',
                        textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).hintColor)),
                  )
                else
                  Builder(
                    builder: (_) => ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: mine.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final d = mine[i];
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                          leading: InkWell(
                            onTap: () => _pickColor(context, (c) => ctrl.updateColor(d.id, c)),
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                color: Color(d.colorArgb),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(color: Theme.of(context).dividerColor),
                              ),
                              child: const Icon(Icons.edit, size: 13, color: Colors.white),
                            ),
                          ),
                          title: Text(d.displayName,
                              style: TextStyle(fontWeight: FontWeight.w600, color: d.hidden ? Theme.of(context).hintColor : null)),
                          subtitle: Text(d.summary(digits)),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            // MT5's eye: hide the object without deleting it.
                            IconButton(
                              key: ValueKey('drawing-eye-${d.id}'),
                              tooltip: d.hidden ? 'Show' : 'Hide',
                              icon: Icon(d.hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
                              onPressed: () => ctrl.setHidden(d.id, !d.hidden),
                            ),
                            IconButton(
                              tooltip: 'Remove',
                              icon: const Icon(Icons.close, size: 20),
                              onPressed: () => ctrl.remove(d.id),
                            ),
                          ]),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 12),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
