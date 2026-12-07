import 'notebook_op.dart';
import 'stroke.dart';

/// Refusal with a stable code, matching tools/reference_ink.py.
class OpError implements Exception {
  OpError(this.code, [this.detail = '']);
  final String code;
  final String detail;
  @override
  String toString() => 'OpError($code${detail.isEmpty ? '' : ': $detail'})';
}

class _Effect {
  _Effect(this.removed, this.added);
  final List<Stroke> removed; // strokes as they were before the op
  final List<Stroke> added; // strokes as they are after the op
}

/// The live state of one page, built only by applying operations in order.
///
/// Rules: seq rises by exactly 1 (undo and redo are operations too); stroke IDs
/// are never reused; a student writes only student ink and the AI only AI
/// layers; an AI operation never touches student ink; undo targets the
/// author's latest effective operation and redo the author's latest undo;
/// a refused operation leaves the page unchanged.
class PageLog {
  PageLog({required this.pageId, required this.width, required this.height});

  final String pageId;
  final double width;
  final double height;

  int _seq = 0;
  final Map<String, Stroke> _strokes = {};
  final Map<String, int> _strokeVersion = {};
  final Set<String> _everIds = {};
  final Set<String> _opIds = {};
  final Map<String, _Effect> _effects = {};
  final Map<String, String> _undoTarget = {};
  final Map<InkAuthor, List<String>> _undoStack = {InkAuthor.student: [], InkAuthor.ai: []};
  final Map<InkAuthor, List<String>> _redoStack = {InkAuthor.student: [], InkAuthor.ai: []};

  /// The page revision: the seq of the last applied operation.
  int get revision => _seq;

  Map<String, Stroke> get strokes => Map.unmodifiable(_strokes);

  /// seq of the operation that last wrote each live stroke.
  int strokeVersion(String strokeId) => _strokeVersion[strokeId]!;

  /// Latest effective operation per author, for the Undo button.
  String? undoCandidate(InkAuthor a) => _undoStack[a]!.isEmpty ? null : _undoStack[a]!.last;

  /// Latest undo per author, for the Redo button.
  String? redoCandidate(InkAuthor a) => _redoStack[a]!.isEmpty ? null : _redoStack[a]!.last;

  void apply(NotebookOp op) {
    if (op.pageId != pageId) throw OpError('wrong_page', op.pageId);
    if (op.seq != _seq + 1) throw OpError('seq_gap', 'expected ${_seq + 1}, got ${op.seq}');
    if (_opIds.contains(op.opId)) throw OpError('duplicate_op', op.opId);

    final author = op.author;
    final _Effect effect;
    final p = op.payload;
    if (p is Undo) {
      effect = _undo(op, author, p.targetOpId);
    } else if (p is Redo) {
      effect = _redo(op, author, p.targetOpId);
    } else {
      effect = _edit(author, p);
      _redoStack[author]!.clear();
      _undoStack[author]!.add(op.opId);
    }

    // Commit only after every check passed.
    for (final s in effect.removed) {
      _strokes.remove(s.strokeId);
      _strokeVersion.remove(s.strokeId);
    }
    for (final s in effect.added) {
      _strokes[s.strokeId] = s;
      _strokeVersion[s.strokeId] = op.seq;
      _everIds.add(s.strokeId);
    }
    _effects[op.opId] = effect;
    _opIds.add(op.opId);
    _seq = op.seq;
  }

  void _checkNewStroke(InkAuthor author, Stroke s, Set<String> taken) {
    if (_everIds.contains(s.strokeId) || taken.contains(s.strokeId)) {
      throw OpError('duplicate_stroke', s.strokeId);
    }
    if (!authorMayWrite(author, s.layer)) throw OpError('layer_author', '$author cannot write ${s.layer}');
    var lastT = -1;
    for (final pt in s.points) {
      if (pt.x > width || pt.y > height) throw OpError('out_of_page', s.strokeId);
      if (pt.tMs < lastT) throw OpError('time_order', s.strokeId);
      lastT = pt.tMs;
    }
  }

  List<Stroke> _liveTargets(InkAuthor author, List<String> ids) {
    final out = <Stroke>[];
    for (final id in ids) {
      final s = _strokes[id];
      if (s == null) throw OpError('unknown_stroke', id);
      if (author == InkAuthor.ai && s.layer == InkLayer.studentInk) throw OpError('ai_touches_student', id);
      out.add(s);
    }
    return out;
  }

  _Effect _edit(InkAuthor author, OpPayload p) {
    switch (p) {
      case AddStroke(:final stroke):
        _checkNewStroke(author, stroke, {});
        if (stroke.parentStrokeIds.isNotEmpty) throw OpError('bad_lineage', 'a new stroke has no parents');
        return _Effect([], [stroke]);
      case EraseStrokes(:final strokeIds):
        return _Effect(_liveTargets(author, strokeIds), []);
      case SplitStroke(:final strokeId, :final replacements):
        final orig = _liveTargets(author, [strokeId]).single;
        final taken = <String>{};
        for (final r in replacements) {
          _checkNewStroke(author, r, taken);
          if (r.layer != orig.layer || r.parentStrokeIds.length != 1 || r.parentStrokeIds.single != orig.strokeId) {
            throw OpError('bad_lineage', r.strokeId);
          }
          taken.add(r.strokeId);
        }
        return _Effect([orig], List.of(replacements));
      case TransformStrokes(:final strokeIds, :final matrix):
        final olds = _liveTargets(author, strokeIds);
        final news = <Stroke>[];
        for (final s in olds) {
          final n = s.transformed(matrix);
          for (final pt in n.points) {
            if (!(0 <= pt.x && pt.x <= width && 0 <= pt.y && pt.y <= height)) {
              throw OpError('out_of_page', s.strokeId);
            }
          }
          news.add(n);
        }
        return _Effect(olds, news);
      case Undo() || Redo():
        throw StateError('handled by apply');
    }
  }

  bool _matchesNow(List<Stroke> ss) => ss.every((s) => _strokes[s.strokeId] == s);

  bool _absentNow(List<Stroke> ss) => ss.every((s) => !_strokes.containsKey(s.strokeId));

  _Effect _undo(NotebookOp op, InkAuthor author, String target) {
    final stack = _undoStack[author]!;
    if (stack.isEmpty || stack.last != target) throw OpError('undo_target', target);
    final eff = _effects[target]!;
    final addedIds = {for (final s in eff.added) s.strokeId};
    if (!_matchesNow(eff.added) || !_absentNow([for (final s in eff.removed) if (!addedIds.contains(s.strokeId)) s])) {
      throw OpError('undo_conflict', target);
    }
    stack.removeLast();
    _redoStack[author]!.add(op.opId);
    _undoTarget[op.opId] = target;
    return _Effect(eff.added, eff.removed);
  }

  _Effect _redo(NotebookOp op, InkAuthor author, String target) {
    final stack = _redoStack[author]!;
    if (stack.isEmpty || stack.last != target) throw OpError('redo_target', target);
    final eff = _effects[_undoTarget[target]!]!;
    final removedIds = {for (final s in eff.removed) s.strokeId};
    if (!_matchesNow(eff.removed) || !_absentNow([for (final s in eff.added) if (!removedIds.contains(s.strokeId)) s])) {
      throw OpError('redo_conflict', target);
    }
    stack.removeLast();
    _undoStack[author]!.add(op.opId);
    return _Effect(eff.removed, eff.added);
  }
}
