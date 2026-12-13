import 'dart:ui';

import '../design/tokens.dart';
import 'page_painters.dart' show PageTransform;

/// The paper a page is printed with. Stored by [id] in the notebook index.
enum PaperStyle {
  blank('blank', 'Blank'),
  ruled('ruled', 'Ruled'),
  grid('grid', 'Grid'),
  dots('dots', 'Dots');

  const PaperStyle(this.id, this.label);
  final String id;
  final String label;

  /// The style stored as [id]; ruled for anything unknown (the paper every page had before).
  static PaperStyle fromId(String? id) {
    for (final p in values) {
      if (p.id == id) return p;
    }
    return ruled;
  }

  /// Squares and dot pitch: 5 mm on an A4-proportioned page (210 mm across).
  static const double gridSpacing = Tokens.pageWidth / 42;

  /// Draws this paper's lines or dots (not the page colour) in [line] through [t].
  void paint(Canvas canvas, PageTransform t, Color line) {
    final pen = Paint()
      ..color = line
      ..strokeWidth = 1;
    switch (this) {
      case PaperStyle.blank:
        return;
      case PaperStyle.ruled:
        for (var y = Tokens.ruleSpacing * 3; y < Tokens.pageHeight; y += Tokens.ruleSpacing) {
          canvas.drawLine(t.toScreen(0, y), t.toScreen(Tokens.pageWidth, y), pen);
        }
        canvas.drawLine(t.toScreen(Tokens.marginX, 0), t.toScreen(Tokens.marginX, Tokens.pageHeight), pen);
      case PaperStyle.grid:
        // Thinner than rules: a grid has many more lines, so each is fainter.
        pen.strokeWidth = 0.6;
        for (var x = gridSpacing; x < Tokens.pageWidth; x += gridSpacing) {
          canvas.drawLine(t.toScreen(x, 0), t.toScreen(x, Tokens.pageHeight), pen);
        }
        for (var y = gridSpacing; y < Tokens.pageHeight; y += gridSpacing) {
          canvas.drawLine(t.toScreen(0, y), t.toScreen(Tokens.pageWidth, y), pen);
        }
      case PaperStyle.dots:
        // One call for every dot: a page has over two thousand.
        final dot = Paint()
          ..color = line
          ..strokeWidth = 2.2 * t.scale.clamp(1, 2.5).toDouble()
          ..strokeCap = StrokeCap.round;
        canvas.drawPoints(
            PointMode.points,
            [
              for (var y = gridSpacing; y < Tokens.pageHeight; y += gridSpacing)
                for (var x = gridSpacing; x < Tokens.pageWidth; x += gridSpacing) t.toScreen(x, y),
            ],
            dot);
    }
  }
}
