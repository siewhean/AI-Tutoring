import 'dart:math' as math;
import 'dart:ui';

import 'package:universal_ink/universal_ink.dart';

/// The shapes "draw and hold" turns a pen stroke into. An arrow is a line with a head drawn
/// at its far end (draw the shaft, then one or two barbs, and hold).
enum SnapShape { line, arrow, triangle, rectangle, quadrilateral, ellipse, circle }

/// A recognised shape: its kind and clean points (page units) to replace the drawn stroke.
class ShapeSnap {
  const ShapeSnap(this.shape, this.points,
      {this.corners = const [], this.centre = Offset.zero, this.rx = 0, this.ry = 0, this.turn = 0, this.t0 = 0});
  final SnapShape shape;
  final List<InkPoint> points;

  /// The geometry behind [points], so the shape can follow the Pencil until it lifts:
  /// a line's two ends or a polygon's corners; an ellipse's centre, radii and turn (radians).
  final List<Offset> corners;
  final Offset centre;
  final double rx, ry, turn;
  final int t0;

  /// Smallest closed shape (bounding box diagonal, page units). Rules are 32 apart, so a
  /// letter, even a held "0" or "D", stays as written.
  static const double minSize = 48;

  /// Shortest line that snaps: longer than a "1" or an "l".
  static const double minLine = 44;

  /// Lines snap only to level, upright and 45 degrees (sh, 13 Dec: "not more than that"),
  /// when within [angleSnap] of one.
  static const double angleStep = math.pi / 4, angleSnap = 4 * math.pi / 180;

  /// [b] moved so the line from [a] is level, upright or at 45 degrees when it is within
  /// 4 degrees of one of them; otherwise [b] as given.
  /// A level line drawn this close to a rule (page units) sits on it.
  static const double ruleSnap = 5;

  /// [y] moved onto the nearest rule of paper ruled every [spacing] from the third rule
  /// down, when within [ruleSnap]; otherwise [y].
  static double snapToRule(double y, double spacing, double pageHeight) {
    final nearest = (y / spacing).round() * spacing;
    if (nearest < spacing * 3 || nearest >= pageHeight) return y;
    return (y - nearest).abs() <= ruleSnap ? nearest : y;
  }

  static Offset snapAngle(Offset a, Offset b) {
    final d = b - a;
    final len = d.distance;
    if (len == 0) return b;
    final ang = math.atan2(d.dy, d.dx);
    final stepped = (ang / angleStep).round() * angleStep;
    if ((ang - stepped).abs() > angleSnap) return b;
    // Projected onto the snapped direction, so a level line's end keeps its x (and an
    // upright one its y): an alignment guide stays true after the angle snaps.
    final dir = Offset(math.cos(stepped), math.sin(stepped));
    return a + dir * (d.dx * dir.dx + d.dy * dir.dy);
  }

  /// The point that follows the Pencil exactly once the shape has moved from [from] to
  /// [to]: a line's free end or a level box's moving corner. Null for shapes that scale and
  /// turn about [pivot] instead.
  Offset? handle(Offset from, Offset to) {
    switch (shape) {
      case SnapShape.line:
      case SnapShape.arrow:
        return follow(from, to).corners.last;
      case SnapShape.rectangle when _isLevel(corners):
        return corners[_nearest(from)] + (to - from);
      default:
        return null;
    }
  }

  /// What a shape that is not a line or level box scales and turns about.
  Offset get pivot => shape == SnapShape.ellipse || shape == SnapShape.circle ? centre : _centroid(corners);

  /// This line or arrow with its free end at [b] exactly (no angle snap).
  ShapeSnap lineTo(Offset b) {
    assert(shape == SnapShape.line || shape == SnapShape.arrow);
    final a = corners.first;
    final pts = shape == SnapShape.arrow ? arrow(a, b, t0) : line(_pt(a, t0), _pt(b, t0));
    return ShapeSnap(shape, pts, corners: [a, b], t0: t0);
  }

  int _nearest(Offset p) {
    var near = 0;
    for (var i = 1; i < corners.length; i++) {
      if ((corners[i] - p).distance < (corners[near] - p).distance) near = i;
    }
    return near;
  }

  /// The shape after the Pencil moved from [from] (where it was at the snap) to [to], before
  /// lifting. A line's end follows the Pencil (angle snapped); a level box stretches from the
  /// corner opposite the Pencil; anything else scales and turns about its centre, with the
  /// turn snapping back to none within 4 degrees.
  ShapeSnap follow(Offset from, Offset to) {
    switch (shape) {
      case SnapShape.line:
      case SnapShape.arrow:
        return lineTo(snapAngle(corners.first, corners.last + (to - from)));
      case SnapShape.rectangle when _isLevel(corners):
        // The corner nearest the Pencil moves with it; the opposite corner stays put.
        final near = _nearest(from);
        final anchor = corners[(near + 2) % 4];
        final r = Rect.fromPoints(anchor, corners[near] + (to - from));
        final rect = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
        return ShapeSnap(shape, polygon(rect, t0), corners: rect, t0: t0);
      default:
        final pivot = this.pivot;
        final v0 = from - pivot, v1 = to - pivot;
        if (v0.distance < 8 || v1.distance < 2) return this;
        final scale = (v1.distance / v0.distance).clamp(0.2, 6.0);
        var rot = math.atan2(v1.dy, v1.dx) - math.atan2(v0.dy, v0.dx);
        rot = math.atan2(math.sin(rot), math.cos(rot));
        if (shape == SnapShape.circle || rot.abs() < angleSnap) rot = 0;
        Offset map(Offset p) {
          final d = p - pivot;
          final c = math.cos(rot), s = math.sin(rot);
          return pivot + Offset(d.dx * c - d.dy * s, d.dx * s + d.dy * c) * scale;
        }
        if (shape == SnapShape.ellipse || shape == SnapShape.circle) {
          final t = turn + rot;
          return ShapeSnap(shape, ellipse(centre, rx * scale, ry * scale, t0, turn: t),
              centre: centre, rx: rx * scale, ry: ry * scale, turn: t, t0: t0);
        }
        final moved = [for (final c in corners) map(c)];
        return ShapeSnap(shape, polygon(moved, t0), corners: moved, t0: t0);
    }
  }

  static Offset _centroid(List<Offset> ps) {
    var s = Offset.zero;
    for (final p in ps) {
      s += p;
    }
    return s / ps.length.toDouble();
  }

  static bool _isLevel(List<Offset> q) =>
      q.length == 4 && (q[0].dy - q[1].dy).abs() < 0.01 && (q[1].dx - q[2].dx).abs() < 0.01;

  /// Recognises [pts] as a line or a closed shape, or returns null to keep the stroke as drawn.
  /// Pure geometry: no timing, no device.
  ///
  /// On ruled paper ([ruleSpacing] set), a level line or arrow near a rule sits on it.
  static ShapeSnap? recognise(List<InkPoint> pts, {double? ruleSpacing, double pageHeight = 1024}) {
    if (pts.length < 3) return null;
    final ps = [for (final p in pts) Offset(p.x, p.y)];
    final bounds = _bounds(ps);
    final diag = math.sqrt(bounds.width * bounds.width + bounds.height * bounds.height);
    final t0 = pts.first.tMs;

    // A line: every point close to the chord from first to last.
    final a = ps.first, b = ps.last;
    final chord = (b - a).distance;
    if (chord >= minLine) {
      var dev = 0.0;
      for (final p in ps) {
        dev = math.max(dev, _distToSegment(p, a, b));
      }
      if (dev / chord < 0.07) {
        return _straight(SnapShape.line, a, b, t0, ruleSpacing, pageHeight);
      }
    }

    final arrowEnds = _arrow(ps);
    if (arrowEnds != null) {
      return _straight(SnapShape.arrow, arrowEnds.$1, arrowEnds.$2, t0, ruleSpacing, pageHeight);
    }

    // Closed shapes: big enough, and the ends meet (within a quarter of the size).
    if (diag < minSize || chord > diag * 0.25) return null;
    final loop = [...ps, ps.first];
    final corners = _simplify(loop, diag * 0.07);
    // corners repeats the start at the end.
    final n = corners.length - 1;
    if (n == 3 && _minSide(corners) > diag * 0.2) {
      final tri = corners.sublist(0, 3);
      return ShapeSnap(SnapShape.triangle, polygon(tri, t0), corners: tri, t0: t0);
    }
    if (n == 4 && _minSide(corners) > diag * 0.15) {
      final quad = corners.sublist(0, 4);
      if (_rightAngles(quad)) {
        final r = _bounds(quad);
        // Near level: a clean axis-aligned rectangle; otherwise keep the drawn tilt.
        final level = _levelness(quad) < 0.17;
        final rect = level ? [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft] : quad;
        return ShapeSnap(SnapShape.rectangle, polygon(rect, t0), corners: rect, t0: t0);
      }
      return ShapeSnap(SnapShape.quadrilateral, polygon(quad, t0), corners: quad, t0: t0);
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
      return ShapeSnap(SnapShape.circle, ellipse(c, r, r, t0), centre: c, rx: r, ry: r, t0: t0);
    }
    return ShapeSnap(SnapShape.ellipse, ellipse(c, rx, ry, t0), centre: c, rx: rx, ry: ry, t0: t0);
  }

  /// A line or arrow from [a] to [b], angle snapped, and on a rule when level and near one.
  static ShapeSnap _straight(SnapShape shape, Offset a, Offset b, int t0, double? ruleSpacing, double pageHeight) {
    var end = snapAngle(a, b);
    var start = a;
    if (ruleSpacing != null && (end.dy - start.dy).abs() < 0.01) {
      final y = snapToRule(start.dy, ruleSpacing, pageHeight);
      start = Offset(start.dx, y);
      end = Offset(end.dx, y);
    }
    return ShapeSnap(shape, const [], corners: [start, start], t0: t0).lineTo(end);
  }

  /// An arrow drawn in one stroke: a straight shaft out to its tip (the point furthest from
  /// the start), then a short barb back towards the shaft. Returns the shaft's ends.
  static (Offset, Offset)? _arrow(List<Offset> ps) {
    if (ps.length < 6) return null;
    var tip = 0;
    var far = 0.0;
    for (var i = 1; i < ps.length; i++) {
      final d = (ps[i] - ps.first).distance;
      if (d > far) {
        far = d;
        tip = i;
      }
    }
    if (far < minLine || tip < 2 || tip > ps.length - 3) return null;
    final shaft = ps.sublist(0, tip + 1), tail = ps.sublist(tip);
    final shaftLen = _length(shaft), tailLen = _length(tail);
    if (shaftLen / far > 1.18 || tailLen < 8 || tailLen > shaftLen * 0.75) return null;
    for (final p in shaft) {
      if (_distToSegment(p, ps.first, ps[tip]) > math.max(6.0, 0.08 * far)) return null;
    }
    // The barb heads back along the shaft (not on past the tip or off square to it).
    final dir = (ps[tip] - ps.first) / far;
    final barb = tail.firstWhere((p) => (p - ps[tip]).distance >= 6, orElse: () => tail.last) - ps[tip];
    if (barb.distance < 4) return null;
    if ((barb.dx * -dir.dx + barb.dy * -dir.dy) / barb.distance < 0.25) return null;
    return (ps.first, ps[tip]);
  }

  static double _length(List<Offset> ps) {
    var l = 0.0;
    for (var i = 1; i < ps.length; i++) {
      l += (ps[i] - ps[i - 1]).distance;
    }
    return l;
  }

  /// Arrowhead wings: this long (page units, scaled with the shaft) and this far off it.
  static const double headMin = 12, headMax = 24, headAngle = 28 * math.pi / 180;

  /// A shaft from [a] to [b] with a head at [b]: shaft, one wing, back to the tip, the other.
  static List<InkPoint> arrow(Offset a, Offset b, int t0) {
    final len = (b - a).distance;
    if (len == 0) return line(_pt(a, t0), _pt(b, t0));
    final back = (a - b) / len;
    final head = (len * 0.22).clamp(headMin, headMax);
    Offset wing(double sign) {
      final c = math.cos(headAngle), s = math.sin(headAngle) * sign;
      return b + Offset(back.dx * c - back.dy * s, back.dx * s + back.dy * c) * head;
    }

    final out = <InkPoint>[];
    var t = t0;
    for (final seg in [(a, b), (b, wing(1)), (wing(1), b), (b, wing(-1))]) {
      final pts = line(_pt(seg.$1, t), _pt(seg.$2, t));
      out.addAll(out.isEmpty ? pts : pts.skip(1));
      t = out.last.tMs;
    }
    return out;
  }

  /// Even ink: a steady mid pressure, so the pen draws the shape at its normal width.
  /// The handles a snapped line or shape is edited by: a straight line's two ends, or a
  /// closed polygon's corners (3 to 6). Null for anything else (handwriting, an ellipse, an
  /// arrow), which keeps the box handles. Works after a move, resize or turn, which keep a
  /// snapped shape's points exactly on its sides.
  static List<Offset>? editableCorners(List<InkPoint> pts, {double tolerance = 1.5}) {
    if (pts.length < 2) return null;
    // A snapped shape is drawn at one even pressure; a hand-drawn stroke never is.
    final pressure = pts.first.pressure;
    if (pts.any((p) => p.pressure != pressure)) return null;
    final ps = [for (final p in pts) Offset(p.x, p.y)];
    final a = ps.first, b = ps.last;
    if ((b - a).distance >= minLine / 2) {
      return ps.every((p) => _distToSegment(p, a, b) <= tolerance) ? [a, b] : null;
    }
    if ((b - a).distance > tolerance * 2 || ps.length < 8) return null;
    final closed = _simplify(ps, tolerance);
    final corners = closed.sublist(0, closed.length - 1);
    if (corners.length < 3 || corners.length > 6) return null;
    for (var i = 0; i < corners.length; i++) {
      if ((corners[(i + 1) % corners.length] - corners[i]).distance < 12) return null;
    }
    bool onSides(Offset p) {
      for (var i = 0; i < corners.length; i++) {
        if (_distToSegment(p, corners[i], corners[(i + 1) % corners.length]) <= tolerance) return true;
      }
      return false;
    }

    return ps.every(onSides) ? corners : null;
  }

  /// Clean points for a shape edited by its [corners]: a line for two, else a closed polygon.
  static List<InkPoint> fromCorners(List<Offset> corners, int t0) =>
      corners.length == 2 ? line(_pt(corners[0], t0), _pt(corners[1], t0)) : polygon(corners, t0);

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

  /// An ellipse about [c], turned by [turn] radians, starting at the top and going clockwise.
  static List<InkPoint> ellipse(Offset c, double rx, double ry, int t0, {double step = 2, double turn = 0}) {
    final perimeter = 2 * math.pi * math.sqrt((rx * rx + ry * ry) / 2);
    final n = math.max(24, (perimeter / step).ceil());
    final ct = math.cos(turn), st = math.sin(turn);
    return [
      for (var i = 0; i <= n; i++)
        () {
          final x = rx * math.sin(2 * math.pi * i / n), y = -ry * math.cos(2 * math.pi * i / n);
          return _pt(Offset(c.dx + x * ct - y * st, c.dy + x * st + y * ct), t0 + i * 4);
        }(),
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
