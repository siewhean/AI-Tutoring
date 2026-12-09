import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:universal_ink/universal_ink.dart';

/// How the eraser removes ink.
enum EraserMode {
  /// Removes only the ink under the eraser, splitting a stroke where it cuts (the default:
  /// fix one digit of "12" without losing the other).
  partial,

  /// Removes every stroke the eraser touches.
  whole,
}

/// Geometry for the partial eraser. Pure, so it is tested without a device.
class PartialErase {
  PartialErase._();

  /// Strokes are densified to this spacing (page units) before cutting, so the cut lands
  /// where the eraser was, not at the nearest 60 Hz sample.
  static const double spacing = 1.0;

  /// The parts of [points] left after erasing along [path] with an eraser of [radius].
  /// The ink's own half width counts too, so no sliver is left at the edge.
  ///
  /// Returns null when the eraser never touched the stroke, an empty list when it erased all
  /// of it, otherwise one point list per surviving piece (in drawing order).
  static List<List<InkPoint>>? cut(List<InkPoint> points, double inkWidth, List<Offset> path, double radius) {
    if (points.isEmpty || path.isEmpty) return null;
    final reach = radius + inkWidth / 2;
    if (!_boundsNear(points, path, reach)) return null;

    final dense = densify(points);
    final keep = [for (final p in dense) _distToPath(p.x, p.y, path) > reach];
    if (keep.every((k) => k)) return null;

    final pieces = <List<InkPoint>>[];
    var run = <InkPoint>[];
    for (var i = 0; i < dense.length; i++) {
      if (keep[i]) {
        run.add(dense[i]);
      } else if (run.isNotEmpty) {
        pieces.add(run);
        run = <InkPoint>[];
      }
    }
    if (run.isNotEmpty) pieces.add(run);
    // A lone point left at the edge of a cut would show as a dot; drop it.
    pieces.removeWhere((r) => r.length < 2);
    return pieces;
  }

  /// [points] with extra points so no gap is longer than [spacing]. Real samples are kept
  /// exactly; new ones interpolate position, time and pressure.
  static List<InkPoint> densify(List<InkPoint> points) {
    final out = <InkPoint>[points.first];
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final d = math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y));
      final n = (d / spacing).ceil();
      for (var k = 1; k < n; k++) {
        final u = k / n;
        double? lerp(double? p, double? q) => p == null || q == null ? (p ?? q) : p + (q - p) * u;
        out.add(InkPoint(a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, (a.tMs + (b.tMs - a.tMs) * u).round(),
            pressure: lerp(a.pressure, b.pressure),
            tiltRad: lerp(a.tiltRad, b.tiltRad),
            azimuthRad: lerp(a.azimuthRad, b.azimuthRad)));
      }
      out.add(b);
    }
    return out;
  }

  /// True when any point of [points] lies within [reach] of the eraser [path] (whole-stroke
  /// mode).
  static bool touches(List<InkPoint> points, double inkWidth, List<Offset> path, double radius) {
    final reach = radius + inkWidth / 2;
    if (!_boundsNear(points, path, reach)) return false;
    return densify(points).any((p) => _distToPath(p.x, p.y, path) <= reach);
  }

  static bool _boundsNear(List<InkPoint> pts, List<Offset> path, double reach) {
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (final p in pts) {
      x0 = math.min(x0, p.x);
      y0 = math.min(y0, p.y);
      x1 = math.max(x1, p.x);
      y1 = math.max(y1, p.y);
    }
    for (final e in path) {
      if (e.dx >= x0 - reach && e.dx <= x1 + reach && e.dy >= y0 - reach && e.dy <= y1 + reach) return true;
    }
    // A fast eraser can jump over a small stroke between two samples; check the segments.
    for (var i = 1; i < path.length; i++) {
      final cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
      final half = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)) / 2 + reach;
      if (_distToSegment(cx, cy, path[i - 1], path[i]) <= half) return true;
    }
    return false;
  }

  static double _distToPath(double x, double y, List<Offset> path) {
    if (path.length == 1) return (Offset(x, y) - path.first).distance;
    var best = double.infinity;
    for (var i = 1; i < path.length; i++) {
      best = math.min(best, _distToSegment(x, y, path[i - 1], path[i]));
    }
    return best;
  }

  static double _distToSegment(double x, double y, Offset a, Offset b) {
    final dx = b.dx - a.dx, dy = b.dy - a.dy;
    final len2 = dx * dx + dy * dy;
    var u = len2 == 0 ? 0.0 : ((x - a.dx) * dx + (y - a.dy) * dy) / len2;
    u = u.clamp(0.0, 1.0);
    final px = a.dx + dx * u - x, py = a.dy + dy * u - y;
    return math.sqrt(px * px + py * py);
  }
}
