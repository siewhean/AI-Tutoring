import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:universal_ink/universal_ink.dart';

import '../ai_writing/ink_stage.dart';
import '../design/tokens.dart';
import 'pencil_input.dart';

enum Tool { pen, eraser, selectQuestion }

/// Owns one page through its [SemanticNotebook]: the operation log on disk, the
/// live strokes, the line objects and the question region. Every change goes
/// through [SemanticNotebook.apply], so the rules in packages/universal_ink
/// (rising revision, no reused IDs, AI never touching student ink) always hold.
class NotebookController extends ChangeNotifier {
  NotebookController._(this.notebook);

  static Future<NotebookController> open(File file, {String pageId = 'p1'}) async {
    final nb = await SemanticNotebook.open(file, pageId: pageId, width: Tokens.pageWidth, height: Tokens.pageHeight);
    return NotebookController._(nb);
  }

  final SemanticNotebook notebook;

  /// Where the tutor writes on this page (C05). Its commits are the AI's own
  /// ink and repaint the page, but they are not student edits.
  late final InkLessonStage stage = InkLessonStage(notebook: notebook, newId: newId)..addListener(notifyListeners);

  LineIndex get lines => notebook.lines;
  final _rand = Random();
  int _counter = 0;

  Tool tool = Tool.pen;

  /// Fingers scroll by default; this setting lets a finger draw (HIG: let people choose).
  bool fingerDraws = false;

  /// The student's selected question region in page units, if any.
  Region? get questionRegion {
    final q = notebook.questionRegion;
    return q == null ? null : Region(q.bounds.x0, q.bounds.y0, q.bounds.x1, q.bounds.y1);
  }

  /// Rises whenever the question region changes; a tutor envelope planned under
  /// an older epoch must not play.
  int get cancelEpoch => notebook.cancelEpoch;

  /// Shows the line objects with their L1, L2 labels: exactly what a Mark turn would send.
  bool showLines = false;

  PageLog get page => notebook.page;
  int get revision => notebook.revision;
  int get recoveredTornBytes => notebook.recoveredTornBytes;

  /// Operations set aside on open because they broke a rule (D21).
  int get quarantinedOps => notebook.quarantinedOps;

  /// The lines a Mark would send, in label order: the crop of the question
  /// region, or every live line when no region is chosen.
  List<LineObject> markLines() {
    final q = notebook.questionRegion;
    if (q == null) return lines.liveLines();
    final plan = notebook.planCrop(questionRegionId: q.objectId);
    return [for (final id in plan.labels.values) lines.objects[id]!];
  }

  /// A fresh ID: the client owns every ID and never reuses one.
  String newId(String prefix) {
    _counter++;
    final r = _rand.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-$_counter-$r';
  }

  Future<void> _append(OpPayload payload) async {
    final op = NotebookOp(
      opId: newId('op'),
      pageId: page.pageId,
      seq: page.revision + 1,
      author: InkAuthor.student,
      payload: payload,
    );
    await notebook.apply(op);
    onStudentEdit?.call(page.revision, false);
    notifyListeners();
  }

  /// Called after every student operation and question region change (not
  /// after the AI's own ink), so the lesson player can stop a group that is
  /// playing. The tutor session sets it.
  void Function(int revision, bool questionChanged)? onStudentEdit;

  /// Commit a finished pen stroke. Points are already in page units.
  Future<void> commitStroke(List<InkPoint> points, {required String tool}) async {
    if (points.isEmpty) return;
    // Clamp to the page so a stroke that slides off the edge is kept, not refused.
    final clamped = [
      for (final p in points)
        p.moved(p.x.clamp(0, Tokens.pageWidth).toDouble(), p.y.clamp(0, Tokens.pageHeight).toDouble())
    ];
    await _append(AddStroke(Stroke(
      strokeId: newId('s'),
      layer: InkLayer.studentInk,
      tool: tool,
      brushVersion: 'pen-2', // smoothed variable-width outline (stroke_outline.dart)
      width: Tokens.penWidth,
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

  /// The tool before the current one, for the Pencil's "switch to previous" double tap.
  Tool previousTool = Tool.pen;

  void setTool(Tool t) {
    if (t == tool) return;
    previousTool = tool;
    tool = t;
    notifyListeners();
  }

  /// Apple Pencil double tap, following the user's iPad setting.
  void pencilDoubleTap(PencilTapAction action) {
    switch (action) {
      case PencilTapAction.switchEraser:
        setTool(tool == Tool.eraser ? (previousTool == Tool.eraser ? Tool.pen : previousTool) : Tool.eraser);
      case PencilTapAction.switchPrevious:
        setTool(previousTool);
      case PencilTapAction.showColorPalette:
      case PencilTapAction.ignore:
        break; // the colour popover arrives with pen colours and sizes
    }
  }

  /// A new region gets a new object ID; line objects do not change (D10).
  Future<void> setQuestionRegion(Region? r) async {
    if (r == null) {
      await notebook.clearQuestionRegion();
    } else {
      await notebook.setQuestionRegion(r.bounds);
    }
    onStudentEdit?.call(page.revision, true);
    notifyListeners();
  }

  void toggleLines() {
    showLines = !showLines;
    notifyListeners();
  }

  Future<void> close() => notebook.close();

  @override
  void dispose() {
    stage.removeListener(notifyListeners);
    stage.dispose();
    super.dispose();
  }
}
