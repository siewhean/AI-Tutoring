part of 'notebook_screen.dart';

/// Imperative handle for jumping to a specific page in [DocumentCanvas].
class DocumentCanvasController {
  _DocumentCanvasState? _state;

  /// Shows page [index]; with [y] (page units), that part of it a third of the way down.
  void scrollToPage(int index, {double? y}) => _state?.scrollToPage(index, y: y);

  /// The part of page [index] that is on screen, in page units (may reach past the page).
  Rect? visiblePageRect(int index) => _state?.visiblePageRect(index);
}

/// All the pages of a notebook in one continuous vertical scroll.
///
/// The canvas owns only navigation: one finger scrolls (with momentum), two fingers pinch to
/// zoom, and a two- or three-finger tap undoes or redoes. Everything written on a page goes
/// through that page's own [_PageCanvas], the same input code as a single page, so a fix to
/// the pen, highlighter, eraser, lasso or shapes reaches both.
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
  PageZoom _view = PageZoom.fit;
  final Map<int, Offset> _touches = {};
  PageZoom _gestureStart = PageZoom.fit;
  Offset _focalStart = Offset.zero;
  double _spanStart = 0;
  Offset _lastFocal = Offset.zero;
  Size _viewSize = Size.zero;
  PageTransform _fittedBase = const PageTransform(1, Offset.zero);
  Rect _totalFittedBounds = Rect.zero;

  /// Touches a page has already used (to close the tool options, or to write with when finger
  /// drawing is on). Pages see a pointer before this canvas does, so they mark it here.
  final Set<int> _claimed = {};

  /// Whether a page is writing right now; a touch then is the hand resting, not a scroll.
  int _writing = 0;

  static const double palmRadius = 35;
  Offset _handFrom = Offset.zero;

  bool _panning = false; // one finger has moved past the slop and is scrolling

  /// A page started writing. A touch already down was the hand landing just before the
  /// Pencil: it stops scrolling and is never a tap.
  void _pencilDown() {
    if (_selPage != null) _dropSelection(keep: false);
    if (_touches.isEmpty) return;
    _taps.reset();
    _stopFling();
    _touches.clear();
    _panning = false;
  }

  bool get _pinching => _touches.length >= 2;

  // Two fingers on a lasso selection move, turn and scale it instead of the pages (as in
  // Notability). Where the two fingers started, in the selected page's units.
  int? _selPage;
  Offset _selA = Offset.zero, _selB = Offset.zero;
  List<double>? _selLast; // the newest matrix that keeps the ink on the page

  /// [screen] (this canvas's coordinates) in page [i]'s units.
  Offset _toPage(int i, Offset screen) {
    final s = _fittedBase.scale, z = _view.zoom, pan = _view.pan;
    final fx = _fittedBase.offset.dx, fy = _fittedBase.offset.dy + i * _pitch;
    return Offset(((screen.dx - pan.dx) / z - fx) / s, ((screen.dy - pan.dy) / z - fy) / s);
  }

  /// When a second finger lands, starts moving the selection if either finger is on it.
  void _maybeHoldSelection() {
    final c = activeC;
    if (_touches.length != 2 || c.tool != Tool.lasso || !c.hasSelection) return;
    final box = c.selectionBounds;
    if (box == null) return;
    final i = doc.activePageIndex;
    final pts = _touches.values.map((p) => _toPage(i, p)).toList();
    final reach = 24 / (_fittedBase.scale * _view.zoom); // 24 screen points around it
    if (!pts.any((p) => box.inflate(reach).contains(p))) return;
    _selPage = i;
    _selA = pts[0];
    _selB = pts[1];
    _selLast = null;
  }

  void _moveSelectionByFingers() {
    final i = _selPage!;
    final now = _touches.values.take(2).map((p) => _toPage(i, p)).toList();
    final c = activeC;
    // Notes and photos stay upright, so a selection holding them only moves and scales.
    final m = Lasso.twoFinger(_selA, _selB, now[0], now[1], turns: !c.selectionHasItems);
    if (!c.selectionFits(m)) return; // held where it is while any ink would leave the page
    _selLast = m;
    c.previewPinch(m);
    setState(() {});
  }

  /// The fingers lifted (or one did): the selection stays where they left it, one Undo.
  void _dropSelection({bool keep = true}) {
    final m = _selLast;
    _selPage = null;
    _selLast = null;
    _touches.clear();
    _panning = false;
    final c = activeC;
    if (keep && m != null) {
      unawaited(c.transformSelection(m).then((_) {
        if (mounted) setState(() {});
      }));
    } else {
      c.previewPinch(null);
    }
  }

  VelocityTracker _velocity = VelocityTracker.withKind(PointerDeviceKind.touch);
  late final Ticker _flingTicker = createTicker(_flingTick);
  FrictionSimulation? _flingX, _flingY;
  static const double _flingDrag = 0.135;
  static const double _minFlingSpeed = 50;

  final FingerTapDetector _taps = FingerTapDetector();
  PageZoom _tapView = PageZoom.fit;
  final ValueNotifier<String?> _tapNote = ValueNotifier(null);
  Timer? _tapNoteTimer;

  NotebookDocumentController get doc => widget.document;
  NotebookController get activeC => doc.activeController;

  @override
  void initState() {
    super.initState();
    widget.canvasController?._state = this;
    doc.addListener(_docChanged);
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
    _flingTicker.dispose();
    _tapNoteTimer?.cancel();
    _tapNote.dispose();
    super.dispose();
  }

  void _docChanged() {
    if (mounted) setState(() {});
  }

  double get _pitch => Tokens.pageHeight * _fittedBase.scale + Tokens.pageGap;

  int _pageIndexAtScreenY(double screenY) {
    final fittedY = _view.toFitted(Offset(0, screenY)).dy;
    if (_pitch <= 0) return 0;
    return ((fittedY - _fittedBase.offset.dy) / _pitch).floor().clamp(0, doc.pageCount - 1);
  }

  void _updateActivePageFromViewport() {
    if (_viewSize.isEmpty) return;
    final mid = _pageIndexAtScreenY(_viewSize.height / 2);
    if (mid != doc.activePageIndex) doc.setActivePage(mid);
  }

  Rect? visiblePageRect(int i) {
    if (_viewSize.isEmpty) return null;
    final s = _fittedBase.scale, z = _view.zoom, pan = _view.pan;
    final fx = _fittedBase.offset.dx, fy = _fittedBase.offset.dy + i * _pitch;
    Offset toPage(Offset at) => Offset(((at.dx - pan.dx) / z - fx) / s, ((at.dy - pan.dy) / z - fy) / s);
    return Rect.fromPoints(toPage(Offset.zero), toPage(Offset(_viewSize.width, _viewSize.height)));
  }

  void scrollToPage(int index, {double? y}) {
    if (doc.pageCount == 0) return;
    _stopFling();
    final clamped = index.clamp(0, doc.pageCount - 1);
    doc.setActivePage(clamped);
    var pageTop = _fittedBase.offset.dy + clamped * _pitch;
    if (y != null) pageTop += y * _fittedBase.scale - _viewSize.height / (3 * _view.zoom);
    final next =
        PageZoom(_view.zoom, Offset(_view.pan.dx, -pageTop * _view.zoom + 8)).clamped(_viewSize, _totalFittedBounds);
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
    _velocity = VelocityTracker.withKind(PointerDeviceKind.touch);
    _gestureStart = _view;
    _focalStart = _lastFocal = _focal;
    _spanStart = _span;
  }

  void _down(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch || _claimed.contains(e.pointer)) return;
    if (_writing > 0 || e.radiusMajor > palmRadius) return; // the hand, not a scroll
    _stopFling();
    if (_touches.isEmpty) {
      _tapView = _view;
      _handFrom = e.localPosition;
      _panning = false;
    }
    _taps.down(e.pointer, e.localPosition, e.timeStamp);
    _touches[e.pointer] = e.localPosition;
    if (_selPage != null) return; // a third finger on a held selection changes nothing
    _rebaseline();
    _velocity.addPosition(e.timeStamp, _focal);
    _maybeHoldSelection();
  }

  void _move(PointerMoveEvent e) {
    if (!_touches.containsKey(e.pointer)) return;
    _touches[e.pointer] = e.localPosition;
    _taps.move(e.pointer, e.localPosition);
    if (_selPage != null) {
      if (!_taps.candidate) _moveSelectionByFingers();
      return;
    }
    // One finger scrolls only once it has moved past the touch slop, as in any iPad scroll
    // view, so a hand settling on the glass before the Pencil lands never shifts the pages.
    if (_pinching) {
      _panning = true;
    } else if (!_panning) {
      if ((e.localPosition - _handFrom).distance < kTouchSlop) return;
      _panning = true; // then catches up from where the finger landed, as UIScrollView does
    }
    final focal = _focal;
    final next = _pinching
        ? PageZoom.pinch(_gestureStart, _focalStart, focal,
            _spanStart > 0 && doc.activeController.prefs.pinchZoom ? _span / _spanStart : 1)
        : _view.panBy(focal - _lastFocal);
    _lastFocal = focal;
    _velocity.addPosition(e.timeStamp, focal);
    final v = next.clamped(_viewSize, _totalFittedBounds);
    if (v != _view) {
      setState(() => _view = v);
      _updateActivePageFromViewport();
    }
  }

  void _end(PointerEvent e) {
    _claimed.remove(e.pointer);
    if (_touches.remove(e.pointer) == null) return;
    FingerTap? tap;
    if (e is PointerUpEvent) {
      tap = _taps.up(e.pointer, e.timeStamp);
    } else {
      _taps.cancel(e.pointer);
    }
    if (_selPage != null) {
      // A two-finger tap on the selection is still Undo; a real move keeps the selection where
      // it was left. The other finger then does nothing until it lifts.
      _dropSelection(keep: tap == null);
      if (tap != null) unawaited(_fingerTap(tap));
      return;
    }
    if (tap != null) {
      unawaited(_fingerTap(tap));
    } else if (_touches.isEmpty) {
      final v = _view.snapped(_viewSize, _totalFittedBounds);
      setState(() => _view = v);
      _updateActivePageFromViewport();
      if (e is PointerUpEvent && !_taps.candidate) _startFling(_velocity.getVelocity());
    } else {
      setState(_rebaseline);
    }
  }

  Future<void> _fingerTap(FingerTap tap) async {
    _stopFling();
    setState(() => _view = _tapView); // a tap never scrolls, even by a point or two
    final c = activeC;
    c.closeOptions();
    final String note;
    switch (tap) {
      case FingerTap.undo:
        note = c.undoNote;
        if (c.canUndo) await c.undo();
      case FingerTap.redo:
        note = c.redoNote;
        if (c.canRedo) await c.redo();
    }
    _tapNoteTimer?.cancel();
    _tapNote.value = note;
    _tapNoteTimer = Timer(const Duration(milliseconds: 900), () => _tapNote.value = null);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      final fitSize = Size(math.max(100, size.width - (size.width >= 700 ? 32 : 0)), size.height);
      final base = PageTransform.fit(fitSize);
      _fittedBase = PageTransform(base.scale, Offset((size.width - Tokens.pageWidth * base.scale) / 2, 12));
      _viewSize = size;
      final pageW = Tokens.pageWidth * _fittedBase.scale;
      final pageH = Tokens.pageHeight * _fittedBase.scale;
      const addRoom = 88.0;
      final totalH = doc.pageCount * pageH + math.max(0, doc.pageCount - 1) * Tokens.pageGap + addRoom;
      _totalFittedBounds = Rect.fromLTWH(_fittedBase.offset.dx, _fittedBase.offset.dy, pageW, totalH);
      final lastBottom = _fittedBase.offset.dy + doc.pageCount * _pitch - Tokens.pageGap;

      return Container(
        color: Tokens.canvasBackdrop.resolveFrom(context),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _end,
          onPointerCancel: _end,
          child: ClipRect(
            child: Stack(fit: StackFit.expand, children: [
              // The pages' stack is as tall as all the pages, not the screen: a box only takes
              // touches inside its own size, so a screen-sized stack left every page below the
              // first screenful deaf to the pen (page 2 on the iPad, 15 Dec).
              Positioned(
                left: 0,
                top: 0,
                width: size.width,
                height: math.max(size.height, lastBottom + 16 + 56 + addRoom),
                child: Transform(
                  transform: _view.matrix,
                  child: Stack(clipBehavior: Clip.none, children: [
                    for (var i = 0; i < doc.pageCount; i++)
                      if (_visible(i, pageH, size))
                        Positioned(
                          key: ValueKey(doc.pages[i]),
                          left: _fittedBase.offset.dx,
                          top: _fittedBase.offset.dy + i * _pitch,
                          width: pageW,
                          height: pageH,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(boxShadow: [
                              BoxShadow(color: Color(0x18000000), blurRadius: 16, offset: Offset(0, 4)),
                            ]),
                            child: _PageCanvas(
                              controller: doc.pages[i],
                              embedded: _Embedding(
                                optionsOwner: activeC,
                                claim: _claimed.add,
                                onWriting: (on) {
                                  _writing = math.max(0, _writing + (on ? 1 : -1));
                                  if (on) _pencilDown();
                                },
                                onActivate: () => doc.setActivePage(i),
                                zoom: _view.zoom,
                              ),
                            ),
                          ),
                        ),
                    if (widget.onAddPage != null)
                      Positioned(
                        left: _fittedBase.offset.dx,
                        top: lastBottom + 16,
                        width: pageW,
                        height: 56,
                        child: Center(
                          child: CupertinoButton(
                            onPressed: () => unawaited(widget.onAddPage!()),
                            child: const Text('Add page'),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
              Positioned(
                top: Tokens.gap,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: ValueListenableBuilder<String?>(
                    valueListenable: _tapNote,
                    builder: (context, note, _) => Center(child: _TapNote(note)),
                  ),
                ),
              ),
              Positioned(
                top: Tokens.gap,
                left: Tokens.gap,
                child: _ZoomBadge(
                  zoom: _view.zoom,
                  pinching: _pinching,
                  onReset: () {
                    _stopFling();
                    setState(() => _view = PageZoom.fit);
                  },
                ),
              ),
            ]),
          ),
        ),
      );
    });
  }

  bool _visible(int i, double pageH, Size size) {
    final top = _fittedBase.offset.dy + i * _pitch;
    final screenTop = top * _view.zoom + _view.pan.dy;
    final screenBottom = (top + pageH) * _view.zoom + _view.pan.dy;
    return !(screenBottom < -pageH || screenTop > size.height + pageH);
  }
}
