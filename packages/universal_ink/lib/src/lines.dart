import 'page_log.dart';
import 'stroke.dart';

/// A rectangle in page units used as an optional grouping region.
class Region {
  const Region(this.x0, this.y0, this.x1, this.y1);
  final double x0, y0, x1, y1;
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
List<List<String>> groupLines(Iterable<Stroke> strokes, {Region? region}) {
  final items = <_Item>[];
  for (final s in strokes) {
    if (s.layer != InkLayer.studentInk) continue;
    final b = s.bounds;
    final it = _Item(s.strokeId, b);
    if (region != null) {
      final cx = (b.x0 + b.x1) / 2;
      if (!(region.x0 <= cx && cx <= region.x1 && region.y0 <= it.cy && it.cy <= region.y1)) continue;
    }
    items.add(it);
  }
  if (items.isEmpty) return [];

  final heights = [for (final it in items) it.h]..sort();
  final typical = heights[heights.length ~/ 2] < 1.0 ? 1.0 : heights[heights.length ~/ 2];
  final margin = typical / 2;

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

  // Python's sort is stable; Dart's List.sort is not guaranteed to be, so ties
  // fall back to the creation index to keep the order identical.
  final indexed = [for (var i = 0; i < lines.length; i++) (i, lines[i])];
  indexed.sort((a, b) {
    var c = _cmpNum(a.$2.top, b.$2.top);
    if (c != 0) return c;
    c = _cmpNum(a.$2.bottom, b.$2.bottom);
    if (c != 0) return c;
    return a.$1.compareTo(b.$1);
  });
  return [
    for (final (_, ln) in indexed)
      (List.of(ln.ids)
        ..sort((a, b) {
          final c = _cmpNum(ln.xs[a]!, ln.xs[b]!);
          return c != 0 ? c : a.compareTo(b);
        }))
  ];
}

/// A line object. IDs are never reused: any change to a line's strokes
/// invalidates it and a new object with a new ID takes its place.
class LineObject {
  LineObject({
    required this.objectId,
    required this.pageId,
    required this.createdRev,
    required this.bounds,
    required this.strokeIds,
    required this.signature,
  });

  final String objectId;
  final String pageId;
  final int createdRev;
  int? invalidatedRev;
  final Bounds bounds;
  final List<String> strokeIds;
  final String signature;

  bool get isLive => invalidatedRev == null;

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

class LineIndex {
  LineIndex(this.pageId);
  final String pageId;
  final Map<String, LineObject> objects = {};

  /// Call after every applied operation.
  void refresh(PageLog page, {Region? region}) {
    final rev = page.revision;
    final groups = groupLines(page.strokes.values, region: region);
    final live = {for (final o in objects.values) if (o.isLive) o.signature: o};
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
