import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart' show FrictionSimulation;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:universal_ink/universal_ink.dart';

import '../ai_writing/ai_stage_layer.dart';
import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import '../g0/bakeoff_probe.dart';
import 'auto_shape.dart';
import 'eraser.dart';
import 'lasso.dart';
import 'notebook_controller.dart';
import 'notebook_document.dart';
import 'page_painters.dart';
import 'page_zoom.dart';
import 'pencil_input.dart';
import 'scribble_erase.dart';
import 'selection_actions.dart';

/// Imperative handle for jumping to a specific page in [DocumentCanvas].
class DocumentCanvasController {
  _DocumentCanvasState? _state;

  void scrollToPage(int index) => _state?.scrollToPage(index);
}

/// Continuous vertical multi-page writing canvas.
///
/// Renders pages `0..N-1` in a vertical stack with [Tokens.pageGap] spacing,
/// viewport culling, 1-finger pan + momentum fling, 2-finger pinch zoom,
/// 240 Hz Apple Pencil input, hold-to-snap Auto-Shape, Highlighter straight-line
/// snapping, and Scribble-to-Delete.
class DocumentCanvas extends StatefulWidget {
  const DocumentCanvas({
    super.key,
    required this.document,
    this.canvasController,
    this.onAddPage,
  });

  final NotebookDocumentController document;
  final DocumentCanvasController? canvasController;
  final Future<void> Function()? onAddPage;

  @override
  State<DocumentCanvas> createState() => _DocumentCanvasState();
}

class _DocumentCanvasState extends State<DocumentCanvas> with SingleTickerProviderStateMixin {
  final _live = LiveStroke();
  final Set<String> _pendingErase = {};
  final Set<String> _scribblePreview = {};
  Map<String, List<List<InkPoint>>> _partial = const {};
  final List<Offset> _erasePath = [];
  final ValueNotifier<Offset?> _eraserAt = ValueNotifier(null);
  int _eraseVersion = 0;

  Duration? _strokeStart;
  int? _pointer;
  int _writingPageIdx = 0;
  String _toolKind = 'stylus';

  // Auto-shape hold timer & scribble detection state
  Timer? _holdTimer;
  Offset? _holdAnchor;
  AutoShapeResult? _snappedShape;
  String? _snapNotice;
  Timer? _snapNoticeTimer;

  // Lasso
  final ValueNotifier<List<Offset>> _loop = ValueNotifier(const []);
  _DocLassoDrag _drag = _DocLassoDrag.none;
  Offset _dragFrom = Offset.zero;
  Offset _anchor = Offset.zero;
  List<double>? _dragMatrix;
  int _selVersion = 0;
  Offset? _selStart, _selEnd;

  // 240 Hz Pencil
  StreamSubscription<PencilEvent>? _pencilSub;
  final List<PencilSample> _native = [];
  List<PencilSample> _nativePredicted = const [];
  bool _nativeDone = true;
  Completer<void>? _nativeEnded;

  // Unified zoom & vertical scroll across all pages
  PageZoom _view = PageZoom.fit;
  final Map<int, Offset> _touches = {};
  PageZoom _gestureStart = PageZoom.fit;
  Offset _focalStart = Offset.zero;
  double _spanStart = 0;
  Offset _lastFocal = Offset.zero;
  Size _viewSize = Size.zero;
  PageTransform _fittedBase = const PageTransform(1, Offset.zero);
  Rect _totalFittedBounds = Rect.zero;

  static const double palmRadius = 35;
  bool get _pinching => _touches.length >= 2;

  VelocityTracker _velocity = VelocityTracker.withKind(PointerDeviceKind.touch);
  late final Ticker _flingTicker = createTicker(_flingTick);
  FrictionSimulation? _flingX, _flingY;
  static const double _flingDrag = 0.135;
  static const double _minFlingSpeed = 50;

  NotebookDocumentController get doc => widget.document;
  NotebookController get activeC => doc.activeController;
  NotebookController get writingC => doc.pages[_writingPageIdx.clamp(0, doc.pageCount - 1)];

  @override
  void initState() {
    super.initState();
    widget.canvasController?._state = this;
    doc.addListener(_docChanged);
    if (PencilInput.hiResEnabled) _pencilSub = PencilInput.instance.events.listen(_onPencil);
  }

  @override
  void didUpdateWidget(DocumentCanvas old) {
    super.didUpdateWidget(old);
    if (old.canvasController != widget.canvasController) {
      old.canvasController?._state = null;
      widget.canvasController?._state = this;
    }
    if (old.document != widget.document) {
      old.document.removeListener(_docChanged);
      widget.document.addListener(_docChanged);
    }
  }

  @override
  void dispose() {
    widget.canvasController?._state = null;
    doc.removeListener(_docChanged);
    _pencilSub?.cancel();
    _holdTimer?.cancel();
    _snapNoticeTimer?.cancel();
    _eraserAt.dispose();
    _loop.dispose();
    _flingTicker.dispose();
    super.dispose();
  }

  void _docChanged() {
    if (mounted) setState(() {});
  }

  PageTransform _fittedForPage(int index, PageTransform base) => PageTransform(
        base.scale,
        Offset(base.offset.dx, base.offset.dy + index * (Tokens.pageHeight * base.scale + Tokens.pageGap)),
      );

  PageTransform _screenForPage(int index) => _view.compose(_fittedForPage(index, _fittedBase));

  int _pageIndexAtScreenY(double screenY) {
    final fittedY = _view.toFitted(Offset(0, screenY)).dy;
    final pitch = Tokens.pageHeight * _fittedBase.scale + Tokens.pageGap;
    if (pitch <= 0) return 0;
    final idx = ((fittedY - _fittedBase.offset.dy) / pitch).floor();
    return idx.clamp(0, doc.pageCount - 1);
  }

  void _updateActivePageFromViewport() {
    if (_viewSize.isEmpty) return;
    final midIdx = _pageIndexAtScreenY(_viewSize.height / 2);
    if (midIdx != doc.activePageIndex) {
      doc.setActivePage(midIdx);
    }
  }

  void scrollToPage(int index) {
    if (doc.pageCount == 0) return;
    _stopFling();
    final clamped = index.clamp(0, doc.pageCount - 1);
    doc.setActivePage(clamped);
    final pageTopFitted = _fittedForPage(clamped, _fittedBase).offset.dy;
    final nextPanY = -pageTopFitted * _view.zoom + 8;
    final next = PageZoom(_view.zoom, Offset(_view.pan.dx, nextPanY)).clamped(_viewSize, _totalFittedBounds);
    setState(() => _view = next);
  }

  void _startFling(Velocity v) {
    final px = v.pixelsPerSecond;
    if (px.distance < _minFlingSpeed) return;
    _flingX = FrictionSimulation(_flingDrag, _view.pan.dx, px.dx);
    _flingY = FrictionSimulation(_flingDrag, _view.pan.dy, px.dy);
    _flingTicker
      ..stop()
      ..start();
  }

  void _stopFling() {
    if (_flingTicker.isActive) _flingTicker.stop();
  }

  void _flingTick(Duration elapsed) {
    final t = elapsed.inMicroseconds / 1e6;
    final fx = _flingX!, fy = _flingY!;
    final next = PageZoom(_view.zoom, Offset(fx.x(t), fy.x(t))).clamped(_viewSize, _totalFittedBounds);
    final stuck = t > 0.05 && next == _view;
    setState(() => _view = next);
    _updateActivePageFromViewport();
    if ((fx.isDone(t) && fy.isDone(t)) || stuck) _stopFling();
  }

  void _resetVelocity() => _velocity = VelocityTracker.withKind(PointerDeviceKind.touch);

  Offset get _focal {
    var sum = Offset.zero;
    for (final p in _touches.values) {
      sum += p;
    }
    return sum / _touches.length.toDouble();
  }

  double get _span {
    final f = _focal;
    var sum = 0.0;
    for (final p in _touches.values) {
      sum += (p - f).distance;
    }
    return sum / _touches.length;
  }

  void _rebaseline() {
    if (_touches.isEmpty) return;
    _resetVelocity();
    _gestureStart = _view;
    _focalStart = _lastFocal = _focal;
    _spanStart = _span;
  }

  bool _navDown(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch || _accepts(e)) return false;
    if (_pointer != null) return true;
    if (e.radiusMajor > palmRadius) return true;
    activeC.closeOptions();
    _stopFling();
    _touches[e.pointer] = e.localPosition;
    _rebaseline();
    _velocity.addPosition(e.timeStamp, _focal);
    return true;
  }

  bool _navMove(PointerMoveEvent e) {
    if (!_touches.containsKey(e.pointer)) return false;
    _touches[e.pointer] = e.localPosition;
    final focal = _focal;
    final next = _pinching
        ? PageZoom.pinch(_gestureStart, _focalStart, focal, _spanStart > 0 ? _span / _spanStart : 1)
        : _view.panBy(focal - _lastFocal);
    _lastFocal = focal;
    _velocity.addPosition(e.timeStamp, focal);
    final v = next.clamped(_viewSize, _totalFittedBounds);
    if (v != _view) {
      setState(() => _view = v);
      _updateActivePageFromViewport();
    }
    return true;
  }

  bool _navEnd(PointerEvent e) {
    if (_touches.remove(e.pointer) == null) return false;
    if (_touches.isEmpty) {
      final v = _view.snapped(_viewSize, _totalFittedBounds);
      setState(() => _view = v);
      _updateActivePageFromViewport();
      if (e is PointerUpEvent) _startFling(_velocity.getVelocity());
    } else {
      setState(_rebaseline);
    }
    return true;
  }

  void _onPencil(PencilEvent e) {
    switch (e) {
      case PencilDoubleTap(:final action):
        activeC.pencilDoubleTap(action);
      case PencilSamples(:final phase, :final coalesced, :final predicted):
        if (phase == 'began') {
          _native.clear();
          _nativeDone = false;
        }
        _native.addAll(coalesced);
        _nativePredicted = predicted;
        if (phase == 'ended' || phase == 'cancelled') {
          _nativeDone = true;
          _nativePredicted = const [];
          _nativeEnded?.complete();
          _nativeEnded = null;
        }
        if (_pointer != null &&
            (writingC.tool == Tool.pen || writingC.tool == Tool.highlighter) &&
            _toolKind == 'stylus') {
          _showNative();
        }
    }
  }

  List<InkPoint>? _nativePoints(List<PencilSample> samples) {
    final start = _strokeStart;
    final box = context.findRenderObject() as RenderBox?;
    if (start == null || box == null || !box.hasSize) return null;
    final t = _screenForPage(_writingPageIdx);
    final startUs = start.inMicroseconds.toDouble();
    return [
      for (final s in samples)
        if (s.timeUs >= startUs - 4000)
          () {
            final p = t.toPage(box.globalToLocal(Offset(s.x, s.y)));
            return InkPoint(
              p.dx,
              p.dy,
              math.max(0, ((s.timeUs - startUs) / 1000).round()),
              pressure: s.force,
              tiltRad: s.tilt,
              azimuthRad: s.azimuth,
            );
          }(),
    ];
  }

  void _showNative() {
    final pts = _nativePoints(_native);
    if (pts == null || pts.length < 2) return;
    if (writingC.tool == Tool.highlighter && writingC.highlighterStraightLine) {
      _live.replace(AutoShapeRecognizer.straightLine(pts.first, pts.last), const []);
      return;
    }
    _live.replace(pts, _nativePoints(_nativePredicted) ?? const []);
  }

  bool _accepts(PointerEvent e) =>
      e.kind == PointerDeviceKind.stylus ||
      e.kind == PointerDeviceKind.invertedStylus ||
      e.kind == PointerDeviceKind.mouse ||
      (activeC.fingerDraws && e.kind == PointerDeviceKind.touch);

  InkPoint _point(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    final hasPressure = e.pressureMax > e.pressureMin;
    final double? pressure = hasPressure
        ? ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin)).clamp(0.0, 1.0).toDouble()
        : null;
    final double? tilt = e.kind == PointerDeviceKind.stylus ? e.tilt.clamp(0.0, 1.571).toDouble() : null;
    final double? azimuth = e.kind == PointerDeviceKind.stylus
        ? ((e.orientation + 2 * math.pi) % (2 * math.pi)).clamp(0.0, 6.284).toDouble()
        : null;
    return InkPoint(
      p.dx,
      p.dy,
      (e.timeStamp - _strokeStart!).inMilliseconds,
      pressure: pressure,
      tiltRad: tilt,
      azimuthRad: azimuth,
    );
  }

  void _resetHoldTimer(InkPoint p) {
    _holdTimer?.cancel();
    if (!writingC.autoShapeEnabled || writingC.tool != Tool.pen) return;
    final cur = Offset(p.x, p.y);
    if (_holdAnchor == null || (cur - _holdAnchor!).distance > 6.0) {
      _holdAnchor = cur;
      if (_snappedShape != null) setState(() => _snappedShape = null);
    }
    _holdTimer = Timer(const Duration(milliseconds: 420), () {
      if (!mounted || _pointer == null || writingC.tool != Tool.pen) return;
      final res = AutoShapeRecognizer.recognize(_live.points);
      if (res != null) {
        unawaited(HapticFeedback.selectionClick());
        _showSnapNotice(res.label);
        setState(() => _snappedShape = res);
      }
    });
  }

  void _showSnapNotice(String label) {
    _snapNoticeTimer?.cancel();
    setState(() => _snapNotice = label);
    _snapNoticeTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _snapNotice = null);
    });
  }

  void _down(PointerDownEvent e) {
    if (_navDown(e)) return;
    if (_pointer != null || !_accepts(e)) return;
    if (_touches.isNotEmpty) setState(_touches.clear);

    final pageIdx = _pageIndexAtScreenY(e.localPosition.dy);
    doc.setActivePage(pageIdx);
    _writingPageIdx = pageIdx;
    final c = writingC;
    c.closeOptions();

    final t = _screenForPage(pageIdx);
    _pointer = e.pointer;
    _strokeStart = e.timeStamp;
    _snappedShape = null;
    _holdAnchor = null;
    _scribblePreview.clear();
    _toolKind = switch (e.kind) {
      PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => 'stylus',
      PointerDeviceKind.touch => 'finger',
      PointerDeviceKind.mouse => 'mouse',
      _ => 'unknown',
    };
    BakeoffProbe.instance.down(e);
    switch (c.tool) {
      case Tool.pen:
        _live.take();
        final pt = _point(e, t);
        _live.add(pt);
        _resetHoldTimer(pt);
      case Tool.highlighter:
        _live.take();
        _live.add(_point(e, t));
      case Tool.eraser:
        _erase(e, t);
      case Tool.lasso:
        _lassoDown(e, t);
      case Tool.selectQuestion:
        final p = t.toPage(e.localPosition);
        setState(() => _selStart = _selEnd = p);
    }
  }

  void _move(PointerMoveEvent e) {
    if (_navMove(e)) return;
    if (e.pointer != _pointer) return;
    BakeoffProbe.instance.move(e);
    final c = writingC;
    final t = _screenForPage(_writingPageIdx);
    switch (c.tool) {
      case Tool.pen:
        if (_toolKind == 'stylus' && !_nativeDone && _native.length >= 2) {
          _showNative();
        } else {
          _live.add(_point(e, t));
        }
        if (_live.points.isNotEmpty && _scribblePreview.isEmpty) {
          _resetHoldTimer(_live.points.last);
        }
        if (c.scribbleToEraseEnabled && _live.points.length >= 12) {
          final hits = ScribbleEraseDetector.detect(_live.points, c.page.strokes.values);
          final changed = hits.length != _scribblePreview.length || !hits.containsAll(_scribblePreview);
          if (changed) {
            if (hits.isNotEmpty) {
              _holdTimer?.cancel();
              _snappedShape = null;
            }
            setState(() {
              _scribblePreview
                ..clear()
                ..addAll(hits);
              _eraseVersion++;
            });
          }
        }
      case Tool.highlighter:
        if (_toolKind == 'stylus' && !_nativeDone && _native.length >= 2) {
          _showNative();
        } else {
          _live.add(_point(e, t));
        }
        if (c.highlighterStraightLine && _live.points.length >= 2) {
          final straight = AutoShapeRecognizer.straightLine(_live.points.first, _live.points.last);
          _live.replace(straight, const []);
        }
      case Tool.eraser:
        _erase(e, t);
      case Tool.lasso:
        _lassoMove(e, t);
      case Tool.selectQuestion:
        setState(() => _selEnd = t.toPage(e.localPosition));
    }
  }

  Future<void> _up(PointerEvent e) async {
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    _pointer = null;
    _holdTimer?.cancel();
    BakeoffProbe.instance.up();
    final c = writingC;

    switch (c.tool) {
      case Tool.pen:
        final snapped = _snappedShape;
        final scribbleHits = Set<String>.of(_scribblePreview);
        setState(() {
          _snappedShape = null;
          if (_scribblePreview.isNotEmpty) {
            _scribblePreview.clear();
            _eraseVersion++;
          }
        });
        var points = List.of(_live.points);
        if (_toolKind == 'stylus' && _native.isNotEmpty) {
          if (!_nativeDone) {
            final done = _nativeEnded ??= Completer<void>();
            await done.future.timeout(const Duration(milliseconds: 60), onTimeout: () {});
          }
          final hi = _nativePoints(_native);
          if (hi != null && hi.length >= points.length) points = hi;
          _native.clear();
        }
        if (scribbleHits.isNotEmpty) {
          if (_pointer == null) _live.take();
          unawaited(HapticFeedback.mediumImpact());
          await c.eraseStrokes(scribbleHits);
          return;
        }
        if (snapped != null) {
          await c.commitStroke(snapped.points, tool: _toolKind, applySmoothing: false);
          if (_pointer == null) _live.take();
          return;
        }
        await c.commitStroke(points, tool: _toolKind);
        if (_pointer == null) _live.take();
      case Tool.highlighter:
        var points = List.of(_live.points);
        if (_toolKind == 'stylus' && _native.isNotEmpty && !c.highlighterStraightLine) {
          if (!_nativeDone) {
            final done = _nativeEnded ??= Completer<void>();
            await done.future.timeout(const Duration(milliseconds: 60), onTimeout: () {});
          }
          final hi = _nativePoints(_native);
          if (hi != null && hi.length >= points.length) points = hi;
          _native.clear();
        } else {
          _native.clear();
        }
        if (c.highlighterStraightLine && points.length >= 2) {
          points = AutoShapeRecognizer.straightLine(points.first, points.last);
        }
        await c.commitStroke(points, tool: _toolKind, isHighlighter: true, applySmoothing: false);
        if (_pointer == null) _live.take();
      case Tool.eraser:
        final ids = Set.of(_pendingErase);
        final partial = _partial;
        setState(() {
          _pendingErase.clear();
          _partial = const {};
          _erasePath.clear();
          _eraseVersion++;
        });
        _eraserAt.value = null;
        if (c.eraserMode == EraserMode.whole) {
          await c.eraseStrokes(ids);
        } else {
          await c.commitPartialErase(partial);
        }
      case Tool.lasso:
        await _lassoUp();
      case Tool.selectQuestion:
        final a = _selStart, b = _selEnd;
        setState(() => _selStart = _selEnd = null);
        if (a != null && b != null && (a - b).distance > 12) {
          double clampX(double v) => v.clamp(0.0, Tokens.pageWidth).toDouble();
          double clampY(double v) => v.clamp(0.0, Tokens.pageHeight).toDouble();
          await c.setQuestionRegion(Region(
            clampX(math.min(a.dx, b.dx)),
            clampY(math.min(a.dy, b.dy)),
            clampX(math.max(a.dx, b.dx)),
            clampY(math.max(a.dy, b.dy)),
          ));
        }
    }
  }

  void _cancel(PointerCancelEvent e) {
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    _pointer = null;
    _holdTimer?.cancel();
    _live.take();
    _native.clear();
    _pendingErase.clear();
    _scribblePreview.clear();
    _partial = const {};
    _erasePath.clear();
    _eraserAt.value = null;
    _eraseVersion++;
    _loop.value = const [];
    setState(() {
      _snappedShape = null;
      _holdAnchor = null;
      _drag = _DocLassoDrag.none;
      _dragMatrix = null;
      _selStart = _selEnd = null;
      _selVersion++;
    });
  }

  // ---- Lasso on writing page ----

  void _lassoDown(PointerEvent e, PageTransform t) {
    final c = writingC;
    final p = t.toPage(e.localPosition);
    final box = selectionBox(c.page, c.selection, null);
    if (box != null) {
      final handle = t.toScreen(box.right, box.bottom);
      if ((handle - e.localPosition).distance <= 22) {
        final pts = Lasso.pointBounds(c.selectedStrokes)!;
        setState(() {
          _drag = _DocLassoDrag.resize;
          _anchor = pts.topLeft;
          _dragFrom = p;
        });
        return;
      }
      if (box.contains(p)) {
        setState(() {
          _drag = _DocLassoDrag.move;
          _dragFrom = p;
        });
        return;
      }
    }
    c.clearSelection();
    _drag = _DocLassoDrag.loop;
    _loop.value = [p];
  }

  void _lassoMove(PointerEvent e, PageTransform t) {
    final c = writingC;
    final p = t.toPage(e.localPosition);
    switch (_drag) {
      case _DocLassoDrag.loop:
        _loop.value = [..._loop.value, p];
      case _DocLassoDrag.move:
        final pts = Lasso.pointBounds(c.selectedStrokes);
        if (pts == null) return;
        final d = Lasso.clampMove(pts, p - _dragFrom, Tokens.pageWidth, Tokens.pageHeight);
        setState(() {
          _dragMatrix = Lasso.translate(d);
          _selVersion++;
        });
      case _DocLassoDrag.resize:
        final pts = Lasso.pointBounds(c.selectedStrokes);
        if (pts == null) return;
        final from = _dragFrom - _anchor, now = p - _anchor;
        final len2 = from.dx * from.dx + from.dy * from.dy;
        if (len2 < 1) return;
        final scale = (now.dx * from.dx + now.dy * from.dy) / len2;
        final sc = Lasso.clampScale(pts, _anchor, scale, Tokens.pageWidth, Tokens.pageHeight);
        setState(() {
          _dragMatrix = Lasso.scaleAbout(_anchor, sc);
          _selVersion++;
        });
      case _DocLassoDrag.none:
        break;
    }
  }

  Future<void> _lassoUp() async {
    final c = writingC;
    final drag = _drag, m = _dragMatrix;
    _drag = _DocLassoDrag.none;
    switch (drag) {
      case _DocLassoDrag.loop:
        final loop = _loop.value;
        _loop.value = const [];
        c.select(Lasso.pick(c.page.strokes.values, loop));
      case _DocLassoDrag.move:
        if (m != null) await c.moveSelection(Offset(m[4], m[5]));
      case _DocLassoDrag.resize:
        if (m != null) await c.scaleSelection(_anchor, m[0]);
      case _DocLassoDrag.none:
        break;
    }
    if (!mounted) return;
    setState(() {
      _dragMatrix = null;
      _selVersion++;
    });
  }

  void _erase(PointerEvent e, PageTransform t) {
    final c = writingC;
    final p = t.toPage(e.localPosition);
    _erasePath.add(p);
    _eraserAt.value = p;
    final r = c.eraserRadius;
    final seg = _erasePath.length < 2 ? [p] : _erasePath.sublist(_erasePath.length - 2);
    final touched = <String>[
      for (final s in c.page.strokes.values)
        if (s.layer == InkLayer.studentInk &&
            (!c.eraseHighlighterOnly || s.isHighlighter) &&
            PartialErase.touches(s.points, s.width, seg, r))
          s.strokeId,
    ];
    if (c.eraserMode == EraserMode.whole) {
      if (touched.any((h) => !_pendingErase.contains(h))) {
        setState(() {
          _pendingErase.addAll(touched);
          _eraseVersion++;
        });
      }
      return;
    }
    if (touched.isEmpty) return;
    final again = c.partialEraseResult(_erasePath, r, only: {..._partial.keys, ...touched});
    setState(() {
      _partial = again;
      _eraseVersion++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final paper = Tokens.paper(context);
    final rule = Tokens.rule(context);
    final lightPaper = paper == Tokens.paperLight;

    return LayoutBuilder(builder: (context, constraints) {
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      final fitSize = Size(math.max(100, size.width - (size.width >= 700 ? 32 : 0)), size.height);
      final base = PageTransform.fit(fitSize);
      _fittedBase = PageTransform(base.scale, Offset((size.width - Tokens.pageWidth * base.scale) / 2, 12));
      _viewSize = size;

      final pageW = Tokens.pageWidth * _fittedBase.scale;
      final pageH = Tokens.pageHeight * _fittedBase.scale;
      final totalH = doc.pageCount * pageH + math.max(0, doc.pageCount - 1) * Tokens.pageGap + 88;
      _totalFittedBounds = Rect.fromLTWH(_fittedBase.offset.dx, _fittedBase.offset.dy, pageW, totalH);

      final isHl = activeC.tool == Tool.highlighter;
      final liveColor = isHl
          ? strokeColor(Tokens.highlighterColorHex[activeC.highlighterColor])
          : strokeColor(Tokens.penColorHex[activeC.penColor]);
      final liveWidth = isHl ? activeC.highlighterWidth : activeC.penWidth;
      final activeBox = selectionBox(activeC.page, activeC.selection, _dragMatrix);

      return Container(
        color: Tokens.canvasBackdrop.resolveFrom(context),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _up,
          onPointerCancel: _cancel,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Transform(
                  transform: _view.matrix,
                  child: Stack(
                    fit: StackFit.loose,
                    clipBehavior: Clip.none,
                    children: [
                      for (var i = 0; i < doc.pageCount; i++)
                        () {
                          final top = _fittedBase.offset.dy + i * (pageH + Tokens.pageGap);
                          final left = _fittedBase.offset.dx;
                          final screenTop = top * _view.zoom + _view.pan.dy;
                          final screenBottom = (top + pageH) * _view.zoom + _view.pan.dy;
                          if (screenBottom < -pageH || screenTop > size.height + pageH) {
                            return const SizedBox.shrink();
                          }
                          final c = doc.pages[i];
                          final isWritingPage = i == _writingPageIdx;
                          final region = (isWritingPage && _selStart != null && _selEnd != null)
                              ? Region(
                                  math.min(_selStart!.dx, _selEnd!.dx),
                                  math.min(_selStart!.dy, _selEnd!.dy),
                                  math.max(_selStart!.dx, _selEnd!.dx),
                                  math.max(_selStart!.dy, _selEnd!.dy),
                                )
                              : c.questionRegion;
                          return Positioned(
                            left: left,
                            top: top,
                            width: pageW,
                            height: pageH,
                            child: Container(
                              decoration: const BoxDecoration(
                                boxShadow: [
                                  BoxShadow(color: Color(0x18000000), blurRadius: 16, offset: Offset(0, 4)),
                                ],
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  RepaintBoundary(
                                    child: CustomPaint(
                                      painter: CommittedInkPainter(
                                        page: c.page,
                                        revision: c.revision,
                                        paper: paper,
                                        rule: rule,
                                        pendingErase: isWritingPage ? _pendingErase : const {},
                                        scribbleErasePreview: isWritingPage ? _scribblePreview : const {},
                                        partialPreview: isWritingPage ? _partial : const {},
                                        eraseVersion: isWritingPage ? _eraseVersion : 0,
                                        lines: c.showLines ? c.markLines() : null,
                                        region: region,
                                        showTutorInk: c.showTutorInk,
                                        backgroundImage: c.backgroundImage,
                                        backgroundVersion: c.backgroundVersion,
                                        selection: c.selection,
                                        selectionMatrix: isWritingPage ? _dragMatrix : null,
                                        selectionVersion: (isWritingPage ? _selVersion : 0) + c.revision,
                                      ),
                                    ),
                                  ),
                                  if (c.showTutorInk) AiStageLayer(stage: c.stage),
                                  if (isWritingPage)
                                    RepaintBoundary(
                                      child: CustomPaint(
                                        painter: LiveStrokePainter(
                                          _live,
                                          liveColor,
                                          width: liveWidth,
                                          isHighlighter: isHl,
                                          lightPaper: lightPaper,
                                          overridePoints: _snappedShape?.points,
                                          snappedHighlight: _snappedShape != null,
                                        ),
                                      ),
                                    ),
                                  if (isWritingPage && c.tool == Tool.lasso)
                                    IgnorePointer(child: CustomPaint(painter: LassoLoopPainter(_loop))),
                                  if (isWritingPage && c.tool == Tool.eraser)
                                    IgnorePointer(
                                      child: CustomPaint(
                                        painter: EraserCursorPainter(
                                          _eraserAt,
                                          c.eraserRadius,
                                          CupertinoColors.secondaryLabel.resolveFrom(context),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        }(),
                      Positioned(
                        left: _fittedBase.offset.dx,
                        top: _fittedBase.offset.dy + doc.pageCount * (pageH + Tokens.pageGap),
                        width: pageW,
                        child: Center(
                          child: FluidPressable(
                            child: CupertinoButton(
                              minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                              onPressed: widget.onAddPage ?? doc.addPage,
                              child: GlassSurface(
                                borderRadius: 20,
                                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(CupertinoIcons.plus, size: 18, color: Tokens.tutorAccent.resolveFrom(context)),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Add Page',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: CupertinoColors.label.resolveFrom(context),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (activeBox != null && _drag == _DocLassoDrag.none && activeC.tool == Tool.lasso)
                  SelectionActions.positioned(
                    controller: activeC,
                    box: activeBox,
                    t: _screenForPage(doc.activePageIndex),
                    view: size,
                  ),
                if (_snapNotice != null)
                  Positioned(
                    top: Tokens.gap,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: GlassSurface(
                        borderRadius: 20,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        child: Text(
                          _snapNotice!,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Tokens.tutorAccent.resolveFrom(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_pinching || _view.zoom != 1)
                  Positioned(
                    top: Tokens.gap,
                    right: Tokens.gap,
                    child: Semantics(
                      button: !_pinching,
                      label: 'Zoom ${(_view.zoom * 100).round()} percent',
                      child: GestureDetector(
                        onTap: _pinching
                            ? null
                            : () {
                                _stopFling();
                                setState(() => _view = PageZoom.fit);
                              },
                        child: GlassSurface(
                          borderRadius: 12,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: Text('${(_view.zoom * 100).round()}%'),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    });
  }
}

enum _DocLassoDrag { none, loop, move, resize }
