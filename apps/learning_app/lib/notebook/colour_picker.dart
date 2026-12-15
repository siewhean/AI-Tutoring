import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/tokens.dart';
import 'custom_colours.dart';
import 'page_painters.dart';

/// The colour field in the pen and highlighter options: drag across it to draw in that colour
/// straight away, then Save Colour to keep it as a swatch. Pen colours in the field are all
/// dark enough to read on the page; highlighter colours are all bright.
class ColourPicker extends StatelessWidget {
  const ColourPicker({
    super.key,
    required this.highlight,
    required this.current,
    required this.saved,
    required this.full,
    required this.onChanged,
    required this.onSave,
  });

  final bool highlight;

  /// The colour in use (#RRGGBB).
  final String current;

  /// Whether [current] is already one of the saved swatches.
  final bool saved;

  /// Whether this tool already has [CustomColours.max] saved colours.
  final bool full;
  final ValueChanged<String> onChanged;
  final VoidCallback onSave;

  static const double fieldHeight = 120;

  @override
  Widget build(BuildContext context) {
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    final at = ColourField.positionOf(current, highlight: highlight);
    final String note;
    if (saved) {
      note = 'Saved';
    } else if (full) {
      note = '${CustomColours.max} colours saved. Press and hold one to remove it.';
    } else {
      note = 'Drag to choose';
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          void pick(Offset p) => onChanged(ColourField.hexAt(p.dx / w, p.dy / fieldHeight, highlight: highlight));
          return Semantics(
            label: highlight ? 'Highlighter colour field' : 'Pen colour field',
            value: ColourField.describe(current),
            hint: 'Drag to choose a colour',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanDown: (d) => pick(d.localPosition),
              onPanUpdate: (d) => pick(d.localPosition),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  height: fieldHeight,
                  child: Stack(fit: StackFit.expand, children: [
                    RepaintBoundary(child: CustomPaint(painter: _FieldPainter(highlight))),
                    if (at != null)
                      Positioned(
                        left: at.$1 * w - 11,
                        top: at.$2 * fieldHeight - 11,
                        child: IgnorePointer(
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: strokeColor(current),
                              border: Border.all(color: const Color(0xFFFFFFFF), width: 3),
                              boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 4)],
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          );
        }),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: Text(note, style: TextStyle(fontSize: 13, color: secondary), maxLines: 2),
          ),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: saved || full ? null : onSave,
            child: const Text('Save Colour', style: TextStyle(fontSize: 15)),
          ),
        ]),
      ],
    );
  }
}

class _FieldPainter extends CustomPainter {
  _FieldPainter(this.highlight);
  final bool highlight;

  static const _cols = 72, _rows = 24;

  @override
  void paint(Canvas canvas, Size size) {
    final cw = size.width / _cols, rh = size.height / _rows;
    final paint = Paint()..isAntiAlias = false;
    for (var i = 0; i < _cols; i++) {
      for (var j = 0; j < _rows; j++) {
        paint.color = ColourField.colourAt((i + 0.5) / _cols, (j + 0.5) / _rows, highlight: highlight);
        // A hair of overlap so no seams show between cells.
        canvas.drawRect(Rect.fromLTWH(i * cw, j * rh, cw + 0.6, rh + 0.6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_FieldPainter old) => old.highlight != highlight;
}
