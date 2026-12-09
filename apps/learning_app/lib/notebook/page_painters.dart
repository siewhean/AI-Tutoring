import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';
import 'stroke_outline.dart';

/// Maps page units to widget pixels: the page is scaled to fit and centred.
class PageTransform {
  const PageTransform(this.scale, this.offset);

  factory PageTransform.fit(Size box) {
    final s = (box.width / Tokens.pageWidth) < (box.height / Tokens.pageHeight)
        ? box.width / Tokens.pageWidth
        : box.height / Tokens.pageHeight;
    final w = Tokens.pageWidth * s, h = Tokens.pageHeight * s;
    return PageTransform(s, Offset((box.width - w) / 2, (box.height - h) / 2));
  }

  final double scale;
  final Offset offset;

  Offset toScreen(double x, double y) => Offset(offset.dx + x * scale, offset.dy + y * scale);
  Offset toPage(Offset local) => (local - offset) / scale;
  Rect pageRect() => Rect.fromLTWH(offset.dx, offset.dy, Tokens.pageWidth * scale, Tokens.pageHeight * scale);
}

/// Smoothed outlines of committed strokes, built once per stroke object. Strokes are
/// immutable, so the cache never goes stale; an Expando lets erased strokes be collected.
final Expando<Path> _outlineCache = Expando<Path>('strokeOutline');

Path _outlineOf(Stroke s) => _outlineCache[s] ??= StrokeOutline.path(s.points, s.width);

final Map<String, Color> _colorCache = {};

/// A stroke's stored "#RRGGBB" colour; anything unreadable draws in the default ink.
Color strokeColor(String hex) => _colorCache[hex] ??= () {
      final v = hex.length == 7 && hex.startsWith('#') ? int.tryParse(hex.substring(1), radix: 16) : null;
      return v == null ? Tokens.studentInk : Color(0xFF000000 | v);
    }();

/// Draws a page-unit path through the page transform.
void _fillInPage(Canvas canvas, PageTransform t, Path path, Color color, {double opacity = 1}) {
  canvas.save();
  canvas.translate(t.offset.dx, t.offset.dy);
  canvas.scale(t.scale);
  canvas.drawPath(
      path,
      Paint()
        ..color = color.withAlpha((opacity * 255).round())
        ..style = PaintingStyle.fill
        ..isAntiAlias = true);
  canvas.restore();
}

/// Paper, rules, margin line and every committed stroke. Repaints only when the
/// page revision, the erase preview or the line overlay changes.
class CommittedInkPainter extends CustomPainter {
  CommittedInkPainter({
    required this.page,
    required this.revision,
    required this.paper,
    required this.rule,
    required this.pendingErase,
    this.partialPreview = const {},
    required this.eraseVersion,
    required this.lines,
    required this.region,
  });

  final PageLog page;
  final int revision;
  final Color paper;
  final Color rule;
  final Set<String> pendingErase;

  /// During a partial erase: what is left of each touched stroke, drawn instead of it.
  final Map<String, List<List<InkPoint>>> partialPreview;
  final int eraseVersion; // bumps whenever pendingErase or partialPreview changes
  final List<LineObject>? lines; // null when the overlay is off
  final Region? region;

  @override
  void paint(Canvas canvas, Size size) {
    final t = PageTransform.fit(size);
    final pageRect = t.pageRect();
    canvas.drawRect(pageRect, Paint()..color = paper);

    final rulePaint = Paint()
      ..color = rule
      ..strokeWidth = 1;
    for (var y = Tokens.ruleSpacing * 3; y < Tokens.pageHeight; y += Tokens.ruleSpacing) {
      canvas.drawLine(t.toScreen(0, y), t.toScreen(Tokens.pageWidth, y), rulePaint);
    }
    canvas.drawLine(t.toScreen(Tokens.marginX, 0), t.toScreen(Tokens.marginX, Tokens.pageHeight), rulePaint);

    canvas.save();
    canvas.clipRect(pageRect);
    for (final s in page.strokes.values) {
      final color = s.layer == InkLayer.studentInk ? strokeColor(s.color) : Tokens.tutorInk;
      final pieces = partialPreview[s.strokeId];
      if (pieces != null) {
        for (final piece in pieces) {
          _fillInPage(canvas, t, StrokeOutline.path(piece, s.width), color);
        }
        continue;
      }
      _fillInPage(canvas, t, _outlineOf(s), color, opacity: pendingErase.contains(s.strokeId) ? 0.25 : 1);
    }

    if (region != null) {
      final r = Rect.fromPoints(t.toScreen(region!.x0, region!.y0), t.toScreen(region!.x1, region!.y1));
      canvas.drawRect(
        r,
        Paint()
          ..color = Tokens.studentInk.withAlpha(128)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }

    if (lines != null) {
      // Developer overlay: the line objects and the L labels a Mark turn would send.
      final box = Paint()
        ..color = const Color(0xFF6C6C70)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1;
      for (var i = 0; i < lines!.length; i++) {
        final b = lines![i].bounds;
        final r = Rect.fromPoints(t.toScreen(b.x0 - 4, b.y0 - 4), t.toScreen(b.x1 + 4, b.y1 + 4));
        canvas.drawRect(r, box);
        final tp = TextPainter(
          text: TextSpan(text: 'L${i + 1}', style: const TextStyle(fontSize: 12, color: Color(0xFF6C6C70))),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(t.toScreen(8, 0).dx, r.center.dy - tp.height / 2));
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(CommittedInkPainter old) =>
      old.revision != revision ||
      old.paper != paper ||
      old.eraseVersion != eraseVersion ||
      old.lines != lines ||
      old.region != region;
}

/// Only the stroke being drawn right now. Repaints on every pointer move, alone.
class LiveStroke extends ChangeNotifier {
  final List<InkPoint> points = [];

  /// Where iOS predicts the Pencil will be in the next few milliseconds. Drawn after the real
  /// points to hide latency, never committed.
  List<InkPoint> predicted = const [];

  void add(InkPoint p) {
    points.add(p);
    notifyListeners();
  }

  /// Replaces the stroke with full-rate Pencil samples.
  void replace(List<InkPoint> pts, List<InkPoint> ahead) {
    points
      ..clear()
      ..addAll(pts);
    predicted = ahead;
    notifyListeners();
  }

  List<InkPoint> take() {
    final out = List.of(points);
    points.clear();
    predicted = const [];
    notifyListeners();
    return out;
  }
}

/// The eraser's circle under the Pencil, so the student sees exactly what will go.
class EraserCursorPainter extends CustomPainter {
  EraserCursorPainter(this.at, this.radius, this.color) : super(repaint: at);

  final ValueNotifier<Offset?> at; // page units
  final double radius; // page units
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = at.value;
    if (p == null) return;
    final t = PageTransform.fit(size);
    canvas.drawCircle(
        t.toScreen(p.dx, p.dy),
        radius * t.scale,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(EraserCursorPainter old) => old.at != at || old.radius != radius || old.color != color;
}

class LiveStrokePainter extends CustomPainter {
  LiveStrokePainter(this.live, this.color, {this.width = Tokens.penWidth}) : super(repaint: live);

  final LiveStroke live;
  final Color color;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final pts = live.predicted.isEmpty ? live.points : [...live.points, ...live.predicted];
    if (pts.isEmpty) return;
    final t = PageTransform.fit(size);
    canvas.save();
    canvas.clipRect(t.pageRect());
    _fillInPage(canvas, t, StrokeOutline.path(pts, width), color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(LiveStrokePainter old) => old.color != color || old.live != live || old.width != width;
}
