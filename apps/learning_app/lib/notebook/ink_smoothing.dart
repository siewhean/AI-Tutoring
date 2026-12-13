import 'dart:math' as math;

import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';

/// Corner-preserving, velocity-adaptive zero-phase stroke smoother.
///
/// Removes hand tremor on curves while locking endpoints and sharp math corners
/// (such as the apex of '7', 'V', '4', 'x', '+', and '=') so digits stay crisp.
class InkSmoother {
  InkSmoother._();

  /// Sharp turns exceeding ~75 degrees across a ~5-unit chord window are locked.
  static const double cornerAngleRad = 1.30;

  static List<InkPoint> smooth(
    List<InkPoint> raw, {
    double strength = 0.45,
    double pageWidth = Tokens.pageWidth,
    double pageHeight = Tokens.pageHeight,
  }) {
    final s = strength.clamp(0.0, 1.0).toDouble();
    if (s <= 0.01 || raw.length < 4) return raw;

    final n = raw.length;
    final locked = List<bool>.filled(n, false);
    locked[0] = true;
    locked[n - 1] = true;

    for (var i = 1; i < n - 1; i++) {
      final prev = _neighborBack(raw, i, 18.0);
      final next = _neighborForward(raw, i, 18.0);
      if (prev == null || next == null) continue;
      if (_turnAngle(prev, raw[i], next) > cornerAngleRad) {
        locked[i] = true;
      }
    }

    // Work on mutable x/y arrays across each unlocked span between locked corners.
    final xs = [for (final p in raw) p.x];
    final ys = [for (final p in raw) p.y];

    var start = 0;
    while (start < n - 1) {
      var end = start + 1;
      while (end < n - 1 && !locked[end]) {
        end++;
      }
      if (end - start >= 3) {
        _smoothSpan(raw, xs, ys, start, end, s);
      }
      start = end;
    }

    var lastT = 0;
    return [
      for (var i = 0; i < n; i++)
        () {
          final t = math.max(lastT, raw[i].tMs);
          lastT = t;
          return InkPoint(
            xs[i].clamp(0.0, pageWidth).toDouble(),
            ys[i].clamp(0.0, pageHeight).toDouble(),
            t,
            pressure: raw[i].pressure,
            tiltRad: raw[i].tiltRad,
            azimuthRad: raw[i].azimuthRad,
          );
        }(),
    ];
  }

  static void _smoothSpan(
    List<InkPoint> raw,
    List<double> xs,
    List<double> ys,
    int start,
    int end,
    double strength,
  ) {
    final len = end - start + 1;
    final fx = List<double>.generate(len, (k) => xs[start + k]);
    final fy = List<double>.generate(len, (k) => ys[start + k]);

    // Forward pass: slower movement gets more smoothing; fast sweeps stay responsive.
    for (var k = 1; k < len - 1; k++) {
      final a = raw[start + k - 1];
      final b = raw[start + k];
      final dt = math.max(1, b.tMs - a.tMs);
      final speed = _dist(a.x, a.y, b.x, b.y) / dt; // page units per ms
      // alpha is weight of the new point (smaller alpha = stronger smoothing).
      final baseMin = 0.85 - 0.55 * strength; // 0.85 at 0, 0.30 at 1.0
      final speedBoost = (speed * 0.25).clamp(0.0, 0.35);
      final alpha = (baseMin + speedBoost).clamp(0.25, 0.95);
      fx[k] = fx[k - 1] + alpha * (fx[k] - fx[k - 1]);
      fy[k] = fy[k - 1] + alpha * (fy[k] - fy[k - 1]);
    }

    // Backward pass for zero-phase (zero directional lag).
    for (var k = len - 2; k >= 1; k--) {
      final a = raw[start + k];
      final b = raw[start + k + 1];
      final dt = math.max(1, b.tMs - a.tMs);
      final speed = _dist(a.x, a.y, b.x, b.y) / dt;
      final baseMin = 0.85 - 0.55 * strength;
      final speedBoost = (speed * 0.25).clamp(0.0, 0.35);
      final alpha = (baseMin + speedBoost).clamp(0.25, 0.95);
      fx[k] = fx[k + 1] + alpha * (fx[k] - fx[k + 1]);
      fy[k] = fy[k + 1] + alpha * (fy[k] - fy[k + 1]);
    }

    for (var k = 1; k < len - 1; k++) {
      xs[start + k] = fx[k];
      ys[start + k] = fy[k];
    }
  }

  static InkPoint? _neighborBack(List<InkPoint> pts, int idx, double minDist) {
    for (var i = idx - 1; i >= 0; i--) {
      if (_dist(pts[i].x, pts[i].y, pts[idx].x, pts[idx].y) >= minDist) return pts[i];
    }
    return idx > 0 ? pts.first : null;
  }

  static InkPoint? _neighborForward(List<InkPoint> pts, int idx, double minDist) {
    for (var i = idx + 1; i < pts.length; i++) {
      if (_dist(pts[i].x, pts[i].y, pts[idx].x, pts[idx].y) >= minDist) return pts[i];
    }
    return idx < pts.length - 1 ? pts.last : null;
  }

  static double _turnAngle(InkPoint a, InkPoint b, InkPoint c) {
    final ux = b.x - a.x, uy = b.y - a.y;
    final vx = c.x - b.x, vy = c.y - b.y;
    final lu = math.sqrt(ux * ux + uy * uy);
    final lv = math.sqrt(vx * vx + vy * vy);
    if (lu < 1e-6 || lv < 1e-6) return 0;
    final cos = ((ux * vx + uy * vy) / (lu * lv)).clamp(-1.0, 1.0);
    return math.acos(cos);
  }

  static double _dist(double ax, double ay, double bx, double by) {
    final dx = bx - ax, dy = by - ay;
    return math.sqrt(dx * dx + dy * dy);
  }
}
