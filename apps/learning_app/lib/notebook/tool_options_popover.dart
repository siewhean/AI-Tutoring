import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import 'eraser.dart';
import 'notebook_controller.dart';
import 'page_painters.dart';

/// Options for the active pen, highlighter or eraser, opened by tapping it again (or by a
/// Pencil double tap set to "Show colour palette"); it hangs just under its own button.
/// Colours, three quick sizes (the slider fine-tunes the one in use) with a live preview,
/// and the tool's switch. Every choice is a 44 point target named for VoiceOver.
class ToolOptions extends StatelessWidget {
  const ToolOptions({super.key, required this.controller});

  final NotebookController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    final selectedRing = CupertinoColors.systemBlue.resolveFrom(context);

    Widget choice({
      required String name,
      required bool selected,
      required VoidCallback onTap,
      required Widget child,
    }) =>
        Semantics(
          button: true,
          selected: selected,
          label: name,
          child: FluidPressable(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: SizedBox.square(
                dimension: Tokens.minTarget,
                child: Center(
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected ? selectedRing : const Color(0x00000000),
                        width: 2,
                      ),
                    ),
                    child: Center(child: ExcludeSemantics(child: child)),
                  ),
                ),
              ),
            ),
          ),
        );

    Widget presetRow({
      required int selectedIndex,
      required List<double> diameters,
      required void Function(int) onSelect,
      Color? fill,
    }) =>
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              choice(
                name: Tokens.sizeNames[i],
                selected: selectedIndex == i,
                onTap: () => onSelect(i),
                child: Container(
                  width: diameters[i],
                  height: diameters[i],
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: fill,
                    border: fill == null ? Border.all(color: label, width: 1.5) : null,
                  ),
                ),
              ),
          ],
        );

    Widget sizeSlider({
      required String semanticsLabel,
      required double value,
      required double min,
      required double max,
      required ValueChanged<double> onChanged,
      required Color previewColor,
      bool translucent = false,
    }) =>
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(
                    'Tip size',
                    style: TextStyle(fontSize: 13, color: secondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${value.toStringAsFixed(1)} pt',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: label),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Container(
                  width: 44,
                  height: 24,
                  alignment: Alignment.center,
                  child: Container(
                    width: 34,
                    height: value.clamp(2.0, 20.0),
                    decoration: BoxDecoration(
                      color: previewColor.withAlpha(translucent ? 115 : 255),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                Expanded(
                  child: Semantics(
                    slider: true,
                    label: semanticsLabel,
                    child: CupertinoSlider(
                      value: value.clamp(min, max),
                      min: min,
                      max: max,
                      onChanged: onChanged,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

    Widget toggleRow(String title, bool value, ValueChanged<bool> onChanged) => MergeSemantics(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Tokens.minTarget),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: Text(title, style: TextStyle(fontSize: 14, color: label))),
                CupertinoSwitch(value: value, onChanged: onChanged),
              ],
            ),
          ),
        );

    final List<Widget> rows;
    if (c.optionsFor == Tool.pen) {
      final activeColor = strokeColor(Tokens.penColorHex[c.penColor]);
      rows = [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 2,
          children: [
            for (var i = 0; i < Tokens.penColorHex.length; i++)
              choice(
                name: Tokens.penColorNames[i],
                selected: c.penColor == i,
                onTap: () => c.setPenColor(i),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: strokeColor(Tokens.penColorHex[i])),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        presetRow(
          selectedIndex: c.penSize,
          diameters: [for (final w in c.penWidths) (w * 2.4).clamp(4.0, 30.0)],
          onSelect: c.setPenSize,
          fill: activeColor,
        ),
        sizeSlider(
          semanticsLabel: 'Pen tip size',
          value: c.penWidth,
          min: Tokens.penMinWidth,
          max: Tokens.penMaxWidth,
          onChanged: c.setPenWidth,
          previewColor: activeColor,
        ),
        // Draw and hold to snap a line or shape; the switch is the way to turn it off.
        toggleRow('Snap shapes when held', c.snapShapes, c.setSnapShapes),
      ];
    } else if (c.optionsFor == Tool.highlighter) {
      final activeColor = strokeColor(Tokens.highlightColorHex[c.highlightColor]);
      rows = [
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 2,
          children: [
            for (var i = 0; i < Tokens.highlightColorHex.length; i++)
              choice(
                name: Tokens.highlightColorNames[i],
                selected: c.highlightColor == i,
                onTap: () => c.setHighlightColor(i),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: strokeColor(Tokens.highlightColorHex[i]).withAlpha(200),
                    border: Border.all(color: Tokens.glassBorder.resolveFrom(context)),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        presetRow(
          selectedIndex: c.highlightSize,
          diameters: const [10, 16, 24],
          onSelect: c.setHighlightSize,
          fill: activeColor.withAlpha(160),
        ),
        sizeSlider(
          semanticsLabel: 'Highlighter tip size',
          value: c.highlightWidth,
          min: Tokens.highlightMinWidth,
          max: Tokens.highlightMaxWidth,
          onChanged: c.setHighlightWidth,
          previewColor: activeColor,
          translucent: true,
        ),
      ];
    } else {
      rows = [
        CupertinoSlidingSegmentedControl<EraserMode>(
          groupValue: c.eraserMode,
          onValueChanged: (m) {
            if (m != null) c.setEraserMode(m);
          },
          children: const {
            EraserMode.partial: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Part of stroke')),
            EraserMode.whole: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Whole stroke')),
          },
        ),
        const SizedBox(height: Tokens.gap),
        presetRow(
          selectedIndex: c.eraserSize,
          diameters: const [8, 14, 22],
          onSelect: c.setEraserSize,
        ),
        sizeSlider(
          semanticsLabel: 'Eraser tip size',
          value: c.eraserRadius,
          min: Tokens.eraserMinRadius,
          max: Tokens.eraserMaxRadius,
          onChanged: c.setEraserRadius,
          previewColor: label,
        ),
        toggleRow('Erase highlighter only', c.eraseHighlightOnly, c.setEraseHighlightOnly),
      ];
    }

    return OriginPopover(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320, maxHeight: 420),
        child: GlassSurface(
          borderRadius: 18,
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: rows),
          ),
        ),
      ),
    );
  }
}
