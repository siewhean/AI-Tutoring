import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:universal_ink/universal_ink.dart';

import 'eraser.dart';

/// Detects rapid back-and-forth scribble-to-delete gestures made while using the Pen,
/// returning the IDs of existing student strokes to erase in one undoable operation.
///
/// Requires both high path-to-diagonal density and >= 3 sharp direction reversals (> 120 deg)
/// so normal math digits/letters like '3', '8', 'm', 'w', or 'x' never trigger deletion.
class ScribbleEraseDetector {
  ScribbleEraseDetector._();

  static const double minPathLength = 45.0;
  static const int minReversals = 3;
  static const double minDensityRatio = 2.2;
  static const double touchRadius = 6.0;

  static Set<String> detect(List<InkPoint> stroke, Iterable<Stroke> existingStrokes) {
    if (stroke.length < 12) return const {};

    // Subsample to ~10-unit chords so back-and-forth scribble passes form sharp ~180 deg
    // reversals while normal writing jitter is ignored.
    final coarse = <Offset>[Offset(stroke.first.x, stroke.first.y)];
    var pathLen = 0.0;
    for (var i = 1; i < stroke.length; i++) {
      final p = Offset(stroke[i].x, stroke[i].y);
      final d = (p - coarse.last).distance;
      if (d >= 10.0) {
        pathLen += d;
        coarse.add(p);
      }
    }
    if (coarse.length < 4 || pathLen < minPathLength) return const {};

    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (final p in coarse) {
      if (p.dx < x0) x0 = p.dx;
      if (p.dy < y0) y0 = p.dy;
      if (p.dx > x1) x1 = p.dx;
      if (p.dy > y1) y1 = p.dy;
    }
    final diag = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
    if (pathLen / math.max(1.0, diag) < minDensityRatio) return const {};

    var reversals = 0;
    for (var i = 1; i < coarse.length - 1; i++) {
      final u = coarse[i] - coarse[i - 1];
      final v = coarse[i + 1] - coarse[i];
      final lu = u.distance, lv = v.distance;
      if (lu < 2.0 || lv < 2.0) continue;
      final cos = (u.dx * v.dx + u.dy * v.dy) / (lu * lv);
      if (cos < -0.5) reversals++; // > 120 deg turn
    }
    if (reversals < minReversals) return const {};

    final hits = <String>{};
    for (final s in existingStrokes) {
      if (s.layer != InkLayer.studentInk) continue;
      if (PartialErase.touches(s.points, s.width, coarse, touchRadius)) {
        hits.add(s.strokeId);
      }
    }
    return hits;
  }
}
