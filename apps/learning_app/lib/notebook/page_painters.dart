import 'dart:math' as math;
import 'dart:typed_data';

import 'dart:ui' as ui show Image;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';
import 'align_guides.dart';
import 'highlighter.dart';
import 'lasso.dart';
import 'paper.dart';
import 'photos.dart';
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

/// Draws a highlighter mark (page units) through the page transform.
void _highlightInPage(Canvas canvas, PageTransform t, List<InkPoint> pts, double width, Color color,
    {double opacity = Tokens.highlightOpacity, List<double>? m}) {
  canvas.save();
  canvas.translate(t.offset.dx, t.offset.dy);
  canvas.scale(t.scale);
  if (m != null) {
    canvas.transform(Float64List.fromList([m[0], m[1], 0, 0, m[2], m[3], 0, 0, 0, 0, 1, 0, m[4], m[5], 0, 1]));
  }
  canvas.drawPath(Highlighter.path(pts), Highlighter.paint(color, width, opacity: opacity));
  canvas.restore();
}

/// Draws a page-unit path through the page transform.
void _fillInPage(Canvas canvas, PageTransform t, Path path, Color color, {double opacity = 1, List<double>? m}) {
  canvas.save();
  canvas.translate(t.offset.dx, t.offset.dy);
  canvas.scale(t.scale);
  if (m != null) {
    // Affine [a, b, c, d, tx, ty] in page units, as in a transform operation.
    canvas.transform(Float64List.fromList([m[0], m[1], 0, 0, m[2], m[3], 0, 0, 0, 0, 1, 0, m[4], m[5], 0, 1]));
  }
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
    this.paperStyle = PaperStyle.ruled,
    this.pendingErase = const {},
    this.partialPreview = const {},
    required this.eraseVersion,
    required this.lines,
    required this.region,
    this.selection = const {},
    this.selectionMatrix,
    this.selectionVersion = 0,
    this.selectionExtra,
    this.selectionRegion,
    this.selectionTurns = true,
    this.reshape,
    this.vertexHandles,
    this.showTutorInk = true,
    this.backgroundImage,
    this.backgroundVersion = 0,
    this.photos = const [],
    this.photoImage,
    this.photoVersion = 0,
    this.cropping,
  });

  final PageLog page;
  final int revision;
  final Color paper;
  final Color rule;
  final PaperStyle paperStyle;
  final Set<String> pendingErase;

  /// During a partial erase: what is left of each touched stroke, drawn instead of it.
  final Map<String, List<List<InkPoint>>> partialPreview;
  final int eraseVersion; // bumps whenever pendingErase or partialPreview changes
  final List<LineObject>? lines; // null when the overlay is off
  final Region? region;
  final bool showTutorInk;
  final ui.Image? backgroundImage;
  final int backgroundVersion;

  /// Photos, under all ink, oldest first; [photoImage] gives each one's decoded picture.
  /// [photoVersion] bumps whenever they or a move in progress change. The photo being
  /// [cropping] also shows the rest of its picture, faint, so the student sees what is cut.
  final List<PagePhoto> photos;
  final ui.Image? Function(String id)? photoImage;
  final int photoVersion;
  final String? cropping;

  /// Lasso-selected strokes, drawn inside a dashed box; [selectionMatrix] is a move or resize
  /// in progress, shown before it is committed.
  final Set<String> selection;
  final List<double>? selectionMatrix;
  final int selectionVersion; // bumps whenever selection or selectionMatrix changes

  /// Notes and photos riding with the selection: the area they cover (page units).
  final Rect? selectionExtra;

  /// The lasso loop the selection was picked with (page units), kept on the page as a shaded
  /// region; null for a selection picked by a tap.
  final List<Offset>? selectionRegion;

  /// Whether the turn handle shows (not when notes or photos ride along).
  final bool selectionTurns;

  /// A snapped line or shape being edited: its stroke id and the points it will have, drawn
  /// in place of its own.
  final (String, List<InkPoint>)? reshape;

  /// The ends or corners a selected snapped line or shape is edited by (page units). They
  /// replace the box's corner handles; a line also has no box and no turn handle.
  final List<Offset>? vertexHandles;

  @override
  void paint(Canvas canvas, Size size) {
    final t = PageTransform.fit(size);
    final pageRect = t.pageRect();
    canvas.drawRect(pageRect, Paint()..color = paper);

    paperStyle.paint(canvas, t, rule);

    canvas.save();
    canvas.clipRect(pageRect);
    if (backgroundImage != null) {
      final img = backgroundImage!;
      final box = pageRect.deflate(16 * t.scale);
      if (box.width > 0 && box.height > 0) {
        final scale = math.min(box.width / img.width, box.height / img.height);
        final dst = Rect.fromLTWH(box.left, box.top, img.width * scale, img.height * scale);
        final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
        canvas.drawImageRect(
          img,
          src,
          dst,
          Paint()..filterQuality = FilterQuality.medium,
        );
      }
    }
    for (final ph in photos) {
      _paintPhoto(canvas, t, ph);
    }
    // Highlighter marks first, so the ink sits on top of them. Marks of one colour share a
    // layer that is made see-through once, so where they overlap the colour does not build up.
    final marks = <(Color, double), List<(List<InkPoint>, double, List<double>?)>>{};
    for (final s in page.strokes.values) {
      if (!s.isHighlight) continue;
      final color = strokeColor(s.color);
      final pieces = partialPreview[s.strokeId];
      if (pieces != null) {
        for (final piece in pieces) {
          (marks[(color, Tokens.highlightOpacity)] ??= []).add((piece, s.width, null));
        }
        continue;
      }
      final opacity = pendingErase.contains(s.strokeId) ? 0.12 : Tokens.highlightOpacity;
      final edited = reshape != null && reshape!.$1 == s.strokeId ? reshape!.$2 : null;
      (marks[(color, opacity)] ??= [])
          .add((edited ?? s.points, s.width, selection.contains(s.strokeId) ? selectionMatrix : null));
    }
    for (final MapEntry(key: (color, opacity), value: group) in marks.entries) {
      canvas.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, opacity));
      for (final (pts, width, m) in group) {
        _highlightInPage(canvas, t, pts, width, color, opacity: 1, m: m);
      }
      canvas.restore();
    }
    for (final s in page.strokes.values) {
      if (s.isHighlight) continue;
      if (!showTutorInk && s.layer != InkLayer.studentInk) continue;
      final color = s.layer == InkLayer.studentInk ? strokeColor(s.color) : Tokens.tutorInk;
      final pieces = partialPreview[s.strokeId];
      if (pieces != null) {
        for (final piece in pieces) {
          _fillInPage(canvas, t, StrokeOutline.path(piece, s.width), color);
        }
        continue;
      }
      final edited = reshape != null && reshape!.$1 == s.strokeId ? reshape!.$2 : null;
      _fillInPage(canvas, t, edited != null ? StrokeOutline.path(edited, s.width) : _outlineOf(s), color,
          opacity: pendingErase.contains(s.strokeId) ? 0.25 : 1,
          m: selection.contains(s.strokeId) ? selectionMatrix : null);
    }

    final box = selectionBox(page, selection, selectionMatrix, extra: selectionExtra);
    if (box != null) {
      final loop = selectionRegion;
      if (loop != null && loop.length > 2) {
        _paintRegion(canvas, t, [
          for (final p in loop) selectionMatrix == null ? p : Lasso.mapPoint(selectionMatrix!, p),
        ]);
      }
      final vertices = vertexHandles;
      final line = vertices != null && vertices.length == 2;
      if (!line) {
        _paintSelection(canvas, t, box, outline: loop == null, turns: selectionTurns, corners: vertices == null);
      }
      if (vertices != null) {
        for (final v in vertices) {
          _paintVertex(canvas, t.toScreen(v.dx, v.dy));
        }
      }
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
      old.paperStyle != paperStyle ||
      old.eraseVersion != eraseVersion ||
      old.lines != lines ||
      old.region != region ||
      old.selectionVersion != selectionVersion ||
      old.reshape != reshape ||
      old.showTutorInk != showTutorInk ||
      old.backgroundVersion != backgroundVersion ||
      old.photoVersion != photoVersion ||
      old.cropping != cropping;

  void _paintPhoto(Canvas canvas, PageTransform t, PagePhoto ph) {
    Rect screen(Rect r) => Rect.fromPoints(t.toScreen(r.left, r.top), t.toScreen(r.right, r.bottom));
    final dst = screen(ph.frame);
    final img = photoImage?.call(ph.id);
    if (img == null) {
      // Still loading, or the picture is missing: a quiet placeholder of the right size.
      canvas.drawRect(dst, Paint()..color = const Color(0x14000000));
      return;
    }
    final w = img.width.toDouble(), h = img.height.toDouble();
    final paint = Paint()..filterQuality = FilterQuality.medium;
    if (cropping == ph.id) {
      canvas.drawImageRect(
          img,
          Rect.fromLTWH(0, 0, w, h),
          screen(ph.uncropped),
          Paint()
            ..filterQuality = FilterQuality.low
            ..color = const Color(0x40000000));
    }
    final src = Rect.fromLTRB(ph.crop.left * w, ph.crop.top * h, ph.crop.right * w, ph.crop.bottom * h);
    canvas.drawImageRect(img, src, dst, paint);
  }
}

/// The frame and handles of a selected photo: round corners to resize, or, while cropping,
/// bars on each edge.
class PhotoSelectionPainter extends CustomPainter {
  PhotoSelectionPainter({required this.frame, required this.cropping, this.locked = false});
  final Rect frame; // page units
  final bool cropping;
  final bool locked; // outlined only: a locked photo has no handles

  @override
  void paint(Canvas canvas, Size size) {
    final t = PageTransform.fit(size);
    final r = Rect.fromPoints(t.toScreen(frame.left, frame.top), t.toScreen(frame.right, frame.bottom));
    final line = Paint()
      ..color = SelectionStyle.color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final fill = Paint()..color = const Color(0xFFFFFFFF);
    canvas.drawRect(r, line);
    if (locked) return;
    if (cropping) {
      const half = 14.0, thick = 5.0;
      for (final (c, across) in [
        (r.centerLeft, false),
        (r.centerRight, false),
        (r.topCenter, true),
        (r.bottomCenter, true)
      ]) {
        final bar = across
            ? Rect.fromCenter(center: c, width: half * 2, height: thick)
            : Rect.fromCenter(center: c, width: thick, height: half * 2);
        final rr = RRect.fromRectAndRadius(bar, const Radius.circular(2.5));
        canvas.drawRRect(rr, Paint()..color = SelectionStyle.color);
      }
      return;
    }
    for (final c in [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft]) {
      canvas.drawCircle(c, SelectionStyle.handleRadius, fill);
      canvas.drawCircle(c, SelectionStyle.handleRadius, line);
    }
  }

  @override
  bool shouldRepaint(PhotoSelectionPainter old) =>
      old.frame != frame || old.cropping != cropping || old.locked != locked;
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
  LiveStrokePainter(this.live, this.color, {this.width = Tokens.penWidth, this.highlight = false})
      : super(repaint: live);

  final LiveStroke live;
  final Color color;
  final double width;
  final bool highlight; // an even, translucent highlighter mark

  @override
  void paint(Canvas canvas, Size size) {
    final pts = live.predicted.isEmpty ? live.points : [...live.points, ...live.predicted];
    if (pts.isEmpty) return;
    final t = PageTransform.fit(size);
    canvas.save();
    canvas.clipRect(t.pageRect());
    if (highlight) {
      _highlightInPage(canvas, t, live.points, width, color);
    } else {
      _fillInPage(canvas, t, StrokeOutline.path(pts, width), color);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(LiveStrokePainter old) =>
      old.color != color || old.live != live || old.width != width || old.highlight != highlight;
}

/// The selection box in page units (ink bounds plus a margin), after [m] if given.
Rect? selectionBox(PageLog page, Set<String> ids, List<double>? m, {Rect? extra}) {
  Rect? r = extra;
  for (final id in ids) {
    final s = page.strokes[id];
    if (s == null) continue;
    final b = s.bounds, h = s.width / 2;
    final sr = Rect.fromLTRB(b.x0 - h, b.y0 - h, b.x1 + h, b.y1 + h);
    r = r == null ? sr : r.expandToInclude(sr);
  }
  if (r == null) return null;
  if (m != null) {
    Offset map(Offset p) => Offset(m[0] * p.dx + m[2] * p.dy + m[4], m[1] * p.dx + m[3] * p.dy + m[5]);
    // All four corners, so a turned selection is still inside its box.
    final cs = [map(r.topLeft), map(r.topRight), map(r.bottomRight), map(r.bottomLeft)];
    r = Rect.fromLTRB(cs.map((c) => c.dx).reduce(math.min), cs.map((c) => c.dy).reduce(math.min),
        cs.map((c) => c.dx).reduce(math.max), cs.map((c) => c.dy).reduce(math.max));
  }
  return r.inflate(SelectionStyle.margin);
}

/// Sizes for the lasso selection's box and resize handle.
class SelectionStyle {
  static const double margin = 6; // page units around the ink
  static const double handleRadius = 7; // screen points: half a corner handle's side
  static const double knobRadius = 13; // screen points: the turn button
  static const double vertexRadius = 8; // screen points: a line end or shape corner
  static const double rotateReach = 32; // screen points from the box's top edge to the turn button

  /// Where the turn handle sits on screen for a box whose top edge runs [topLeft] to [topRight].
  static Offset rotateHandle(Offset topLeft, Offset topRight) =>
      Offset((topLeft.dx + topRight.dx) / 2, topLeft.dy - rotateReach);
  static const Color color = Color(0xFF0A84FF);
}

/// The lasso loop kept around a selection: lightly shaded, with a dashed edge.
void _paintRegion(Canvas canvas, PageTransform t, List<Offset> loop) {
  final pts = [for (final p in loop) t.toScreen(p.dx, p.dy)];
  final path = Path()
    ..fillType = PathFillType.nonZero
    ..addPolygon(pts, true);
  canvas.drawPath(path, Paint()..color = SelectionStyle.color.withAlpha(22));
  final dash = Paint()
    ..color = SelectionStyle.color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;
  for (final metric in path.computeMetrics()) {
    for (var d = 0.0; d < metric.length; d += 10) {
      canvas.drawPath(metric.extractPath(d, math.min(d + 5, metric.length)), dash);
    }
  }
}

/// A line end or shape corner to drag: a white dot ringed in blue.
void _paintVertex(Canvas canvas, Offset at) {
  canvas.drawCircle(at, SelectionStyle.vertexRadius + 1, Paint()..color = const Color(0x33000000));
  canvas.drawCircle(at, SelectionStyle.vertexRadius, Paint()..color = const Color(0xFFFFFFFF));
  canvas.drawCircle(
      at,
      SelectionStyle.vertexRadius,
      Paint()
        ..color = SelectionStyle.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5);
}

void _paintSelection(Canvas canvas, PageTransform t, Rect box,
    {bool outline = true, bool turns = true, bool corners = true}) {
  final r = Rect.fromPoints(t.toScreen(box.left, box.top), t.toScreen(box.right, box.bottom));
  final dash = Paint()
    ..color = SelectionStyle.color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;
  void dashed(Offset a, Offset b) {
    final len = (b - a).distance;
    final dir = (b - a) / len;
    for (var d = 0.0; d < len; d += 10) {
      canvas.drawLine(a + dir * d, a + dir * (d + 5 < len ? d + 5 : len), dash);
    }
  }

  if (outline) {
    dashed(r.topLeft, r.topRight);
    dashed(r.topRight, r.bottomRight);
    dashed(r.bottomRight, r.bottomLeft);
    dashed(r.bottomLeft, r.topLeft);
  }
  final white = Paint()..color = const Color(0xFFFFFFFF);
  final ring = Paint()
    ..color = SelectionStyle.color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;
  final shadow = Paint()..color = const Color(0x33000000);
  if (corners) {
    // A square handle at each corner: drag any of them to resize from the opposite corner.
    for (final c in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
      final sq = RRect.fromRectAndRadius(
          Rect.fromCenter(center: c, width: SelectionStyle.handleRadius * 2, height: SelectionStyle.handleRadius * 2),
          const Radius.circular(2.5));
      canvas.drawRRect(sq.inflate(1), shadow);
      canvas.drawRRect(sq, white);
      canvas.drawRRect(sq, ring);
    }
  }
  if (!turns) return;
  // The turn button: a stalk up from the top edge to a round button with a turning arrow.
  final knob = SelectionStyle.rotateHandle(r.topLeft, r.topRight);
  const k = SelectionStyle.knobRadius;
  canvas.drawLine(Offset(knob.dx, r.top), knob + const Offset(0, k), dash);
  canvas.drawCircle(knob, k + 1, shadow);
  canvas.drawCircle(knob, k, white);
  canvas.drawCircle(knob, k, ring);
  final arrow = Paint()
    ..color = SelectionStyle.color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final arc = Rect.fromCircle(center: knob, radius: k * 0.5);
  canvas.drawArc(arc, -math.pi * 0.35, math.pi * 1.5, false, arrow);
  // The arrowhead at the arc's start, pointing along the turn.
  const a = -math.pi * 0.35;
  final tip = knob + Offset(math.cos(a), math.sin(a)) * (k * 0.5);
  canvas.drawPath(
      Path()
        ..moveTo(tip.dx - 4.5, tip.dy - 1)
        ..lineTo(tip.dx, tip.dy)
        ..lineTo(tip.dx + 0.5, tip.dy - 4.5),
      arrow);
}

/// The lasso loop while it is being drawn.
class LassoLoopPainter extends CustomPainter {
  LassoLoopPainter(this.loop) : super(repaint: loop);
  final ValueNotifier<List<Offset>> loop; // page units

  @override
  void paint(Canvas canvas, Size size) {
    final pts = loop.value;
    if (pts.length < 2) return;
    final t = PageTransform.fit(size);
    final screen = [for (final p in pts) t.toScreen(p.dx, p.dy)];
    final path = Path()..addPolygon(screen, false);
    final line = Paint()
      ..color = SelectionStyle.color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    // The loop always closes on lift: the area it will take is shaded as it is drawn, and a
    // dashed line runs from the pen back to the start.
    if (pts.length >= 3) {
      canvas.drawPath(
          Path()
            ..fillType = PathFillType.nonZero
            ..addPolygon(screen, true),
          Paint()..color = SelectionStyle.color.withAlpha(22));
      final a = screen.last, b = screen.first, len = (b - a).distance;
      if (len > 1) {
        final dir = (b - a) / len;
        for (var d = 0.0; d < len; d += 10) {
          canvas.drawLine(a + dir * d, a + dir * math.min(d + 5, len), line);
        }
      }
    }
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(LassoLoopPainter old) => old.loop != loop;
}

/// Alignment guides: thin lines (one screen point at any zoom) across things that line up.
///
/// The ink being lined up with ([targets]) gets a soft halo, so it is clear which line or
/// shape the guide belongs to.
class GuidePainter extends CustomPainter {
  GuidePainter(this.guides, this.color, {this.zoom = 1, ValueNotifier<List<Stroke>>? targets})
      : targets = targets ?? ValueNotifier(const []),
        super(repaint: Listenable.merge([guides, if (targets != null) targets]));

  final ValueNotifier<List<Guide>> guides; // page units
  final ValueNotifier<List<Stroke>> targets;
  final Color color;
  final double zoom; // how much the canvas is magnified, so the line stays one point wide

  @override
  void paint(Canvas canvas, Size size) {
    final gs = guides.value;
    if (gs.isEmpty) return;
    final t = PageTransform.fit(size);
    final halo = Paint()
      ..color = color.withAlpha(70)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final s in targets.value) {
      if (s.points.isEmpty) continue;
      final first = t.toScreen(s.points.first.x, s.points.first.y);
      final path = Path()..moveTo(first.dx, first.dy);
      for (final p in s.points.skip(1)) {
        final o = t.toScreen(p.x, p.y);
        path.lineTo(o.dx, o.dy);
      }
      halo.strokeWidth = s.width * t.scale + 8 / zoom;
      canvas.drawPath(path, halo);
    }
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1 / zoom
      ..style = PaintingStyle.stroke;
    // Overhang so a guide reads as a line, not an edge, even between two things that touch.
    final over = 12 / zoom;
    for (final g in gs) {
      final a = t.toScreen(g.from.dx, g.from.dy), b = t.toScreen(g.to.dx, g.to.dy);
      final d = b - a;
      final dir = d.distance == 0 ? Offset.zero : d / d.distance;
      canvas.drawLine(a - dir * over, b + dir * over, paint);
    }
  }

  @override
  bool shouldRepaint(GuidePainter old) =>
      old.guides != guides || old.targets != targets || old.color != color || old.zoom != zoom;
}

/// A box outlined on the page, in page units, lightly filled: the zoom writing box, or
/// where a search found the words.
class PageBoxPainter extends CustomPainter {
  PageBoxPainter(this.box, this.color, {this.fill = 18});
  final Rect box;
  final Color color;
  final int fill;

  @override
  void paint(Canvas canvas, Size size) {
    final t = PageTransform.fit(size);
    final r = Rect.fromPoints(t.toScreen(box.left, box.top), t.toScreen(box.right, box.bottom));
    canvas.drawRRect(
      RRect.fromRectAndRadius(r, const Radius.circular(4)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = color,
    );
    canvas.drawRect(r, Paint()..color = color.withAlpha(fill));
  }

  @override
  bool shouldRepaint(PageBoxPainter old) => old.box != box || old.color != color || old.fill != fill;
}
