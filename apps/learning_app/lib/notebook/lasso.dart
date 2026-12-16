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

  /// A loop shorter than this (page units, end to end along the path) is a tap.
  static bool isTap(List<Offset> loop, double tapSlop) {
    var len = 0.0;
    for (var i = 1; i < loop.length; i++) {
      len += (loop[i] - loop[i - 1]).distance;
      if (len > tapSlop) return false;
    }
    return true;
  }

  /// The student stroke a tap at [p] lands on: the nearest whose ink is within [reach] page
  /// units, ink before highlighter (it sits on top), the newest on a tie. Null for none.
  static String? hit(Iterable<Stroke> strokes, Offset p, double reach) {
    String? best;
    var bestD = double.infinity;
    var bestMark = true;
    for (final s in strokes) {
      if (s.layer != InkLayer.studentInk) continue;
      final b = s.bounds;
      final pad = reach + s.width / 2;
      if (p.dx < b.x0 - pad || p.dx > b.x1 + pad || p.dy < b.y0 - pad || p.dy > b.y1 + pad) continue;
      var d = double.infinity;
      final pts = s.points;
      for (var i = 0; i < pts.length; i++) {
        final a = Offset(pts[i].x, pts[i].y);
        final c = i + 1 < pts.length ? Offset(pts[i + 1].x, pts[i + 1].y) : a;
        d = math.min(d, _toSegment(p, a, c));
      }
      d = math.max(0, d - s.width / 2);
      if (d > reach) continue;
      final mark = s.isHighlight;
      // Ink beats a highlighter mark under it; otherwise nearer wins, and later on a tie.
      if (best == null || (bestMark && !mark) || (mark == bestMark && d <= bestD)) {
        best = s.strokeId;
        bestD = d;
        bestMark = mark;
      }
    }
    return best;
  }

  static double _toSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  /// Whether [p] is inside the loop, which closes itself from its last point back to its
  /// first. Non-zero winding, so a loop drawn past its start (the ends overlapping, as people
  /// draw them) still holds everything inside: even-odd would leave the overlap out.
  static bool contains(List<Offset> poly, Offset p) {
    var winding = 0;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[j], b = poly[i];
      final side = (b.dx - a.dx) * (p.dy - a.dy) - (p.dx - a.dx) * (b.dy - a.dy);
      if (a.dy <= p.dy) {
        if (b.dy > p.dy && side > 0) winding++;
      } else if (b.dy <= p.dy && side < 0) {
        winding--;
      }
    }
    return winding != 0;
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

  /// Turning by [angle] radians (clockwise on the page) about [anchor].
  static List<double> rotateAbout(Offset anchor, double angle) {
    final c = math.cos(angle), s = math.sin(angle);
    return [c, s, -s, c, anchor.dx - (c * anchor.dx - s * anchor.dy), anchor.dy - (s * anchor.dx + c * anchor.dy)];
  }

  /// [angle] pulled to the nearest quarter or eighth turn when within 4 degrees, so a
  /// selection squares up easily; otherwise as given.
  static double snapTurn(double angle) {
    const step = math.pi / 4, near = 4 * math.pi / 180;
    final stepped = (angle / step).round() * step;
    return (angle - stepped).abs() <= near ? stepped : angle;
  }

  /// Whether every point of [strokes] moved by matrix [m] stays on the page.
  static bool fitsPage(Iterable<Stroke> strokes, List<double> m, double pageW, double pageH) {
    for (final s in strokes) {
      for (final p in s.points) {
        final x = m[0] * p.x + m[2] * p.y + m[4], y = m[1] * p.x + m[3] * p.y + m[5];
        if (x < 0 || x > pageW || y < 0 || y > pageH) return false;
      }
    }
    return true;
  }

  /// [p] under the 2D matrix [m] ([a, b, c, d, tx, ty]).
  static Offset mapPoint(List<double> m, Offset p) =>
      Offset(m[0] * p.dx + m[2] * p.dy + m[4], m[1] * p.dx + m[3] * p.dy + m[5]);

  /// [r] under [m], a move or a resize (no turn): the box of its mapped corners.
  static Rect mapRect(List<double> m, Rect r) => Rect.fromPoints(mapPoint(m, r.topLeft), mapPoint(m, r.bottomRight));

  /// A photo's frame under [m]: its middle follows [m] and it grows by [m]'s scale. Photos
  /// stay upright, so a turn moves them without turning them.
  static Rect mapFrame(List<double> m, Rect r) {
    final s = math.sqrt(m[0] * m[0] + m[1] * m[1]);
    return Rect.fromCenter(center: mapPoint(m, r.center), width: r.width * s, height: r.height * s);
  }

  /// The move, turn and scale that takes two fingers from [a0], [b0] to [a1], [b1] (page
  /// units): the point between them follows, the gap between them sets the scale (0.2x to
  /// 5x) and the line between them sets the turn, pulled square as [snapTurn] does (none
  /// when [turns] is false).
  static List<double> twoFinger(Offset a0, Offset b0, Offset a1, Offset b1, {bool turns = true}) {
    final v0 = b0 - a0, v1 = b1 - a1;
    if (v0.distance < 1 || v1.distance < 1) return translate((a1 + b1) / 2 - (a0 + b0) / 2);
    final s = (v1.distance / v0.distance).clamp(0.2, 5.0).toDouble();
    final turn = !turns
        ? 0.0
        : snapTurn(math.atan2(math.sin(v1.direction - v0.direction), math.cos(v1.direction - v0.direction)));
    final c = s * math.cos(turn), n = s * math.sin(turn);
    final from = (a0 + b0) / 2, to = (a1 + b1) / 2;
    return [c, n, -n, c, to.dx - (c * from.dx - n * from.dy), to.dy - (n * from.dx + c * from.dy)];
  }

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
