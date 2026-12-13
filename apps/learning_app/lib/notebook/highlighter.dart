import 'dart:math' as math;
import 'dart:ui';

import 'package:universal_ink/universal_ink.dart';

import 'shape_snap.dart';

/// Highlighter helpers: an even-width translucent mark, and "hold to straighten" (draw, pause
/// with the Pencil still down, and the mark snaps to a straight line from where it began; keep
/// moving to swing the end).
class Highlighter {
  /// Still for this long, with the Pencil down, straightens the mark.
  static const Duration hold = Duration(milliseconds: 650);

  /// Only marks at least this long (page units) straighten: a dot stays a dot.
  static const double minLength = 12;

  /// A straight mark from [from] to [to], with points every [step] page units so the partial
  /// eraser and lasso treat it like any drawn stroke.
  static List<InkPoint> straight(InkPoint from, InkPoint to, {double step = 2}) {
    // Level, upright and 45 degrees pull the end in when within 4 degrees; nothing else does.
    final end = ShapeSnap.snapAngle(Offset(from.x, from.y), Offset(to.x, to.y));
    final dx = end.dx - from.x, dy = end.dy - from.y;
    final n = math.max(1, (math.sqrt(dx * dx + dy * dy) / step).ceil());
    return [
      for (var i = 0; i <= n; i++)
        InkPoint(from.x + dx * i / n, from.y + dy * i / n, (from.tMs + (to.tMs - from.tMs) * i / n).round()),
    ];
  }

  /// Whether the mark so far is long enough to straighten.
  static bool longEnough(List<InkPoint> pts) {
    if (pts.length < 2) return false;
    final a = pts.first;
    for (final p in pts) {
      if ((Offset(p.x, p.y) - Offset(a.x, a.y)).distance >= minLength) return true;
    }
    return false;
  }

  /// The even-width centre line of a highlighter mark in page units (drawn with a stroked
  /// paint, square ends, round joins).
  static Path path(List<InkPoint> pts) {
    final path = Path();
    if (pts.isEmpty) return path;
    path.moveTo(pts.first.x, pts.first.y);
    if (pts.length == 1) {
      path.lineTo(pts.first.x + 0.01, pts.first.y);
      return path;
    }
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].x, pts[i].y);
    }
    return path;
  }

  /// The paint for a highlighter mark of [width] page units in [color].
  static Paint paint(Color color, double width, {double opacity = 0.38}) => Paint()
    ..color = color.withAlpha((opacity * 255).round())
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.square
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;
}
