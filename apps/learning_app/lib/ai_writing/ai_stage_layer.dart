import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:handwriting_renderer/handwriting_renderer.dart';
import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';
import '../notebook/page_painters.dart';
import 'ink_stage.dart';

/// The tutor's live layer above the committed page: cards the pen is writing
/// now with the pen cursor, typeset cards, and transient marks. Committed AI
/// ink is drawn by [CommittedInkPainter] like any other stroke.
///
/// A ticker runs only while a pen is moving, and each frame reads ink and
/// cursor from the same instant of the stage's clock.
class AiStageLayer extends StatefulWidget {
  const AiStageLayer({super.key, required this.stage});
  final InkLessonStage stage;

  @override
  State<AiStageLayer> createState() => _AiStageLayerState();
}

class _AiStageLayerState extends State<AiStageLayer> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => _frame.value++);
  final ValueNotifier<int> _frame = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    widget.stage.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(AiStageLayer old) {
    super.didUpdateWidget(old);
    if (old.stage != widget.stage) {
      old.stage.removeListener(_changed);
      widget.stage.addListener(_changed);
      _changed();
    }
  }

  void _changed() {
    final moving = widget.stage.isAnimating;
    if (moving && !_ticker.isActive) _ticker.start();
    if (!moving && _ticker.isActive) _ticker.stop();
    _frame.value++;
  }

  @override
  void dispose() {
    widget.stage.removeListener(_changed);
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final said = widget.stage.lastAccessibilityText;
    return Semantics(
      liveRegion: true,
      label: said == null ? null : 'Tutor wrote: $said',
      child: IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(painter: AiStagePainter(widget.stage, repaint: _frame), size: Size.infinite),
        ),
      ),
    );
  }
}

class AiStagePainter extends CustomPainter {
  AiStagePainter(this.stage, {required Listenable repaint}) : super(repaint: repaint);

  final InkLessonStage stage;

  @override
  void paint(Canvas canvas, Size size) {
    final t = PageTransform.fit(size);
    canvas.save();
    canvas.clipRect(t.pageRect());

    for (final m in stage.marks) {
      _mark(canvas, t, m);
    }
    for (final c in stage.typeset) {
      final region = stage.notebook.byId(c.regionId);
      if (region != null) _typeset(canvas, t, c.card, region.bounds);
    }
    for (final run in stage.running) {
      final f = stage.frameOf(run);
      for (final s in f.ink) {
        _ink(canvas, t, s, run.strokeWidth);
      }
      final cur = f.cursor;
      if (cur != null) {
        final at = t.toScreen(cur.x, cur.y);
        canvas.drawCircle(at, 5, Paint()..color = const Color(0xFFFFFFFF));
        canvas.drawCircle(at, 3.5, Paint()..color = Tokens.tutorInk.withAlpha(f.penDown ? 255 : 140));
      }
    }
    canvas.restore();
  }

  void _ink(Canvas canvas, PageTransform t, List<Pt> s, double width) {
    final paint = Paint()
      ..color = Tokens.tutorInk
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..strokeWidth = width * t.scale;
    if (s.length == 1) {
      canvas.drawCircle(t.toScreen(s.first.x, s.first.y), width * t.scale / 2, paint..style = PaintingStyle.fill);
      return;
    }
    final path = Path()..moveTo(t.toScreen(s.first.x, s.first.y).dx, t.toScreen(s.first.x, s.first.y).dy);
    for (final p in s.skip(1)) {
      final o = t.toScreen(p.x, p.y);
      path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(path, paint);
  }

  void _mark(Canvas canvas, PageTransform t, StageMark m) {
    final b = m.bounds;
    final r = Rect.fromPoints(t.toScreen(b.x0 - 6, b.y0 - 6), t.toScreen(b.x1 + 6, b.y1 + 6));
    final stroke = Paint()
      ..color = Tokens.tutorInk
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5 * t.scale;
    switch (m.type) {
      case 'CIRCLE':
        canvas.drawOval(r.inflate(4 * t.scale), stroke);
      case 'POINT':
        final tip = Offset(r.left - 4 * t.scale, r.center.dy);
        canvas.drawLine(tip.translate(-24 * t.scale, 0), tip, stroke);
        canvas.drawLine(tip.translate(-8 * t.scale, -6 * t.scale), tip, stroke);
        canvas.drawLine(tip.translate(-8 * t.scale, 6 * t.scale), tip, stroke);
      case 'RETURN_TO_ORIGINAL':
        final rr = RRect.fromRectAndRadius(r, Radius.circular(6 * t.scale));
        canvas.drawRRect(rr, Paint()..color = Tokens.tutorInk.withAlpha(28));
        canvas.drawRRect(rr, stroke);
        final tip = Offset(r.left - 4 * t.scale, r.center.dy);
        canvas.drawLine(tip.translate(-22 * t.scale, 0), tip, stroke);
        canvas.drawLine(tip.translate(-8 * t.scale, -6 * t.scale), tip, stroke);
        canvas.drawLine(tip.translate(-8 * t.scale, 6 * t.scale), tip, stroke);
      default: // HIGHLIGHT
        canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(6 * t.scale)),
            Paint()..color = Tokens.tutorInk.withAlpha(36));
    }
  }

  /// Typeset text, clipped to its region so it never covers the student's work.
  void _typeset(Canvas canvas, PageTransform t, LaidOutCard c, Bounds region) {
    final b = c.bounds;
    final tp = TextPainter(
      text: TextSpan(
        text: c.typesetText,
        // Cap height is about 0.7 of the font size.
        style: TextStyle(color: Tokens.tutorInk, fontSize: c.typesetCapHeight / 0.7 * t.scale, height: 1.6 * 0.7),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: (region.x1 - b.x0) * t.scale);
    canvas.save();
    canvas.clipRect(Rect.fromPoints(t.toScreen(region.x0, region.y0), t.toScreen(region.x1, region.y1)));
    tp.paint(canvas, t.toScreen(b.x0, b.y0));
    canvas.restore();
  }

  @override
  bool shouldRepaint(AiStagePainter old) => old.stage != stage;
}
