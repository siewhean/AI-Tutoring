import 'dart:math' as math;
import 'dart:ui' show Offset, Path, Radius, Rect;

import 'package:universal_ink/universal_ink.dart';

/// One point of the smoothed centre line, with the full ink width there, in page units.
class OutlineSample {
  const OutlineSample(this.x, this.y, this.width);
  final double x;
  final double y;
  final double width;
}

/// Turns raw pen samples into a filled ink shape.
///
/// The Pencil reaches Flutter at about 60 samples a second, so fast curves arrive as a few
/// far-apart points. Joining them with straight lines looks angular. This class:
///  1. fits a centripetal Catmull-Rom spline through the samples, which passes through every
///     real sample, never overshoots and adds no lag (it does not average points away);
///  2. gives each spline point a width from pressure (or from speed when there is no pressure),
///     smoothed so the edge never steps;
///  3. walks the left and right edges into one closed shape with round ends, split at sharp
///     corners so a "V" or a "7" keeps a clean point.
///
/// The live stroke and the committed stroke use this same function on the same points, so ink
/// never shifts when the pen lifts.
class StrokeOutline {
  StrokeOutline._();

  /// Spline points per page unit of chord. 1.0 keeps segments under a pixel at 100% zoom.
  static const double spacing = 1.0;

  /// Most spline points between two raw samples.
  static const int maxSubdivisions = 64;

  /// Turns sharper than this (radians) split the outline and get a round join.
  static const double cornerAngle = 1.1; // about 63 degrees

  /// A raw sample whose turn is sharper than this is a real corner (the top of a 7), so the
  /// spline stops there instead of rounding it off. A fast loop or S drawn in four or five
  /// frames a turn bends 72 to 90 degrees a sample, so it stays round.
  static const double rawCornerAngle = 1.75; // about 100 degrees

  /// Width relative to the nominal width at pressure 0 and 1.
  static const double minPressureFactor = 0.55;
  static const double maxPressureFactor = 1.45;

  /// The filled shape of [points] at nominal [width], in page units.
  static Path path(List<InkPoint> points, double width) => pathFromSamples(samples(points, width));

  /// The smoothed centre line with widths. Exposed for tests and hit testing.
  static List<OutlineSample> samples(List<InkPoint> points, double width) {
    final pts = _dedupe(points);
    if (pts.isEmpty) return const [];
    if (pts.length == 1) return [OutlineSample(pts[0].x, pts[0].y, width * _pressureFactor(pts[0].pressure))];

    final rawWidths = _rawWidths(pts, width);
    final n0 = pts.length;
    // A stroke that ends where it began (an "o" or a "0") is smoothed across the join.
    final closed = n0 > 3 && _dist(pts.first.x, pts.first.y, pts.last.x, pts.last.y) < 1.0;
    bool corner(int i) {
      if (closed && (i == 0 || i == n0 - 1)) return false;
      if (i <= 0 || i >= n0 - 1) return true;
      return _turnRaw(pts[i - 1], pts[i], pts[i + 1]) > rawCornerAngle;
    }

    final out = <OutlineSample>[];
    for (var i = 0; i < n0 - 1; i++) {
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p0 = !corner(i) ? (i == 0 ? pts[n0 - 2] : pts[i - 1]) : p1;
      final p3 = !corner(i + 1) ? (i + 2 < n0 ? pts[i + 2] : pts[1]) : p2;
      final chord = _dist(p1.x, p1.y, p2.x, p2.y);
      // The spline arc is longer than its chord, hence 1.2.
      final n = math.max(1, math.min(maxSubdivisions, (chord * 1.2 / spacing).ceil()));
      final w1 = rawWidths[i], w2 = rawWidths[i + 1];
      for (var k = 0; k < n; k++) {
        final u = k / n;
        final o = _centripetal(p0, p1, p2, p3, u);
        out.add(OutlineSample(o.dx, o.dy, w1 + (w2 - w1) * u));
      }
    }
    final last = pts.last;
    out.add(OutlineSample(last.x, last.y, rawWidths.last));
    return out;
  }

  /// Builds the closed shape. Every piece is wound the same way and filled non-zero, so the
  /// round joins between pieces merge with them.
  static Path pathFromSamples(List<OutlineSample> s) {
    final path = Path();
    if (s.isEmpty) return path;
    if (s.length == 1) {
      path.addOval(Rect.fromCircle(center: Offset(s[0].x, s[0].y), radius: s[0].width / 2));
      return path;
    }
    var start = 0;
    for (var i = 1; i < s.length - 1; i++) {
      if (_turn(s[i - 1], s[i], s[i + 1]) > cornerAngle) {
        _addPiece(path, s, start, i);
        start = i;
      }
    }
    _addPiece(path, s, start, s.length - 1);
    return path;
  }

  // ---------------------------------------------------------------------------------------

  static List<InkPoint> _dedupe(List<InkPoint> points) {
    final out = <InkPoint>[];
    for (final p in points) {
      if (out.isEmpty || _dist(out.last.x, out.last.y, p.x, p.y) > 0.05) {
        out.add(p);
      } else if (p.pressure != null) {
        // Same spot, newer pressure: keep the position, take the pressure.
        out[out.length - 1] = InkPoint(out.last.x, out.last.y, p.tMs, pressure: p.pressure);
      }
    }
    return out;
  }

  static double _pressureFactor(double? p) =>
      p == null ? 1.0 : minPressureFactor + (maxPressureFactor - minPressureFactor) * p.clamp(0.0, 1.0);

  /// Widths at the raw samples: from pressure if the device reports it, else a gentle speed
  /// thinning (fast strokes slightly thinner, like a real pen). Then an exponential smoothing
  /// pass forward and back so no single noisy sample makes a bump.
  static List<double> _rawWidths(List<InkPoint> pts, double width) {
    final hasPressure = pts.any((p) => p.pressure != null);
    final w = List<double>.filled(pts.length, width);
    for (var i = 0; i < pts.length; i++) {
      if (hasPressure) {
        w[i] = width * _pressureFactor(pts[i].pressure ?? 0.5);
      } else if (i > 0) {
        final dt = math.max(1, pts[i].tMs - pts[i - 1].tMs);
        final v = _dist(pts[i - 1].x, pts[i - 1].y, pts[i].x, pts[i].y) / dt; // units per ms
        w[i] = width * (1.1 - 0.25 * (v / 2).clamp(0.0, 1.0));
      } else {
        w[i] = width * 1.1;
      }
    }
    const a = 0.45;
    for (var i = 1; i < w.length; i++) {
      w[i] = w[i - 1] + a * (w[i] - w[i - 1]);
    }
    for (var i = w.length - 2; i >= 0; i--) {
      w[i] = w[i + 1] + a * (w[i] - w[i + 1]);
    }
    return w;
  }

  /// Centripetal Catmull-Rom (alpha 0.5), Barry and Goldman form, at u in [0, 1) between p1 and p2.
  static Offset _centripetal(InkPoint p0, InkPoint p1, InkPoint p2, InkPoint p3, double u) {
    double knot(InkPoint a, InkPoint b) => math.max(1e-4, math.sqrt(_dist(a.x, a.y, b.x, b.y)));
    const t0 = 0.0;
    final t1 = t0 + knot(p0, p1);
    final t2 = t1 + knot(p1, p2);
    final t3 = t2 + knot(p2, p3);
    final t = t1 + (t2 - t1) * u;

    Offset lerp(double ta, double tb, Offset a, Offset b) {
      final d = tb - ta;
      if (d.abs() < 1e-9) return a;
      return a * ((tb - t) / d) + b * ((t - ta) / d);
    }

    final q0 = Offset(p0.x, p0.y), q1 = Offset(p1.x, p1.y), q2 = Offset(p2.x, p2.y), q3 = Offset(p3.x, p3.y);
    final a1 = lerp(t0, t1, q0, q1);
    final a2 = lerp(t1, t2, q1, q2);
    final a3 = lerp(t2, t3, q2, q3);
    final b1 = lerp(t0, t2, a1, a2);
    final b2 = lerp(t1, t3, a2, a3);
    return lerp(t1, t2, b1, b2);
  }

  static double _turnRaw(InkPoint a, InkPoint b, InkPoint c) =>
      _turn(OutlineSample(a.x, a.y, 0), OutlineSample(b.x, b.y, 0), OutlineSample(c.x, c.y, 0));

  static double _turn(OutlineSample a, OutlineSample b, OutlineSample c) {
    final ux = b.x - a.x, uy = b.y - a.y, vx = c.x - b.x, vy = c.y - b.y;
    final lu = math.sqrt(ux * ux + uy * uy), lv = math.sqrt(vx * vx + vy * vy);
    if (lu < 1e-6 || lv < 1e-6) return 0;
    final cos = ((ux * vx + uy * vy) / (lu * lv)).clamp(-1.0, 1.0);
    return math.acos(cos);
  }

  /// One smooth piece from s[from] to s[to] inclusive: left edge forward, round end, right
  /// edge back, round start. Wound clockwise in a y-down space.
  static void _addPiece(Path path, List<OutlineSample> s, int from, int to) {
    if (to <= from) {
      path.addOval(Rect.fromCircle(center: Offset(s[from].x, s[from].y), radius: s[from].width / 2));
      return;
    }
    final left = <Offset>[], right = <Offset>[];
    for (var i = from; i <= to; i++) {
      final a = s[i == from ? from : i - 1], b = s[i == to ? to : i + 1];
      var tx = b.x - a.x, ty = b.y - a.y;
      final len = math.sqrt(tx * tx + ty * ty);
      if (len < 1e-9) {
        tx = 1;
        ty = 0;
      } else {
        tx /= len;
        ty /= len;
      }
      final h = s[i].width / 2;
      // Normal pointing to the left of travel in a y-down space.
      left.add(Offset(s[i].x + ty * h, s[i].y - tx * h));
      right.add(Offset(s[i].x - ty * h, s[i].y + tx * h));
    }
    path.moveTo(left.first.dx, left.first.dy);
    for (var i = 1; i < left.length; i++) {
      path.lineTo(left[i].dx, left[i].dy);
    }
    final endR = s[to].width / 2;
    path.arcToPoint(right.last, radius: Radius.circular(endR), clockwise: true);
    for (var i = right.length - 2; i >= 0; i--) {
      path.lineTo(right[i].dx, right[i].dy);
    }
    path.arcToPoint(left.first, radius: Radius.circular(s[from].width / 2), clockwise: true);
    path.close();
  }

  static double _dist(double ax, double ay, double bx, double by) {
    final dx = bx - ax, dy = by - ay;
    return math.sqrt(dx * dx + dy * dy);
  }
}
