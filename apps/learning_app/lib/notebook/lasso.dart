import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:universal_ink/universal_ink.dart';

/// Geometry for the lasso. Pure, so it is tested without a device. All in page units.
class Lasso {
  Lasso._();

  /// A stroke is picked when at least this share of its points is inside the loop, so a loop
  /// drawn a little loosely around a line still takes every digit, and one that clips the end
  /// of a neighbouring stroke does not take it.
  static const double insideShare = 0.5;

  /// Student strokes picked by the closed [loop].
  static Set<String> pick(Iterable<Stroke> strokes, List<Offset> loop) {
    if (loop.length < 3) return {};
    final box = _bounds(loop);
    final out = <String>{};
    for (final s in strokes) {
      if (s.layer != InkLayer.studentInk) continue;
      final b = s.bounds;
      if (b.x1 < box.left || b.x0 > box.right || b.y1 < box.top || b.y0 > box.bottom) continue;
      var inside = 0;
      for (final p in s.points) {
        if (contains(loop, Offset(p.x, p.y))) inside++;
      }
      if (inside >= s.points.length * insideShare) out.add(s.strokeId);
    }
    return out;
  }

  /// Even-odd point in polygon; the polygon closes itself.
  static bool contains(List<Offset> poly, Offset p) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) && p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  /// The ink area of [strokes], including half the pen width, or null for none.
  static Rect? inkBounds(Iterable<Stroke> strokes) {
    Rect? r;
    for (final s in strokes) {
      final b = s.bounds;
      final h = s.width / 2;
      final sr = Rect.fromLTRB(b.x0 - h, b.y0 - h, b.x1 + h, b.y1 + h);
      r = r == null ? sr : r.expandToInclude(sr);
    }
    return r;
  }

  /// The centre-line extent of [strokes] (what the page bounds check uses).
  static Rect? pointBounds(Iterable<Stroke> strokes) {
    Rect? r;
    for (final s in strokes) {
      final b = s.bounds;
      final sr = Rect.fromLTRB(b.x0, b.y0, b.x1, b.y1);
      r = r == null ? sr : r.expandToInclude(sr);
    }
    return r;
  }

  /// [delta] shortened so [points] moved by it stay inside the page.
  static Offset clampMove(Rect points, Offset delta, double pageW, double pageH) => Offset(
        delta.dx.clamp(-points.left, pageW - points.right).toDouble(),
        delta.dy.clamp(-points.top, pageH - points.bottom).toDouble(),
      );

  /// [scale] about [anchor] limited to 0.2x..5x and so [points] stay inside the page.
  static double clampScale(Rect points, Offset anchor, double scale, double pageW, double pageH) {
    var s = scale.clamp(0.2, 5.0).toDouble();
    double fit(double from, double to, double limit) => to == from ? double.infinity : (limit - from) / (to - from);
    // Distances from the anchor to the far edges set the largest allowed scale.
    final maxs = [
      if (points.right > anchor.dx) fit(anchor.dx, points.right, pageW),
      if (points.bottom > anchor.dy) fit(anchor.dy, points.bottom, pageH),
      if (points.left < anchor.dx) fit(anchor.dx, points.left, 0),
      if (points.top < anchor.dy) fit(anchor.dy, points.top, 0),
    ];
    for (final m in maxs) {
      if (m.isFinite && m > 0) s = math.min(s, m);
    }
    return s;
  }

  /// Affine matrix [a, b, c, d, tx, ty] (schema 2.1 transform).
  static List<double> translate(Offset d) => [1, 0, 0, 1, d.dx, d.dy];

  static List<double> scaleAbout(Offset anchor, double s) =>
      [s, 0, 0, s, anchor.dx - s * anchor.dx, anchor.dy - s * anchor.dy];

  static Rect _bounds(List<Offset> pts) {
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (final p in pts) {
      x0 = math.min(x0, p.dx);
      y0 = math.min(y0, p.dy);
      x1 = math.max(x1, p.dx);
      y1 = math.max(y1, p.dy);
    }
    return Rect.fromLTRB(x0, y0, x1, y1);
  }
}
