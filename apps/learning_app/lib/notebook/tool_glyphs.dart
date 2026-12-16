import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

/// The toolbar's drawing-tool symbols, drawn as one family so they look the same size.
///
/// The rules (HIG icons.md, "Maintain visual consistency": the same size, level of detail,
/// stroke weight and perspective; Material system-icon keylines for the optical sizes):
/// - A 24 point canvas with a 20 point live area. A symbol is always drawn at 24 points and
///   centred in its button, never stretched to the button.
/// - One stroke weight, 1.75 points with round joins and caps, close to the regular weight
///   of the Undo and Redo symbols next to them.
/// - One perspective: pen, highlighter and eraser are the same flat body, 6.5 points wide and
///   21 long, laid on the same 45 degree diagonal with the tip at the lower left. Only the tip
///   differs, so none of them looks bigger or heavier than the others.
/// - Each tip is filled: with the current ink for the pen and highlighter (so the colour shows
///   without opening the options). The eraser is a wider rubber block with a pink end on a
///   rubbed-out line, so it never reads as a pen.
/// - Text is a "T" in a rounded square on the square keyline (18 points), drawn with the same
///   stroke, so its outline carries as much ink as the tool bodies.
/// - The lasso is a dashed loop. A dashed line carries less ink than a solid one, so the loop
///   takes the full 21 point width (the wide keyline) instead of a smaller circle.
class ToolGlyph extends StatelessWidget {
  const ToolGlyph.pen({super.key, required Color this.ink}) : kind = ToolGlyphKind.pen;
  const ToolGlyph.highlighter({super.key, required Color this.ink}) : kind = ToolGlyphKind.highlighter;
  const ToolGlyph.eraser({super.key})
      : kind = ToolGlyphKind.eraser,
        ink = null;
  const ToolGlyph.lasso({super.key})
      : kind = ToolGlyphKind.lasso,
        ink = null;
  const ToolGlyph.text({super.key})
      : kind = ToolGlyphKind.text,
        ink = null;

  final ToolGlyphKind kind;
  final Color? ink;

  static const double canvas = 24, stroke = 1.75;

  @override
  Widget build(BuildContext context) {
    final line = IconTheme.of(context).color ?? CupertinoColors.label.resolveFrom(context);
    return SizedBox.square(
      dimension: canvas,
      child: CustomPaint(painter: ToolGlyphPainter(kind, line, ink)),
    );
  }
}

enum ToolGlyphKind { pen, highlighter, eraser, lasso, text }

class ToolGlyphPainter extends CustomPainter {
  ToolGlyphPainter(this.kind, this.line, this.ink);
  final ToolGlyphKind kind;
  final Color line;
  final Color? ink;

  /// Half the body's width and half its length, in canvas points.
  static const double halfWidth = 3.25, halfLength = 10.5;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / ToolGlyph.canvas;
    canvas.scale(s);
    final outline = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = ToolGlyph.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    if (kind == ToolGlyphKind.lasso) {
      _lasso(canvas, outline);
      return;
    }
    if (kind == ToolGlyphKind.text) {
      canvas.drawRRect(RRect.fromLTRBR(3, 3, 21, 21, const Radius.circular(4)), outline);
      canvas.drawLine(const Offset(8, 8.5), const Offset(16, 8.5), outline);
      canvas.drawLine(const Offset(12, 8.5), const Offset(12, 16.5), outline);
      return;
    }
    if (kind == ToolGlyphKind.eraser) {
      _eraser(canvas, outline);
      return;
    }
    // The body lies along x, tip at -x, then turns 45 degrees so the tip points lower left.
    canvas.translate(12, 12);
    canvas.rotate(-math.pi / 4);
    const h = halfWidth, l = halfLength;
    final fill = Paint()..style = PaintingStyle.fill;
    switch (kind) {
      case ToolGlyphKind.pen:
        // A round-ended barrel and a cone to a point.
        const neck = -3.0;
        final tip = Path()
          ..moveTo(neck, -h)
          ..lineTo(-l, 0)
          ..lineTo(neck, h)
          ..close();
        canvas.drawPath(tip, fill..color = ink!);
        final body = Path()
          ..moveTo(neck, -h)
          ..lineTo(l - 1.5, -h)
          ..arcToPoint(const Offset(l - 1.5, h), radius: const Radius.circular(h))
          ..lineTo(neck, h)
          ..lineTo(-l, 0)
          ..close();
        canvas.drawPath(body, outline);
        canvas.drawLine(const Offset(neck, -h), const Offset(neck, h), outline);
      case ToolGlyphKind.highlighter:
        // A square barrel and a chisel tip cut at a slant.
        const neck = -2.5;
        final tip = Path()
          ..moveTo(neck, -h)
          ..lineTo(-l + 1, -h)
          ..lineTo(-l, h * 0.2)
          ..lineTo(neck, h)
          ..close();
        canvas.drawPath(tip, fill..color = ink!);
        final body = Path()
          ..moveTo(-l + 1, -h)
          ..lineTo(l, -h)
          ..lineTo(l, h)
          ..lineTo(neck, h)
          ..lineTo(-l, h * 0.2)
          ..close();
        canvas.drawPath(body, outline);
        canvas.drawLine(const Offset(neck, -h), const Offset(neck, h), outline);
      case ToolGlyphKind.eraser:
      case ToolGlyphKind.lasso:
      case ToolGlyphKind.text:
        break;
    }
  }

  /// A chunky rubber block, tilted, its pink end resting on a short line it has just rubbed
  /// out: wider than the pen and highlighter bodies, so it reads as an eraser, not a pen.
  void _eraser(Canvas canvas, Paint outline) {
    canvas.save();
    canvas.translate(13, 10.5);
    canvas.rotate(-math.pi / 4);
    const l = 8.5, h = 5.0, band = -1.5;
    final rubber = RRect.fromLTRBAndCorners(-l, -h, band, h,
        topLeft: const Radius.circular(2.5), bottomLeft: const Radius.circular(2.5));
    canvas.drawRRect(rubber, Paint()..color = eraserPink);
    canvas.drawRRect(RRect.fromLTRBR(-l, -h, l, h, const Radius.circular(2.5)), outline);
    canvas.drawLine(const Offset(band, -h), const Offset(band, h), outline);
    canvas.restore();
    canvas.drawLine(const Offset(11.5, 21.5), const Offset(21, 21.5), outline);
  }

  /// The rubber's colour: a soft pink that reads on light and dark bars alike.
  static const Color eraserPink = Color(0xFFF4899E);

  /// A dashed loop 20 points wide with a short tail from its lower left.
  void _lasso(Canvas canvas, Paint outline) {
    const oval = Rect.fromLTRB(1.5, 3, 22.5, 17);
    const dashes = 9;
    for (var i = 0; i < dashes; i++) {
      final a = math.pi * 0.62 + i * 2 * math.pi / dashes; // a gap where the tail leaves
      canvas.drawArc(oval, a, math.pi / dashes * 1.15, false, outline);
    }
    final tail = Path()
      ..moveTo(7.6, 16.5)
      ..cubicTo(5.6, 18.4, 6.2, 21.4, 9.4, 22.2);
    canvas.drawPath(tail, outline);
  }

  @override
  bool shouldRepaint(ToolGlyphPainter old) => old.kind != kind || old.line != line || old.ink != ink;
}
