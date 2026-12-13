import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart' show FrictionSimulation;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:universal_ink/universal_ink.dart';

import '../ai_writing/ai_stage_layer.dart';
import '../clarify/clarify.dart';
import '../clarify/clarify_sheet.dart';
import '../conversation/conversation_model.dart';
import '../conversation/conversation_panel.dart';
import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import '../g0/bakeoff_probe.dart';
import '../learning_progress/review_bank.dart';
import '../learning_progress/review_queue.dart';
import '../learning_progress/review_screen.dart';
import '../pdf/pdf_crop_sheet.dart';
import '../pdf/pdf_importer.dart';
import 'auto_shape.dart';
import 'document_canvas.dart';
import 'notebook_controller.dart';
import 'notebook_document.dart';
import 'eraser.dart';
import 'lasso.dart';
import 'page_nav.dart';
import 'page_painters.dart';
import 'pencil_input.dart';
import 'page_zoom.dart';
import 'scribble_erase.dart';
import 'selection_actions.dart';
import 'tool_options_popover.dart';
import 'tutor_caption.dart';
import '../tutor_session/tutor_session.dart';
import '../tutor_session/tutor_setup.dart';

export 'tool_options_popover.dart' show ToolOptions;

/// The notebook workspace: frosted toolbar, continuous multi-page (or single-page)
/// Notes canvas, and an adaptive collapsible AI Tutor Conversation pane.
class NotebookScreen extends StatefulWidget {
  const NotebookScreen({
    super.key,
    required NotebookController controller,
    required this.title,
    this.tutor,
    this.reviewQueue,
    this.reviewBank,
    this.pages,
    this.pdfImporter,
  })  : _controller = controller,
        document = null,
        tutorForPage = null,
        conversationLog = null;

  const NotebookScreen.document({
    super.key,
    required NotebookDocumentController this.document,
    required this.title,
    this.tutorForPage,
    this.conversationLog,
    this.reviewQueue,
    this.reviewBank,
    this.pdfImporter,
  })  : _controller = null,
        tutor = null,
        pages = null;

  final NotebookController? _controller;
  final NotebookDocumentController? document;
  final TutorSession? Function(int pageIndex)? tutorForPage;
  final ConversationLog? conversationLog;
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
  NotebookController get c => widget.document?.activeController ?? widget._controller!;
  TutorSession? get tutor =>
      widget.document != null ? widget.tutorForPage?.call(widget.document!.activePageIndex) : widget.tutor;

  final DocumentCanvasController _docCanvasController = DocumentCanvasController();
  late final ConversationLog _fallbackLog = ConversationLog();
  ConversationLog get _conversationLog => tutor?.conversation ?? widget.conversationLog ?? _fallbackLog;

  TutorPhase _phase = TutorPhase.idle;
  bool _sheetOpen = false;
  bool _conversationOpen = false;
  TutorSession? _observedTutor;

  @override
  void initState() {
    super.initState();
    widget._controller?.addListener(_changed);
    widget.document?.addListener(_docChanged);
    _attachTutor(tutor);
    BakeoffProbe.instance.start();
  }

  @override
  void didUpdateWidget(NotebookScreen old) {
    super.didUpdateWidget(old);
    if (old._controller != widget._controller) {
      old._controller?.removeListener(_changed);
      widget._controller?.addListener(_changed);
    }
    if (old.document != widget.document) {
      old.document?.removeListener(_docChanged);
      widget.document?.addListener(_docChanged);
    }
    _attachTutor(tutor);
  }

  @override
  void dispose() {
    widget._controller?.removeListener(_changed);
    widget.document?.removeListener(_docChanged);
    _observedTutor?.removeListener(_tutorChanged);
    _fallbackLog.dispose();
    super.dispose();
  }

  void _attachTutor(TutorSession? next) {
    if (identical(_observedTutor, next)) return;
    _observedTutor?.removeListener(_tutorChanged);
    _observedTutor = next;
    _observedTutor?.addListener(_tutorChanged);
    final pending = next?.clarify;
    if (pending != null && !_sheetOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_observedTutor, next) && identical(next?.clarify, pending) && !_sheetOpen) {
          unawaited(_showClarify(pending));
        }
      });
    }
  }

  void _docChanged() {
    _attachTutor(tutor);
    if (mounted) setState(() {});
  }

  void _changed() => setState(() {});

  void _tutorChanged() {
    if (!mounted) return;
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
    if (!_conversationOpen) setState(() => _conversationOpen = true);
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
    _conversationLog.append(
      role: ConversationRole.system,
      kind: ConversationEntryKind.notice,
      text: 'The tutor is offline. Your notebook still works.',
      dedupeSameLast: true,
    );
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
    _conversationLog.append(
      role: ConversationRole.system,
      kind: ConversationEntryKind.notice,
      text: 'The tutor is offline. Your notebook still works.',
      dedupeSameLast: true,
    );
    setState(() => _phase = TutorPhase.unavailable);
  }

  Future<void> _ask() async {
    final t = tutor;
    if (t == null) {
      _conversationLog.append(
        role: ConversationRole.system,
        kind: ConversationEntryKind.notice,
        text: 'The tutor is offline. Your notebook still works.',
        dedupeSameLast: true,
      );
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
              child: Text(widget.reviewQueue!.due.isEmpty
                  ? 'Review'
                  : 'Review (${widget.reviewQueue!.due.length} due)'),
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
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    tutor?.player.reducedMotion = reduceMotion;
    final active = tutor != null &&
        (tutor!.phase == TutorPhase.reading || tutor!.phase == TutorPhase.checking || tutor!.phase == TutorPhase.speaking);

    final doc = widget.document;
    final PageNav? nav = doc != null
        ? PageNav(
            number: doc.activePageIndex + 1,
            count: doc.pageCount,
            onPrevious: doc.activePageIndex > 0
                ? () => _docCanvasController.scrollToPage(doc.activePageIndex - 1)
                : null,
            onNext: doc.activePageIndex + 1 < doc.pageCount
                ? () => _docCanvasController.scrollToPage(doc.activePageIndex + 1)
                : null,
            onAdd: () => unawaited(() async {
              await doc.addPage();
              _docCanvasController.scrollToPage(doc.pageCount - 1);
            }()),
          )
        : widget.pages;

    final notesCanvas = Stack(children: [
      Positioned.fill(
        child: doc != null
            ? DocumentCanvas(
                document: doc,
                canvasController: _docCanvasController,
                onAddPage: () async {
                  await doc.addPage();
                  _docCanvasController.scrollToPage(doc.pageCount - 1);
                },
              )
            : _PageCanvas(controller: c),
      ),
      if (nav != null)
        Positioned(
          bottom: Tokens.gap,
          left: 0,
          right: 0,
          child: Center(child: PageNavBar(nav: nav)),
        ),
      if (c.optionsFor != null)
        Positioned(top: Tokens.gap, left: 0, right: 0, child: Center(child: ToolOptions(controller: c))),
    ]);

    final conversationPanel = ConversationPanel(
      log: _conversationLog,
      tutor: tutor,
      onMark: _mark,
      onHint: _hint,
      onClose: () => setState(() => _conversationOpen = false),
      onJumpToPage: doc != null ? (p) => _docCanvasController.scrollToPage(p - 1) : null,
      onToggleTutorInk: c.hasTutorInk ? c.toggleTutorInk : null,
      tutorInkHidden: !c.showTutorInk,
      hasTutorInk: c.hasTutorInk,
    );

    return CupertinoPageScaffold(
      backgroundColor: Tokens.canvasBackdrop.resolveFrom(context),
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
              conversationOpen: _conversationOpen,
              onToggleConversation: () => setState(() => _conversationOpen = !_conversationOpen),
              onStop: tutor?.stop ?? () => setState(() => _phase = TutorPhase.idle),
              onMore: _more,
            ),
            if (!_conversationOpen)
              if (tutor == null)
                TutorCaption(
                  phase: _phase,
                  onStop: () => setState(() => _phase = TutorPhase.idle),
                  onOpenConversation: () => setState(() => _conversationOpen = true),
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
                  onOpenConversation: () => setState(() => _conversationOpen = true),
                  tutorInkHidden: !c.showTutorInk,
                ),
            if (c.recoveredTornBytes > 0)
              const _Notice('The last change before the app closed was incomplete and was not kept.'),
            if (c.quarantinedOps > 0)
              const _Notice('Some recent changes on this page could not be restored. '
                  'They have been set aside, and the rest of your page is here.'),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final wide = box.maxWidth >= 840;
                  final animDur = reduceMotion ? Duration.zero : FluidMotion.panelDuration;
                  if (wide) {
                    return Row(
                      children: [
                        Expanded(child: notesCanvas),
                        AnimatedContainer(
                          duration: animDur,
                          curve: FluidMotion.easeOut,
                          width: _conversationOpen ? 350 : 0,
                          clipBehavior: Clip.hardEdge,
                          decoration: const BoxDecoration(),
                          child: AnimatedSwitcher(
                            duration: animDur,
                            switchInCurve: FluidMotion.easeOut,
                            switchOutCurve: FluidMotion.easeOut,
                            child: _conversationOpen
                                ? Padding(
                                    key: const ValueKey('conv-open'),
                                    padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
                                    child: conversationPanel,
                                  )
                                : const SizedBox.shrink(key: ValueKey('conv-closed')),
                          ),
                        ),
                      ],
                    );
                  }
                  final sheetH = (box.maxHeight * 0.44).clamp(240.0, 390.0);
                  return Column(
                    children: [
                      Expanded(child: notesCanvas),
                      AnimatedContainer(
                        duration: animDur,
                        curve: FluidMotion.easeOut,
                        height: _conversationOpen ? sheetH : 0,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedSwitcher(
                          duration: animDur,
                          switchInCurve: FluidMotion.easeOut,
                          switchOutCurve: FluidMotion.easeOut,
                          child: _conversationOpen
                              ? Padding(
                                  key: const ValueKey('conv-open'),
                                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                                  child: conversationPanel,
                                )
                              : const SizedBox.shrink(key: ValueKey('conv-closed')),
                        ),
                      ),
                    ],
                  );
                },
              ),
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
  const _Toolbar({
    required this.title,
    required this.controller,
    required this.onMark,
    required this.onHint,
    required this.onAsk,
    required this.tutorActive,
    required this.conversationOpen,
    required this.onToggleConversation,
    required this.onStop,
    required this.onMore,
  });

  final String title;
  final NotebookController controller;
  final VoidCallback onMark;
  final VoidCallback onHint;
  final VoidCallback onAsk;
  final bool tutorActive;
  final bool conversationOpen;
  final VoidCallback onToggleConversation;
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
      _IconButton(
          glyph: _PenGlyph(color: strokeColor(Tokens.penColorHex[c.penColor])),
          label: 'Pen, ${Tokens.penColorNames[c.penColor]}, ${Tokens.sizeNames[c.penSize]}',
          selected: c.tool == Tool.pen,
          onPressed: () => c.tapTool(Tool.pen)),
      _IconButton(
          glyph: _HighlighterGlyph(color: strokeColor(Tokens.highlighterColorHex[c.highlighterColor])),
          label: 'Highlighter',
          selected: c.tool == Tool.highlighter,
          onPressed: () => c.tapTool(Tool.highlighter)),
      _IconButton(
          glyph: const _EraserGlyph(),
          label: 'Eraser',
          selected: c.tool == Tool.eraser,
          onPressed: () => c.tapTool(Tool.eraser)),
      _IconButton(
          glyph: const _LassoGlyph(),
          label: 'Lasso',
          selected: c.tool == Tool.lasso,
          onPressed: () => c.tapTool(Tool.lasso)),
      _IconButton(
          icon: CupertinoIcons.crop,
          label: 'Select Question',
          selected: c.tool == Tool.selectQuestion,
          onPressed: () => c.tapTool(Tool.selectQuestion)),
      const SizedBox(width: Tokens.gap),
      _IconButton(icon: CupertinoIcons.arrow_uturn_left, label: 'Undo', onPressed: c.canUndo ? c.undo : null),
      _IconButton(icon: CupertinoIcons.arrow_uturn_right, label: 'Redo', onPressed: c.canRedo ? c.redo : null),
    ]);

    final actions = Row(mainAxisSize: MainAxisSize.min, children: [
      _IconButton(
        icon: CupertinoIcons.chat_bubble_2,
        label: 'Tutor Conversation',
        selected: conversationOpen,
        onPressed: onToggleConversation,
      ),
      _TextButton(label: 'Hint', onPressed: onHint),
      _TextButton(label: 'Ask', onPressed: onAsk),
      const SizedBox(width: 4),
      _MarkButton(active: tutorActive, onPressed: tutorActive ? onStop : onMark),
      _IconButton(icon: CupertinoIcons.ellipsis_circle, label: 'More', onPressed: onMore),
    ]);

    return Padding(
      padding: const EdgeInsets.fromLTRB(Tokens.gap, 6, Tokens.gap, 4),
      child: GlassSurface(
        borderRadius: 16,
        padding: const EdgeInsets.symmetric(horizontal: Tokens.gap, vertical: 2),
        child: LayoutBuilder(builder: (context, box) {
          final scaledBody = MediaQuery.textScalerOf(context).scale(17);
          if (box.maxWidth >= 960 && scaledBody <= 22) {
            return Row(children: [
              Expanded(child: leading),
              tools,
              const SizedBox(width: Tokens.gap),
              actions,
            ]);
          }
          return Column(children: [
            Row(children: [
              Expanded(child: leading),
              _IconButton(
                icon: CupertinoIcons.chat_bubble_2,
                label: 'Tutor Conversation',
                selected: conversationOpen,
                onPressed: onToggleConversation,
              ),
              _MarkButton(active: tutorActive, onPressed: tutorActive ? onStop : onMark),
            ]),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                tools,
                const SizedBox(width: Tokens.gap),
                _TextButton(label: 'Hint', onPressed: onHint),
                _TextButton(label: 'Ask', onPressed: onAsk),
                _IconButton(icon: CupertinoIcons.ellipsis_circle, label: 'More', onPressed: onMore),
              ]),
            ),
          ]);
        }),
      ),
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
      child: FluidPressable(
        enabled: onPressed != null,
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
      ),
    );
  }
}

class _TextButton extends StatelessWidget {
  const _TextButton({required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FluidPressable(
        child: CupertinoButton(
          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          onPressed: onPressed,
          child: Text(label, style: TextStyle(color: CupertinoColors.label.resolveFrom(context))),
        ),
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
        child: FluidPressable(
          child: CupertinoButton(
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            color: Tokens.tutorAccent.resolveFrom(context),
            borderRadius: BorderRadius.circular(22),
            onPressed: onPressed,
            child: Text(active ? 'Stop' : 'Mark',
                style: TextStyle(fontWeight: FontWeight.w600, color: Tokens.onTutorAccent.resolveFrom(context))),
          ),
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
  final Set<String> _scribblePreview = {};
  Map<String, List<List<InkPoint>>> _partial = const {}; // partial mode preview
  final List<Offset> _erasePath = [];
  final ValueNotifier<Offset?> _eraserAt = ValueNotifier(null);
  int _eraseVersion = 0;
  Duration? _strokeStart;
  int? _pointer;
  Timer? _holdTimer;
  Offset? _holdAnchor;
  AutoShapeResult? _snappedShape;
  // Lasso: drawing a loop, or moving or resizing the selection.
  final ValueNotifier<List<Offset>> _loop = ValueNotifier(const []);
  _LassoDrag _drag = _LassoDrag.none;
  Offset _dragFrom = Offset.zero; // page units
  Offset _anchor = Offset.zero; // resize anchor, page units
  List<double>? _dragMatrix;
  int _selVersion = 0;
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
    c.closeOptions();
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
    _holdTimer?.cancel();
    _eraserAt.dispose();
    _loop.dispose();
    _flingTicker.dispose();
    super.dispose();
  }

  void _resetHoldTimer(InkPoint p) {
    _holdTimer?.cancel();
    if (!c.autoShapeEnabled || c.tool != Tool.pen) return;
    final cur = Offset(p.x, p.y);
    if (_holdAnchor == null || (cur - _holdAnchor!).distance > 6.0) {
      _holdAnchor = cur;
      if (_snappedShape != null) setState(() => _snappedShape = null);
    }
    _holdTimer = Timer(const Duration(milliseconds: 420), () {
      if (!mounted || _pointer == null || c.tool != Tool.pen) return;
      final res = AutoShapeRecognizer.recognize(_live.points);
      if (res != null) {
        unawaited(HapticFeedback.selectionClick());
        setState(() => _snappedShape = res);
      }
    });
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
        if (_pointer != null && (c.tool == Tool.pen || c.tool == Tool.highlighter) && _toolKind == 'stylus') {
          _showNative();
        }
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
    if (c.tool == Tool.highlighter && c.highlighterStraightLine) {
      _live.replace(AutoShapeRecognizer.straightLine(pts.first, pts.last), const []);
      return;
    }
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
        if (_live.points.isNotEmpty && _scribblePreview.isEmpty) _resetHoldTimer(_live.points.last);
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
          _live.replace(AutoShapeRecognizer.straightLine(_live.points.first, _live.points.last), const []);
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
          // The native "ended" batch can land just after Flutter's pointer up.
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
    _live.take(); // a cancelled touch leaves no ink
    _native.clear();
    _pendingErase.clear();
    _partial = const {};
    _erasePath.clear();
    _eraserAt.value = null;
    _eraseVersion++;
    _loop.value = const [];
    setState(() {
      if (_scribblePreview.isNotEmpty) _scribblePreview.clear();
      _snappedShape = null;
      _holdAnchor = null;
      _drag = _LassoDrag.none;
      _dragMatrix = null;
      _selStart = _selEnd = null;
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
    return LayoutBuilder(builder: (context, constraints) {
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      final fitted = PageTransform.fit(size);
      _viewSize = size;
      _fittedPage = fitted.pageRect();
      final t = _t = _view.compose(fitted);
      final selected = c.selection;
      final box = selectionBox(c.page, selected, _dragMatrix);
      final region = (_selStart != null && _selEnd != null)
          ? Region(
              math.min(_selStart!.dx, _selEnd!.dx),
              math.min(_selStart!.dy, _selEnd!.dy),
              math.max(_selStart!.dx, _selEnd!.dx),
              math.max(_selStart!.dy, _selEnd!.dy),
            )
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
                        scribbleErasePreview: _scribblePreview,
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
                          painter: LiveStrokePainter(
                    _live,
                    c.tool == Tool.highlighter
                        ? strokeColor(Tokens.highlighterColorHex[c.highlighterColor])
                        : strokeColor(Tokens.penColorHex[c.penColor]),
                    width: c.tool == Tool.highlighter ? c.highlighterWidth : c.penWidth,
                    isHighlighter: c.tool == Tool.highlighter,
                    lightPaper: Tokens.paper(context) == Tokens.paperLight,
                    overridePoints: _snappedShape?.points,
                    snappedHighlight: _snappedShape != null,
                  ))),
                  if (c.tool == Tool.lasso) IgnorePointer(child: CustomPaint(painter: LassoLoopPainter(_loop))),
                  if (c.tool == Tool.eraser)
                    IgnorePointer(
                        child: CustomPaint(
                            painter: EraserCursorPainter(
                                _eraserAt, c.eraserRadius, CupertinoColors.secondaryLabel.resolveFrom(context)))),
                ]),
              ),
              if (box != null && _drag == _LassoDrag.none && c.tool == Tool.lasso)
                SelectionActions.positioned(controller: c, box: box, t: t, view: size),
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

enum _LassoDrag { none, loop, move, resize }

/// A highlighter marker icon with a live colour bar.
class _HighlighterGlyph extends StatelessWidget {
  const _HighlighterGlyph({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return CustomPaint(
      size: Size.square(theme.size ?? 24),
      painter: _HighlighterPainter(theme.color ?? const Color(0xFF000000), color),
    );
  }
}

class _HighlighterPainter extends CustomPainter {
  _HighlighterPainter(this.ink, this.highlight);
  final Color ink;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(3 * s, 18 * s, 18 * s, 4 * s), Radius.circular(2 * s)),
      Paint()..color = highlight.withAlpha(190),
    );
    final p = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * s
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(12 * s, 10 * s);
    canvas.rotate(-math.pi / 4);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 13 * s, height: 6 * s), Radius.circular(1.5 * s)),
      p,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HighlighterPainter old) => old.ink != ink || old.highlight != highlight;
}

/// A dashed loop with a small tail: the lasso symbol (CupertinoIcons has none that fits).
class _LassoGlyph extends StatelessWidget {
  const _LassoGlyph();

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return CustomPaint(size: Size.square(theme.size ?? 24), painter: _LassoPainter(theme.color ?? const Color(0xFF000000)));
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
