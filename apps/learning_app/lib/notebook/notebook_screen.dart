import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart' show FrictionSimulation;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:universal_ink/universal_ink.dart';

import '../ai_writing/ai_stage_layer.dart';
import '../clarify/clarify.dart';
import '../clarify/clarify_sheet.dart';
import '../design/tokens.dart';
import '../g0/bakeoff_probe.dart';
import 'notebook_controller.dart';
import 'eraser.dart';
import 'page_nav.dart';
import 'page_painters.dart';
import 'pencil_input.dart';
import 'page_zoom.dart';
import 'tutor_caption.dart';
import '../tutor_session/tutor_session.dart';

/// The notebook page. Layout and controls follow docs/design/notebook-screen.md.
class NotebookScreen extends StatefulWidget {
  const NotebookScreen({super.key, required this.controller, required this.title, this.tutor, this.pages});

  final NotebookController controller;
  final String title;

  /// Page number and moves between pages, or null for a single page.
  final PageNav? pages;

  /// The tutor for this page, or null when it is not set up on this device
  /// (no server, invite or signed content pack): Mark then says it is offline.
  final TutorSession? tutor;

  @override
  State<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends State<NotebookScreen> {
  NotebookController get c => widget.controller;
  TutorSession? get tutor => widget.tutor;
  TutorPhase _phase = TutorPhase.idle;
  bool _sheetOpen = false;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    tutor?.addListener(_tutorChanged);
    BakeoffProbe.instance.start();
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    tutor?.removeListener(_tutorChanged);
    super.dispose();
  }

  void _changed() => setState(() {});

  void _tutorChanged() {
    setState(() {});
    final form = tutor?.clarify;
    if (form != null && !_sheetOpen) unawaited(_showClarify(form));
  }

  Future<void> _showClarify(ClarifyForm form) async {
    final t = tutor!;
    _sheetOpen = true;
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => ClarifySheet(
        form: form,
        prompt: t.clarifyPrompt,
        onSend: (answers) {
          Navigator.pop(ctx);
          unawaited(t.sendClarify(answers));
        },
        onCancel: () {
          Navigator.pop(ctx);
          t.cancelClarify();
        },
      ),
    );
    _sheetOpen = false;
    if (identical(t.clarify, form)) t.cancelClarify(); // dismissed by a tap outside
  }

  Future<void> _typeReply() async {
    final t = tutor;
    if (t == null) return;
    final field = TextEditingController();
    final text = await showCupertinoDialog<String>(
      context: context,
      builder: (d) => CupertinoAlertDialog(
        title: const Text('Your Reply'),
        content: Padding(
          padding: const EdgeInsets.only(top: Tokens.gap),
          child: CupertinoTextField(controller: field, maxLength: 500, autofocus: true),
        ),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(d, field.text),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    field.dispose();
    if (text != null && text.trim().isNotEmpty) await t.reply(text);
  }

  void _mark() {
    final t = tutor;
    if (t != null) {
      unawaited(t.mark());
      return;
    }
    // No tutor on this device: Mark shows the labelled line objects a Mark
    // turn would send, and says plainly that the tutor is offline instead of
    // pretending to answer.
    if (!c.showLines) c.toggleLines();
    setState(() => _phase = TutorPhase.unavailable);
  }

  Future<void> _more() async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              c.fingerDraws = !c.fingerDraws;
              Navigator.pop(ctx);
              setState(() {});
            },
            child: Text(c.fingerDraws ? 'Stop Drawing with Finger' : 'Draw with Finger'),
          ),
          CupertinoActionSheetAction(
            onPressed: () {
              c.toggleLines();
              Navigator.pop(ctx);
            },
            child: Text(c.showLines ? 'Hide Line Labels' : 'Show Line Labels'),
          ),
          if (BakeoffProbe.enabled)
            CupertinoActionSheetAction(
              onPressed: () async {
                Navigator.pop(ctx);
                final f = await BakeoffProbe.instance.save(device: 'iPad Air 5', note: 'G0 Flutter run');
                if (mounted) {
                  await showCupertinoDialog<void>(
                    context: context,
                    builder: (d) => CupertinoAlertDialog(
                      title: const Text('G0 Results Saved'),
                      content: Text(f.uri.pathSegments.last),
                      actions: [CupertinoDialogAction(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
                    ),
                  );
                }
              },
              child: const Text('Save G0 Results'),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Reduce Motion: groups appear at once, with their captions.
    tutor?.player.reducedMotion = MediaQuery.disableAnimationsOf(context);
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _Toolbar(title: widget.title, controller: c, onMark: _mark, onMore: _more),
            if (tutor == null)
              TutorCaption(
                phase: _phase,
                onStop: () => setState(() => _phase = TutorPhase.idle),
              )
            else
              TutorCaption(
                phase: tutor!.phase,
                message: tutor!.message,
                onStop: tutor!.stop,
                onTypeReply: tutor!.canTypeReply ? _typeReply : null,
                onNotWhatIWrote: tutor!.correctableLabel != null ? tutor!.notWhatIWrote : null,
              ),
            if (c.recoveredTornBytes > 0)
              const _Notice('The last change before the app closed was incomplete and was not kept.'),
            if (c.quarantinedOps > 0)
              const _Notice('Some recent changes on this page could not be restored. '
                  'They have been set aside, and the rest of your page is here.'),
            Expanded(
              child: Stack(children: [
                Positioned.fill(child: _PageCanvas(controller: c)),
                if (widget.pages != null)
                  Positioned(
                    bottom: Tokens.gap,
                    left: 0,
                    right: 0,
                    child: Center(child: PageNavBar(nav: widget.pages!)),
                  ),
                if (c.optionsFor != null)
                  Positioned(top: Tokens.gap, left: 0, right: 0, child: Center(child: ToolOptions(controller: c))),
              ]),
            ),
            if (BakeoffProbe.enabled) _ProbeFooter(),
          ],
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(Tokens.gap),
        child: Text(text, style: CupertinoTheme.of(context).textTheme.textStyle),
      );
}

class _ProbeFooter extends StatefulWidget {
  @override
  State<_ProbeFooter> createState() => _ProbeFooterState();
}

class _ProbeFooterState extends State<_ProbeFooter> {
  @override
  Widget build(BuildContext context) {
    // Refreshes once a second; cheap text only, so it does not distort the frame timings much.
    Future<void>.delayed(const Duration(seconds: 1), () {
      if (mounted) setState(() {});
    });
    return Padding(
      padding: const EdgeInsets.all(Tokens.gap),
      child: Text('G0 · ${BakeoffProbe.instance.liveSummary()}',
          style: CupertinoTheme.of(context).textTheme.tabLabelTextStyle),
    );
  }
}

/// Toolbar: leading back and title; centre tools, undo and redo; trailing Hint, Ask and the
/// single prominent Mark. Below 700 points wide the tools move to a second row; nothing is removed.
class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.title, required this.controller, required this.onMark, required this.onMore});

  final String title;
  final NotebookController controller;
  final VoidCallback onMark;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final textStyle = CupertinoTheme.of(context).textTheme.navTitleTextStyle;

    final leading = Row(mainAxisSize: MainAxisSize.min, children: [
      _IconButton(icon: CupertinoIcons.back, label: 'Notebooks', onPressed: () => Navigator.maybePop(context)),
      Flexible(child: Text(title, style: textStyle, overflow: TextOverflow.ellipsis)),
    ]);

    final tools = Row(mainAxisSize: MainAxisSize.min, children: [
      _IconButton(
          glyph: _PenGlyph(color: strokeColor(Tokens.penColorHex[c.penColor])),
          label: 'Pen, ${Tokens.penColorNames[c.penColor]}, ${Tokens.sizeNames[c.penSize]}',
          selected: c.tool == Tool.pen,
          onPressed: () => c.tapTool(Tool.pen)),
      _IconButton(
          glyph: const _EraserGlyph(),
          label: 'Eraser',
          selected: c.tool == Tool.eraser,
          onPressed: () => c.tapTool(Tool.eraser)),
      _IconButton(
          icon: CupertinoIcons.crop,
          label: 'Select Question',
          selected: c.tool == Tool.selectQuestion,
          onPressed: () => c.tapTool(Tool.selectQuestion)),
      const SizedBox(width: Tokens.gapL),
      _IconButton(icon: CupertinoIcons.arrow_uturn_left, label: 'Undo', onPressed: c.canUndo ? c.undo : null),
      _IconButton(icon: CupertinoIcons.arrow_uturn_right, label: 'Redo', onPressed: c.canRedo ? c.redo : null),
    ]);

    final actions = Row(mainAxisSize: MainAxisSize.min, children: [
      _TextButton(label: 'Hint', onPressed: onMark),
      _TextButton(label: 'Ask', onPressed: onMark),
      const SizedBox(width: Tokens.gap),
      _MarkButton(onPressed: onMark),
      _IconButton(icon: CupertinoIcons.ellipsis_circle, label: 'More', onPressed: onMore),
    ]);

    return Container(
      color: CupertinoColors.systemBackground.resolveFrom(context),
      padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
      child: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth >= 700) {
          return Row(children: [
            Expanded(child: leading),
            tools,
            Expanded(child: Align(alignment: Alignment.centerRight, child: actions)),
          ]);
        }
        return Column(children: [
          Row(children: [Expanded(child: leading), _MarkButton(onPressed: onMark)]),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              tools,
              const SizedBox(width: Tokens.gapL),
              _TextButton(label: 'Hint', onPressed: onMark),
              _TextButton(label: 'Ask', onPressed: onMark),
              _IconButton(icon: CupertinoIcons.ellipsis_circle, label: 'More', onPressed: onMore),
            ]),
          ),
        ]);
      }),
    );
  }
}

class _IconButton extends StatelessWidget {
  const _IconButton({this.icon, this.glyph, required this.label, this.onPressed, this.selected = false})
      : assert(icon != null || glyph != null);

  final IconData? icon;
  final Widget? glyph; // for symbols the bundled icon fonts lack, such as an eraser
  final String label; // read by VoiceOver; HIG: every icon only control has a text label
  final VoidCallback? onPressed;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final fill = CupertinoColors.tertiarySystemFill.resolveFrom(context);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: CupertinoButton(
        minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        child: Container(
          width: Tokens.minTarget,
          height: Tokens.minTarget,
          decoration: BoxDecoration(color: selected ? fill : null, borderRadius: BorderRadius.circular(10)),
          // Monochrome symbols; indigo is kept for the tutor (toolbars.md).
          child: IconTheme(
            data: IconThemeData(
                size: 24,
                color: onPressed == null
                    ? CupertinoColors.tertiaryLabel.resolveFrom(context)
                    : CupertinoColors.label.resolveFrom(context)),
            child: glyph ?? Icon(icon),
          ),
        ),
      ),
    );
  }
}

class _TextButton extends StatelessWidget {
  const _TextButton({required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => CupertinoButton(
        minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        onPressed: onPressed,
        child: Text(label, style: TextStyle(color: CupertinoColors.label.resolveFrom(context))),
      );
}

/// The one prominent action, tinted with the tutor colour, at the trailing end.
class _MarkButton extends StatelessWidget {
  const _MarkButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: CupertinoButton(
          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
          padding: const EdgeInsets.symmetric(horizontal: 20),
          color: Tokens.tutorAccent.resolveFrom(context),
          borderRadius: BorderRadius.circular(22),
          onPressed: onPressed,
          child: Text('Mark',
              style: TextStyle(fontWeight: FontWeight.w600, color: Tokens.onTutorAccent.resolveFrom(context))),
        ),
      );
}

/// The page. Apple Pencil marks the moment it touches; a finger does nothing here
/// unless "Draw with Finger" is on (zoom and scroll arrive with G1).
class _PageCanvas extends StatefulWidget {
  const _PageCanvas({required this.controller});
  final NotebookController controller;

  @override
  State<_PageCanvas> createState() => _PageCanvasState();
}

class _PageCanvasState extends State<_PageCanvas> with SingleTickerProviderStateMixin {
  final _live = LiveStroke();
  final Set<String> _pendingErase = {}; // whole-stroke mode
  Map<String, List<List<InkPoint>>> _partial = const {}; // partial mode preview
  final List<Offset> _erasePath = [];
  final ValueNotifier<Offset?> _eraserAt = ValueNotifier(null);
  int _eraseVersion = 0;
  Duration? _strokeStart;
  int? _pointer;
  Offset? _selStart, _selEnd;
  String _toolKind = 'stylus';

  // Full-rate Pencil samples from iOS (pencil_input.dart) for the stroke in progress.
  StreamSubscription<PencilEvent>? _pencilSub;
  final List<PencilSample> _native = [];
  List<PencilSample> _nativePredicted = const [];
  bool _nativeDone = true;
  Completer<void>? _nativeEnded;
  PageTransform? _t; // fitted page then the student's zoom and scroll: what input sees

  // Zoom and scroll by fingers (the Pencil always writes).
  PageZoom _view = PageZoom.fit;
  final Map<int, Offset> _touches = {};
  PageZoom _gestureStart = PageZoom.fit;
  Offset _focalStart = Offset.zero;
  double _spanStart = 0;
  Offset _lastFocal = Offset.zero;
  Size _viewSize = Size.zero;
  Rect _fittedPage = Rect.zero;

  /// A contact this wide (points) is a resting palm or the side of a hand, never a finger.
  static const double palmRadius = 35;

  bool get _pinching => _touches.length >= 2;

  // Momentum: after the fingers lift, the page keeps gliding and slows down, as in any iPad
  // scroll view. Any new touch or Pencil-down stops it.
  VelocityTracker _velocity = VelocityTracker.withKind(PointerDeviceKind.touch);
  late final Ticker _flingTicker = createTicker(_flingTick);
  FrictionSimulation? _flingX, _flingY;

  /// UIScrollView's normal deceleration rate, as a per-second drag coefficient.
  static const double _drag = 0.135;
  static const double _minFlingSpeed = 50; // points per second

  void _startFling(Velocity v) {
    final px = v.pixelsPerSecond;
    if (px.distance < _minFlingSpeed) return;
    _flingX = FrictionSimulation(_drag, _view.pan.dx, px.dx);
    _flingY = FrictionSimulation(_drag, _view.pan.dy, px.dy);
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
    final next = PageZoom(_view.zoom, Offset(fx.x(t), fy.x(t))).clamped(_viewSize, _fittedPage);
    final stuck = t > 0.05 && next == _view; // pinned at an edge, or stopped
    setState(() => _view = next);
    if ((fx.isDone(t) && fy.isDone(t)) || stuck) _stopFling();
  }

  /// A fresh velocity history: the focal point jumps when a finger is added or lifted.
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

  /// Fingers that do not draw scroll (one finger) or zoom and scroll (two). Returns true when
  /// the event was a navigation touch.
  bool _navDown(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch || _accepts(e)) return false;
    if (_pointer != null) return true; // the Pencil is writing: a touch now is the hand
    if (e.radiusMajor > palmRadius) return true;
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
    final v = next.clamped(_viewSize, _fittedPage);
    if (v != _view) setState(() => _view = v);
    return true;
  }

  bool _navEnd(PointerEvent e) {
    if (_touches.remove(e.pointer) == null) return false;
    if (_touches.isEmpty) {
      final v = _view.snapped(_viewSize, _fittedPage);
      setState(() => _view = v);
      if (e is PointerUpEvent) _startFling(_velocity.getVelocity());
    } else {
      setState(_rebaseline);
    }
    return true;
  }

  NotebookController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    if (PencilInput.hiResEnabled) _pencilSub = PencilInput.instance.events.listen(_onPencil);
  }

  @override
  void dispose() {
    _pencilSub?.cancel();
    _eraserAt.dispose();
    _flingTicker.dispose();
    super.dispose();
  }

  void _onPencil(PencilEvent e) {
    switch (e) {
      case PencilDoubleTap(:final action):
        c.pencilDoubleTap(action);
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
        if (_pointer != null && c.tool == Tool.pen && _toolKind == 'stylus') _showNative();
    }
  }

  /// Native samples for the current stroke in page units, or null when there are too few to
  /// be better than Flutter's own events (another platform, or the plugin is off).
  List<InkPoint>? _nativePoints(List<PencilSample> samples) {
    final t = _t, start = _strokeStart;
    final box = context.findRenderObject() as RenderBox?;
    if (t == null || start == null || box == null || !box.hasSize) return null;
    final startUs = start.inMicroseconds.toDouble();
    return [
      for (final s in samples)
        if (s.timeUs >= startUs - 4000)
          () {
            final p = t.toPage(box.globalToLocal(Offset(s.x, s.y)));
            return InkPoint(p.dx, p.dy, math.max(0, ((s.timeUs - startUs) / 1000).round()),
                pressure: s.force, tiltRad: s.tilt, azimuthRad: s.azimuth);
          }(),
    ];
  }

  void _showNative() {
    final pts = _nativePoints(_native);
    if (pts == null || pts.length < 2) return;
    _live.replace(pts, _nativePoints(_nativePredicted) ?? const []);
  }

  bool _accepts(PointerEvent e) =>
      e.kind == PointerDeviceKind.stylus ||
      e.kind == PointerDeviceKind.invertedStylus ||
      e.kind == PointerDeviceKind.mouse || // simulator and pointer testing
      (c.fingerDraws && e.kind == PointerDeviceKind.touch);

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
    return InkPoint(p.dx, p.dy, (e.timeStamp - _strokeStart!).inMilliseconds,
        pressure: pressure, tiltRad: tilt, azimuthRad: azimuth);
  }

  void _down(PointerDownEvent e, PageTransform t) {
    if (_navDown(e)) return;
    if (_pointer != null || !_accepts(e)) return;
    if (_touches.isNotEmpty) setState(_touches.clear); // a palm that landed first stops scrolling
    c.closeOptions();
    _pointer = e.pointer;
    _strokeStart = e.timeStamp;
    _toolKind = switch (e.kind) {
      PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => 'stylus',
      PointerDeviceKind.touch => 'finger',
      PointerDeviceKind.mouse => 'mouse',
      _ => 'unknown',
    };
    BakeoffProbe.instance.down(e);
    switch (c.tool) {
      case Tool.pen:
        _live.add(_point(e, t));
      case Tool.eraser:
        _erase(e, t);
      case Tool.selectQuestion:
        setState(() => _selStart = _selEnd = t.toPage(e.localPosition));
    }
  }

  void _move(PointerMoveEvent e, PageTransform t) {
    if (_navMove(e)) return;
    if (e.pointer != _pointer) return;
    BakeoffProbe.instance.move(e);
    switch (c.tool) {
      case Tool.pen:
        if (_toolKind == 'stylus' && !_nativeDone && _native.length >= 2) {
          _showNative(); // 240 Hz samples already cover this frame
        } else {
          _live.add(_point(e, t));
        }
      case Tool.eraser:
        _erase(e, t);
      case Tool.selectQuestion:
        setState(() => _selEnd = t.toPage(e.localPosition));
    }
  }

  Future<void> _up(PointerEvent e) async {
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    _pointer = null;
    BakeoffProbe.instance.up();
    switch (c.tool) {
      case Tool.pen:
        var points = _live.take();
        if (_toolKind == 'stylus' && _native.isNotEmpty) {
          // The native "ended" batch can land just after Flutter's pointer up.
          if (!_nativeDone) {
            final done = _nativeEnded ??= Completer<void>();
            await done.future.timeout(const Duration(milliseconds: 60), onTimeout: () {});
          }
          final hi = _nativePoints(_native);
          if (hi != null && hi.length >= points.length) points = hi;
          _native.clear();
        }
        await c.commitStroke(points, tool: _toolKind);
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
      case Tool.selectQuestion:
        final a = _selStart, b = _selEnd;
        setState(() => _selStart = _selEnd = null);
        if (a != null && b != null && (a - b).distance > 12) {
          double clampX(double v) => v.clamp(0.0, Tokens.pageWidth).toDouble();
          double clampY(double v) => v.clamp(0.0, Tokens.pageHeight).toDouble();
          await c.setQuestionRegion(Region(clampX(math.min(a.dx, b.dx)), clampY(math.min(a.dy, b.dy)),
              clampX(math.max(a.dx, b.dx)), clampY(math.max(a.dy, b.dy))));
        }
    }
  }

  void _cancel(PointerCancelEvent e) {
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    _pointer = null;
    _live.take(); // a cancelled touch leaves no ink
    _native.clear();
    _pendingErase.clear();
    _partial = const {};
    _erasePath.clear();
    _eraserAt.value = null;
    _eraseVersion++;
    setState(() => _selStart = _selEnd = null);
  }

  void _erase(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    _erasePath.add(p);
    _eraserAt.value = p;
    final r = c.eraserRadius;
    final seg = _erasePath.length < 2 ? [p] : _erasePath.sublist(_erasePath.length - 2);
    // Strokes the newest segment touches; only these can change this move.
    final touched = <String>[
      for (final s in c.page.strokes.values)
        if (s.layer == InkLayer.studentInk && PartialErase.touches(s.points, s.width, seg, r)) s.strokeId,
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
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      final fitted = PageTransform.fit(size);
      _viewSize = size;
      _fittedPage = fitted.pageRect();
      final t = _t = _view.compose(fitted);
      final selection = (_selStart != null && _selEnd != null)
          ? Region(math.min(_selStart!.dx, _selEnd!.dx), math.min(_selStart!.dy, _selEnd!.dy),
              math.max(_selStart!.dx, _selEnd!.dx), math.max(_selStart!.dy, _selEnd!.dy))
          : c.questionRegion;
      return Semantics(
        label: 'Notebook page. ${c.page.strokes.length} strokes. ${c.lines.liveLines().length} lines.',
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _down(e, t),
          onPointerMove: (e) => _move(e, t),
          onPointerUp: _up,
          onPointerCancel: _cancel,
          child: ClipRect(
            child: Stack(fit: StackFit.expand, children: [
              Transform(
                transform: _view.matrix,
                child: Stack(fit: StackFit.expand, children: [
                  RepaintBoundary(
                    child: CustomPaint(
                      painter: CommittedInkPainter(
                        page: c.page,
                        revision: c.revision,
                        paper: Tokens.paper(context),
                        rule: Tokens.rule(context),
                        pendingErase: _pendingErase,
                        partialPreview: _partial,
                        eraseVersion: _eraseVersion,
                        lines: c.showLines ? c.markLines() : null,
                        region: selection,
                      ),
                    ),
                  ),
                  AiStageLayer(stage: c.stage),
                  RepaintBoundary(
                      child: CustomPaint(
                          painter: LiveStrokePainter(_live, strokeColor(Tokens.penColorHex[c.penColor]),
                              width: Tokens.penWidths[c.penSize]))),
                  if (c.tool == Tool.eraser)
                    IgnorePointer(
                        child: CustomPaint(
                            painter: EraserCursorPainter(
                                _eraserAt, c.eraserRadius, CupertinoColors.secondaryLabel.resolveFrom(context)))),
                ]),
              ),
              // Shown while pinching and whenever the page is not at 100%; tap it to go back.
              if (_pinching || _view.zoom != 1)
                Positioned(
                  top: Tokens.gap,
                  right: Tokens.gap,
                  child: _ZoomBadge(
                    zoom: _view.zoom,
                    onReset: _pinching
                        ? null
                        : () {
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
}

/// The zoom level while pinching, so the student knows when the page is back at 100%.
class _ZoomBadge extends StatelessWidget {
  const _ZoomBadge({required this.zoom, this.onReset});
  final double zoom;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) => Semantics(
        button: onReset != null,
        label: 'Zoom ${(zoom * 100).round()} percent${onReset != null ? '. Double tap to fit the page' : ''}',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onReset,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: Tokens.minTarget, minHeight: Tokens.minTarget),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 8, offset: Offset(0, 2))],
                ),
                child: ExcludeSemantics(
                  child: Text('${(zoom * 100).round()}%',
                      style: TextStyle(color: CupertinoColors.label.resolveFrom(context))),
                ),
              ),
            ),
          ),
        ),
      );
}

/// A simple eraser symbol drawn in the current icon colour (CupertinoIcons has none).
class _EraserGlyph extends StatelessWidget {
  const _EraserGlyph();

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return CustomPaint(
        size: Size.square(theme.size ?? 24), painter: _EraserPainter(theme.color ?? const Color(0xFF000000)));
  }
}

class _EraserPainter extends CustomPainter {
  _EraserPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * s
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(12 * s, 11 * s);
    canvas.rotate(-math.pi / 4);
    final body = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 16 * s, height: 8 * s), Radius.circular(2 * s));
    canvas.drawRRect(body, paint);
    canvas.drawLine(Offset(-2 * s, -4 * s), Offset(-2 * s, 4 * s), paint);
    canvas.restore();
    canvas.drawLine(Offset(4 * s, 21 * s), Offset(20 * s, 21 * s), paint);
  }

  @override
  bool shouldRepaint(_EraserPainter old) => old.color != color;
}

/// The pen symbol with a dot in the current ink colour, so the colour shows without opening
/// the options.
class _PenGlyph extends StatelessWidget {
  const _PenGlyph({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 24,
      child: Stack(clipBehavior: Clip.none, children: [
        const Icon(CupertinoIcons.pencil),
        Positioned(
          right: -3,
          bottom: -3,
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: CupertinoColors.systemBackground.resolveFrom(context), width: 1.5),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Options for the active pen or eraser, opened by tapping it again. Three colours and three
/// sizes for the pen; mode and three sizes for the eraser. Every choice is a 44 point target
/// and is named for VoiceOver.
class ToolOptions extends StatelessWidget {
  const ToolOptions({super.key, required this.controller});
  final NotebookController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final label = CupertinoColors.label.resolveFrom(context);
    final selectedRing = CupertinoColors.systemBlue.resolveFrom(context);

    Widget choice({required String name, required bool selected, required VoidCallback onTap, required Widget child}) =>
        Semantics(
          button: true,
          selected: selected,
          label: name,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: SizedBox.square(
              dimension: Tokens.minTarget,
              child: Center(
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: selected ? selectedRing : const Color(0x00000000), width: 2),
                  ),
                  child: Center(child: ExcludeSemantics(child: child)),
                ),
              ),
            ),
          ),
        );

    Widget sizeDots(int selected, void Function(int) set, {required List<double> diameters, Color? fill}) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              choice(
                name: Tokens.sizeNames[i],
                selected: selected == i,
                onTap: () => set(i),
                child: Container(
                  width: diameters[i],
                  height: diameters[i],
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: fill,
                    border: fill == null ? Border.all(color: label, width: 1.5) : null,
                  ),
                ),
              ),
          ],
        );

    final List<Widget> rows;
    if (c.optionsFor == Tool.pen) {
      rows = [
        Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < Tokens.penColorHex.length; i++)
            choice(
              name: Tokens.penColorNames[i],
              selected: c.penColor == i,
              onTap: () => c.setPenColor(i),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(shape: BoxShape.circle, color: strokeColor(Tokens.penColorHex[i])),
              ),
            ),
          const SizedBox(width: Tokens.gap),
          sizeDots(c.penSize, c.setPenSize,
              diameters: [for (final w in Tokens.penWidths) w * 2.4],
              fill: strokeColor(Tokens.penColorHex[c.penColor])),
        ]),
      ];
    } else {
      rows = [
        CupertinoSlidingSegmentedControl<EraserMode>(
          groupValue: c.eraserMode,
          onValueChanged: (m) {
            if (m != null) c.setEraserMode(m);
          },
          children: const {
            EraserMode.partial: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Part of stroke')),
            EraserMode.whole: Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Whole stroke')),
          },
        ),
        const SizedBox(height: Tokens.gap),
        sizeDots(c.eraserSize, c.setEraserSize, diameters: const [8, 14, 22]),
      ];
    }

    return Container(
      padding: const EdgeInsets.all(Tokens.gap),
      decoration: BoxDecoration(
        color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 4))],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: rows),
    );
  }
}
