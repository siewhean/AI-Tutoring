import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:universal_ink/universal_ink.dart';

import '../design/tokens.dart';

enum Tool { pen, eraser, selectQuestion }

/// Owns one page: its operation log on disk, the live strokes and the line objects.
/// Every change goes through [OpStore.append], so the rules in packages/universal_ink
/// (rising revision, no reused IDs, AI never touching student ink) always hold.
class NotebookController extends ChangeNotifier {
  NotebookController._(this._store) : lines = LineIndex(_store.page.pageId) {
    lines.refresh(_store.page);
  }

  static Future<NotebookController> open(File file, {String pageId = 'p1'}) async {
    final store = await OpStore.open(file, pageId: pageId, width: Tokens.pageWidth, height: Tokens.pageHeight);
    return NotebookController._(store);
  }

  final OpStore _store;
  final LineIndex lines;
  final _rand = Random();
  int _counter = 0;

  Tool tool = Tool.pen;

  /// Fingers scroll by default; this setting lets a finger draw (HIG: let people choose).
  bool fingerDraws = false;

  /// The student's selected question region in page units, if any.
  Region? questionRegion;

  /// Shows the line objects with their L1, L2 labels: exactly what a Mark turn would send.
  bool showLines = false;

  PageLog get page => _store.page;
  int get revision => _store.page.revision;
  int get recoveredTornBytes => _store.recoveredTornBytes;

  String _newId(String prefix) {
    _counter++;
    final r = _rand.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-$_counter-$r';
  }

  Future<void> _append(OpPayload payload) async {
    final op = NotebookOp(
      opId: _newId('op'),
      pageId: page.pageId,
      seq: page.revision + 1,
      author: InkAuthor.student,
      payload: payload,
    );
    await _store.append(op);
    lines.refresh(page, region: questionRegion);
    notifyListeners();
  }

  /// Commit a finished pen stroke. Points are already in page units.
  Future<void> commitStroke(List<InkPoint> points, {required String tool}) async {
    if (points.isEmpty) return;
    // Clamp to the page so a stroke that slides off the edge is kept, not refused.
    final clamped = [
      for (final p in points)
        p.moved(p.x.clamp(0, Tokens.pageWidth).toDouble(), p.y.clamp(0, Tokens.pageHeight).toDouble())
    ];
    await _append(AddStroke(Stroke(
      strokeId: _newId('s'),
      layer: InkLayer.studentInk,
      tool: tool,
      brushVersion: 'pen-1',
      width: 2.5,
      color: '#1C1C1E',
      points: clamped,
    )));
  }

  /// Student strokes whose points pass within [radius] page units of [p].
  List<String> hitTest(double x, double y, {double radius = 10}) {
    final r2 = radius * radius;
    final hits = <String>[];
    for (final s in page.strokes.values) {
      if (s.layer != InkLayer.studentInk) continue;
      final b = s.bounds;
      if (x < b.x0 - radius || x > b.x1 + radius || y < b.y0 - radius || y > b.y1 + radius) continue;
      for (final pt in s.points) {
        final dx = pt.x - x, dy = pt.y - y;
        if (dx * dx + dy * dy <= r2) {
          hits.add(s.strokeId);
          break;
        }
      }
    }
    return hits;
  }

  /// One erase operation per eraser gesture, so one Undo brings the whole gesture back.
  Future<void> eraseStrokes(Set<String> ids) async {
    final live = ids.where(page.strokes.containsKey).toList();
    if (live.isEmpty) return;
    await _append(EraseStrokes(live));
  }

  bool get canUndo => page.undoCandidate(InkAuthor.student) != null;
  bool get canRedo => page.redoCandidate(InkAuthor.student) != null;

  Future<void> undo() async {
    final t = page.undoCandidate(InkAuthor.student);
    if (t != null) await _append(Undo(t));
  }

  Future<void> redo() async {
    final t = page.redoCandidate(InkAuthor.student);
    if (t != null) await _append(Redo(t));
  }

  void setTool(Tool t) {
    tool = t;
    notifyListeners();
  }

  void setQuestionRegion(Region? r) {
    questionRegion = r;
    lines.refresh(page, region: r);
    notifyListeners();
  }

  void toggleLines() {
    showLines = !showLines;
    notifyListeners();
  }

  Future<void> close() => _store.close();
}
