import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'lines.dart';
import 'notebook_op.dart';
import 'op_store.dart';
import 'page_log.dart';
import 'stroke.dart';

/// Kinds of semantic object (semantic-object-2.1).
enum SemanticKind { line, questionRegion, exampleRegion }

String semanticKindToJson(SemanticKind k) => switch (k) {
      SemanticKind.line => 'line',
      SemanticKind.questionRegion => 'question_region',
      SemanticKind.exampleRegion => 'example_region',
    };

SemanticKind semanticKindFromJson(String v) => switch (v) {
      'line' => SemanticKind.line,
      'question_region' => SemanticKind.questionRegion,
      'example_region' => SemanticKind.exampleRegion,
      _ => throw FormatException('semantic kind $v'),
    };

/// Something on the page the tutor may name by ID. Created only on the device.
abstract class SemanticObject {
  String get objectId;
  SemanticKind get kind;
  String get pageId;
  int get createdRev;
  int? get invalidatedRev;
  Bounds get bounds;
  List<String> get strokeIds;
  bool get isLive;
  Map<String, dynamic> toJson(); // semantic-object-2.1
}

/// A question region or an example region. It holds no strokes; its ID comes
/// from a per page counter that is stored with the page and never repeats.
class RegionObject implements SemanticObject {
  RegionObject({
    required this.objectId,
    required this.kind,
    required this.pageId,
    required this.createdRev,
    required this.bounds,
    this.invalidatedRev,
  }) : assert(kind != SemanticKind.line);

  @override
  final String objectId;
  @override
  final SemanticKind kind;
  @override
  final String pageId;
  @override
  final int createdRev;
  @override
  int? invalidatedRev;
  @override
  final Bounds bounds;
  @override
  List<String> get strokeIds => const [];
  @override
  bool get isLive => invalidatedRev == null;

  @override
  Map<String, dynamic> toJson() => {
        'schema_version': '2.1',
        'object_id': objectId,
        'kind': semanticKindToJson(kind),
        'page_id': pageId,
        'created_rev': createdRev,
        'invalidated_rev': invalidatedRev,
        'bounds': {'x': bounds.x0, 'y': bounds.y0, 'w': bounds.width, 'h': bounds.height},
        'stroke_ids': const <String>[],
        'transcription': null,
      };

  factory RegionObject.fromJson(Map<String, dynamic> j) {
    final b = j['bounds'] as Map<String, dynamic>;
    final x = (b['x'] as num).toDouble(), y = (b['y'] as num).toDouble();
    return RegionObject(
      objectId: j['object_id'] as String,
      kind: semanticKindFromJson(j['kind'] as String),
      pageId: j['page_id'] as String,
      createdRev: j['created_rev'] as int,
      invalidatedRev: j['invalidated_rev'] as int?,
      bounds: Bounds(x, y, x + (b['w'] as num).toDouble(), y + (b['h'] as num).toDouble()),
    );
  }
}

/// What a Mark sends: L1 is the top line in the question region (the question),
/// then the work lines top to bottom. [bounds] is the union of those lines, or
/// null when no live line has its centre inside the region. [scale] is output
/// pixels per page unit for [CropRenderer].
class CropPlan {
  const CropPlan(this.labels, this.bounds, this.scale);
  final Map<String, String> labels;
  final Bounds? bounds;
  final double scale;

  bool get isEmpty => labels.isEmpty;
}

double _r3(double v) => (v * 1000).roundToDouble() / 1000;

/// Same rule as plan_crop in tools/reference_ink.py: live lines whose centre lies
/// inside [region] (inclusive), ordered by top, then left, then object ID.
/// The crop is capped so its longest side is at most [maxPixels] at [scale].
///
/// [extra] adds lines that are not ink ([TextLineObject]); they take their place by the same
/// rule. With none, the plan is exactly the reference one.
CropPlan planCrop(LineIndex index, Bounds region,
    {double scale = 2.0, int maxPixels = 2048, Iterable<SemanticObject> extra = const []}) {
  final chosen = <SemanticObject>[];
  for (final o in [...index.liveLines(), ...extra]) {
    final b = o.bounds;
    final cx = b.x0 + b.width / 2, cy = b.y0 + b.height / 2;
    if (region.x0 <= cx && cx <= region.x1 && region.y0 <= cy && cy <= region.y1) chosen.add(o);
  }
  chosen.sort((a, b) {
    var c = a.bounds.y0.compareTo(b.bounds.y0);
    if (c != 0) return c;
    c = a.bounds.x0.compareTo(b.bounds.x0);
    return c != 0 ? c : a.objectId.compareTo(b.objectId);
  });
  if (chosen.isEmpty) return CropPlan(const {}, null, scale);
  var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
  for (final o in chosen) {
    x0 = math.min(x0, o.bounds.x0);
    y0 = math.min(y0, o.bounds.y0);
    x1 = math.max(x1, o.bounds.x1);
    y1 = math.max(y1, o.bounds.y1);
  }
  final bounds = Bounds(_r3(x0), _r3(y0), _r3(x0) + _r3(x1 - x0), _r3(y0) + _r3(y1 - y0));
  final longest = math.max(bounds.width, bounds.height);
  final s = longest * scale > maxPixels ? maxPixels / longest : scale;
  return CropPlan({for (var i = 0; i < chosen.length; i++) 'L${i + 1}': chosen[i].objectId}, bounds, s);
}

/// Text on the page that is not ink: a line the student typed, or printed text (on a photo or
/// an imported document) read on the device and confirmed by the student. The app supplies
/// these from its own files; they are not in the op log and never change the Python replay.
/// The tutor names them like any line, and reads [text] as given, never from a picture.
class TextLineObject implements SemanticObject {
  TextLineObject({
    required this.objectId,
    required this.pageId,
    required this.bounds,
    required this.text,
    this.printed = false,
  });

  @override
  final String objectId;
  @override
  final String pageId;
  @override
  final Bounds bounds;

  /// What the line says.
  final String text;

  /// Read from a picture (true) rather than typed (false).
  final bool printed;

  @override
  SemanticKind get kind => SemanticKind.line;
  @override
  int get createdRev => 0;
  @override
  int? get invalidatedRev => null;
  @override
  List<String> get strokeIds => const [];
  @override
  bool get isLive => true;

  @override
  Map<String, dynamic> toJson() => {
        'schema_version': '2.1',
        'object_id': objectId,
        'kind': 'line',
        'page_id': pageId,
        'created_rev': 0,
        'invalidated_rev': null,
        'bounds': {'x': bounds.x0, 'y': bounds.y0, 'w': bounds.width, 'h': bounds.height},
        'stroke_ids': const <String>[],
        'transcription': text,
      };
}

bool _overlaps(Bounds a, Bounds b, double pad) =>
    a.x0 < b.x1 + pad && b.x0 - pad < a.x1 && a.y0 < b.y1 + pad && b.y0 - pad < a.y1;

/// The first free rectangle of [minW] by [minH], scanning top to bottom, then left
/// to right in [step] units, that keeps [margin] from the page edge and from every
/// obstacle. When [near] is given, returns the non-overlapping free rectangle closest
/// to [near] (preferring side-by-side or directly below/above alignment). Null when
/// the page has no such space. Deterministic for equal input.
Bounds? findFreeRect({
  required double pageWidth,
  required double pageHeight,
  required Iterable<Bounds> obstacles,
  required double minW,
  required double minH,
  double margin = 16,
  double step = 8,
  Bounds? near,
}) {
  if (minW <= 0 || minH <= 0) throw ArgumentError('a region needs a positive size');
  final obs = obstacles.toList();
  Bounds? best;
  double? bestScore;
  for (var y = margin; y + minH <= pageHeight - margin; y += step) {
    var x = margin;
    while (x + minW <= pageWidth - margin) {
      final cand = Bounds(x, y, x + minW, y + minH);
      Bounds? hit;
      for (final o in obs) {
        if (_overlaps(cand, o, margin) && (hit == null || o.x1 > hit.x1)) hit = o;
      }
      if (hit == null) {
        if (near == null) return cand;
        final edgeDx = cand.x1 < near.x0 ? near.x0 - cand.x1 : (near.x1 < cand.x0 ? cand.x0 - near.x1 : 0.0);
        final edgeDy = cand.y1 < near.y0 ? near.y0 - cand.y1 : (near.y1 < cand.y0 ? cand.y0 - near.y1 : 0.0);
        final cdx = (cand.x0 + cand.x1 - near.x0 - near.x1) / 2;
        final cdy = (cand.y0 + cand.y1 - near.y0 - near.y1) / 2;
        final alignSq = edgeDy == 0
            ? cdy * cdy
            : (edgeDx == 0 ? cdx * cdx : cdx * cdx + cdy * cdy);
        final score = 4.0 * (edgeDx * edgeDx + edgeDy * edgeDy) + alignSq;
        if (bestScore == null || score < bestScore) {
          best = cand;
          bestScore = score;
        }
        x += step;
      } else {
        // Jump past the blocking obstacle instead of crawling one step at a time.
        final k = (hit.x1 / step).ceil(); // the first x on the grid at least margin right of it
        x = math.max(x + step, margin + k * step);
      }
    }
  }
  return best;
}

/// The Semantic Notebook Engine for one page (ARCHITECTURE 4.1).
///
/// * Strokes change only through [apply], which goes through the operation log;
///   the page revision is the log seq and only rises. Undo and redo are new ops.
/// * Line objects are grouped over the whole page and never depend on the
///   question region (D10). A region only filters which lines go into a crop.
/// * Region objects get IDs from a per page counter stored beside the log
///   (`<page>.regions.jsonl`), so IDs never repeat, even after a restart.
/// * Choosing or clearing the question region changes the live objects without
///   an operation, so it raises [cancelEpoch]: no envelope planned before the
///   change may play.
/// * A stored operation that breaks a rule does not lock the page (D21): see
///   [OpStore.open] and [quarantinedOps].
class SemanticNotebook {
  SemanticNotebook._(this._store, this.page, this._regionLog, List<RegionObject> regions, this._counter)
      : lines = LineIndex(page.pageId) {
    for (final r in regions) {
      _regions[r.objectId] = r;
    }
    lines.refresh(page);
  }

  /// A notebook kept only in memory (tests, previews). Nothing is written.
  factory SemanticNotebook.memory({required String pageId, required double width, required double height}) =>
      SemanticNotebook._(null, PageLog(pageId: pageId, width: width, height: height), null, const [], 0);

  /// Opens the page log [file] and its region file beside it.
  static Future<SemanticNotebook> open(File file,
      {required String pageId, required double width, required double height}) async {
    final store = await OpStore.open(file, pageId: pageId, width: width, height: height);
    final regionFile = File('${OpStore.basePath(file)}.regions.jsonl');
    final regions = <String, RegionObject>{};
    var counter = 0;
    if (await regionFile.exists()) {
      for (final line in await regionFile.readAsLines()) {
        if (line.trim().isEmpty) continue;
        final Map<String, dynamic> j;
        try {
          j = jsonDecode(line) as Map<String, dynamic>;
        } on FormatException {
          continue; // a torn last line: that object was never handed out
        }
        if (j['event'] == 'create') {
          final o = RegionObject.fromJson(j['object'] as Map<String, dynamic>);
          regions[o.objectId] = o;
          counter = math.max(counter, j['n'] as int);
        } else if (j['event'] == 'invalidate') {
          regions[j['object_id'] as String]?.invalidatedRev = j['rev'] as int;
        }
      }
    }
    final raf = await regionFile.open(mode: FileMode.append);
    return SemanticNotebook._(store, store.page, raf, regions.values.toList(), counter);
  }

  final OpStore? _store;
  final RandomAccessFile? _regionLog;
  final PageLog page;
  final LineIndex lines;
  final Map<String, RegionObject> _regions = {};
  int _counter;
  int _cancelEpoch = 0;

  String get pageId => page.pageId;

  /// The op log seq; only rises.
  int get revision => page.revision;

  /// Rises whenever the live objects change without an operation.
  int get cancelEpoch => _cancelEpoch;

  /// Operations moved to the quarantine file when the page was opened (0 when clean).
  int get quarantinedOps => _store?.quarantinedOps ?? 0;

  /// Bytes of a torn last line dropped when the page was opened.
  int get recoveredTornBytes => _store?.recoveredTornBytes ?? 0;

  /// The only way strokes change. A refused operation changes nothing.
  Future<void> apply(NotebookOp op) async {
    final store = _store;
    if (store != null) {
      await store.append(op);
    } else {
      page.apply(op);
    }
    lines.refresh(page);
  }

  /// Typed lines and confirmed printed text, supplied by the app (see [TextLineObject]).
  List<TextLineObject> textLines = const [];

  /// Other areas the tutor must not write over, such as photos and typed notes.
  List<Bounds> blocked = const [];

  Iterable<SemanticObject> live({SemanticKind? kind}) sync* {
    if (kind == null || kind == SemanticKind.line) {
      yield* lines.liveLines();
      yield* textLines;
    }
    for (final r in _regions.values) {
      if (r.isLive && (kind == null || r.kind == kind)) yield r;
    }
  }

  /// Invalidated objects too.
  SemanticObject? byId(String objectId) => lines.objects[objectId] ?? _regions[objectId] ?? _textLine(objectId);

  TextLineObject? _textLine(String id) {
    for (final t in textLines) {
      if (t.objectId == id) return t;
    }
    return null;
  }

  Set<String> liveIds() => {for (final o in live()) o.objectId};

  RegionObject? get questionRegion {
    for (final r in _regions.values) {
      if (r.isLive && r.kind == SemanticKind.questionRegion) return r;
    }
    return null;
  }

  /// Makes a new question region with a new ID and invalidates the old one.
  /// Raises [cancelEpoch]. Line objects do not change.
  Future<RegionObject> setQuestionRegion(Bounds b) async {
    final x0 = math.max(0.0, math.min(b.x0, b.x1)), x1 = math.min(page.width, math.max(b.x0, b.x1));
    final y0 = math.max(0.0, math.min(b.y0, b.y1)), y1 = math.min(page.height, math.max(b.y0, b.y1));
    if (x1 <= x0 || y1 <= y0) throw ArgumentError('the question region is empty');
    final old = questionRegion;
    if (old != null) await _invalidate(old);
    final r = await _create(SemanticKind.questionRegion, Bounds(x0, y0, x1, y1));
    _cancelEpoch++;
    return r;
  }

  /// Removes the question region, if any. Raises [cancelEpoch] when one was live.
  Future<void> clearQuestionRegion() async {
    final old = questionRegion;
    if (old == null) return;
    await _invalidate(old);
    _cancelEpoch++;
  }

  /// A new example region of at least [minW] by [minH] that overlaps no live
  /// stroke, the question region or another live example region. When [near] is
  /// provided, places the region as close to [near] as free space allows. Null
  /// when the page has no room.
  Future<RegionObject?> allocateExampleRegion({required double minW, required double minH, Bounds? near}) async {
    final free = findFreeRect(
      pageWidth: page.width,
      pageHeight: page.height,
      obstacles: [
        for (final s in page.strokes.values) s.bounds,
        for (final r in _regions.values)
          if (r.isLive) r.bounds,
        for (final t in textLines) t.bounds,
        ...blocked,
      ],
      minW: minW,
      minH: minH,
      near: near,
    );
    if (free == null) return null;
    return _create(SemanticKind.exampleRegion, free);
  }

  /// Gives an example region back once its example is finished.
  Future<void> releaseExampleRegion(String objectId) async {
    final r = _regions[objectId];
    if (r == null || r.kind != SemanticKind.exampleRegion) throw ArgumentError('not an example region: $objectId');
    if (r.isLive) await _invalidate(r);
  }

  /// The crop for a Mark on the live question region [questionRegionId].
  CropPlan planCrop({required String questionRegionId, double scale = 2.0}) {
    final r = _regions[questionRegionId];
    if (r == null || r.kind != SemanticKind.questionRegion || !r.isLive) {
      throw StateError('no live question region $questionRegionId');
    }
    return _planCrop(lines, r.bounds, scale: scale, extra: textLines);
  }

  Future<RegionObject> _create(SemanticKind kind, Bounds b) async {
    final n = _counter + 1;
    final prefix = kind == SemanticKind.questionRegion ? 'qr' : 'ex';
    final r = RegionObject(
      objectId: '$prefix-$pageId-$n',
      kind: kind,
      pageId: pageId,
      createdRev: revision,
      bounds: b,
    );
    await _write({'event': 'create', 'n': n, 'object': r.toJson()});
    _counter = n;
    _regions[r.objectId] = r;
    return r;
  }

  Future<void> _invalidate(RegionObject r) async {
    // semantic-object-2.1 needs invalidated_rev >= 1; a region replaced on an
    // empty page (revision 0) is recorded as invalidated at 1.
    final rev = math.max(1, revision);
    await _write({'event': 'invalidate', 'object_id': r.objectId, 'rev': rev});
    r.invalidatedRev = rev;
  }

  Future<void> _write(Map<String, dynamic> event) async {
    final raf = _regionLog;
    if (raf == null) return;
    await raf.writeString('${jsonEncode(event)}\n');
    await raf.flush();
  }

  Future<void> close() async {
    await _store?.close();
    await _regionLog?.close();
  }
}

CropPlan _planCrop(LineIndex index, Bounds region,
        {required double scale, Iterable<SemanticObject> extra = const []}) =>
    planCrop(index, region, scale: scale, extra: extra);
