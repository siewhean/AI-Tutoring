import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:universal_ink/universal_ink.dart';

import '../ai_writing/ai_stage_layer.dart';
import '../clarify/clarify.dart';
import '../clarify/clarify_sheet.dart';
import '../design/tokens.dart';
import '../g0/bakeoff_probe.dart';
import '../learning_progress/review_bank.dart';
import '../learning_progress/review_queue.dart';
import '../learning_progress/review_screen.dart';
import 'notebook_controller.dart';
import 'page_painters.dart';
import 'tutor_caption.dart';
import '../tutor_session/tutor_session.dart';

/// The notebook page. Layout and controls follow docs/design/notebook-screen.md.
class NotebookScreen extends StatefulWidget {
  const NotebookScreen({
    super.key,
    required this.controller,
    required this.title,
    this.tutor,
    this.reviewQueue,
    this.reviewBank,
  });

  final NotebookController controller;
  final String title;

  /// The tutor for this page, or null when it is not set up on this device
  /// (no server, invite or signed content pack): Mark then says it is offline.
  final TutorSession? tutor;
  final ReviewQueueController? reviewQueue;
  final ReviewBank? reviewBank;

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

  void _hint() {
    final t = tutor;
    if (t != null) {
      unawaited(t.hint());
      return;
    }
    setState(() => _phase = TutorPhase.unavailable);
  }

  Future<void> _ask() async {
    final t = tutor;
    if (t == null) {
      setState(() => _phase = TutorPhase.unavailable);
      return;
    }
    final field = TextEditingController();
    final text = await showCupertinoDialog<String>(
      context: context,
      builder: (d) => CupertinoAlertDialog(
        title: const Text('Ask the Tutor'),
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
    if (text != null && text.trim().isNotEmpty) await t.ask(text);
  }

  Future<void> _openReview() async {
    final queue = widget.reviewQueue;
    final bank = widget.reviewBank;
    if (queue == null || bank == null) return;
    await Navigator.of(context).push(CupertinoPageRoute<void>(
      builder: (_) => ReviewScreen(
        controller: queue,
        bank: bank,
        onStartReview: (eq, prompt) {
          tutor?.startReviewItem(equation: eq, prompt: prompt);
        },
      ),
    ));
  }

  Future<void> _more() async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        actions: [
          if (widget.reviewQueue != null && widget.reviewBank != null)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_openReview());
              },
              child: Text(widget.reviewQueue!.due.isEmpty
                  ? 'Review'
                  : 'Review (${widget.reviewQueue!.due.length} due)'),
            ),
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
          CupertinoActionSheetAction(
            onPressed: () {
              c.toggleTutorInk();
              Navigator.pop(ctx);
            },
            child: Text(c.showTutorInk ? 'Hide Tutor Ink' : 'Show Tutor Ink'),
          ),
          if (tutor?.datasetRecorder != null)
            CupertinoActionSheetAction(
              onPressed: () async {
                final rec = tutor!.datasetRecorder!;
                await rec.setEnabled(!rec.enabled);
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) setState(() {});
              },
              child: Text(
                tutor!.datasetRecorder!.enabled
                    ? 'Stop Recording OCR Samples (${tutor!.datasetRecorder!.sampleCount})'
                    : 'Record OCR Samples (${tutor!.datasetRecorder!.sampleCount})',
              ),
            ),
          if (tutor?.datasetRecorder != null && tutor!.datasetRecorder!.sampleCount > 0)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () async {
                await tutor!.datasetRecorder!.clearAll();
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) setState(() {});
              },
              child: const Text('Clear Recorded OCR Samples'),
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
    final active = tutor != null &&
        (tutor!.phase == TutorPhase.reading || tutor!.phase == TutorPhase.checking || tutor!.phase == TutorPhase.speaking);
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _Toolbar(
              title: widget.title,
              controller: c,
              onMark: _mark,
              onHint: _hint,
              onAsk: () => unawaited(_ask()),
              tutorActive: active,
              onStop: tutor?.stop ?? () => setState(() => _phase = TutorPhase.idle),
              onMore: _more,
            ),
            if (tutor == null)
              TutorCaption(
                phase: _phase,
                onStop: () => setState(() => _phase = TutorPhase.idle),
              )
            else
              TutorCaption(
                phase: tutor!.phase,
                detail: tutor!.detail,
                message: tutor!.message,
                onStop: tutor!.stop,
                onTypeReply: tutor!.canTypeReply ? _typeReply : null,
                onNotWhatIWrote: tutor!.correctableLabel != null ? tutor!.notWhatIWrote : null,
                onSolveTransfer: tutor!.pendingTransfer != null ? () => unawaited(tutor!.focusTransferItem()) : null,
                onToggleTutorInk: c.hasTutorInk ? c.toggleTutorInk : null,
                tutorInkHidden: !c.showTutorInk,
              ),
            if (c.recoveredTornBytes > 0)
              const _Notice('The last change before the app closed was incomplete and was not kept.'),
            if (c.quarantinedOps > 0)
              const _Notice('Some recent changes on this page could not be restored. '
                  'They have been set aside, and the rest of your page is here.'),
            Expanded(child: _PageCanvas(controller: c)),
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
  const _Toolbar({
    required this.title,
    required this.controller,
    required this.onMark,
    required this.onHint,
    required this.onAsk,
    required this.tutorActive,
    required this.onStop,
    required this.onMore,
  });

  final String title;
  final NotebookController controller;
  final VoidCallback onMark;
  final VoidCallback onHint;
  final VoidCallback onAsk;
  final bool tutorActive;
  final VoidCallback onStop;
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
      _IconButton(icon: CupertinoIcons.pencil, label: 'Pen', selected: c.tool == Tool.pen, onPressed: () => c.setTool(Tool.pen)),
      _IconButton(glyph: const _EraserGlyph(), label: 'Eraser', selected: c.tool == Tool.eraser, onPressed: () => c.setTool(Tool.eraser)),
      _IconButton(
          icon: CupertinoIcons.crop,
          label: 'Select Question',
          selected: c.tool == Tool.selectQuestion,
          onPressed: () => c.setTool(Tool.selectQuestion)),
      const SizedBox(width: Tokens.gapL),
      _IconButton(icon: CupertinoIcons.arrow_uturn_left, label: 'Undo', onPressed: c.canUndo ? c.undo : null),
      _IconButton(icon: CupertinoIcons.arrow_uturn_right, label: 'Redo', onPressed: c.canRedo ? c.redo : null),
    ]);

    final actions = Row(mainAxisSize: MainAxisSize.min, children: [
      _TextButton(label: 'Hint', onPressed: onHint),
      _TextButton(label: 'Ask', onPressed: onAsk),
      const SizedBox(width: Tokens.gap),
      _MarkButton(active: tutorActive, onPressed: tutorActive ? onStop : onMark),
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
          Row(children: [
            Expanded(child: leading),
            _MarkButton(active: tutorActive, onPressed: tutorActive ? onStop : onMark),
          ]),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              tools,
              const SizedBox(width: Tokens.gapL),
              _TextButton(label: 'Hint', onPressed: onHint),
              _TextButton(label: 'Ask', onPressed: onAsk),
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
/// Switches to Stop while the tutor is active.
class _MarkButton extends StatelessWidget {
  const _MarkButton({required this.active, required this.onPressed});
  final bool active;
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
          child: Text(active ? 'Stop' : 'Mark',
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

class _PageCanvasState extends State<_PageCanvas> {
  final _live = LiveStroke();
  final Set<String> _pendingErase = {};
  int _eraseVersion = 0;
  Duration? _strokeStart;
  int? _pointer;
  Offset? _selStart, _selEnd;
  String _toolKind = 'stylus';

  NotebookController get c => widget.controller;

  bool _accepts(PointerEvent e) =>
      e.kind == PointerDeviceKind.stylus ||
      e.kind == PointerDeviceKind.invertedStylus ||
      e.kind == PointerDeviceKind.mouse || // simulator and pointer testing
      (c.fingerDraws && e.kind == PointerDeviceKind.touch);

  InkPoint _point(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    final hasPressure = e.pressureMax > e.pressureMin;
    final double? pressure =
        hasPressure ? ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin)).clamp(0.0, 1.0).toDouble() : null;
    final double? tilt = e.kind == PointerDeviceKind.stylus ? e.tilt.clamp(0.0, 1.571).toDouble() : null;
    final double? azimuth =
        e.kind == PointerDeviceKind.stylus ? ((e.orientation + 2 * math.pi) % (2 * math.pi)).clamp(0.0, 6.284).toDouble() : null;
    return InkPoint(p.dx, p.dy, (e.timeStamp - _strokeStart!).inMilliseconds,
        pressure: pressure, tiltRad: tilt, azimuthRad: azimuth);
  }

  void _down(PointerDownEvent e, PageTransform t) {
    if (_pointer != null || !_accepts(e)) return;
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
    if (e.pointer != _pointer) return;
    BakeoffProbe.instance.move(e);
    switch (c.tool) {
      case Tool.pen:
        _live.add(_point(e, t));
      case Tool.eraser:
        _erase(e, t);
      case Tool.selectQuestion:
        setState(() => _selEnd = t.toPage(e.localPosition));
    }
  }

  Future<void> _up(PointerEvent e) async {
    if (e.pointer != _pointer) return;
    _pointer = null;
    BakeoffProbe.instance.up();
    switch (c.tool) {
      case Tool.pen:
        await c.commitStroke(_live.take(), tool: _toolKind);
      case Tool.eraser:
        final ids = Set.of(_pendingErase);
        _pendingErase.clear();
        _eraseVersion++;
        await c.eraseStrokes(ids);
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
    if (e.pointer != _pointer) return;
    _pointer = null;
    _live.take(); // a cancelled touch leaves no ink
    _pendingErase.clear();
    _eraseVersion++;
    setState(() => _selStart = _selEnd = null);
  }

  void _erase(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    final hits = c.hitTest(p.dx, p.dy, radius: 10);
    if (hits.any((h) => !_pendingErase.contains(h))) {
      setState(() {
        _pendingErase.addAll(hits);
        _eraseVersion++;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      final t = PageTransform.fit(size);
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
          child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: CommittedInkPainter(
                  page: c.page,
                  revision: c.revision,
                  paper: Tokens.paper(context),
                  rule: Tokens.rule(context),
                  pendingErase: _pendingErase,
                  eraseVersion: _eraseVersion,
                  lines: c.showLines ? c.markLines() : null,
                  region: selection,
                  showTutorInk: c.showTutorInk,
                ),
              ),
            ),
            if (c.showTutorInk) AiStageLayer(stage: c.stage),
            RepaintBoundary(child: CustomPaint(painter: LiveStrokePainter(_live, Tokens.studentInk))),
          ]),
        ),
      );
    });
  }
}


/// A simple eraser symbol drawn in the current icon colour (CupertinoIcons has none).
class _EraserGlyph extends StatelessWidget {
  const _EraserGlyph();

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return CustomPaint(size: Size.square(theme.size ?? 24), painter: _EraserPainter(theme.color ?? const Color(0xFF000000)));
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
    final body = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 16 * s, height: 8 * s), Radius.circular(2 * s));
    canvas.drawRRect(body, paint);
    canvas.drawLine(Offset(-2 * s, -4 * s), Offset(-2 * s, 4 * s), paint);
    canvas.restore();
    canvas.drawLine(Offset(4 * s, 21 * s), Offset(20 * s, 21 * s), paint);
  }

  @override
  bool shouldRepaint(_EraserPainter old) => old.color != color;
}
