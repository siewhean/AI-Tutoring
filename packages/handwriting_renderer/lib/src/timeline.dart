import 'dart:math' as math;

import 'glyphs.dart';
import 'layout.dart';

/// What the page shows at one moment of a card's playback: the ink drawn so
/// far and where the cursor is. Both come from the same time value, so the
/// cursor is always at the tip of the ink while the pen is down.
class PenFrame {
  const PenFrame({required this.tMs, required this.ink, required this.cursor, required this.penDown, required this.done});

  final int tMs;

  /// Strokes drawn so far, the last one possibly partial, in page units.
  final List<List<Pt>> ink;

  /// The pen tip, or null once the card is finished or under reduced motion.
  final Pt? cursor;

  /// True while the pen is drawing, false while it travels between strokes.
  final bool penDown;

  final bool done;
}

/// Arc length playback of a [LaidOutCard] over a fixed duration (chapter 24):
/// the pen moves at one speed along every stroke and at half that cost between
/// strokes, a dot costs the same as a short line, and every point gets the
/// time at which the pen reaches it. [at] is the single clock for ink and
/// cursor.
class PenTimeline {
  PenTimeline(this.card, {required int durationMs}) : durationMs = math.max(1, durationMs) {
    final strokes = card.strokes;
    final cost = <List<double>>[];
    var total = 0.0;
    Pt? last;
    for (final s in strokes) {
      if (last != null) total += 0.5 * _dist(last, s.first);
      final c = <double>[];
      for (var i = 0; i < s.length; i++) {
        if (i > 0) total += _dist(s[i - 1], s[i]);
        c.add(total);
      }
      if (s.length == 1) total += dotCost;
      cost.add(c);
      last = s.last;
    }
    final scale = total == 0 ? 0.0 : this.durationMs / total;
    _times = [
      for (final c in cost) [for (final v in c) (v * scale).round()],
    ];
    _ends = [
      for (var i = 0; i < strokes.length; i++)
        strokes[i].length == 1 ? ((cost[i].first + dotCost) * scale).round() : _times[i].last,
    ];
  }

  /// Pen travel charged for a dot, in page units.
  static const double dotCost = 3;

  final LaidOutCard card;
  final int durationMs;
  late final List<List<int>> _times;
  late final List<int> _ends;

  /// Milliseconds from the start of the card at which the pen reaches each
  /// point; non decreasing along every stroke and across strokes.
  List<List<int>> get pointTimes => _times;

  /// The frame at [tMs] milliseconds after the card started. With
  /// [reducedMotion] the whole card shows at once and there is no cursor.
  PenFrame at(int tMs, {bool reducedMotion = false}) {
    final strokes = card.strokes;
    if (reducedMotion || tMs >= durationMs || strokes.isEmpty) {
      return PenFrame(tMs: tMs, ink: strokes, cursor: null, penDown: false, done: true);
    }
    final ink = <List<Pt>>[];
    for (var i = 0; i < strokes.length; i++) {
      final s = strokes[i], t = _times[i];
      if (tMs < t.first) {
        // Travelling to this stroke from the end of the previous one.
        if (i == 0) return PenFrame(tMs: tMs, ink: ink, cursor: s.first, penDown: false, done: false);
        final from = strokes[i - 1].last, t0 = _ends[i - 1];
        final f = t.first == t0 ? 1.0 : (tMs - t0) / (t.first - t0);
        return PenFrame(tMs: tMs, ink: ink, cursor: _lerp(from, s.first, f.clamp(0, 1)), penDown: false, done: false);
      }
      if (tMs >= _ends[i]) {
        ink.add(s);
        continue;
      }
      if (s.length == 1) {
        ink.add(s);
        return PenFrame(tMs: tMs, ink: ink, cursor: s.first, penDown: true, done: false);
      }
      // Inside this stroke: the drawn part ends exactly at the cursor.
      var j = 1;
      while (t[j] <= tMs) {
        j++;
      }
      final f = t[j] == t[j - 1] ? 1.0 : (tMs - t[j - 1]) / (t[j] - t[j - 1]);
      final tip = _lerp(s[j - 1], s[j], f);
      ink.add([...s.sublist(0, j), tip]);
      return PenFrame(tMs: tMs, ink: ink, cursor: tip, penDown: true, done: false);
    }
    return PenFrame(tMs: tMs, ink: ink, cursor: strokes.last.last, penDown: false, done: false);
  }
}

double _dist(Pt a, Pt b) {
  final dx = a.x - b.x, dy = a.y - b.y;
  return math.sqrt(dx * dx + dy * dy);
}

Pt _lerp(Pt a, Pt b, double f) => Pt(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f);
