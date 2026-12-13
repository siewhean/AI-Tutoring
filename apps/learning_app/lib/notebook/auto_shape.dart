import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';

enum RecognizedShapeKind { line, arrow, circle, ellipse, rectangle, square, triangle }

class AutoShapeResult {
  const AutoShapeResult({
    required this.kind,
    required this.points,
    required this.label,
    this.snapAngleDeg,
    this.snapRuleY,
  });

  final RecognizedShapeKind kind;
  final List<InkPoint> points;
  final String label;
  final double? snapAngleDeg;
  final double? snapRuleY;
}

/// Recognizes hand-drawn lines (with angle & ruled-line snapping), arrows,
/// circles/ellipses, rectangles/squares, and triangles when the pen pauses.
class AutoShapeRecognizer {
  AutoShapeRecognizer._();

  static const double minStrokeLength = 24.0;
  static const double angleSnapToleranceDeg = 7.0;
  static const double ruleSnapTolerance = 5.0;

  static AutoShapeResult? recognize(
    List<InkPoint> raw, {
    double ruleSpacing = Tokens.ruleSpacing,
    double pageWidth = Tokens.pageWidth,
    double pageHeight = Tokens.pageHeight,
  }) {
    if (raw.length < 4) return null;
    final pts = [for (final p in raw) Offset(p.x, p.y)];
    final totalLen = _pathLength(pts);
    if (totalLen < minStrokeLength) return null;

    final startEndDist = (pts.first - pts.last).distance;
    final isClosed = startEndDist <= math.max(28.0, 0.28 * totalLen);
    final duration = math.max(16, raw.last.tMs - raw.first.tMs);
    final pressure = _medianPressure(raw);

    List<InkPoint> finalize(List<Offset> out) => _toInkPoints(
          out,
          durationMs: duration,
          pressure: pressure,
          pageWidth: pageWidth,
          pageHeight: pageHeight,
        );

    if (isClosed) {
      final bounds = _bounds(pts);
      final w = bounds.right - bounds.left;
      final h = bounds.bottom - bounds.top;
      if (w < 14 || h < 14) return null;

      // 1. Try Circle / Ellipse
      final cx = (bounds.left + bounds.right) / 2;
      final cy = (bounds.top + bounds.bottom) / 2;
      final rx = w / 2, ry = h / 2;
      var radialErrSum = 0.0;
      for (final p in pts) {
        final nx = (p.dx - cx) / rx;
        final ny = (p.dy - cy) / ry;
        final r = math.sqrt(nx * nx + ny * ny);
        radialErrSum += (r - 1.0).abs();
      }
      final meanRadialErr = radialErrSum / pts.length;

      // Compare radial error against simplified polygon to distinguish circles from squares.
      final diag = math.sqrt(w * w + h * h);
      final poly = _simplifyClosed(pts, epsilon: 0.06 * diag);

      if (poly.length == 3) {
        final closedTri = [...poly, poly.first];
        return AutoShapeResult(
          kind: RecognizedShapeKind.triangle,
          points: finalize(_densifyPolyline(closedTri, step: 4.0)),
          label: 'Triangle snapped',
        );
      }

      if (poly.length == 4 && _isRectangleLike(poly)) {
        var top = bounds.top, bottom = bounds.bottom;
        final left = bounds.left, right = bounds.right;
        double? snappedY;
        final snapTop = _snapRuleY(top, ruleSpacing, pageHeight);
        if (snapTop != null) {
          top = snapTop;
          snappedY = snapTop;
        }
        final snapBot = _snapRuleY(bottom, ruleSpacing, pageHeight);
        if (snapBot != null) {
          bottom = snapBot;
          snappedY ??= snapBot;
        }
        final rw = (right - left).abs(), rh = (bottom - top).abs();
        final isSquare = (rw - rh).abs() / math.max(rw, rh) < 0.15;
        final side = (rw + rh) / 2;
        final finalRight = isSquare ? left + side : right;
        final finalBottom = isSquare ? top + side : bottom;
        final corners = [
          Offset(left, top),
          Offset(finalRight, top),
          Offset(finalRight, finalBottom),
          Offset(left, finalBottom),
          Offset(left, top),
        ];
        return AutoShapeResult(
          kind: isSquare ? RecognizedShapeKind.square : RecognizedShapeKind.rectangle,
          points: finalize(_densifyPolyline(corners, step: 4.0)),
          label: isSquare ? 'Square snapped' : 'Rectangle snapped',
          snapRuleY: snappedY,
        );
      }

      if (meanRadialErr < 0.18) {
        final isCircle = (rx - ry).abs() / math.max(rx, ry) < 0.15;
        final rAvg = (rx + ry) / 2;
        final rxOut = isCircle ? rAvg : rx;
        final ryOut = isCircle ? rAvg : ry;
        const steps = 48;
        final ring = [
          for (var i = 0; i <= steps; i++)
            Offset(
              cx + rxOut * math.cos(2 * math.pi * i / steps),
              cy + ryOut * math.sin(2 * math.pi * i / steps),
            ),
        ];
        return AutoShapeResult(
          kind: isCircle ? RecognizedShapeKind.circle : RecognizedShapeKind.ellipse,
          points: finalize(ring),
          label: isCircle ? 'Circle snapped' : 'Ellipse snapped',
        );
      }

      return null;
    }

    // 2. Open shapes: Straight Line or Arrow
    final chord = startEndDist;
    if (chord >= minStrokeLength) {
      final maxDev = _maxPerpDistance(pts, pts.first, pts.last);
      if (maxDev <= math.max(6.0, 0.075 * chord) && totalLen / chord <= 1.18) {
        final snapped = _snapSegment(pts.first, pts.last, ruleSpacing: ruleSpacing, pageHeight: pageHeight);
        return AutoShapeResult(
          kind: RecognizedShapeKind.line,
          points: finalize(_densifyPolyline([snapped.a, snapped.b], step: 4.0)),
          label: 'Line snapped',
          snapAngleDeg: snapped.angleDeg,
          snapRuleY: snapped.ruleY,
        );
      }
    }

    // 3. Arrow: straight shaft + 1 or 2 barb segments at the end.
    final arrow = _tryArrow(pts, ruleSpacing: ruleSpacing, pageHeight: pageHeight);
    if (arrow != null) {
      return AutoShapeResult(
        kind: RecognizedShapeKind.arrow,
        points: finalize(arrow.polyline),
        label: 'Arrow snapped',
        snapAngleDeg: arrow.angleDeg,
        snapRuleY: arrow.ruleY,
      );
    }

    return null;
  }

  /// Creates a clean straight stroke between [a] and [b], used by the Highlighter
  /// "Straight Line" mode.
  static List<InkPoint> straightLine(
    InkPoint a,
    InkPoint b, {
    bool snapAngles = true,
    double ruleSpacing = Tokens.ruleSpacing,
    double pageWidth = Tokens.pageWidth,
    double pageHeight = Tokens.pageHeight,
  }) {
    final p0 = Offset(a.x, a.y), p1 = Offset(b.x, b.y);
    final seg = snapAngles
        ? _snapSegment(p0, p1, ruleSpacing: ruleSpacing, pageHeight: pageHeight)
        : (a: p0, b: p1, angleDeg: null, ruleY: null);
    final poly = _densifyPolyline([seg.a, seg.b], step: 4.0);
    return _toInkPoints(
      poly,
      durationMs: math.max(16, b.tMs - a.tMs),
      pressure: a.pressure ?? b.pressure,
      pageWidth: pageWidth,
      pageHeight: pageHeight,
    );
  }

  static ({Offset a, Offset b, double? angleDeg, double? ruleY}) _snapSegment(
    Offset a,
    Offset b, {
    required double ruleSpacing,
    required double pageHeight,
  }) {
    final dx = b.dx - a.dx, dy = b.dy - a.dy;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-3) return (a: a, b: b, angleDeg: null, ruleY: null);
    final deg = math.atan2(dy, dx) * 180 / math.pi;
    for (final target in const [-180.0, -135.0, -90.0, -45.0, 0.0, 45.0, 90.0, 135.0, 180.0]) {
      if ((deg - target).abs() <= angleSnapToleranceDeg) {
        final rad = target * math.pi / 180;
        var sa = a;
        var sb = Offset(a.dx + len * math.cos(rad), a.dy + len * math.sin(rad));
        double? ruleY;
        if (target == 0.0 || target == 180.0 || target == -180.0) {
          final snappedY = _snapRuleY(sa.dy, ruleSpacing, pageHeight);
          if (snappedY != null) {
            sa = Offset(sa.dx, snappedY);
            sb = Offset(sb.dx, snappedY);
            ruleY = snappedY;
          }
        }
        return (a: sa, b: sb, angleDeg: target.abs() == 180 ? 0.0 : target, ruleY: ruleY);
      }
    }
    return (a: a, b: b, angleDeg: null, ruleY: null);
  }

  static double? _snapRuleY(double y, double ruleSpacing, double pageHeight) {
    if (ruleSpacing <= 0) return null;
    final nearest = (y / ruleSpacing).round() * ruleSpacing;
    if (nearest < ruleSpacing * 3 || nearest >= pageHeight) return null;
    return (y - nearest).abs() <= ruleSnapTolerance ? nearest : null;
  }

  static ({List<Offset> polyline, double? angleDeg, double? ruleY})? _tryArrow(
    List<Offset> pts, {
    required double ruleSpacing,
    required double pageHeight,
  }) {
    if (pts.length < 6) return null;
    // Find the farthest point from pts.first — usually the arrow tip before the barb hooks back.
    var tipIdx = 0;
    var maxDist = 0.0;
    for (var i = 1; i < pts.length; i++) {
      final d = (pts[i] - pts.first).distance;
      if (d > maxDist) {
        maxDist = d;
        tipIdx = i;
      }
    }
    if (tipIdx < 2 || tipIdx >= pts.length - 2 || maxDist < minStrokeLength) return null;

    final shaft = pts.sublist(0, tipIdx + 1);
    final tail = pts.sublist(tipIdx);
    final shaftLen = _pathLength(shaft);
    final tailLen = _pathLength(tail);
    if (shaftLen / maxDist > 1.18 || tailLen < 8.0 || tailLen > shaftLen * 0.75) return null;
    if (_maxPerpDistance(shaft, shaft.first, shaft.last) > math.max(6.0, 0.08 * maxDist)) return null;

    // Verify the tail angles back toward the shaft (between 15 and 80 degrees from reverse shaft).
    final dir = (shaft.last - shaft.first) / maxDist;
    final barbVec = tail[math.min(tail.length - 1, 2)] - shaft.last;
    final barbLen = barbVec.distance;
    if (barbLen < 4.0) return null;
    final dot = (barbVec.dx * (-dir.dx) + barbVec.dy * (-dir.dy)) / barbLen;
    if (dot < 0.25) return null; // must point backward toward the shaft

    final snapped = _snapSegment(shaft.first, shaft.last, ruleSpacing: ruleSpacing, pageHeight: pageHeight);
    final sa = snapped.a, sb = snapped.b;
    final sdx = sb.dx - sa.dx, sdy = sb.dy - sa.dy;
    final slen = math.sqrt(sdx * sdx + sdy * sdy);
    if (slen < minStrokeLength) return null;

    final ux = sdx / slen, uy = sdy / slen;
    final headLen = (slen * 0.22).clamp(10.0, 22.0);
    const wingAngle = 28.0 * math.pi / 180.0;
    Offset wing(double sign) {
      final rx = -ux * math.cos(wingAngle) - sign * (-uy) * math.sin(wingAngle);
      final ry = -uy * math.cos(wingAngle) + sign * (-ux) * math.sin(wingAngle);
      return Offset(sb.dx + rx * headLen, sb.dy + ry * headLen);
    }

    final poly = [
      ..._densifyPolyline([sa, sb], step: 4.0),
      ..._densifyPolyline([sb, wing(1)], step: 4.0),
      ..._densifyPolyline([wing(1), sb], step: 4.0),
      ..._densifyPolyline([sb, wing(-1)], step: 4.0),
    ];
    return (polyline: poly, angleDeg: snapped.angleDeg, ruleY: snapped.ruleY);
  }

  static List<Offset> _simplifyClosed(List<Offset> pts, {required double epsilon}) {
    final open = _rdp(pts, epsilon);
    if (open.length >= 2 && (open.first - open.last).distance <= epsilon * 1.5) {
      return open.sublist(0, open.length - 1);
    }
    return open;
  }

  static List<Offset> _rdp(List<Offset> pts, double epsilon) {
    if (pts.length < 3) return pts;
    var maxDist = 0.0;
    var index = 0;
    for (var i = 1; i < pts.length - 1; i++) {
      final d = _perpDistance(pts[i], pts.first, pts.last);
      if (d > maxDist) {
        maxDist = d;
        index = i;
      }
    }
    if (maxDist > epsilon) {
      final left = _rdp(pts.sublist(0, index + 1), epsilon);
      final right = _rdp(pts.sublist(index), epsilon);
      return [...left.sublist(0, left.length - 1), ...right];
    }
    return [pts.first, pts.last];
  }

  static bool _isRectangleLike(List<Offset> corners) {
    if (corners.length != 4) return false;
    for (var i = 0; i < 4; i++) {
      final a = corners[(i + 3) % 4];
      final b = corners[i];
      final c = corners[(i + 1) % 4];
      final u = b - a, v = c - b;
      final lu = u.distance, lv = v.distance;
      if (lu < 8 || lv < 8) return false;
      final cos = ((u.dx * v.dx + u.dy * v.dy) / (lu * lv)).abs();
      if (cos > 0.42) return false; // within ~25 deg of 90 deg
    }
    return true;
  }

  static List<Offset> _densifyPolyline(List<Offset> pts, {required double step}) {
    if (pts.length < 2) return pts;
    final out = <Offset>[pts.first];
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], b = pts[i];
      final d = (b - a).distance;
      final n = math.max(1, (d / step).ceil());
      for (var k = 1; k <= n; k++) {
        final u = k / n;
        out.add(Offset(a.dx + (b.dx - a.dx) * u, a.dy + (b.dy - a.dy) * u));
      }
    }
    return out;
  }

  static List<InkPoint> _toInkPoints(
    List<Offset> pts, {
    required int durationMs,
    required double? pressure,
    required double pageWidth,
    required double pageHeight,
  }) {
    if (pts.isEmpty) return const [];
    final n = math.max(1, pts.length - 1);
    return [
      for (var i = 0; i < pts.length; i++)
        InkPoint(
          pts[i].dx.clamp(0.0, pageWidth).toDouble(),
          pts[i].dy.clamp(0.0, pageHeight).toDouble(),
          (durationMs * i / n).round(),
          pressure: pressure,
        ),
    ];
  }

  static double? _medianPressure(List<InkPoint> raw) {
    final ps = [for (final p in raw) if (p.pressure != null) p.pressure!]..sort();
    return ps.isEmpty ? null : ps[ps.length ~/ 2];
  }

  static ({double left, double top, double right, double bottom}) _bounds(List<Offset> pts) {
    var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
    for (final p in pts) {
      if (p.dx < l) l = p.dx;
      if (p.dy < t) t = p.dy;
      if (p.dx > r) r = p.dx;
      if (p.dy > b) b = p.dy;
    }
    return (left: l, top: t, right: r, bottom: b);
  }

  static double _pathLength(List<Offset> pts) {
    var sum = 0.0;
    for (var i = 1; i < pts.length; i++) {
      sum += (pts[i] - pts[i - 1]).distance;
    }
    return sum;
  }

  static double _maxPerpDistance(List<Offset> pts, Offset a, Offset b) {
    var best = 0.0;
    for (final p in pts) {
      final d = _perpDistance(p, a, b);
      if (d > best) best = d;
    }
    return best;
  }

  static double _perpDistance(Offset p, Offset a, Offset b) {
    final dx = b.dx - a.dx, dy = b.dy - a.dy;
    final len2 = dx * dx + dy * dy;
    if (len2 < 1e-9) return (p - a).distance;
    final t = ((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / len2;
    final proj = Offset(a.dx + t * dx, a.dy + t * dy);
    return (p - proj).distance;
  }
}
