import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:universal_ink/universal_ink.dart';

/// A thin guide line, in page units, drawn while two things line up.
class Guide {
  const Guide(this.from, this.to);
  final Offset from, to;

  @override
  bool operator ==(Object other) => other is Guide && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

/// Where a moving thing lands after alignment: how far to nudge it (page units) and the
/// guides to draw. [scale] is used by [AlignTargets.scaled] (1 = unchanged).
class AlignSnap {
  const AlignSnap(this.delta, this.guides, {this.scale = 1, this.targets = const {}});
  static const AlignSnap none = AlignSnap(Offset.zero, []);

  final Offset delta;
  final List<Guide> guides;
  final double scale;

  /// The strokes being lined up with, so they can be highlighted. Empty when only the
  /// page centre matched.
  final Set<String> targets;

  bool get aligned => guides.isNotEmpty;
}

/// One line something can line up with: an x (or y) and the box it belongs to, so the guide
/// can span both.
class _Mark {
  const _Mark(this.value, this.box, [this.strokeId]);
  final double value;
  final Rect box;
  final String? strokeId; // null for the page centre
}

/// Alignment guides: while a selection moves or a snapped shape follows the Pencil, its
/// edges, centre and line ends lock onto the edges, centres and line ends of other ink and
/// the page centre when they come within a few screen points. Pure geometry in page units.
class AlignTargets {
  AlignTargets._(this._xs, this._ys);

  /// How close counts, in screen points; divide by the page's on-screen scale.
  static const double screenTolerance = 4;

  /// Ink smaller than this on both sides (page units) is writing, not something to line up
  /// with: rules are 32 apart, so a digit or letter is skipped.
  static const double minSize = 40;

  /// A stroke this straight (furthest point from its chord, as a share of its length) has
  /// ends worth lining up with.
  static const double straightness = 0.04;

  final List<_Mark> _xs, _ys;

  /// The marks of [strokes] (student ink, minus [skip]) and of a page [pageW] by [pageH].
  factory AlignTargets.of(Iterable<Stroke> strokes,
      {Set<String> skip = const {}, required double pageW, required double pageH}) {
    final xs = <_Mark>[], ys = <_Mark>[];
    final page = Rect.fromLTWH(0, 0, pageW, pageH);
    xs.add(_Mark(pageW / 2, page));
    ys.add(_Mark(pageH / 2, page));
    for (final s in strokes) {
      if (s.layer != InkLayer.studentInk || skip.contains(s.strokeId) || s.points.length < 2) continue;
      final b = s.bounds;
      final r = Rect.fromLTRB(b.x0, b.y0, b.x1, b.y1);
      if (r.width < minSize && r.height < minSize) continue;
      for (final x in [r.left, r.center.dx, r.right]) {
        xs.add(_Mark(x, r, s.strokeId));
      }
      for (final y in [r.top, r.center.dy, r.bottom]) {
        ys.add(_Mark(y, r, s.strokeId));
      }
      if (_isStraight(s.points)) {
        for (final p in [s.points.first, s.points.last]) {
          final dot = Rect.fromLTWH(p.x, p.y, 0, 0);
          xs.add(_Mark(p.x, dot, s.strokeId));
          ys.add(_Mark(p.y, dot, s.strokeId));
        }
      }
    }
    return AlignTargets._(xs, ys);
  }

  /// The box around [pts] (page units).
  static Rect boundsOf(List<InkPoint> pts) {
    var x0 = pts.first.x, y0 = pts.first.y, x1 = x0, y1 = y0;
    for (final p in pts) {
      x0 = math.min(x0, p.x);
      y0 = math.min(y0, p.y);
      x1 = math.max(x1, p.x);
      y1 = math.max(y1, p.y);
    }
    return Rect.fromLTRB(x0, y0, x1, y1);
  }

  static bool _isStraight(List<InkPoint> pts) {
    final a = Offset(pts.first.x, pts.first.y), b = Offset(pts.last.x, pts.last.y);
    final len = (b - a).distance;
    if (len < minSize) return false;
    final dir = (b - a) / len;
    var dev = 0.0;
    for (final p in pts) {
      final d = Offset(p.x, p.y) - a;
      dev = math.max(dev, (d.dx * dir.dy - d.dy * dir.dx).abs());
    }
    return dev / len < straightness;
  }

  /// [moving] (a selection's box) nudged so its left, centre or right meets a mark within
  /// [tol], and the same for top, centre or bottom.
  AlignSnap box(Rect moving, double tol) {
    final dx = _best([moving.left, moving.center.dx, moving.right], _xs, tol);
    final dy = _best([moving.top, moving.center.dy, moving.bottom], _ys, tol);
    final delta = Offset(dx ?? 0, dy ?? 0);
    final r = moving.shift(delta);
    final ids = <String>{};
    return AlignSnap(
        delta,
        [
          if (dx != null) ..._vertical([r.left, r.center.dx, r.right], r, ids),
          if (dy != null) ..._horizontal([r.top, r.center.dy, r.bottom], r, ids),
        ],
        targets: ids);
  }

  /// [p] (a line's end or a box's corner) nudged onto a mark within [tol]; [x] and [y] say
  /// which ways it may move.
  AlignSnap point(Offset p, double tol, {bool x = true, bool y = true}) {
    final dx = x ? _best([p.dx], _xs, tol) : null;
    final dy = y ? _best([p.dy], _ys, tol) : null;
    final q = p + Offset(dx ?? 0, dy ?? 0);
    final dot = Rect.fromLTWH(q.dx, q.dy, 0, 0);
    final ids = <String>{};
    return AlignSnap(
        q - p,
        [
          if (dx != null) ..._vertical([q.dx], dot, ids),
          if (dy != null) ..._horizontal([q.dy], dot, ids),
        ],
        targets: ids);
  }

  /// A shape growing about [pivot] whose box is now [bounds]: the scale (about [pivot]) that
  /// brings its nearest moving edge onto a mark within [tol]. The centre does not move with
  /// scale, so only edges count.
  AlignSnap scaled(Rect bounds, Offset pivot, double tol) {
    double? best; // ratio
    var bestGap = tol;
    void consider(double edge, double origin, List<_Mark> marks) {
      final arm = edge - origin;
      if (arm.abs() < 1) return;
      for (final m in marks) {
        final gap = (m.value - edge).abs();
        if (gap <= bestGap) {
          bestGap = gap;
          best = (m.value - origin) / arm;
        }
      }
    }

    consider(bounds.left, pivot.dx, _xs);
    consider(bounds.right, pivot.dx, _xs);
    consider(bounds.top, pivot.dy, _ys);
    consider(bounds.bottom, pivot.dy, _ys);
    final ratio = best;
    if (ratio == null || ratio <= 0) return AlignSnap.none;
    Offset grow(Offset p) => pivot + (p - pivot) * ratio;
    final r = Rect.fromPoints(grow(bounds.topLeft), grow(bounds.bottomRight));
    final ids = <String>{};
    return AlignSnap(
        Offset.zero,
        [
          ..._vertical([r.left, r.right], r, ids),
          ..._horizontal([r.top, r.bottom], r, ids),
        ],
        scale: ratio,
        targets: ids);
  }

  /// The smallest nudge that puts one of [values] on a mark within [tol], or null.
  static double? _best(List<double> values, List<_Mark> marks, double tol) {
    double? best;
    for (final v in values) {
      for (final m in marks) {
        final d = m.value - v;
        if (d.abs() <= tol && (best == null || d.abs() < best.abs())) best = d;
      }
    }
    return best;
  }

  /// Exact matches below this count as "on" a mark once nudged.
  static const double _on = 0.5;

  List<Guide> _vertical(List<double> xs, Rect moving, Set<String> ids) {
    final out = <Guide>{};
    for (final x in xs) {
      for (final m in _xs) {
        if ((m.value - x).abs() > _on) continue;
        if (m.strokeId != null) ids.add(m.strokeId!);
        final top = math.min(moving.top, m.box.top), bottom = math.max(moving.bottom, m.box.bottom);
        out.add(Guide(Offset(m.value, top), Offset(m.value, bottom)));
      }
    }
    return _longestPerLine(out, vertical: true);
  }

  List<Guide> _horizontal(List<double> ys, Rect moving, Set<String> ids) {
    final out = <Guide>{};
    for (final y in ys) {
      for (final m in _ys) {
        if ((m.value - y).abs() > _on) continue;
        if (m.strokeId != null) ids.add(m.strokeId!);
        final left = math.min(moving.left, m.box.left), right = math.max(moving.right, m.box.right);
        out.add(Guide(Offset(left, m.value), Offset(right, m.value)));
      }
    }
    return _longestPerLine(out, vertical: false);
  }

  /// One guide per line: the one spanning everything that sits on it.
  static List<Guide> _longestPerLine(Set<Guide> guides, {required bool vertical}) {
    final byLine = <double, Guide>{};
    for (final g in guides) {
      final key = ((vertical ? g.from.dx : g.from.dy) * 2).roundToDouble();
      final had = byLine[key];
      if (had == null) {
        byLine[key] = g;
      } else {
        byLine[key] = vertical
            ? Guide(
                Offset(g.from.dx, math.min(had.from.dy, g.from.dy)), Offset(g.from.dx, math.max(had.to.dy, g.to.dy)))
            : Guide(
                Offset(math.min(had.from.dx, g.from.dx), g.from.dy), Offset(math.max(had.to.dx, g.to.dx), g.from.dy));
      }
    }
    return byLine.values.toList();
  }
}
