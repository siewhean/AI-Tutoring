import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:handwriting_renderer/handwriting_renderer.dart';
import 'package:universal_ink/universal_ink.dart';

import '../lesson_player/lesson_player.dart';

/// A transient tutor mark on a live object: POINT, CIRCLE or HIGHLIGHT, or
/// RETURN_TO_ORIGINAL (drawn as a highlight of the question). Marks are never
/// committed; they go on the next [InkLessonStage.halt] or
/// [InkLessonStage.clearMarks].
@immutable
class StageMark {
  const StageMark(this.type, this.objectId, this.bounds);
  final String type;
  final String objectId;
  final Bounds bounds;
}

/// A card being written by the pen right now.
class PenRun {
  PenRun._(this.regionId, this.card, this.timeline, this.startedAtMs,
      {this.template, this.strokeWidth = AiPen.width});
  final String regionId;
  final LaidOutCard card;
  final PenTimeline timeline;
  final int startedAtMs;
  final String? template;
  final double strokeWidth;
}

/// A card shown as typeset text because a character has no glyph. Not on the
/// page log, so it lasts while its region is live and this stage exists.
@immutable
class TypesetCard {
  const TypesetCard(this.regionId, this.card, {this.template});
  final String regionId;
  final LaidOutCard card;
  final String? template;
}

class _TemplateSlot {
  _TemplateSlot(this.top);
  final double? top;
  final List<String> strokeIds = [];
  bool pendingCommit = false;
}

/// The lesson stage that writes (C05): WRITE, EQUATION and DRAW become
/// handwriting in their region, drawn by a pen whose cursor and ink share one
/// clock, then committed to the page as `ai_teaching` strokes.
///
/// Rules:
/// * a card goes below whatever the AI already wrote in its region, so two
///   cards in one region never overlap, also after a restart;
/// * nothing is drawn outside the region; a card that does not fit is not
///   drawn, and its text is offered in [unplaced] for the caption strip;
/// * a card is committed only when its pen finishes (at once under reduced
///   motion); [halt] drops any card still being written, so a Stop leaves no
///   half written ink on the page;
/// * every committed operation is authored by the AI on the `ai_teaching`
///   layer, so the op log refuses any touch of student ink.
///
/// AI commits raise the page revision. They are the AI's own ink, so the
/// screen must not pass them to [LessonPlayer.onPageChanged], which is for the
/// student's edits.
class InkLessonStage extends ChangeNotifier implements LessonStage {
  InkLessonStage({
    required this.notebook,
    required this.newId,
    AiWritingEngine? engine,
    int Function()? nowMs,
  })  : engine = engine ?? AiWritingEngine(),
        _nowMs = nowMs ?? _monotonicMs;

  final SemanticNotebook notebook;
  final AiWritingEngine engine;

  /// Fresh IDs for operations and strokes (the client owns every ID).
  final String Function(String prefix) newId;

  final int Function() _nowMs;

  static final Stopwatch _clock = Stopwatch()..start();
  static int _monotonicMs() => _clock.elapsedMilliseconds;

  final List<PenRun> _running = [];
  final Map<PenRun, Timer> _timers = {};
  final Map<PenRun, _TemplateSlot> _runSlots = {};
  final List<StageMark> _marks = [];
  final List<TypesetCard> _typeset = [];
  final Map<(String, String), _TemplateSlot> _templateSlots = {};
  final Set<String> _pendingErase = {};
  Future<void> _commits = Future.value();
  final ValueNotifier<String?> _unplaced = ValueNotifier(null);
  String? _lastAccessibilityText;

  List<PenRun> get running => List.unmodifiable(_running);
  List<StageMark> get marks => List.unmodifiable(_marks);
  List<TypesetCard> get typeset => [
        for (final t in _typeset)
          if (notebook.byId(t.regionId)?.isLive ?? false) t,
      ];

  /// Whether a pen is moving; the overlay ticks only while this is true.
  bool get isAnimating => _running.isNotEmpty;

  /// Text of the last card that could not be placed (`no_fit`), for the
  /// caption strip. Null once a card is placed again or after [halt].
  ValueListenable<String?> get unplaced => _unplaced;

  /// What a screen reader announces for the last card written.
  String? get lastAccessibilityText => _lastAccessibilityText;

  /// Milliseconds on this stage's clock.
  int nowMs() => _nowMs();

  /// The frame of [run] now: ink and cursor from the same instant.
  PenFrame frameOf(PenRun run) => run.timeline.at(_nowMs() - run.startedAtMs);

  /// Resolves when every finished card is on the page log.
  Future<void> get settled => _commits;

  @override
  void perform(StageAction action, {required bool animate}) {
    switch (action.type) {
      case 'WRITE' || 'EQUATION' || 'DRAW':
        _write(action, animate: animate);
      case 'POINT' || 'CIRCLE' || 'HIGHLIGHT' || 'RETURN_TO_ORIGINAL':
        final target = action.targetId == null ? null : notebook.byId(action.targetId!);
        if (target == null || !target.isLive) return;
        _marks.add(StageMark(action.type, target.objectId, target.bounds));
        notifyListeners();
      default:
        // SPEAK and ASK are captions, shown by the player; clear any stale no_fit banner.
        _unplaced.value = null;
        return;
    }
  }

  void _write(StageAction a, {required bool animate}) {
    final regionId = a.regionId;
    final region = regionId == null ? null : notebook.byId(regionId);
    if (region == null || !region.isLive) return; // never drawn at a dead region

    final template = a.template;
    final key = template == null ? null : (regionId!, template);
    final prev = key == null ? null : _templateSlots[key];
    final activePrev = prev != null &&
        (_running.any((r) => r.regionId == regionId && r.template == template) ||
            _typeset.any((t) => t.regionId == regionId && t.template == template) ||
            prev.pendingCommit ||
            prev.strokeIds.any((id) => notebook.page.strokes[id]?.layer == InkLayer.aiTeaching));

    double? top;
    LaidOutCard card;
    var clearRegionFirst = false;

    final style = _studentWritingStyle();
    final maxCap = style.capHeight == null
        ? null
        : (a.type == 'EQUATION' ? style.capHeight! : (style.capHeight! * 0.85).clamp(10.0, 20.0));

    LaidOutCard layoutAt(double? t) => template != null
        ? engine.layoutTemplate(
            template,
            a.params,
            region.bounds,
            caption: a.text ?? '',
            top: t,
            targetCapHeight: style.capHeight,
          )
        : engine.layoutCard(a.type, a.text ?? '', region.bounds, top: t, maxCap: maxCap);

    if (activePrev) {
      try {
        top = prev.top;
        card = layoutAt(top);
      } on LayoutError {
        _unplaced.value = a.text;
        notifyListeners();
        return;
      }
    } else if (a.type == 'EQUATION' && a.placement == 'reserved_example' && _hasAiInkInRegion(region)) {
      try {
        top = null;
        card = layoutAt(null);
        clearRegionFirst = true;
      } on LayoutError {
        _unplaced.value = a.text;
        notifyListeners();
        return;
      }
    } else {
      try {
        top = _usedBottom(region);
        card = layoutAt(top);
      } on LayoutError catch (e) {
        if (e.code == 'no_fit' && _hasAiInkInRegion(region)) {
          try {
            top = null;
            card = layoutAt(null);
            clearRegionFirst = true;
          } on LayoutError {
            _unplaced.value = a.text;
            notifyListeners();
            return;
          }
        } else {
          _unplaced.value = a.text;
          notifyListeners();
          return;
        }
      }
    }

    if (clearRegionFirst) {
      _clearRegionAiInk(region);
    }

    _TemplateSlot? slot;
    if (key != null) {
      if (activePrev && !clearRegionFirst) {
        for (var i = _running.length - 1; i >= 0; i--) {
          final run = _running[i];
          if (run.regionId == regionId && run.template == template) {
            _timers.remove(run)?.cancel();
            _runSlots.remove(run);
            _running.removeAt(i);
          }
        }
        _typeset.removeWhere((t) => t.regionId == regionId && t.template == template);
        if (prev.strokeIds.isNotEmpty) {
          _eraseStrokes(List.of(prev.strokeIds));
        }
      }
      slot = _TemplateSlot(top);
      _templateSlots[key] = slot;
    }

    _unplaced.value = null;
    _lastAccessibilityText = card.accessibilityText;
    if (!card.isInk) {
      _typeset.add(TypesetCard(regionId!, card, template: template));
      notifyListeners();
      return;
    }
    final timeline = engine.play(card, durationMs: math.max(1, a.durationMs));
    if (!animate) {
      _commit(card, timeline, slot: slot, strokeWidth: style.strokeWidth);
      notifyListeners();
      return;
    }
    final run = PenRun._(
      regionId!,
      card,
      timeline,
      _nowMs(),
      template: template,
      strokeWidth: style.strokeWidth,
    );
    if (slot != null) _runSlots[run] = slot;
    _running.add(run);
    _timers[run] = Timer(Duration(milliseconds: timeline.durationMs), () => _finish(run));
    notifyListeners();
  }

  /// Measures the student's handwriting cap height and stroke width from the
  /// active question box (falling back to all student ink on the page) so AI
  /// equations, diagrams, and stroke widths match the student's scale.
  ({double? capHeight, double strokeWidth}) _studentWritingStyle() {
    final strokes = <Stroke>[];
    final q = notebook.questionRegion;
    if (q != null) {
      final plan = notebook.planCrop(questionRegionId: q.objectId);
      for (final lineId in plan.labels.values) {
        final obj = notebook.byId(lineId);
        if (obj is LineObject && obj.isLive) {
          for (final sid in obj.strokeIds) {
            final s = notebook.page.strokes[sid];
            if (s != null && s.layer == InkLayer.studentInk) strokes.add(s);
          }
        }
      }
    }
    if (strokes.isEmpty) {
      for (final s in notebook.page.strokes.values) {
        if (s.layer == InkLayer.studentInk) strokes.add(s);
      }
    }
    if (strokes.isEmpty) return (capHeight: null, strokeWidth: AiPen.width);

    final heights = <double>[
      for (final s in strokes)
        if (s.bounds.height >= 4.0) s.bounds.height,
    ]..sort();
    final capHeight = heights.isEmpty
        ? null
        : heights[((heights.length - 1) * 0.75).round()].clamp(10.0, 28.0).toDouble();

    final widths = [for (final s in strokes) s.width]..sort();
    final strokeWidth = widths[widths.length ~/ 2].clamp(1.4, 3.2).toDouble();
    return (capHeight: capHeight, strokeWidth: strokeWidth);
  }

  /// The lowest point already used in [region]: committed AI teaching ink,
  /// cards still being written, and typeset cards.
  double? _usedBottom(SemanticObject region) {
    final r = region.bounds;
    double? bottom;
    void take(Bounds b) {
      final overlaps = b.x0 <= r.x1 && b.x1 >= r.x0 && b.y0 <= r.y1 && b.y1 >= r.y0;
      if (overlaps && (bottom == null || b.y1 > bottom!)) bottom = b.y1;
    }

    for (final s in notebook.page.strokes.values) {
      if (s.layer == InkLayer.aiTeaching && !_pendingErase.contains(s.strokeId)) take(s.bounds);
    }
    for (final run in _running) {
      if (run.regionId == region.objectId) take(run.card.bounds);
    }
    for (final t in _typeset) {
      if (t.regionId == region.objectId) take(t.card.bounds);
    }
    return bottom == null ? null : bottom! + 4;
  }

  void _finish(PenRun run) {
    _timers.remove(run);
    final slot = _runSlots.remove(run);
    if (!_running.remove(run)) return;
    _commit(run.card, run.timeline, slot: slot, strokeWidth: run.strokeWidth);
    notifyListeners();
  }

  void _commit(LaidOutCard card, PenTimeline timeline, {_TemplateSlot? slot, double strokeWidth = AiPen.width}) {
    final ops = engine.commit(
      card,
      pageId: notebook.pageId,
      nextSeq: 1,
      newId: newId,
      timeline: timeline,
      strokeWidth: strokeWidth,
    );
    if (slot != null) {
      for (final op in ops) {
        final payload = op.payload;
        if (payload is AddStroke) {
          slot.strokeIds.add(payload.stroke.strokeId);
        }
      }
      slot.pendingCommit = true;
    }
    _commits = _commits.then((_) async {
      try {
        for (final op in ops) {
          // The seq is taken at the moment of applying, so a student stroke
          // that landed meanwhile does not make the AI's operation a gap.
          try {
            await notebook.apply(NotebookOp(
              opId: op.opId,
              pageId: op.pageId,
              seq: notebook.revision + 1,
              author: op.author,
              payload: op.payload,
            ));
          } on OpError {
            break; // the page refused it; the rest of the card is not written
          }
        }
      } finally {
        if (slot != null) slot.pendingCommit = false;
      }
      if (!_disposed) notifyListeners();
    });
  }

  List<String> _regionAiStrokeIds(SemanticObject region) {
    final r = region.bounds;
    return [
      for (final s in notebook.page.strokes.values)
        if (s.layer == InkLayer.aiTeaching &&
            !_pendingErase.contains(s.strokeId) &&
            s.bounds.x0 <= r.x1 &&
            s.bounds.x1 >= r.x0 &&
            s.bounds.y0 <= r.y1 &&
            s.bounds.y1 >= r.y0)
          s.strokeId,
    ];
  }

  bool _hasAiInkInRegion(SemanticObject region) =>
      _regionAiStrokeIds(region).isNotEmpty ||
      _running.any((r) => r.regionId == region.objectId) ||
      _typeset.any((t) => t.regionId == region.objectId);

  void _clearRegionAiInk(SemanticObject region) {
    for (var i = _running.length - 1; i >= 0; i--) {
      final run = _running[i];
      if (run.regionId == region.objectId) {
        _timers.remove(run)?.cancel();
        _runSlots.remove(run);
        _running.removeAt(i);
      }
    }
    _typeset.removeWhere((t) => t.regionId == region.objectId);
    _templateSlots.removeWhere((k, _) => k.$1 == region.objectId);
    final ids = _regionAiStrokeIds(region);
    if (ids.isNotEmpty) _eraseStrokes(ids);
  }

  void _eraseStrokes(List<String> ids) {
    _pendingErase.addAll(ids);
    _commits = _commits.then((_) async {
      try {
        final liveAi = [
          for (final id in ids)
            if (notebook.page.strokes[id]?.layer == InkLayer.aiTeaching) id,
        ];
        if (liveAi.isEmpty) return;
        try {
          await notebook.apply(NotebookOp(
            opId: newId('op'),
            pageId: notebook.pageId,
            seq: notebook.revision + 1,
            author: InkAuthor.ai,
            payload: EraseStrokes(liveAi),
          ));
        } on OpError {
          // Ignore if already erased.
        }
        if (!_disposed) notifyListeners();
      } finally {
        _pendingErase.removeAll(ids);
      }
    });
  }

  /// Removes the transient marks and any stale unplaced caption (the screen calls this on the next turn).
  void clearMarks() {
    final hadMarks = _marks.isNotEmpty;
    final hadUnplaced = _unplaced.value != null;
    if (!hadMarks && !hadUnplaced) return;
    _marks.clear();
    _unplaced.value = null;
    notifyListeners();
  }

  @override
  void halt() {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    _runSlots.clear();
    _running.clear();
    _marks.clear();
    _unplaced.value = null;
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    halt();
    _disposed = true;
    _unplaced.dispose();
    super.dispose();
  }
}
