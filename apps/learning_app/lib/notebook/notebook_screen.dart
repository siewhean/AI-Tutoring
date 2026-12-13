import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';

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
import '../learning_progress/review_bank.dart';
import '../learning_progress/review_queue.dart';
import '../learning_progress/review_screen.dart';
import '../pdf/pdf_crop_sheet.dart';
import '../pdf/pdf_importer.dart';
import 'notebook_controller.dart';
import 'eraser.dart';
import 'finger_taps.dart';
import 'highlighter.dart';
import 'shape_snap.dart';
import 'lasso.dart';
import 'page_nav.dart';
import 'page_painters.dart';
import 'pencil_input.dart';
import 'page_zoom.dart';
import 'tutor_caption.dart';
import '../tutor_session/tutor_session.dart';
import '../tutor_session/tutor_setup.dart';

/// The notebook page. Layout and controls follow docs/design/notebook-screen.md.
class NotebookScreen extends StatefulWidget {
  const NotebookScreen({
    super.key,
    required this.controller,
    required this.title,
    this.tutor,
    this.reviewQueue,
    this.reviewBank,
    this.pages,
    this.pdfImporter,
  });

  final NotebookController controller;
  final String title;

  /// Page number and moves between pages, or null for a single page.
  final PageNav? pages;

  /// The tutor for this page, or null when it is not set up on this device
  /// (no server, invite or signed content pack): Mark then says it is offline.
  final TutorSession? tutor;
  final ReviewQueueController? reviewQueue;
  final ReviewBank? reviewBank;
  final PdfImporter? pdfImporter;

  @override
  State<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends State<NotebookScreen> {
  final Map<Tool, LayerLink> _toolLinks = {for (final t in Tool.values) t: LayerLink()};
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

  Future<void> _enterInviteCode() async {
    final t = tutor;
    if (t == null || !t.canRedeemInvite) return;
    final field = TextEditingController();
    String? error;
    var submitting = false;
    await showCupertinoDialog<void>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setDialogState) => CupertinoAlertDialog(
          title: const Text('Tutor Access'),
          content: Padding(
            padding: const EdgeInsets.only(top: Tokens.gap),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t.isSignedIn
                      ? 'This iPad is connected. Enter a new invite code to replace it.'
                      : 'Enter your single-use reviewer invite code to connect the AI tutor.',
                ),
                const SizedBox(height: Tokens.gap),
                CupertinoTextField(
                  controller: field,
                  placeholder: 'Invite code',
                  autocorrect: false,
                  enableSuggestions: false,
                  autofocus: true,
                ),
                if (error != null) ...[
                  const SizedBox(height: Tokens.gap),
                  Text(
                    error!,
                    style: TextStyle(color: CupertinoColors.systemRed.resolveFrom(d), fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: submitting ? null : () => Navigator.pop(d),
              child: const Text('Cancel'),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: submitting
                  ? null
                  : () async {
                      setDialogState(() {
                        submitting = true;
                        error = null;
                      });
                      final msg = await t.submitInviteCode(field.text);
                      if (!d.mounted) return;
                      if (msg == null) {
                        Navigator.pop(d);
                      } else {
                        setDialogState(() {
                          submitting = false;
                          error = msg;
                        });
                      }
                    },
              child: const Text('Connect'),
            ),
          ],
        ),
      ),
    );
    field.dispose();
    if (mounted) setState(() {});
  }

  Future<void> _mark() async {
    final t = tutor;
    if (t != null) {
      if (TutorSetup.invite.isEmpty && t.needsInvite) {
        await _enterInviteCode();
        if (!t.isSignedIn) return;
      }
      unawaited(t.mark());
      return;
    }
    // No tutor on this device: Mark shows the labelled line objects a Mark
    // turn would send, and says plainly that the tutor is offline instead of
    // pretending to answer.
    if (!c.showLines) c.toggleLines();
    setState(() => _phase = TutorPhase.unavailable);
  }

  Future<void> _hint() async {
    final t = tutor;
    if (t != null) {
      if (TutorSetup.invite.isEmpty && t.needsInvite) {
        await _enterInviteCode();
        if (!t.isSignedIn) return;
      }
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
    if (TutorSetup.invite.isEmpty && t.needsInvite) {
      await _enterInviteCode();
      if (!t.isSignedIn || !mounted) return;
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

  Future<void> _importPdfWorksheet() async {
    final importer = widget.pdfImporter ?? (Platform.isIOS ? IosPdfImporter() : null);
    if (importer == null) return;
    PickedPdf? picked;
    try {
      picked = await importer.pickPdf();
      if (picked == null || !mounted) return;
      final selected = picked;
      final png = await showCupertinoModalPopup<Uint8List>(
        context: context,
        builder: (ctx) => PdfCropSheet(
          pdf: selected,
          importer: importer,
          onImport: (bytes) => Navigator.pop(ctx, bytes),
          onCancel: () => Navigator.pop(ctx),
        ),
      );
      if (png != null) {
        await c.setBackgroundPng(png);
      }
    } on PdfImportException catch (e) {
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (d) => CupertinoAlertDialog(
          title: const Text('PDF Could Not Be Opened'),
          content: Text(e.message),
          actions: [CupertinoDialogAction(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
        ),
      );
    } finally {
      if (picked != null) {
        await importer.cleanup(picked.path);
      }
    }
  }

  Future<void> _more() async {
    final importer = widget.pdfImporter ?? (Platform.isIOS ? IosPdfImporter() : null);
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
              child:
                  Text(widget.reviewQueue!.due.isEmpty ? 'Review' : 'Review (${widget.reviewQueue!.due.length} due)'),
            ),
          if (c.questionRegion != null)
            CupertinoActionSheetAction(
              onPressed: () async {
                Navigator.pop(ctx);
                await c.setQuestionRegion(null);
              },
              child: const Text('Clear Question Selection'),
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
          if (importer != null)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_importPdfWorksheet());
              },
              child: const Text('Import PDF Worksheet'),
            ),
          if (c.hasBackground)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () async {
                Navigator.pop(ctx);
                await c.clearBackground();
              },
              child: const Text('Remove Worksheet Background'),
            ),
          if (tutor != null && tutor!.canRedeemInvite)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_enterInviteCode());
              },
              child: Text(tutor!.isSignedIn ? 'Tutor Access (Connected)' : 'Enter Invite Code'),
            ),
          if (tutor != null && tutor!.hasSpeech)
            CupertinoActionSheetAction(
              onPressed: () {
                tutor!.toggleSpeech();
                Navigator.pop(ctx);
                setState(() {});
              },
              child: Text(tutor!.speechEnabled ? 'Mute Tutor Voice' : 'Unmute Tutor Voice'),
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
        (tutor!.phase == TutorPhase.reading ||
            tutor!.phase == TutorPhase.checking ||
            tutor!.phase == TutorPhase.speaking);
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
              links: _toolLinks,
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
                // Options hang just under their own tool button, never in the top centre.
                if (c.optionsFor != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    child: CompositedTransformFollower(
                      link: _toolLinks[c.optionsFor]!,
                      showWhenUnlinked: false,
                      targetAnchor: Alignment.bottomLeft,
                      offset: const Offset(-Tokens.gap, Tokens.gap),
                      child: ToolOptions(controller: c),
                    ),
                  ),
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

/// Toolbar: leading back, title, undo and redo; centre tools; trailing Hint, Ask and the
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
    required this.links,
  });

  /// The width kept empty at the top centre of the screen. iPadOS keeps that strip for its
  /// own multitasking control and cancels every second quick tap there (measured on iPad
  /// Air 5, 9 Dec: 10 fast taps undid 5 strokes), so no button may sit in it.
  static const double systemStrip = 160;

  final String title;
  final NotebookController controller;

  /// One link per tool button, so its options popover can hang under that button.
  final Map<Tool, LayerLink> links;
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
      const SizedBox(width: Tokens.gap),
      _IconButton(icon: CupertinoIcons.arrow_uturn_left, label: 'Undo', onPressed: c.canUndo ? c.undo : null),
      _IconButton(icon: CupertinoIcons.arrow_uturn_right, label: 'Redo', onPressed: c.canRedo ? c.redo : null),
    ]);

    Widget tool(Tool t, {required Widget glyph, required String label}) => CompositedTransformTarget(
          link: links[t]!,
          child: _IconButton(glyph: glyph, label: label, selected: c.tool == t, onPressed: () => c.tapTool(t)),
        );

    final tools = Row(mainAxisSize: MainAxisSize.min, children: [
      tool(Tool.pen,
          glyph: _PenGlyph(color: strokeColor(Tokens.penColorHex[c.penColor])),
          label: 'Pen, ${Tokens.penColorNames[c.penColor]}, ${Tokens.sizeNames[c.penSize]}'),
      tool(Tool.highlighter,
          glyph: _HighlighterGlyph(color: strokeColor(Tokens.highlightColorHex[c.highlightColor])),
          label: 'Highlighter, ${Tokens.highlightColorNames[c.highlightColor]}, ${Tokens.sizeNames[c.highlightSize]}'),
      tool(Tool.eraser, glyph: const _EraserGlyph(), label: 'Eraser'),
      tool(Tool.lasso, glyph: const _LassoGlyph(), label: 'Lasso'),
    ]);

    final mark = _MarkButton(active: tutorActive, onPressed: tutorActive ? onStop : onMark);
    final more = _IconButton(icon: CupertinoIcons.ellipsis_circle, label: 'More', onPressed: onMore);
    final actions = Row(mainAxisSize: MainAxisSize.min, children: [
      _TextButton(label: 'Hint', onPressed: onHint),
      _TextButton(label: 'Ask', onPressed: onAsk),
      const SizedBox(width: Tokens.gap),
      mark,
      more,
    ]);

    // Two halves with the system strip empty between them: everything on the left is pinned
    // left and everything on the right is pinned right, so nothing drifts into the strip.
    Widget split(Widget left, Widget right) => Row(children: [
          Expanded(child: Align(alignment: Alignment.centerLeft, child: left)),
          const SizedBox(width: systemStrip),
          Expanded(child: Align(alignment: Alignment.centerRight, child: right)),
        ]);

    return Container(
      color: CupertinoColors.systemBackground.resolveFrom(context),
      padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
      child: LayoutBuilder(builder: (context, box) {
        final scaledBody = MediaQuery.textScalerOf(context).scale(17);
        // Wide: back, title, Undo, Redo and the tools on the left; Hint, Ask, Mark on the right.
        if (box.maxWidth >= 900 && scaledBody <= 22) {
          return split(
            Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: leading),
              const SizedBox(width: Tokens.gap),
              tools,
            ]),
            actions,
          );
        }
        // Narrow: a second row for the tools. When even that does not fit, it scrolls.
        final second = box.maxWidth >= 600 && scaledBody <= 22
            ? split(
                tools,
                Row(mainAxisSize: MainAxisSize.min, children: [
                  _TextButton(label: 'Hint', onPressed: onHint),
                  _TextButton(label: 'Ask', onPressed: onAsk),
                  more,
                ]))
            : SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  tools,
                  const SizedBox(width: Tokens.gapL),
                  _TextButton(label: 'Hint', onPressed: onHint),
                  _TextButton(label: 'Ask', onPressed: onAsk),
                  more,
                ]),
              );
        return Column(children: [
          if (box.maxWidth >= 600) split(leading, mark) else Row(children: [Expanded(child: leading), mark]),
          second,
        ]);
      }),
    );
  }
}

/// A toolbar icon button that reacts the instant a finger touches it: a highlight on touch,
/// the action on lift, and no fade animation (CupertinoButton's fade made Undo feel late).
class _IconButton extends StatefulWidget {
  const _IconButton({this.icon, this.glyph, required this.label, this.onPressed, this.selected = false})
      : assert(icon != null || glyph != null);

  final IconData? icon;
  final Widget? glyph; // for symbols the bundled icon fonts lack, such as an eraser
  final String label; // read by VoiceOver; HIG: every icon only control has a text label
  final VoidCallback? onPressed;
  final bool selected;

  @override
  State<_IconButton> createState() => _IconButtonState();
}

class _IconButtonState extends State<_IconButton> {
  bool _down = false;

  void _setDown(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final fill = CupertinoColors.tertiarySystemFill.resolveFrom(context);
    final pressed = CupertinoColors.systemFill.resolveFrom(context);
    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.selected,
      label: widget.label,
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => _setDown(true) : null,
        onTapCancel: enabled ? () => _setDown(false) : null,
        onTapUp: enabled ? (_) => _setDown(false) : null,
        onTap: widget.onPressed,
        child: Container(
          width: Tokens.minTarget,
          height: Tokens.minTarget,
          decoration: BoxDecoration(
            color: _down && enabled ? pressed : (widget.selected ? fill : null),
            borderRadius: BorderRadius.circular(10),
          ),
          // Monochrome symbols; indigo is kept for the tutor (toolbars.md).
          child: IconTheme(
            data: IconThemeData(
                size: 24,
                color: enabled
                    ? CupertinoColors.label.resolveFrom(context)
                    : CupertinoColors.tertiaryLabel.resolveFrom(context)),
            child: widget.glyph ?? Icon(widget.icon),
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

class _PageCanvasState extends State<_PageCanvas> with SingleTickerProviderStateMixin {
  final _live = LiveStroke();
  final Set<String> _pendingErase = {}; // whole-stroke mode
  Map<String, List<List<InkPoint>>> _partial = const {}; // partial mode preview
  final List<Offset> _erasePath = [];
  final ValueNotifier<Offset?> _eraserAt = ValueNotifier(null);
  int _eraseVersion = 0;
  Duration? _strokeStart;
  int? _pointer;
  // Lasso: drawing a loop, or moving or resizing the selection.
  final ValueNotifier<List<Offset>> _loop = ValueNotifier(const []);
  _LassoDrag _drag = _LassoDrag.none;
  Offset _dragFrom = Offset.zero; // page units
  Offset _anchor = Offset.zero; // resize anchor, page units
  List<double>? _dragMatrix;
  int _selVersion = 0;
  String _toolKind = 'stylus';

  // Full-rate Pencil samples from iOS (pencil_input.dart) for the stroke in progress.
  StreamSubscription<PencilEvent>? _pencilSub;
  List<PencilSample> _native = []; // a new list per stroke, so a commit keeps its own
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

  // Highlighter "hold to straighten": still for a moment with the Pencil down snaps the mark
  // into a straight line from where it began; moving on swings its end.
  Timer? _holdTimer;
  Offset _holdAt = Offset.zero; // screen points: "still" feels the same at any zoom
  InkPoint? _lastPoint; // the newest page point under the Pencil
  bool _straightened = false;
  // Pen draw-and-hold: the stroke became [_snapBase] when the Pencil was at [_snapFrom]; until
  // it lifts, the shape follows the Pencil (_snap is the shape as it stands now).
  ShapeSnap? _snap, _snapBase;
  Offset _snapFrom = Offset.zero;
  final ValueNotifier<List<InkPoint>?> _pulse = ValueNotifier(null); // the shape that just snapped
  Timer? _pulseTimer;

  /// The tool the current stroke started with: a double tap or toolbar tap while the Pencil
  /// is down changes the next stroke, never this one.
  Tool? _strokeTool;

  static const double _holdSlop = 5; // screen points

  void _held(Offset screen, InkPoint page) {
    _lastPoint = page;
    if ((screen - _holdAt).distance <= _holdSlop && _holdTimer != null) return;
    _holdAt = screen;
    _holdTimer?.cancel();
    _holdTimer = Timer(Highlighter.hold, () {
      _holdTimer = null;
      if (!mounted || _pointer == null) return;
      final pts = _live.points;
      final last = _lastPoint;
      if (last == null) return;
      if (_strokeTool == Tool.highlighter) {
        if (!Highlighter.longEnough(pts)) return;
        _straightened = true;
        _live.replace(Highlighter.straight(pts.first, last), const []);
      } else if (_strokeTool == Tool.pen && _snap == null && c.snapShapes) {
        // Pen: a line, triangle, rectangle, circle or ellipse snaps clean; writing stays.
        final snap = ShapeSnap.recognise(pts);
        if (snap == null) return;
        _snap = _snapBase = snap;
        _snapFrom = Offset(last.x, last.y);
        _live.replace(snap.points, const []);
        _flash(snap.points);
      }
    });
  }

  /// A brief outline over a shape that just snapped, so the change is noticed. None with
  /// Reduce Motion on.
  void _flash(List<InkPoint> pts) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return;
    _pulse.value = pts;
    _pulseTimer?.cancel();
    _pulseTimer = Timer(const Duration(milliseconds: 260), () => _pulse.value = null);
  }

  // Two-finger tap undoes, three-finger tap redoes; the same fingers otherwise scroll and zoom.
  final FingerTapDetector _taps = FingerTapDetector();
  PageZoom _tapView = PageZoom.fit; // the view when the first finger landed
  final ValueNotifier<String?> _tapNote = ValueNotifier(null);
  Timer? _tapNoteTimer;

  Future<void> _fingerTap(FingerTap tap) async {
    _stopFling();
    setState(() => _view = _tapView); // a tap never scrolls, even by a point or two
    c.closeOptions();
    final String note;
    switch (tap) {
      case FingerTap.undo:
        note = c.canUndo ? 'Undo' : 'Nothing to undo';
        if (c.canUndo) await c.undo();
      case FingerTap.redo:
        note = c.canRedo ? 'Redo' : 'Nothing to redo';
        if (c.canRedo) await c.redo();
    }
    if (!mounted) return;
    _tapNote.value = note;
    _tapNoteTimer?.cancel();
    _tapNoteTimer = Timer(const Duration(milliseconds: 900), () => _tapNote.value = null);
  }

  // Momentum: after the fingers lift, the page keeps gliding and slows down, as in any iPad
  // scroll view. Any new touch or Pencil-down stops it.
  VelocityTracker _velocity = VelocityTracker.withKind(PointerDeviceKind.touch);
  late final Ticker _flingTicker = createTicker(_flingTick);
  FrictionSimulation? _flingX, _flingY;

  /// UIScrollView's normal deceleration rate, as a per-second drag coefficient.
  static const double _flingDrag = 0.135;
  static const double _minFlingSpeed = 50; // points per second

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
    if (_touches.isEmpty) _tapView = _view;
    _taps.down(e.pointer, e.localPosition, e.timeStamp);
    _touches[e.pointer] = e.localPosition;
    _rebaseline();
    _velocity.addPosition(e.timeStamp, _focal);
    return true;
  }

  bool _navMove(PointerMoveEvent e) {
    if (!_touches.containsKey(e.pointer)) return false;
    _touches[e.pointer] = e.localPosition;
    _taps.move(e.pointer, e.localPosition);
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
    FingerTap? tap;
    if (e is PointerUpEvent) {
      tap = _taps.up(e.pointer, e.timeStamp);
    } else {
      _taps.cancel(e.pointer);
    }
    if (tap != null) {
      unawaited(_fingerTap(tap));
    } else if (_touches.isEmpty) {
      final v = _view.snapped(_viewSize, _fittedPage);
      setState(() => _view = v);
      if (e is PointerUpEvent && !_taps.candidate) _startFling(_velocity.getVelocity());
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
    _loop.dispose();
    _flingTicker.dispose();
    _tapNoteTimer?.cancel();
    _holdTimer?.cancel();
    _pulseTimer?.cancel();
    _pulse.dispose();
    _tapNote.dispose();
    super.dispose();
  }

  void _onPencil(PencilEvent e) {
    switch (e) {
      case PencilDoubleTap(:final action):
        c.pencilDoubleTap(action);
      case PencilSamples(:final phase, :final coalesced, :final predicted):
        if (phase == 'began') {
          _native = [];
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
        if (_pointer != null && _strokeTool == Tool.pen && _toolKind == 'stylus' && _snap == null) _showNative();
    }
  }

  /// Native samples for the current stroke in page units, or null when there are too few to
  /// be better than Flutter's own events (another platform, or the plugin is off).
  List<InkPoint>? _nativePoints(List<PencilSample> samples, [Duration? strokeStart]) {
    final t = _t, start = strokeStart ?? _strokeStart;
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
    // With finger drawing on, a resting palm still never draws.
    if (e.kind == PointerDeviceKind.touch && e.radiusMajor > palmRadius) return;
    if (_touches.isNotEmpty) {
      _taps.reset(); // a palm that landed first stops scrolling and is never a tap
      setState(_touches.clear);
    }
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
    final tool = _strokeTool = c.tool;
    _holdTimer?.cancel();
    _holdTimer = null;
    switch (tool) {
      case Tool.pen:
        _snap = _snapBase = null;
        final p = _point(e, t);
        _live.add(p);
        _held(e.localPosition, p);
      case Tool.highlighter:
        _straightened = false;
        final p = _point(e, t);
        _live.add(p);
        _held(e.localPosition, p);
      case Tool.eraser:
        // A new pass starts its own preview (the last one may still be saving).
        _pendingErase.clear();
        _partial = const {};
        _erasePath.clear();
        _erase(e, t);
      case Tool.lasso:
        _lassoDown(e, t);
    }
  }

  void _move(PointerMoveEvent e, PageTransform t) {
    if (_navMove(e)) return;
    if (e.pointer != _pointer) return;
    BakeoffProbe.instance.move(e);
    switch (_strokeTool ?? c.tool) {
      case Tool.pen:
        final p = _point(e, t);
        final base = _snapBase;
        if (base != null) {
          // Until the Pencil lifts, the snapped shape follows it: a line's end, a box's corner,
          // or the size and turn of anything else.
          final s = _snap = base.follow(_snapFrom, Offset(p.x, p.y));
          _live.replace(s.points, const []);
          break;
        }
        _held(e.localPosition, p);
        if (_toolKind == 'stylus' && !_nativeDone && _native.length >= 2) {
          _showNative(); // 240 Hz samples already cover this frame
        } else {
          _live.add(p);
        }
      case Tool.highlighter:
        final p = _point(e, t);
        if (_straightened) {
          _live.replace(Highlighter.straight(_live.points.first, p), const []);
        } else {
          _live.add(p);
          _held(e.localPosition, p);
        }
      case Tool.eraser:
        _erase(e, t);
      case Tool.lasso:
        _lassoMove(e, t);
    }
  }

  Future<void> _up(PointerEvent e) async {
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    _pointer = null;
    BakeoffProbe.instance.up();
    final tool = _strokeTool ?? c.tool;
    _strokeTool = null;
    _holdTimer?.cancel();
    _holdTimer = null;
    final kind = _toolKind;
    switch (tool) {
      case Tool.pen:
        var points = _live.take();
        if (_snapBase != null) {
          _snap = _snapBase = null;
          await c.commitStroke(points, tool: kind);
          break;
        }
        // Keep this stroke's own samples and start time: a new stroke may begin while we wait.
        final native = _native, start = _strokeStart;
        if (kind == 'stylus' && native.isNotEmpty) {
          // The native "ended" batch can land just after Flutter's pointer up.
          if (!_nativeDone) {
            final done = _nativeEnded ??= Completer<void>();
            await done.future.timeout(const Duration(milliseconds: 60), onTimeout: () {});
          }
          final hi = _nativePoints(native, start);
          if (hi != null && hi.length >= points.length) points = hi;
        }
        await c.commitStroke(points, tool: kind);
      case Tool.highlighter:
        await c.commitStroke(_live.take(), tool: kind, highlight: true);
      case Tool.eraser:
        final ids = Set.of(_pendingErase);
        final partial = _partial;
        _eraserAt.value = null;
        // Save first, then drop the preview, so erased ink never flashes back.
        if (c.eraserMode == EraserMode.whole) {
          await c.eraseStrokes(ids);
        } else {
          await c.commitPartialErase(partial);
        }
        if (!mounted || _pointer != null) break; // a new stroke already reset the preview
        setState(() {
          _pendingErase.clear();
          _partial = const {};
          _erasePath.clear();
          _eraseVersion++;
        });
      case Tool.lasso:
        await _lassoUp();
    }
  }

  void _cancel(PointerCancelEvent e) {
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    _pointer = null;
    _strokeTool = null;
    _holdTimer?.cancel();
    _holdTimer = null;
    _snap = _snapBase = null;
    _live.take(); // a cancelled touch leaves no ink
    _native = [];
    _pendingErase.clear();
    _partial = const {};
    _erasePath.clear();
    _eraserAt.value = null;
    _eraseVersion++;
    _loop.value = const [];
    setState(() {
      _drag = _LassoDrag.none;
      _dragMatrix = null;
      _selVersion++;
    });
  }

  // ---- Lasso ------------------------------------------------------------------------------

  void _lassoDown(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    final box = selectionBox(c.page, c.selection, null);
    if (box != null) {
      final handle = t.toScreen(box.right, box.bottom);
      if ((handle - e.localPosition).distance <= 22) {
        final pts = Lasso.pointBounds(c.selectedStrokes)!;
        setState(() {
          _drag = _LassoDrag.resize;
          _anchor = pts.topLeft;
          _dragFrom = p;
        });
        return;
      }
      if (box.contains(p)) {
        setState(() {
          _drag = _LassoDrag.move;
          _dragFrom = p;
        });
        return;
      }
    }
    c.clearSelection();
    _drag = _LassoDrag.loop;
    _loop.value = [p];
  }

  void _lassoMove(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    switch (_drag) {
      case _LassoDrag.loop:
        _loop.value = [..._loop.value, p];
      case _LassoDrag.move:
        final pts = Lasso.pointBounds(c.selectedStrokes);
        if (pts == null) return;
        final d = Lasso.clampMove(pts, p - _dragFrom, Tokens.pageWidth, Tokens.pageHeight);
        setState(() {
          _dragMatrix = Lasso.translate(d);
          _selVersion++;
        });
      case _LassoDrag.resize:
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
      case _LassoDrag.none:
        break;
    }
  }

  Future<void> _lassoUp() async {
    final drag = _drag, m = _dragMatrix;
    _drag = _LassoDrag.none;
    switch (drag) {
      case _LassoDrag.loop:
        final loop = _loop.value;
        _loop.value = const [];
        c.select(Lasso.pick(c.page.strokes.values, loop));
      case _LassoDrag.move:
        if (m != null) await c.moveSelection(Offset(m[4], m[5]));
      case _LassoDrag.resize:
        if (m != null) await c.scaleSelection(_anchor, m[0]);
      case _LassoDrag.none:
        break;
    }
    if (!mounted) return;
    setState(() {
      _dragMatrix = null;
      _selVersion++;
    });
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
    return LayoutBuilder(builder: (context, constraints) {
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      final fitted = PageTransform.fit(size);
      _viewSize = size;
      _fittedPage = fitted.pageRect();
      final t = _t = _view.compose(fitted);
      final selected = c.selection;
      final box = selectionBox(c.page, selected, _dragMatrix);
      final region = c.questionRegion;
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
                        region: region,
                        showTutorInk: c.showTutorInk,
                        backgroundImage: c.backgroundImage,
                        backgroundVersion: c.backgroundVersion,
                        selection: selected,
                        selectionMatrix: _dragMatrix,
                        selectionVersion: _selVersion + c.revision,
                      ),
                    ),
                  ),
                  if (c.showTutorInk) AiStageLayer(stage: c.stage),
                  RepaintBoundary(
                      child: CustomPaint(
                          painter: c.tool == Tool.highlighter
                              ? LiveStrokePainter(_live, strokeColor(Tokens.highlightColorHex[c.highlightColor]),
                                  width: Tokens.highlightWidths[c.highlightSize], highlight: true)
                              : LiveStrokePainter(_live, strokeColor(Tokens.penColorHex[c.penColor]),
                                  width: Tokens.penWidths[c.penSize]))),
                  if (c.tool == Tool.lasso) IgnorePointer(child: CustomPaint(painter: LassoLoopPainter(_loop))),
                  IgnorePointer(
                      child: CustomPaint(
                          painter: SnapPulsePainter(_pulse, CupertinoColors.systemBlue.resolveFrom(context)))),
                  if (c.tool == Tool.eraser)
                    IgnorePointer(
                        child: CustomPaint(
                            painter: EraserCursorPainter(
                                _eraserAt, c.eraserRadius, CupertinoColors.secondaryLabel.resolveFrom(context)))),
                ]),
              ),
              if (box != null && _drag == _LassoDrag.none && c.tool == Tool.lasso)
                _SelectionActions.positioned(controller: c, box: box, t: t, view: size),
              // Brief confirmation of a two- or three-finger tap.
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

/// A small pill that says what a finger tap did ("Undo", "Nothing to redo"), then fades.
class _TapNote extends StatelessWidget {
  const _TapNote(this.note);
  final String? note;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedOpacity(
      opacity: note == null ? 0 : 1,
      duration: reduce ? Duration.zero : const Duration(milliseconds: 150),
      child: note == null
          ? const SizedBox.shrink()
          : Semantics(
              liveRegion: true,
              label: note,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 8, offset: Offset(0, 2))],
                ),
                child: ExcludeSemantics(
                  child: Text(note!, style: TextStyle(color: CupertinoColors.label.resolveFrom(context))),
                ),
              ),
            ),
    );
  }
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

/// A highlighter tip: a slanted chisel with a band of the current colour under it.
class _HighlighterGlyph extends StatelessWidget {
  const _HighlighterGlyph({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    final ink = IconTheme.of(context).color ?? CupertinoColors.label.resolveFrom(context);
    return SizedBox.square(
      dimension: 24,
      child: CustomPaint(painter: _HighlighterGlyphPainter(ink, color)),
    );
  }
}

class _HighlighterGlyphPainter extends CustomPainter {
  _HighlighterGlyphPainter(this.ink, this.band);
  final Color ink, band;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(1, w * 0.72, w - 2, w * 0.22), const Radius.circular(2)),
        Paint()..color = band.withAlpha(200));
    final body = Path()
      ..moveTo(w * 0.62, w * 0.06)
      ..lineTo(w * 0.86, w * 0.30)
      ..lineTo(w * 0.46, w * 0.70)
      ..lineTo(w * 0.30, w * 0.70)
      ..lineTo(w * 0.22, w * 0.62)
      ..lineTo(w * 0.22, w * 0.46)
      ..close();
    canvas.drawPath(
        body,
        Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_HighlighterGlyphPainter old) => old.ink != ink || old.band != band;
}

/// Options for the active pen, highlighter or eraser, opened by tapping it again (or by a
/// Pencil double tap set to "Show colour palette"). It hangs just under its own button. Three colours and three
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
        const SizedBox(height: Tokens.gap),
        // Draw and hold to snap a line or shape; the switch is the way to turn it off.
        MergeSemantics(
          child: SizedBox(
            height: Tokens.minTarget,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('Snap shapes when held', style: TextStyle(color: label)),
              const SizedBox(width: Tokens.gap),
              CupertinoSwitch(value: c.snapShapes, onChanged: c.setSnapShapes),
            ]),
          ),
        ),
      ];
    } else if (c.optionsFor == Tool.highlighter) {
      rows = [
        Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < Tokens.highlightColorHex.length; i++)
            choice(
              name: Tokens.highlightColorNames[i],
              selected: c.highlightColor == i,
              onTap: () => c.setHighlightColor(i),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(shape: BoxShape.circle, color: strokeColor(Tokens.highlightColorHex[i])),
              ),
            ),
          const SizedBox(width: Tokens.gap),
          sizeDots(c.highlightSize, c.setHighlightSize,
              diameters: const [10, 16, 24], fill: strokeColor(Tokens.highlightColorHex[c.highlightColor])),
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

enum _LassoDrag { none, loop, move, resize }

/// Actions for the lasso selection, floating just above it (or below when there is no room).
class _SelectionActions extends StatelessWidget {
  const _SelectionActions({required this.controller});
  final NotebookController controller;

  static const double width = 360, height = 52;

  static Widget positioned(
      {required NotebookController controller, required Rect box, required PageTransform t, required Size view}) {
    final top = t.toScreen(box.left, box.top), bottom = t.toScreen(box.right, box.bottom);
    final left = ((top.dx + bottom.dx) / 2 - width / 2).clamp(8.0, math.max(8.0, view.width - width - 8)).toDouble();
    var y = top.dy - height - 10;
    if (y < 8) y = math.min(bottom.dy + 10, view.height - height - 8);
    return Positioned(left: left, top: y, child: _SelectionActions(controller: controller));
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final label = CupertinoColors.label.resolveFrom(context);
    Widget action(String name, IconData icon, Future<void> Function() run) => Semantics(
          button: true,
          label: name,
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: run,
            child: ExcludeSemantics(child: Icon(icon, color: label, size: 22)),
          ),
        );
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 4))],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
          onPressed: c.setQuestionFromSelection,
          child: Text('Set as Question', style: TextStyle(color: Tokens.tutorAccent.resolveFrom(context))),
        ),
        action('Duplicate', CupertinoIcons.plus_square_on_square, c.duplicateSelection),
        action('Delete', CupertinoIcons.trash, c.deleteSelection),
        for (var i = 0; i < Tokens.penColorHex.length; i++)
          Semantics(
            button: true,
            label: 'Make ${Tokens.penColorNames[i]}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => c.recolorSelection(Tokens.penColorHex[i]),
              child: SizedBox(
                width: 36,
                height: Tokens.minTarget,
                child: Center(
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: strokeColor(Tokens.penColorHex[i])),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// A dashed loop with a small tail: the lasso symbol (CupertinoIcons has none that fits).
class _LassoGlyph extends StatelessWidget {
  const _LassoGlyph();

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return CustomPaint(
        size: Size.square(theme.size ?? 24), painter: _LassoPainter(theme.color ?? const Color(0xFF000000)));
  }
}

class _LassoPainter extends CustomPainter {
  _LassoPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * s
      ..strokeCap = StrokeCap.round;
    final oval = Rect.fromLTWH(3 * s, 4 * s, 18 * s, 12 * s);
    const dashes = 10;
    for (var i = 0; i < dashes; i++) {
      final a = i * 2 * math.pi / dashes;
      canvas.drawArc(oval, a, math.pi / dashes, false, paint);
    }
    final tail = Path()
      ..moveTo(9 * s, 15.5 * s)
      ..quadraticBezierTo(7 * s, 19 * s, 10 * s, 21 * s);
    canvas.drawPath(tail, paint);
  }

  @override
  bool shouldRepaint(_LassoPainter old) => old.color != color;
}
