import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import 'colour_picker.dart';
import 'custom_colours.dart';
import 'eraser.dart';
import 'notebook_controller.dart';
import 'notebook_prefs.dart';
import 'page_painters.dart';

/// Options for the active pen, highlighter or eraser, opened by tapping it again (or by a
/// Pencil double tap set to "Show colour palette"); it hangs just under its own button.
/// Colours (presets, up to eight saved ones, and + for the colour field), three quick sizes
/// (the slider fine-tunes the one in use) with a live preview, and the tool's switch. The
/// pen and highlighter open with a favourites row: saved set-ups, one tap each. Every
/// choice is a 44 point target named for VoiceOver.
class ToolOptions extends StatefulWidget {
  const ToolOptions({super.key, required this.controller});

  final NotebookController controller;

  @override
  State<ToolOptions> createState() => _ToolOptionsState();
}

class _ToolOptionsState extends State<ToolOptions> {
  /// The colour field is open (for the tool whose options these are).
  bool _picking = false;

  @override
  void didUpdateWidget(ToolOptions old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) _picking = false;
  }

  Future<void> _confirmRemove(String hex, {required bool highlight}) async {
    final colours = widget.controller.colours;
    final remove = await showCupertinoDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) => CupertinoAlertDialog(
        title: const Text('Remove This Colour?'),
        content: Text('Ink already drawn in ${ColourField.describe(hex)} stays as it is.'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (remove == true) await colours.remove(hex, highlight: highlight);
  }

  Future<void> _confirmRemoveFavourite(PenFavourite f) async {
    final prefs = widget.controller.prefs;
    final remove = await showCupertinoDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) => CupertinoAlertDialog(
        title: const Text('Remove This Favourite?'),
        content: const Text('Ink already drawn with it stays as it is.'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (remove == true) await prefs.removeFavourite(f);
  }

  /// What VoiceOver reads for a favourite: "Highlighter, Yellow, 18.0 pt".
  static String favouriteName(PenFavourite f) {
    final presets = f.highlight ? Tokens.highlightColorHex : Tokens.penColorHex;
    final names = f.highlight ? Tokens.highlightColorNames : Tokens.penColorNames;
    final i = presets.indexWhere((h) => h.toUpperCase() == f.hex);
    final colour = i < 0 ? ColourField.describe(f.hex) : names[i];
    return '${f.highlight ? 'Highlighter' : 'Pen'}, $colour, ${f.width.toStringAsFixed(1)} pt';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([widget.controller.colours, widget.controller.prefs]),
      builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final c = widget.controller;
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    final selectedRing = CupertinoColors.systemBlue.resolveFrom(context);

    Widget choice({
      required String name,
      required bool selected,
      required VoidCallback onTap,
      required Widget child,
      VoidCallback? onLongPress,
      String? hint,
    }) =>
        Semantics(
          button: true,
          selected: selected,
          label: name,
          hint: hint,
          onLongPress: onLongPress,
          child: FluidPressable(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              onLongPress: onLongPress,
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

    // Presets, then saved colours (press and hold to remove), then + for the colour field.
    List<Widget> colourRows({required bool highlight}) {
      final presets = highlight ? Tokens.highlightColorHex : Tokens.penColorHex;
      final names = highlight ? Tokens.highlightColorNames : Tokens.penColorNames;
      final custom = highlight ? c.highlightCustom : c.penCustom;
      final preset = highlight ? c.highlightColor : c.penColor;
      final current = highlight ? c.highlightHex : c.penHex;
      final saved = c.colours.of(highlight: highlight);
      void useCustom(String hex) => highlight ? c.setHighlightCustom(hex) : c.setPenCustom(hex);
      Widget dot(String hex) => Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: highlight ? strokeColor(hex).withAlpha(200) : strokeColor(hex),
              border: highlight ? Border.all(color: Tokens.glassBorder.resolveFrom(context)) : null,
            ),
          );
      return [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 2,
          children: [
            for (var i = 0; i < presets.length; i++)
              choice(
                name: names[i],
                selected: custom == null && preset == i,
                onTap: () => highlight ? c.setHighlightColor(i) : c.setPenColor(i),
                child: dot(presets[i]),
              ),
            for (final hex in saved)
              choice(
                name: 'Custom ${ColourField.describe(hex)}',
                hint: 'Press and hold to remove',
                selected: custom == hex,
                onTap: () => useCustom(hex),
                onLongPress: () => _confirmRemove(hex, highlight: highlight),
                child: dot(hex),
              ),
            choice(
              name: _picking ? 'Hide colour field' : 'New colour',
              selected: _picking,
              onTap: () => setState(() => _picking = !_picking),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: secondary, width: 1.5),
                ),
                child: Icon(_picking ? CupertinoIcons.chevron_up : CupertinoIcons.add, size: 14, color: label),
              ),
            ),
          ],
        ),
        if (_picking) ...[
          const SizedBox(height: 6),
          ColourPicker(
            highlight: highlight,
            current: current,
            saved: saved.contains(current),
            full: c.colours.isFull(highlight: highlight),
            onChanged: useCustom,
            onSave: () => c.colours.add(current, highlight: highlight),
          ),
        ],
      ];
    }

    // Saved set-ups of either tool (a tap switches to it), then + to save the one in use.
    Widget favouritesRow() {
      final favourites = c.prefs.favourites;
      final current = c.currentSetup;
      final saved = favourites.contains(current);
      final full = favourites.length >= NotebookPrefs.maxFavourites;
      Widget mark(PenFavourite f) {
        final colour = strokeColor(f.hex);
        return f.highlight
            ? Transform.rotate(
                angle: -0.5,
                child: Container(
                  width: 24,
                  height: (f.width * 0.5).clamp(5.0, 14.0),
                  decoration: BoxDecoration(color: colour.withAlpha(170), borderRadius: BorderRadius.circular(2)),
                ),
              )
            : Container(
                width: (f.width * 2.4).clamp(5.0, 26.0),
                height: (f.width * 2.4).clamp(5.0, 26.0),
                decoration: BoxDecoration(shape: BoxShape.circle, color: colour),
              );
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 2),
            child: Text('Favourites', style: TextStyle(fontSize: 13, color: secondary)),
          ),
          Wrap(
            spacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final f in favourites)
                choice(
                  name: 'Favourite: ${favouriteName(f)}',
                  hint: 'Press and hold to remove',
                  selected: c.isCurrentSetup(f),
                  onTap: () => c.useFavourite(f),
                  onLongPress: () => _confirmRemoveFavourite(f),
                  child: mark(f),
                ),
              if (!saved && !full)
                choice(
                  name: 'Add to Favourites',
                  hint: favouriteName(current),
                  selected: false,
                  onTap: () => c.prefs.addFavourite(current),
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: secondary, width: 1.5),
                    ),
                    child: Icon(CupertinoIcons.star, size: 13, color: label),
                  ),
                ),
              if (favourites.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(c.tool == Tool.highlighter ? 'Save this highlighter' : 'Save this pen',
                      style: TextStyle(fontSize: 13, color: secondary)),
                ),
            ],
          ),
          const SizedBox(height: 4),
        ],
      );
    }

    final List<Widget> rows;
    if (c.optionsFor == Tool.pen) {
      final activeColor = strokeColor(c.penHex);
      rows = [
        favouritesRow(),
        ...colourRows(highlight: false),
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
      final activeColor = strokeColor(c.highlightHex);
      rows = [
        favouritesRow(),
        ...colourRows(highlight: true),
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
    } else if (c.optionsFor == Tool.lasso) {
      // Freeform: draw a loop. Rectangle: drag a box, quicker for a whole block of working.
      rows = [
        CupertinoSlidingSegmentedControl<bool>(
          groupValue: c.lassoBoxed,
          onValueChanged: (v) {
            if (v != null) c.setLassoBoxed(v);
          },
          children: const {
            false: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Freeform')),
            true: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Rectangle')),
          },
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
        constraints: const BoxConstraints(maxWidth: 320, maxHeight: 560),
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
