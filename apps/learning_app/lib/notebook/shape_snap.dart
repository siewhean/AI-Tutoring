import 'dart:math' as math;
import 'dart:ui';

import 'package:universal_ink/universal_ink.dart';

/// The shapes "draw and hold" turns a pen stroke into.
enum SnapShape { line, triangle, rectangle, quadrilateral, ellipse, circle }

/// A recognised shape: its kind and clean points (page units) to replace the drawn stroke.
class ShapeSnap {
  const ShapeSnap(this.shape, this.points);
  final SnapShape shape;
  final List<InkPoint> points;

  /// Too short to be a shape: a dot, a tick or a small letter stays as drawn.
  static const double minSize = 24;

  /// Recognises [pts] as a line or a closed shape, or returns null to keep the stroke as drawn.
  /// Pure geometry: no timing, no device.
  static ShapeSnap? recognise(List<InkPoint> pts) {
    if (pts.length < 3) return null;
    final ps = [for (final p in pts) Offset(p.x, p.y)];
    final bounds = _bounds(ps);
    final diag = math.sqrt(bounds.width * bounds.width + bounds.height * bounds.height);
    if (diag < minSize) return null;

    // A line: every point close to the chord from first to last.
    final a = ps.first, b = ps.last;
    final chord = (b - a).distance;
    if (chord >= minSize) {
      var dev = 0.0;
      for (final p in ps) {
        dev = math.max(dev, _distToSegment(p, a, b));
      }
      if (dev / chord < 0.07) return ShapeSnap(SnapShape.line, line(pts.first, pts.last));
    }

    // Closed shapes: the ends meet (within a quarter of the size).
    if (chord > diag * 0.25) return null;
    final loop = [...ps, ps.first];
    final corners = _simplify(loop, diag * 0.07);
    // corners repeats the start at the end.
    final n = corners.length - 1;
    if (n == 3 && _minSide(corners) > diag * 0.2) {
      return ShapeSnap(SnapShape.triangle, polygon(corners.sublist(0, 3), pts.first.tMs));
    }
    if (n == 4 && _minSide(corners) > diag * 0.15) {
      final quad = corners.sublist(0, 4);
      if (_rightAngles(quad)) {
        final r = _bounds(quad);
        // Near level: a clean axis-aligned rectangle; otherwise keep the drawn tilt.
        final level = _levelness(quad) < 0.17;
        final rect = level ? [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft] : quad;
        return ShapeSnap(SnapShape.rectangle, polygon(rect, pts.first.tMs));
      }
      return ShapeSnap(SnapShape.quadrilateral, polygon(quad, pts.first.tMs));
    }
    // An ellipse: points keep near the ellipse inscribed in the bounds.
    final c = bounds.center, rx = bounds.width / 2, ry = bounds.height / 2;
    if (rx < 4 || ry < 4) return null;
    var err = 0.0;
    for (final p in ps) {
      final dx = (p.dx - c.dx) / rx, dy = (p.dy - c.dy) / ry;
      err += (math.sqrt(dx * dx + dy * dy) - 1).abs();
    }
    err /= ps.length;
    if (err > 0.16) return null;
    if ((rx - ry).abs() / math.max(rx, ry) < 0.15) {
      final r = (rx + ry) / 2;
      return ShapeSnap(SnapShape.circle, ellipse(c, r, r, pts.first.tMs));
    }
    return ShapeSnap(SnapShape.ellipse, ellipse(c, rx, ry, pts.first.tMs));
  }

  /// Even ink: a steady mid pressure, so the pen draws the shape at its normal width.
  static const double _pressure = 0.5;

  static InkPoint _pt(Offset p, int t) => InkPoint(p.dx, p.dy, t, pressure: _pressure);

  /// A straight line from [from] to [to], a point every [step] page units.
  static List<InkPoint> line(InkPoint from, InkPoint to, {double step = 2}) {
    final a = Offset(from.x, from.y), b = Offset(to.x, to.y);
    final n = math.max(1, ((b - a).distance / step).ceil());
    return [for (var i = 0; i <= n; i++) _pt(Offset.lerp(a, b, i / n)!, from.tMs + i * 4)];
  }

  /// A closed polygon through [corners], back to the first.
  static List<InkPoint> polygon(List<Offset> corners, int t0, {double step = 2}) {
    final out = <InkPoint>[];
    var t = t0;
    for (var i = 0; i < corners.length; i++) {
      final a = corners[i], b = corners[(i + 1) % corners.length];
      final n = math.max(1, ((b - a).distance / step).ceil());
      for (var k = 0; k < n; k++) {
        out.add(_pt(Offset.lerp(a, b, k / n)!, t));
        t += 4;
      }
    }
    out.add(_pt(corners.first, t));
    return out;
  }

  /// An ellipse about [c], starting at the top and going clockwise.
  static List<InkPoint> ellipse(Offset c, double rx, double ry, int t0, {double step = 2}) {
    final perimeter = 2 * math.pi * math.sqrt((rx * rx + ry * ry) / 2);
    final n = math.max(24, (perimeter / step).ceil());
    return [
      for (var i = 0; i <= n; i++)
        _pt(Offset(c.dx + rx * math.sin(2 * math.pi * i / n), c.dy - ry * math.cos(2 * math.pi * i / n)), t0 + i * 4),
    ];
  }

  static Rect _bounds(List<Offset> ps) {
    var x0 = ps.first.dx, y0 = ps.first.dy, x1 = x0, y1 = y0;
    for (final p in ps) {
      x0 = math.min(x0, p.dx);
      y0 = math.min(y0, p.dy);
      x1 = math.max(x1, p.dx);
      y1 = math.max(y1, p.dy);
    }
    return Rect.fromLTRB(x0, y0, x1, y1);
  }

  static double _distToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  /// Ramer-Douglas-Peucker on a closed loop: splits at the point furthest from the start
  /// first, so the start itself is never forced to be a corner.
  static List<Offset> _simplify(List<Offset> loop, double eps) {
    var far = 0, best = -1.0;
    for (var i = 0; i < loop.length; i++) {
      final d = (loop[i] - loop.first).distance;
      if (d > best) {
        best = d;
        far = i;
      }
    }
    final first = _rdp(loop.sublist(0, far + 1), eps);
    final second = _rdp(loop.sublist(far), eps);
    var pts = [...first, ...second.skip(1)];
    // The start may sit mid-side: drop it when its neighbours are in line with it.
    if (pts.length > 3 && _distToSegment(pts.first, pts[pts.length - 2], pts[1]) < eps) {
      pts = [...pts.sublist(1, pts.length - 1), pts[1]];
    }
    return pts;
  }

  static List<Offset> _rdp(List<Offset> ps, double eps) {
    if (ps.length < 3) return ps;
    var idx = 0, dmax = 0.0;
    for (var i = 1; i < ps.length - 1; i++) {
      final d = _distToSegment(ps[i], ps.first, ps.last);
      if (d > dmax) {
        dmax = d;
        idx = i;
      }
    }
    if (dmax <= eps) return [ps.first, ps.last];
    final left = _rdp(ps.sublist(0, idx + 1), eps);
    final right = _rdp(ps.sublist(idx), eps);
    return [...left, ...right.skip(1)];
  }

  static double _minSide(List<Offset> c) {
    var m = double.infinity;
    for (var i = 0; i < c.length - 1; i++) {
      m = math.min(m, (c[i + 1] - c[i]).distance);
    }
    return m;
  }

  /// Every corner within 20 degrees of square.
  static bool _rightAngles(List<Offset> q) {
    for (var i = 0; i < 4; i++) {
      final p = q[i], u = q[(i + 3) % 4] - p, v = q[(i + 1) % 4] - p;
      final cos = (u.dx * v.dx + u.dy * v.dy) / (u.distance * v.distance);
      if (cos.abs() > math.sin(20 * math.pi / 180)) return false;
    }
    return true;
  }

  /// How far the first side is from level or upright, in radians.
  static double _levelness(List<Offset> q) {
    final d = q[1] - q[0];
    final a = math.atan2(d.dy, d.dx).abs() % (math.pi / 2);
    return math.min(a, math.pi / 2 - a);
  }
}
