import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';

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

void _paintStroke(Canvas canvas, PageTransform t, List<InkPoint> pts, Color color, double width, {double opacity = 1}) {
  final paint = Paint()
    ..color = color.withAlpha((opacity * 255).round())
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke;
  if (pts.length == 1) {
    paint.style = PaintingStyle.fill;
    canvas.drawCircle(t.toScreen(pts.first.x, pts.first.y), width * t.scale / 2, paint);
    return;
  }
  for (var i = 1; i < pts.length; i++) {
    final a = pts[i - 1], b = pts[i];
    // Pressure changes width a little; with no pressure data the nominal width is used.
    final p = ((a.pressure ?? 0.5) + (b.pressure ?? 0.5)) / 2;
    paint.strokeWidth = width * t.scale * (0.7 + 0.6 * p);
    canvas.drawLine(t.toScreen(a.x, a.y), t.toScreen(b.x, b.y), paint);
  }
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
    required this.eraseVersion,
    required this.lines,
    required this.region,
    this.showTutorInk = true,
  });

  final PageLog page;
  final int revision;
  final Color paper;
  final Color rule;
  final Set<String> pendingErase;
  final int eraseVersion; // bumps whenever pendingErase changes
  final List<LineObject>? lines; // null when the overlay is off
  final Region? region;
  final bool showTutorInk;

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
      if (!showTutorInk && s.layer != InkLayer.studentInk) continue;
      final color = s.layer == InkLayer.studentInk ? Tokens.studentInk : Tokens.tutorInk;
      _paintStroke(canvas, t, s.points, color, s.width, opacity: pendingErase.contains(s.strokeId) ? 0.25 : 1);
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
      old.region != region ||
      old.showTutorInk != showTutorInk;
}

/// Only the stroke being drawn right now. Repaints on every pointer move, alone.
class LiveStroke extends ChangeNotifier {
  final List<InkPoint> points = [];

  void add(InkPoint p) {
    points.add(p);
    notifyListeners();
  }

  List<InkPoint> take() {
    final out = List.of(points);
    points.clear();
    notifyListeners();
    return out;
  }
}

class LiveStrokePainter extends CustomPainter {
  LiveStrokePainter(this.live, this.color) : super(repaint: live);

  final LiveStroke live;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pts = live.points;
    if (pts.isEmpty) return;
    final t = PageTransform.fit(size);
    canvas.save();
    canvas.clipRect(t.pageRect());
    _paintStroke(canvas, t, pts, color, 2.5);
    canvas.restore();
  }

  @override
  bool shouldRepaint(LiveStrokePainter old) => old.color != color || old.live != live;
}
