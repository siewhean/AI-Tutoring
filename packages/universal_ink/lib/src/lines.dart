import 'page_log.dart';
import 'semantic.dart';
import 'stroke.dart';

/// A rectangle in page units (x0, y0) to (x1, y1), as the app draws a selection.
/// It never changes line grouping (D10); see [SemanticNotebook.setQuestionRegion].
class Region {
  const Region(this.x0, this.y0, this.x1, this.y1);
  final double x0, y0, x1, y1;

  Bounds get bounds => Bounds(x0, y0, x1, y1);
}

class _Item {
  _Item(this.id, this.b) : cy = (b.y0 + b.y1) / 2;
  final String id;
  final Bounds b;
  final double cy;
  double get h => b.y1 - b.y0;
}

class _Line {
  _Line(_Item first)
      : ids = [first.id],
        xs = {first.id: first.b.x0},
        top = first.b.y0,
        bottom = first.b.y1;
  final List<String> ids;
  final Map<String, double> xs;
  double top;
  double bottom;
}

int _cmpNum(num a, num b) => a < b ? -1 : (a > b ? 1 : 0);

/// Groups student strokes into lines, top to bottom, strokes left to right.
/// Same algorithm as group_lines in tools/reference_ink.py:
/// typical = upper median stroke height (at least 1); visit tallest first;
/// join the line whose band, widened by typical / 2, holds the stroke's centre,
/// preferring the nearest band centre, then the earliest line.
/// Lines are always grouped over the whole page: a question region never takes
/// part (D10), it only filters which live lines go into a crop ([planCrop]).
List<List<String>> groupLines(Iterable<Stroke> strokes) {
  final items = <_Item>[];
  for (final s in strokes) {
    if (s.layer != InkLayer.studentInk || s.isHighlighter) continue;
    final b = s.bounds;
    items.add(_Item(s.strokeId, b));
  }
  if (items.isEmpty) return [];

  final heights = [for (final it in items) it.h]..sort();
  final typical = heights[heights.length ~/ 2] < 1.0 ? 1.0 : heights[heights.length ~/ 2];
  final margin = typical / 2;
  final columnGap = typical * 5.0 > 65.0 ? typical * 5.0 : 65.0;
  final boundsById = {for (final it in items) it.id: it.b};

  items.sort((a, b) {
    var c = _cmpNum(b.h, a.h);
    if (c != 0) return c;
    c = _cmpNum(a.cy, b.cy);
    if (c != 0) return c;
    c = _cmpNum(a.b.x0, b.b.x0);
    if (c != 0) return c;
    return a.id.compareTo(b.id);
  });

  final lines = <_Line>[];
  for (final it in items) {
    _Line? best;
    double? bestDist;
    for (final ln in lines) {
      if (ln.top - margin <= it.cy && it.cy <= ln.bottom + margin) {
        final dist = (it.cy - (ln.top + ln.bottom) / 2).abs();
        if (bestDist == null || dist < bestDist) {
          best = ln;
          bestDist = dist;
        }
      }
    }
    if (best == null) {
      lines.add(_Line(it));
    } else {
      best.ids.add(it.id);
      best.xs[it.id] = it.b.x0;
      if (it.b.y0 < best.top) best.top = it.b.y0;
      if (it.b.y1 > best.bottom) best.bottom = it.b.y1;
    }
  }

  final segments = <(int, double, double, double, List<String>)>[];
  for (final ln in lines) {
    final ordered = List.of(ln.ids)
      ..sort((a, b) {
        final c = _cmpNum(boundsById[a]!.x0, boundsById[b]!.x0);
        return c != 0 ? c : a.compareTo(b);
      });
    var seg = <String>[ordered[0]];
    final b0 = boundsById[ordered[0]]!;
    var segMaxX1 = b0.x1;
    var segTop = b0.y0;
    var segBottom = b0.y1;
    var segLeft = b0.x0;
    for (var i = 1; i < ordered.length; i++) {
      final sid = ordered[i];
      final b = boundsById[sid]!;
      if (b.x0 - segMaxX1 > columnGap) {
        segments.add((segments.length, segTop, segBottom, segLeft, seg));
        seg = <String>[sid];
        segMaxX1 = b.x1;
        segTop = b.y0;
        segBottom = b.y1;
        segLeft = b.x0;
      } else {
        seg.add(sid);
        if (b.x1 > segMaxX1) segMaxX1 = b.x1;
        if (b.y0 < segTop) segTop = b.y0;
        if (b.y1 > segBottom) segBottom = b.y1;
      }
    }
    segments.add((segments.length, segTop, segBottom, segLeft, seg));
  }

  // Python's sort is stable; Dart's List.sort is not guaranteed to be, so ties
  // fall back to the creation index to keep the order identical.
  segments.sort((a, b) {
    var c = _cmpNum(a.$2, b.$2);
    if (c != 0) return c;
    c = _cmpNum(a.$3, b.$3);
    if (c != 0) return c;
    c = _cmpNum(a.$4, b.$4);
    if (c != 0) return c;
    return a.$1.compareTo(b.$1);
  });
  return [for (final s in segments) s.$5];
}

/// A line object. IDs are never reused: any change to a line's strokes
/// invalidates it and a new object with a new ID takes its place.
class LineObject implements SemanticObject {
  LineObject({
    required this.objectId,
    required this.pageId,
    required this.createdRev,
    required this.bounds,
    required this.strokeIds,
    required this.signature,
  });

  @override
  final String objectId;
  @override
  final String pageId;
  @override
  final int createdRev;
  @override
  int? invalidatedRev;
  @override
  final Bounds bounds;
  @override
  final List<String> strokeIds;
  final String signature;

  @override
  SemanticKind get kind => SemanticKind.line;

  @override
  bool get isLive => invalidatedRev == null;

  @override
  Map<String, dynamic> toJson() => {
        'schema_version': '2.1',
        'object_id': objectId,
        'kind': 'line',
        'page_id': pageId,
        'created_rev': createdRev,
        'invalidated_rev': invalidatedRev,
        'bounds': {'x': bounds.x0, 'y': bounds.y0, 'w': bounds.width, 'h': bounds.height},
        'stroke_ids': strokeIds,
        'transcription': null,
      };
}

/// Line objects over the whole page. Object IDs are `line-<page>-r<rev>-<k>`:
/// new objects are only made by a refresh at a new revision (a refresh at the same
/// revision finds every signature already live and changes nothing), and the index
/// never depends on the question region, so an ID never names two stroke lists.
class LineIndex {
  LineIndex(this.pageId);
  final String pageId;
  final Map<String, LineObject> objects = {};

  /// Call after every applied operation.
  void refresh(PageLog page) {
    final rev = page.revision;
    final groups = groupLines(page.strokes.values);
    final live = {
      for (final o in objects.values)
        if (o.isLive) o.signature: o
    };
    final kept = <String>{};
    final fresh = <LineObject>[];
    for (var k = 0; k < groups.length; k++) {
      final ids = groups[k];
      final sorted = List.of(ids)..sort();
      final sig = [for (final id in sorted) '$id@${page.strokeVersion(id)}'].join('|');
      final existing = live[sig];
      if (existing != null) {
        kept.add(existing.objectId);
        continue;
      }
      var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
      for (final id in ids) {
        final b = page.strokes[id]!.bounds;
        if (b.x0 < x0) x0 = b.x0;
        if (b.y0 < y0) y0 = b.y0;
        if (b.x1 > x1) x1 = b.x1;
        if (b.y1 > y1) y1 = b.y1;
      }
      fresh.add(LineObject(
        objectId: 'line-$pageId-r$rev-$k',
        pageId: pageId,
        createdRev: rev,
        bounds: Bounds(x0, y0, x1, y1),
        strokeIds: List.unmodifiable(ids),
        signature: sig,
      ));
    }
    for (final o in live.values) {
      if (!kept.contains(o.objectId)) o.invalidatedRev = rev;
    }
    for (final o in fresh) {
      objects[o.objectId] = o;
    }
  }

  List<LineObject> liveLines() {
    final out = objects.values.where((o) => o.isLive).toList();
    out.sort((a, b) {
      final c = _cmpNum(a.bounds.y0, b.bounds.y0);
      return c != 0 ? c : _cmpNum(a.bounds.x0, b.bounds.x0);
    });
    return out;
  }
}
