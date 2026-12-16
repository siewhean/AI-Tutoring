import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart' show FrictionSimulation;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HapticFeedback, SystemChannels;
import 'package:universal_ink/universal_ink.dart';

import '../ai_writing/ai_stage_layer.dart';
import '../clarify/clarify.dart';
import '../clarify/clarify_sheet.dart';
import '../conversation/conversation_model.dart';
import '../conversation/conversation_panel.dart';
import '../design/fluid_motion.dart';
import '../design/tokens.dart';
import '../g0/bakeoff_probe.dart';
import '../learning_progress/review_bank.dart';
import '../learning_progress/review_queue.dart';
import '../learning_progress/review_screen.dart';
import '../pdf/pdf_crop_sheet.dart';
import '../pdf/pdf_importer.dart';
import '../tutor_session/tutor_session.dart';
import '../tutor_session/tutor_setup.dart';
import 'align_guides.dart';
import 'custom_colours.dart';
import 'eraser.dart';
import 'finger_taps.dart';
import 'highlighter.dart';
import 'lasso.dart';
import 'notebook_panel.dart';
import 'notebook_prefs.dart';
import 'notebook_controller.dart';
import 'notebook_document.dart';
import 'page_export.dart';
import 'page_manager.dart';
import 'page_nav.dart';
import 'page_painters.dart';
import 'page_zoom.dart';
import 'paper.dart';
import 'photo_picker.dart';
import 'photos.dart';
import 'pencil_input.dart';
import 'shape_snap.dart';
import 'text_boxes.dart';
import 'text_layer.dart';
import 'tool_glyphs.dart';
import 'zoom_strip.dart';
import 'tutor_caption.dart';

import 'tool_options_popover.dart';
export 'tool_options_popover.dart' show ToolOptions;

part 'document_canvas.dart';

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
    this.photoPicker,
    this.pdfOutput = const SystemPdfOutput(),
  })  : _controller = controller,
        document = null,
        tutorForPage = null,
        conversationLog = null,
        initialPage = null,
        initialFound = null;

  const NotebookScreen.document({
    super.key,
    required NotebookDocumentController this.document,
    required this.title,
    this.tutorForPage,
    this.conversationLog,
    this.reviewQueue,
    this.reviewBank,
    this.pdfImporter,
    this.photoPicker,
    this.pdfOutput = const SystemPdfOutput(),
    this.initialPage,
    this.initialFound,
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

  /// Photos from the library or camera; the iPad's own picker when null on iOS.
  final PhotoPicker? photoPicker;

  /// Where an exported PDF goes: the share sheet or the print dialog.
  final PdfOutput pdfOutput;

  /// Opens the notebook at this page (0-based), with [initialFound] (page units) marked: where
  /// a search found the words.
  final int? initialPage;
  final Rect? initialFound;

  @override
  State<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends State<NotebookScreen> {
  NotebookController get c => widget.document?.activeController ?? widget._controller!;
  TutorSession? get tutor =>
      widget.document != null ? widget.tutorForPage?.call(widget.document!.activePageIndex) : widget.tutor;

  final DocumentCanvasController _docCanvasController = DocumentCanvasController();
  final Map<Tool, LayerLink> _toolLinks = {for (final t in Tool.values) t: LayerLink()};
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
    _shownTool = c.tool;
    BakeoffProbe.instance.start();
    final doc = widget.document, page = widget.initialPage;
    if (doc != null && page != null && page < doc.pageCount) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final found = widget.initialFound;
        _docCanvasController.scrollToPage(page, y: found?.top);
        if (found != null) doc.pages[page].showFound(found);
      });
    }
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
    _toolNoteTimer?.cancel();
    _toolNote.dispose();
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
    _noteTool();
    if (mounted) setState(() {});
  }

  Future<void> _setToolPlace(ToolPlace p) async {
    c.closeOptions();
    await c.prefs.setToolPlace(p);
    if (mounted) setState(() {});
  }

  // ---- Moving the tools: press and hold them anywhere, then drag to a corner or side.
  final GlobalKey _pageStackKey = GlobalKey();
  Offset? _toolsDrag; // the finger, in the page area's coordinates, while the tools move

  Offset? _inPageArea(Offset global) {
    final box = _pageStackKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.globalToLocal(global);
  }

  /// Where tools let go at [at] (page area coordinates) go: into the top bar when let go on
  /// it or in the top left, else the nearest corner or side.
  ToolPlace _dropPlace(Offset at, Size area) {
    if (at.dy < 0) return at.dx < area.width / 2 ? ToolPlace.topLeft : ToolPlace.topRight;
    return _ToolPaletteState.nearest(at, area);
  }

  void _toolsMoveStart(Offset global) {
    c.closeOptions();
    setState(() => _toolsDrag = _inPageArea(global));
  }

  void _toolsMoveUpdate(Offset global) => setState(() => _toolsDrag = _inPageArea(global));

  void _toolsMoveEnd(Offset global) {
    final at = _inPageArea(global);
    final box = _pageStackKey.currentContext?.findRenderObject() as RenderBox?;
    setState(() => _toolsDrag = null);
    if (at == null || box == null) return;
    HapticFeedback.selectionClick();
    unawaited(_setToolPlace(_dropPlace(at, box.size)));
  }

  Widget _toolsMover(Widget child) =>
      _ToolsMover(onStart: _toolsMoveStart, onMove: _toolsMoveUpdate, onEnd: _toolsMoveEnd, child: child);

  /// Where a tool's options open from its button: (button point, popover point, nudge).
  static (Alignment, Alignment, Offset) _optionsAnchor(ToolPlace p) => switch (p) {
        ToolPlace.topLeft => (Alignment.bottomLeft, Alignment.topLeft, const Offset(-Tokens.gap, Tokens.gap)),
        ToolPlace.topRight => (Alignment.bottomRight, Alignment.topRight, const Offset(Tokens.gap, Tokens.gap)),
        ToolPlace.left => (Alignment.centerRight, Alignment.centerLeft, const Offset(Tokens.gap * 2, 0)),
        ToolPlace.right => (Alignment.centerLeft, Alignment.centerRight, const Offset(-Tokens.gap * 2, 0)),
        ToolPlace.bottomLeft => (Alignment.topLeft, Alignment.bottomLeft, const Offset(-Tokens.gap, -Tokens.gap * 2)),
        ToolPlace.bottomRight => (Alignment.topRight, Alignment.bottomRight, const Offset(Tokens.gap, -Tokens.gap * 2)),
      };

  /// The tool's name, shown for a moment at the top centre whenever the tool changes.
  final ValueNotifier<String?> _toolNote = ValueNotifier(null);
  Timer? _toolNoteTimer;
  Tool? _shownTool;

  void _noteTool() {
    final t = c.tool;
    final was = _shownTool;
    _shownTool = t;
    if (was == null || was == t) return;
    _toolNote.value = Tokens.toolNames[t.index];
    _toolNoteTimer?.cancel();
    _toolNoteTimer = Timer(const Duration(milliseconds: 1200), () => _toolNote.value = null);
  }

  void _changed() {
    _noteTool();
    setState(() {});
  }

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
        printed: t.clarifyIsPrinted,
        prompt: t.clarifyIsPrinted ? (n) => 'Line $n of the picture: is this what it says?' : t.clarifyPrompt,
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

  /// Opens the zoom writing pane with its box near the top of what is on screen, or closes it.
  void _toggleZoomWriting() {
    c.closeOptions();
    if (c.stripOpen) {
      c.setStripOpen(false);
      return;
    }
    final doc = widget.document;
    final area = doc == null ? null : _docCanvasController.visiblePageRect(doc.pages.indexOf(c));
    final top = area == null ? 96.0 : area.top + 48;
    c.setStripOpen(true, at: Offset(ZoomStrip.margin, top));
  }

  /// Pastes what was copied in the middle of what is on screen of the page in use.
  Future<void> _pasteInView() async {
    c.closeOptions();
    final page = c;
    final doc = widget.document;
    final area = doc == null ? null : _docCanvasController.visiblePageRect(doc.pages.indexOf(page));
    const whole = Rect.fromLTWH(0, 0, Tokens.pageWidth, Tokens.pageHeight);
    final room = area?.intersect(whole);
    await page.paste((room == null || room.isEmpty ? whole : room).center);
  }

  PhotoPicker? get _photoPicker => widget.photoPicker ?? (Platform.isIOS ? DevicePhotoPicker() : null);

  /// A photo from the library or the camera, placed in the middle of what is on screen and
  /// picked with the lasso so it can be moved, resized or cropped straight away.
  Future<void> _insertPhoto({required bool camera}) async {
    final picker = _photoPicker;
    if (picker == null) return;
    c.closeOptions();
    final page = c;
    final doc = widget.document;
    try {
      final bytes = await picker.pick(camera: camera);
      if (bytes == null || !mounted) return;
      final area = doc == null ? null : _docCanvasController.visiblePageRect(doc.pages.indexOf(page));
      await page.insertPhoto(bytes, area: area);
    } on Object {
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (d) => CupertinoAlertDialog(
          title: Text(camera ? 'Camera Not Available' : 'Photo Could Not Be Added'),
          content: Text(camera
              ? 'Allow camera access for this app in Settings, then try again.'
              : 'Allow photo access for this app in Settings, or choose another photo.'),
          actions: [CupertinoDialogAction(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
        ),
      );
    }
  }

  bool _exporting = false;

  /// This page or the whole notebook as a PDF, to the share sheet ([print] false) or the
  /// print dialog. A notebook of more than one page asks which.
  Future<void> _exportPdf({required bool print}) async {
    if (_exporting) return;
    c.closeOptions();
    final doc = widget.document;
    var pages = [c];
    final exportable = doc?.pagesForExport ?? const <NotebookController>[];
    if (doc != null && exportable.length > 1) {
      final all = await showCupertinoModalPopup<bool>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: Text(print ? 'Print' : 'Export PDF'),
          actions: [
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(ctx, false), child: const Text('This Page')),
            CupertinoActionSheetAction(
                onPressed: () => Navigator.pop(ctx, true), child: Text('All ${exportable.length} Pages')),
          ],
          cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ),
      );
      if (all == null || !mounted) return;
      if (all) pages = exportable;
    }
    final title = widget.title;
    final size = MediaQuery.sizeOf(context);
    final from = Rect.fromLTWH(size.width - 60, MediaQuery.paddingOf(context).top + 4, 44, 44);
    _exporting = true;
    try {
      final bytes = await PageExport.pdf(pages, title: title);
      if (!mounted) return;
      if (print) {
        await widget.pdfOutput.print(bytes, title);
      } else {
        await widget.pdfOutput.share(bytes, PageExport.fileName(title), from: from);
      }
    } on Object {
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (d) => CupertinoAlertDialog(
          title: Text(print ? 'Could Not Print' : 'Could Not Export'),
          content: const Text('The PDF could not be made. Try again.'),
          actions: [CupertinoDialogAction(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
        ),
      );
    } finally {
      _exporting = false;
    }
  }

  /// Every page at a glance: open, reorder, duplicate, delete (with Undo) or add.
  Future<void> _openPages() async {
    final doc = widget.document;
    if (doc == null) return;
    c.closeOptions();
    var open = -1;
    await Navigator.of(context).push(CupertinoPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PageManagerScreen(document: doc, onOpenPage: (i) => open = i),
    ));
    if (!mounted) return;
    final to = open >= 0 ? open : doc.activePageIndex;
    doc.setActivePage(to);
    _docCanvasController.scrollToPage(to);
  }

  /// Paper for this page (blank, ruled, grid or dots), or the same for every page.
  Future<void> _more() async {
    final importer = widget.pdfImporter ?? (Platform.isIOS ? IosPdfImporter() : null);
    c.closeOptions();
    await showNotebookPanel(
      context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, refresh) {
        final page = c;
        final doc = widget.document;
        final t = tutor;
        // Run [action] after the panel closes (for anything that opens its own screen or sheet).
        VoidCallback close(FutureOr<void> Function() action) => () {
              Navigator.pop(ctx);
              unawaited(Future<void>.sync(action));
            };
        // Change something in place and show it on the switch.
        void flip(void Function() change) {
          change();
          refresh(() {});
          if (mounted) setState(() {});
        }

        return PanelBody(title: 'Notebook', children: [
          PanelTiles(tiles: [
            if (_photoPicker != null) ...[
              (CupertinoIcons.photo, 'Insert Photo', close(() => _insertPhoto(camera: false))),
              (CupertinoIcons.camera, 'Take Photo', close(() => _insertPhoto(camera: true))),
            ],
            if (page.canPaste) (CupertinoIcons.doc_on_clipboard, 'Paste', close(_pasteInView)),
            if (importer != null) (CupertinoIcons.doc_text, 'Import PDF Worksheet', close(_importPdfWorksheet)),
          ]),
          PanelSection(title: 'Page', children: [
            PaperPicker(
              value: page.paper,
              onChanged: (style) async {
                if (doc != null) {
                  await doc.setPaper(style);
                } else {
                  page.paper = style;
                }
                refresh(() {});
                if (mounted) setState(() {});
              },
            ),
            if (doc != null)
              PanelRow(
                icon: CupertinoIcons.square_stack_3d_up,
                label: 'Use ${page.paper.label} for Every Page',
                onTap: () async {
                  await doc.setPaper(page.paper, allPages: true);
                  refresh(() {});
                },
              ),
            if (doc != null)
              PanelRow(icon: CupertinoIcons.square_grid_2x2, label: 'Pages', opens: true, onTap: close(_openPages)),
            PanelSwitch(
              icon: CupertinoIcons.zoom_in,
              label: 'Zoom Writing',
              value: page.stripOpen,
              onChanged: (_) => flip(_toggleZoomWriting),
            ),
            if (page.questionRegion != null)
              PanelRow(
                icon: CupertinoIcons.clear_circled,
                label: 'Clear Question Selection',
                onTap: close(() => page.setQuestionRegion(null)),
              ),
            if (page.hasBackground)
              PanelRow(
                icon: CupertinoIcons.trash,
                label: 'Remove Worksheet Background',
                destructive: true,
                onTap: close(page.clearBackground),
              ),
          ]),
          PanelSection(title: 'Share', children: [
            PanelRow(icon: CupertinoIcons.share, label: 'Export PDF', onTap: close(() => _exportPdf(print: false))),
            PanelRow(icon: CupertinoIcons.printer, label: 'Print', onTap: close(() => _exportPdf(print: true))),
          ]),
          PanelSection(title: 'Tools', children: [
            ToolPlacePicker(
              value: page.prefs.toolPlace,
              onChanged: (p) async {
                await _setToolPlace(p);
                refresh(() {});
              },
            ),
            PanelSwitch(
              icon: CupertinoIcons.zoom_in,
              label: 'Pinch to Zoom',
              value: page.prefs.pinchZoom,
              onChanged: (on) async {
                await page.prefs.setPinchZoom(on);
                refresh(() {});
              },
            ),
            ToolListEditor(
              tools: [
                for (final name in page.prefs.toolOrder)
                  (
                    id: name,
                    label: Tokens.toolNames[Tool.values.byName(name).index],
                    glyph: _toolGlyph(page, Tool.values.byName(name)),
                  ),
              ],
              hidden: page.prefs.hiddenTools,
              onReorder: (order) async {
                await page.prefs.setToolOrder(order);
                refresh(() {});
                if (mounted) setState(() {});
              },
              onHidden: (name, hide) async {
                await page.prefs.setToolHidden(name, hide);
                // A hidden tool cannot stay in hand: take the first one still shown.
                if (hide && page.tool.name == name) page.setTool(page.shownTools.first);
                refresh(() {});
                if (mounted) setState(() {});
              },
            ),
            PanelSwitch(
              icon: CupertinoIcons.pencil,
              label: 'Pressure Sensitivity',
              value: page.prefs.pressure,
              onChanged: (on) async {
                await page.prefs.setPressure(on);
                refresh(() {});
              },
            ),
            PanelSwitch(
              icon: CupertinoIcons.hand_draw,
              label: 'Draw with Finger',
              value: page.fingerDraws,
              onChanged: (on) => flip(() => page.fingerDraws = on),
            ),
          ]),
          PanelSection(title: 'Tutor', children: [
            if (widget.reviewQueue != null && widget.reviewBank != null)
              PanelRow(
                icon: CupertinoIcons.book,
                label: 'Review',
                detail: widget.reviewQueue!.due.isEmpty ? null : '${widget.reviewQueue!.due.length} due',
                opens: true,
                onTap: close(_openReview),
              ),
            PanelSwitch(
              icon: CupertinoIcons.pencil_outline,
              label: 'Tutor Ink',
              value: page.showTutorInk,
              onChanged: (_) => flip(page.toggleTutorInk),
            ),
            if (t != null && t.hasSpeech)
              PanelSwitch(
                icon: CupertinoIcons.speaker_2,
                label: 'Tutor Voice',
                value: t.speechEnabled,
                onChanged: (_) => flip(t.toggleSpeech),
              ),
            PanelSwitch(
              icon: CupertinoIcons.list_number,
              label: 'Line Labels',
              value: page.showLines,
              onChanged: (_) => flip(page.toggleLines),
            ),
            if (t != null && t.canRedeemInvite)
              PanelRow(
                icon: CupertinoIcons.person_badge_plus,
                label: t.isSignedIn ? 'Tutor Access (Connected)' : 'Enter Invite Code',
                opens: true,
                onTap: close(_enterInviteCode),
              ),
            if (t?.datasetRecorder != null)
              PanelSwitch(
                icon: CupertinoIcons.waveform,
                label: 'Record OCR Samples (${t!.datasetRecorder!.sampleCount})',
                value: t.datasetRecorder!.enabled,
                onChanged: (on) async {
                  await t.datasetRecorder!.setEnabled(on);
                  refresh(() {});
                },
              ),
            if (t?.datasetRecorder != null && t!.datasetRecorder!.sampleCount > 0)
              PanelRow(
                icon: CupertinoIcons.trash,
                label: 'Clear Recorded OCR Samples',
                destructive: true,
                onTap: () async {
                  await t.datasetRecorder!.clearAll();
                  refresh(() {});
                },
              ),
            if (BakeoffProbe.enabled)
              PanelRow(
                icon: CupertinoIcons.chart_bar,
                label: 'Save G0 Results',
                onTap: close(() async {
                  final f = await BakeoffProbe.instance.save(device: 'iPad Air 5', note: 'G0 Flutter run');
                  if (!mounted) return;
                  await showCupertinoDialog<void>(
                    context: context,
                    builder: (d) => CupertinoAlertDialog(
                      title: const Text('G0 Results Saved'),
                      content: Text(f.uri.pathSegments.last),
                      actions: [CupertinoDialogAction(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
                    ),
                  );
                }),
              ),
          ]),
        ]);
      }),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    tutor?.player.reducedMotion = reduceMotion;
    final active = tutor != null &&
        (tutor!.phase == TutorPhase.reading ||
            tutor!.phase == TutorPhase.checking ||
            tutor!.phase == TutorPhase.speaking);

    final doc = widget.document;
    final PageNav? nav = doc != null
        ? PageNav(
            number: doc.activePageIndex + 1,
            count: doc.pageCount,
            onPrevious:
                doc.activePageIndex > 0 ? () => _docCanvasController.scrollToPage(doc.activePageIndex - 1) : null,
            onNext: doc.activePageIndex + 1 < doc.pageCount
                ? () => _docCanvasController.scrollToPage(doc.activePageIndex + 1)
                : null,
            onAdd: () => unawaited(() async {
              await doc.addPage();
              _docCanvasController.scrollToPage(doc.pageCount - 1);
            }()),
            onPages: () => unawaited(_openPages()),
          )
        : widget.pages;

    final place = c.prefs.toolPlace;
    final pageStack = Stack(key: _pageStackKey, children: [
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
      if (place.floating)
        Positioned.fill(
          child: Opacity(
            opacity: _toolsDrag == null ? 1 : 0.35,
            child: _ToolPalette(
              controller: c,
              links: _toolLinks,
              place: place,
              liftAbove: nav != null,
              onPlace: _setToolPlace,
              mover: _toolsMover,
            ),
          ),
        ),
      if (_toolsDrag case final at?)
        Positioned.fill(
          child: IgnorePointer(
            child: LayoutBuilder(builder: (context, box) {
              final area = Size(box.maxWidth, box.maxHeight);
              final target = _dropPlace(at, area);
              return _ToolsDropPreview(
                place: target,
                area: area,
                finger: at,
                liftAbove: nav != null,
                tools: c.shownTools.length,
              );
            }),
          ),
        ),
      // The tool just picked, for a moment, so the student knows what is in hand.
      Positioned(
        top: Tokens.gap,
        left: 0,
        right: 0,
        child: IgnorePointer(
          child: ValueListenableBuilder<String?>(
            valueListenable: _toolNote,
            builder: (context, note, _) => Center(child: _TapNote(note)),
          ),
        ),
      ),
      if (c.optionsFor != null)
        // Options open beside their own tool button, never in the top centre.
        Positioned(
          top: 0,
          left: 0,
          child: CompositedTransformFollower(
            link: _toolLinks[c.optionsFor]!,
            showWhenUnlinked: false,
            targetAnchor: _optionsAnchor(place).$1,
            followerAnchor: _optionsAnchor(place).$2,
            offset: _optionsAnchor(place).$3,
            child: ToolOptions(controller: c),
          ),
        ),
    ]);
    final notesCanvas = Column(children: [
      Expanded(child: pageStack),
      if (c.stripOpen) ZoomStripPane(controller: c),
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
              links: _toolLinks,
              toolsInBar: !place.floating,
              mover: _toolsMover,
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
    required this.onStop,
    required this.onMore,
    required this.links,
    required this.conversationOpen,
    required this.onToggleConversation,
    this.toolsInBar = true,
    this.mover,
  });

  /// Wraps the tools so pressing and holding them, then dragging, moves them.
  final Widget Function(Widget)? mover;

  /// Whether the drawing tools stand in this bar (otherwise they float over the page).
  final bool toolsInBar;

  /// The width kept empty at the top centre of the screen. iPadOS keeps that strip for its
  /// own multitasking control and cancels every second quick tap there (measured on iPad
  /// Air 5, 9 Dec: 10 fast taps undid 5 strokes), so no button may sit in it.
  static const double systemStrip = 160;

  final String title;
  final NotebookController controller;

  /// One link per tool button, so its options popover can hang under that button.
  final Map<Tool, LayerLink> links;
  final bool conversationOpen;
  final VoidCallback onToggleConversation;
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

    final tools = toolsInBar
        ? (mover ?? (w) => w)(Row(mainAxisSize: MainAxisSize.min, children: _toolButtons(c, links)))
        : const SizedBox.shrink();

    final mark = _MarkButton(active: tutorActive, onPressed: tutorActive ? onStop : onMark);
    final more = _IconButton(icon: CupertinoIcons.ellipsis_circle, label: 'More', onPressed: onMore);
    final conversation = _IconButton(
      icon: CupertinoIcons.chat_bubble_2,
      label: 'Tutor Conversation',
      selected: conversationOpen,
      onPressed: onToggleConversation,
    );
    final actions = Row(mainAxisSize: MainAxisSize.min, children: [
      _TextButton(label: 'Hint', onPressed: onHint),
      _TextButton(label: 'Ask', onPressed: onAsk),
      conversation,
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
                  conversation,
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
  int? _pointer;
  Offset _from = Offset.zero;
  Duration _at = Duration.zero;
  bool _moved = false;

  /// A press that moves further than this is a drag, not a tap.
  static const double _slop = 18;

  /// iPadOS takes back every second quick tap along the top of the screen while it checks for
  /// its own swipe (measured on iPad Air 5: a PointerCancel about 70 ms after the touch, at the
  /// centre on 9 Dec and again at the left on 13 Dec). A press that was cancelled this soon,
  /// without moving, was a tap the system kept, so it still counts.
  static const Duration cancelledTap = Duration(milliseconds: 300);

  void _setDown(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  void _onDown(PointerDownEvent e) {
    if (_pointer != null) return;
    _pointer = e.pointer;
    _from = e.position;
    _at = e.timeStamp;
    _moved = false;
    _setDown(true);
  }

  void _onMove(PointerMoveEvent e) {
    if (e.pointer != _pointer || _moved) return;
    if ((e.position - _from).distance > _slop) {
      _moved = true;
      _setDown(false);
    }
  }

  void _onUp(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _setDown(false);
    final box = context.findRenderObject() as RenderBox?;
    final inside = box != null && (Offset.zero & box.size).contains(box.globalToLocal(e.position));
    // A press held this long was the start of moving the tools, not a tap.
    final held = e.timeStamp - _at >= _ToolsMover.hold;
    if (!_moved && inside && !held) widget.onPressed?.call();
  }

  void _onCancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _setDown(false);
    if (!_moved && e.timeStamp - _at <= cancelledTap) widget.onPressed?.call();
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
      // A raw Listener, not a tap recogniser: it acts on lift with no gesture arena wait, and it
      // can count a tap the system cancelled (see cancelledTap).
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: enabled ? _onDown : null,
        onPointerMove: enabled ? _onMove : null,
        onPointerUp: enabled ? _onUp : null,
        onPointerCancel: enabled ? _onCancel : null,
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
            // Centred at its own 24 points, never stretched to the 44 point button.
            child: Center(child: widget.glyph ?? Icon(widget.icon)),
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
/// How a page sits inside the continuous [DocumentCanvas]: the document scrolls and zooms, and
/// the page only takes the Pencil (and fingers, when finger drawing is on).
class _Embedding {
  const _Embedding({
    required this.optionsOwner,
    required this.claim,
    required this.onWriting,
    required this.onActivate,
    required this.zoom,
  });

  /// The page whose tool options are showing (the active page).
  final NotebookController optionsOwner;

  /// Tells the document a touch is the page's, so it does not also scroll.
  final bool Function(int pointer) claim;

  /// The page started (true) or finished (false) a stroke.
  final void Function(bool writing) onWriting;

  /// A stroke started here, so this becomes the active page (Undo, the toolbar).
  final VoidCallback onActivate;

  /// The document's zoom, so screen-point distances stay screen points.
  final double zoom;
}

class _PageCanvas extends StatefulWidget {
  const _PageCanvas({required this.controller, this.embedded});
  final NotebookController controller;

  /// Set when the page is one of a document's pages rather than the whole canvas.
  final _Embedding? embedded;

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

  /// The loop the current selection was drawn with (page units), kept as its region: a touch
  /// anywhere inside it moves the selection. Null after a tap pick or once nothing is picked.
  List<Offset>? _region;
  List<Offset>? get _liveRegion => c.hasSelection ? _region : null;

  // A snapped line or shape picked alone is edited by its ends or corners.
  int _vertex = 0; // the end or corner being dragged
  List<Offset>? _corners, _liveCorners; // before and during the drag (page units)

  /// The ends or corners of the one snapped line or shape selected, or null.
  List<Offset>? get _editCorners {
    if (c.selection.length != 1 || c.selectionHasItems) return null;
    final s = c.page.strokes[c.selection.single];
    return s == null ? null : ShapeSnap.editableCorners(s.points);
  }

  /// The area the selection's notes and photos cover (page units), for its box.
  Rect? get _itemsBox {
    Rect? r;
    for (final b in c.selectedTexts) {
      final tr = TextBoxes.rectOf(b);
      r = r == null ? tr : r.expandToInclude(tr);
    }
    for (final ph in c.selectedPhotos) {
      r = r == null ? ph.frame : r.expandToInclude(ph.frame);
    }
    return r;
  }

  _LassoDrag _drag = _LassoDrag.none;
  Offset _dragFrom = Offset.zero; // page units
  Offset _anchor = Offset.zero; // resize anchor, page units
  List<double>? _dragMatrix;
  int _selVersion = 0;
  String _toolKind = 'stylus';
  // A picked photo being moved, resized or cropped: how it looks now, before it is saved.
  PagePhoto? _photoLive;
  PhotoHandle _photoGrab = PhotoHandle.none;
  Offset _photoFrom = Offset.zero; // page units

  /// One screen point, in page units, at the zoom the page is shown.
  double get _screenPt => 1 / ((_t?.scale ?? 1) * (widget.embedded?.zoom ?? 1));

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

  Offset _handFrom = Offset.zero; // where the first finger landed
  bool _panning = false; // one finger has moved past the slop and is scrolling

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

  // Alignment guides while a selection moves or resizes, or a snapped shape follows the
  // Pencil: what can be lined up with (gathered when the drag starts) and the guides showing.
  AlignTargets? _targets;
  final ValueNotifier<List<Guide>> _guides = ValueNotifier(const []);
  final ValueNotifier<List<Stroke>> _aligned = ValueNotifier(const []); // ink being lined up with

  // ---- Text tool: a tap places or edits a typed note; the Pencil drags one to move it.
  TextBox? _editing; // the note being typed in
  final TextEditingController _typing = TextEditingController();
  final FocusNode _typingFocus = FocusNode(debugLabel: 'text box');
  Timer? _keyboardTimer;
  String? _textMoving; // the note under the Pencil
  Offset _textFrom = Offset.zero, _textMoveBy = Offset.zero; // page units
  bool _textDragged = false;
  int? _textTouch; // a finger that may be a tap to place a note
  bool _closingNote = false; // this touch landed while a note was open
  Offset _textTouchAt = Offset.zero;

  /// The editor's area on screen (local), so touches inside it go to the text field.
  Rect? _editorRect(PageTransform t) {
    final b = _editing;
    if (b == null) return null;
    final r = TextBoxes.rectOf(b.copyWith(text: _typing.text));
    return Rect.fromPoints(t.toScreen(r.left, r.top), t.toScreen(r.right, r.bottom)).inflate(8);
  }

  void _textDown(Offset p) {
    final hit = TextBoxes.hit(c.text.boxes, p);
    _textFrom = p;
    _textDragged = false;
    _textMoving = hit?.id;
    _textMoveBy = Offset.zero;
  }

  void _textMove(Offset p) {
    if (_textMoving == null) return;
    final d = p - _textFrom;
    final screen = (_t?.scale ?? 1) * (widget.embedded?.zoom ?? 1);
    if (!_textDragged && d.distance * screen < 8) return;
    _textDragged = true;
    setState(() => _textMoveBy = d);
  }

  Future<void> _textUp(Offset p) async {
    final id = _textMoving;
    _textMoving = null;
    final moved = c.text.byId(id ?? '');
    if (moved != null && _textDragged) {
      final r = TextBoxes.rectOf(moved);
      final at = Offset(
        (moved.at.dx + _textMoveBy.dx).clamp(0.0, Tokens.pageWidth - r.width).toDouble(),
        (moved.at.dy + _textMoveBy.dy).clamp(0.0, Tokens.pageHeight - r.height).toDouble(),
      );
      setState(() => _textMoveBy = Offset.zero);
      await c.putText(moved.copyWith(at: at));
      return;
    }
    await _textTap(p, hit: moved);
  }

  /// A tap with the text tool: edit the note under it, or start a new one there. While a
  /// note is open, a tap away from it only closes it (and the keyboard), as in Notes.
  Future<void> _textTap(Offset p, {TextBox? hit}) async {
    hit ??= TextBoxes.hit(c.text.boxes, p);
    if (hit != null && hit.id == _editing?.id) return;
    final wasEditing = _editing != null || _closingNote;
    _closingNote = false;
    await _commitTyping();
    if (!mounted || (wasEditing && hit == null)) return;
    final fresh = hit == null;
    var box = hit ??
        TextBox(
          id: c.newId('t'),
          at: Offset.zero,
          text: '',
          color: c.penHex,
        );
    if (fresh) {
      // The tap marks where the first line sits; the note fits inside the page.
      final width = math.min(TextBox.defaultWidth, math.max(160.0, Tokens.pageWidth - p.dx - 16));
      final x = p.dx.clamp(0.0, Tokens.pageWidth - width).toDouble();
      final y = (p.dy - box.size * TextBoxes.lineHeight / 2).clamp(0.0, Tokens.pageHeight - 40).toDouble();
      box = box.copyWith(at: Offset(x, y), width: width);
    }
    setState(() {
      _editing = box;
      _typing.text = box.text;
    });
    // Once the field is on screen, so it takes focus and the keyboard comes up.
    _typingFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing?.id == box.id && !_typingFocus.hasFocus) _typingFocus.requestFocus();
    });
    // Ask for the keyboard again once the touch is over, as a tap inside the field does: on
    // the iPad, focus given during the tap itself left the keyboard down (16 Dec).
    _keyboardTimer?.cancel();
    _keyboardTimer = Timer(const Duration(milliseconds: 150), () {
      if (!mounted || _editing?.id != box.id) return;
      if (!_typingFocus.hasFocus) _typingFocus.requestFocus();
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
    });
  }

  /// Saves the note being typed (an emptied note is removed) and stops editing.
  Future<void> _commitTyping() async {
    final b = _editing;
    if (b == null) return;
    final text = _typing.text;
    if (mounted) setState(() => _editing = null);
    if (_typingFocus.hasFocus) _typingFocus.unfocus();
    final had = c.text.byId(b.id);
    if (had == null && text.trim().isEmpty) return; // a new note left empty
    if (had != null && had.text == text) return;
    await c.putText(b.copyWith(text: text));
  }

  /// Four screen points, in page units at the current zoom.
  double get _alignTol => AlignTargets.screenTolerance / ((_t?.scale ?? 1) * (widget.embedded?.zoom ?? 1));

  void _startGuides({Set<String> skip = const {}}) =>
      _targets = AlignTargets.of(c.page.strokes.values, skip: skip, pageW: Tokens.pageWidth, pageH: Tokens.pageHeight);

  /// Shows [a]'s guides, with a light tick each time something new lines up.
  void _showGuides(AlignSnap a) {
    final was = _guides.value;
    if (a.aligned && !_sameGuides(was, a.guides)) HapticFeedback.selectionClick();
    if (a.guides.isEmpty && was.isEmpty) return;
    _aligned.value = [
      for (final id in a.targets)
        if (c.page.strokes[id] case final s?) s
    ];
    _guides.value = a.guides;
  }

  static bool _sameGuides(List<Guide> a, List<Guide> b) => a.length == b.length && a.every(b.contains);

  void _endGuides() {
    _targets = null;
    _aligned.value = const [];
    _guides.value = const [];
  }

  /// The tool the current stroke started with: a double tap or toolbar tap while the Pencil
  /// is down changes the next stroke, never this one.
  Tool? _strokeTool;

  static const double _holdSlop = 5; // screen points

  void _held(Offset screen, InkPoint page) {
    _lastPoint = page;
    if ((screen - _holdAt).distance * (widget.embedded?.zoom ?? 1) <= _holdSlop && _holdTimer != null) return;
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
        HapticFeedback.selectionClick();
        _live.replace(Highlighter.straight(pts.first, last), const []);
      } else if (_strokeTool == Tool.pen && _snap == null && c.snapShapes) {
        // Pen: a line, triangle, rectangle, circle or ellipse snaps clean; writing stays.
        final snap = ShapeSnap.recognise(pts,
            ruleSpacing: c.paper == PaperStyle.ruled ? Tokens.ruleSpacing : null, pageHeight: Tokens.pageHeight);
        if (snap == null) return;
        HapticFeedback.selectionClick();
        _snap = _snapBase = snap;
        _snapFrom = Offset(last.x, last.y);
        _startGuides();
        _live.replace(snap.points, const []);
      }
    });
  }

  /// [base] following the Pencil to [to], then nudged onto any alignment guide: a line's or
  /// arrow's free end or a box's moving corner locks onto a mark; anything else grows or
  /// shrinks until an edge meets one. A level line only slides along itself, so it stays level.
  ShapeSnap _alignedFollow(ShapeSnap base, Offset to) {
    var s = base.follow(_snapFrom, to);
    final targets = _targets;
    if (targets == null) return s;
    final tol = _alignTol;
    final h = base.handle(_snapFrom, to);
    var a = AlignSnap.none;
    if ((s.shape == SnapShape.line || s.shape == SnapShape.arrow) && h != null) {
      final d = h - s.corners.first;
      final level = d.dy.abs() < 0.01, upright = d.dx.abs() < 0.01;
      final diagonal = !level && !upright && (d.dx.abs() - d.dy.abs()).abs() < 0.01;
      if (!diagonal) {
        a = targets.point(h, tol, x: !upright, y: !level);
        if (a.aligned) s = s.lineTo(h + a.delta);
      }
    } else if (h != null) {
      a = targets.point(h, tol);
      if (a.aligned) s = base.follow(_snapFrom, to + a.delta);
    } else if (s.points.length > 1) {
      final pivot = base.pivot;
      a = targets.scaled(AlignTargets.boundsOf(s.points), pivot, tol);
      if (a.aligned) s = base.follow(_snapFrom, pivot + (to - pivot) * a.scale);
    }
    _showGuides(a);
    return s;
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
        note = c.undoNote;
        if (c.canUndo) await c.undo();
      case FingerTap.redo:
        note = c.redoNote;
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
    if (widget.embedded != null) return true; // the document scrolls and zooms
    if (_pointer != null) return true; // the Pencil is writing: a touch now is the hand
    if (e.radiusMajor > palmRadius) return true;
    _stopFling();
    if (_touches.isEmpty) {
      _tapView = _view;
      _handFrom = e.localPosition;
      _panning = false;
    }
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
    // One finger scrolls only past the touch slop, so a settling hand never shifts the page.
    if (_pinching) {
      _panning = true;
    } else if (!_panning) {
      if ((e.localPosition - _handFrom).distance < kTouchSlop) return true;
      _panning = true; // then catches up from where the finger landed, as UIScrollView does
    }
    final focal = _focal;
    final next = _pinching
        ? PageZoom.pinch(
            _gestureStart, _focalStart, focal, _spanStart > 0 && c.prefs.pinchZoom ? _span / _spanStart : 1)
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
    _typingFocus.addListener(() {
      if (!_typingFocus.hasFocus) unawaited(_commitTyping());
    });
  }

  @override
  void dispose() {
    _pencilSub?.cancel();
    _typing.dispose();
    _typingFocus.dispose();
    _eraserAt.dispose();
    _loop.dispose();
    _keyboardTimer?.cancel();
    _flingTicker.dispose();
    _tapNoteTimer?.cancel();
    _holdTimer?.cancel();
    _pasteTimer?.cancel();
    _guides.dispose();
    _aligned.dispose();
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
        final follows =
            (_strokeTool == Tool.pen && _snap == null) || (_strokeTool == Tool.highlighter && !_straightened);
        if (_pointer != null && follows && _toolKind == 'stylus') _showNative();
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
                pressure: c.prefs.pressure ? s.force : 0.5, tiltRad: s.tilt, azimuthRad: s.azimuth);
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
    // Pressure Sensitivity off: every point at the same middle pressure, so the line is even.
    final double? pressure = !c.prefs.pressure
        ? 0.5
        : hasPressure
            ? ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin)).clamp(0.0, 1.0).toDouble()
            : null;
    final double? tilt = e.kind == PointerDeviceKind.stylus ? e.tilt.clamp(0.0, 1.571).toDouble() : null;
    final double? azimuth = e.kind == PointerDeviceKind.stylus
        ? ((e.orientation + 2 * math.pi) % (2 * math.pi)).clamp(0.0, 6.284).toDouble()
        : null;
    return InkPoint(p.dx, p.dy, (e.timeStamp - _strokeStart!).inMilliseconds,
        pressure: pressure, tiltRad: tilt, azimuthRad: azimuth);
  }

  /// The touch that closed the tool options. It only closes them: it draws, erases, selects
  /// and scrolls nothing until it lifts (sh, 13 Dec).
  int? _dismissing;

  /// Touches that landed on a floating bar (the selection's or a photo's actions, or Paste):
  /// the bar's buttons take them, and the page draws, selects and scrolls nothing with them.
  final Set<int> _barTouches = {};

  /// A floating bar at its normal size however far the notebook is zoomed: [place] lays it
  /// out in screen points (it gets the page transform and size as they look on screen), and
  /// the result is shrunk back by the zoom the notebook applies around this page.
  Positioned _unzoomed(PageTransform t, Size view, Positioned Function(PageTransform t, Size view) place) {
    final z = widget.embedded?.zoom ?? 1;
    if (z == 1) return place(t, view);
    final p = place(PageTransform(t.scale * z, t.offset * z), view * z);
    return Positioned(
      left: p.left == null ? null : p.left! / z,
      top: p.top == null ? null : p.top! / z,
      child: Transform.scale(scale: 1 / z, alignment: Alignment.topLeft, child: p.child),
    );
  }

  Positioned _shield(Positioned p) => Positioned(
        left: p.left,
        top: p.top,
        right: p.right,
        bottom: p.bottom,
        width: p.width,
        height: p.height,
        child: Listener(
          onPointerDown: (e) {
            _barTouches.add(e.pointer);
            widget.embedded?.claim(e.pointer);
          },
          child: p.child,
        ),
      );

  /// Where a lasso press-and-hold offered Paste (screen point, page point). It goes with
  /// Paste or with the next touch, which does nothing else (like closing tool options).
  (Offset, Offset)? _pasteAt;
  Timer? _pasteTimer;
  Offset _pasteFrom = Offset.zero;

  /// The zoom writing box shows on the page in use only.
  bool get _stripHere => c.stripOpen && (widget.embedded == null || identical(widget.embedded!.optionsOwner, c));

  /// The touch dragging the zoom writing box by its handle, and where on the box it took hold.
  int? _stripGrab;
  Offset? _stripGrabFrom;

  Positioned _stripHandle(PageTransform t) {
    // On the box's left edge, halfway down, so it stays in view even at the top of the page.
    final edge = t.toScreen(c.stripAt.dx, c.stripAt.dy + c.stripSize.height / 2);
    return Positioned(
      left: edge.dx - Tokens.minTarget / 2,
      top: edge.dy - Tokens.minTarget / 2,
      child: Listener(
        onPointerDown: (e) {
          _stripGrab = e.pointer;
          _stripGrabFrom = null;
          widget.embedded?.claim(e.pointer);
        },
        child: Semantics(
          container: true,
          label: 'Zoom writing box',
          hint: 'Drag to move',
          child: Container(
            width: Tokens.minTarget,
            height: Tokens.minTarget,
            alignment: Alignment.center,
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: CupertinoColors.systemBlue.resolveFrom(context),
              ),
              child: const Icon(CupertinoIcons.move, size: 18, color: Color(0xFFFFFFFF)),
            ),
          ),
        ),
      ),
    );
  }

  void _down(PointerDownEvent e, PageTransform t) {
    if (c.found != null) c.showFound(null); // the search mark goes with the next touch
    if (e.pointer == _stripGrab) {
      _stripGrabFrom = c.stripAt - t.toPage(e.localPosition);
      return;
    }
    if (_barTouches.contains(e.pointer)) return;
    if (_pasteAt != null && _pointer == null) {
      setState(() => _pasteAt = null);
      _dismissing = e.pointer;
      widget.embedded?.claim(e.pointer);
      return;
    }
    final owner = widget.embedded?.optionsOwner ?? c;
    if (owner.optionsFor != null && _pointer == null) {
      owner.closeOptions();
      _dismissing = e.pointer;
      widget.embedded?.claim(e.pointer);
      return;
    }
    if (e.pointer == _dismissing) return;
    if (_editorRect(t)?.contains(e.localPosition) ?? false) return; // the text field's own touch
    // A touch away from an open note closes it; the field may lose focus before the lift.
    _closingNote = c.tool == Tool.text && _editing != null;
    if (c.tool == Tool.text && e.kind == PointerDeviceKind.touch && _pointer == null) {
      _textTouch = e.pointer; // a finger tap places a note; a drag still scrolls
      _textTouchAt = e.localPosition;
    }
    if (_navDown(e)) return;
    if (_pointer != null || !_accepts(e)) return;
    // With finger drawing on, a resting palm still never draws.
    if (e.kind == PointerDeviceKind.touch && e.radiusMajor > palmRadius) return;
    if (_touches.isNotEmpty) {
      // A palm that landed just before the Pencil stops scrolling and is never a tap.
      _taps.reset();
      _stopFling();
      _panning = false;
      setState(_touches.clear);
    }
    c.closeOptions();
    _pointer = e.pointer;
    final embed = widget.embedded;
    if (embed != null) {
      embed.claim(e.pointer);
      embed.onWriting(true);
      embed.onActivate();
    }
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
      case Tool.text:
        _textDown(t.toPage(e.localPosition));
    }
  }

  void _move(PointerMoveEvent e, PageTransform t) {
    if (e.pointer == _stripGrab) {
      final from = _stripGrabFrom;
      if (from != null) c.moveStripTo(t.toPage(e.localPosition) + from);
      return;
    }
    if (e.pointer == _dismissing || _barTouches.contains(e.pointer)) return;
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
          final s = _snap = _alignedFollow(base, Offset(p.x, p.y));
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
          // The highlighter uses the Pencil's 240 Hz samples too, so fast marks stay smooth.
          if (_toolKind == 'stylus' && !_nativeDone && _native.length >= 2) {
            _showNative();
          } else {
            _live.add(p);
          }
          _held(e.localPosition, p);
        }
      case Tool.eraser:
        _erase(e, t);
      case Tool.lasso:
        _lassoMove(e, t);
      case Tool.text:
        _textMove(t.toPage(e.localPosition));
    }
  }

  Future<void> _up(PointerEvent e) async {
    if (e.pointer == _stripGrab) {
      _stripGrab = _stripGrabFrom = null;
      return;
    }
    if (_barTouches.remove(e.pointer)) return;
    if (e.pointer == _dismissing) {
      _dismissing = null;
      return;
    }
    if (e.pointer == _textTouch) {
      _textTouch = null;
      final t = _t;
      if (t != null && (e.localPosition - _textTouchAt).distance < kTouchSlop && c.tool == Tool.text) {
        unawaited(_textTap(t.toPage(e.localPosition)));
      }
    }
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    _pointer = null;
    widget.embedded?.onWriting(false);
    _endGuides();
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
        var points = _live.take();
        final native = _native, start = _strokeStart;
        if (!_straightened && kind == 'stylus' && native.isNotEmpty) {
          if (!_nativeDone) {
            final done = _nativeEnded ??= Completer<void>();
            await done.future.timeout(const Duration(milliseconds: 60), onTimeout: () {});
          }
          final hi = _nativePoints(native, start);
          if (hi != null && hi.length >= points.length) points = hi;
        }
        await c.commitStroke(points, tool: kind, highlight: true);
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
      case Tool.text:
        final t = _t;
        if (t != null) await _textUp(t.toPage(e.localPosition));
    }
  }

  void _cancel(PointerCancelEvent e) {
    if (e.pointer == _stripGrab) {
      _stripGrab = _stripGrabFrom = null;
      return;
    }
    if (_barTouches.remove(e.pointer)) return;
    if (e.pointer == _dismissing) {
      _dismissing = null;
      return;
    }
    if (e.pointer == _textTouch) _textTouch = null;
    if (e.pointer == _pointer && _textMoving != null) {
      _textMoving = null;
      _textMoveBy = Offset.zero;
    }
    if (_navEnd(e)) return;
    if (e.pointer != _pointer) return;
    // A lasso loop that was really drawn still closes and selects when iPadOS cancels the
    // touch at the lift (it can, near the screen edges): the loop was meant, not stray.
    if (c.tool == Tool.lasso &&
        _drag == _LassoDrag.loop &&
        _loop.value.length >= 3 &&
        !Lasso.isTap(_loop.value, 10 * _screenPt)) {
      _pointer = null;
      widget.embedded?.onWriting(false);
      unawaited(_lassoUp().then((_) {
        if (mounted) setState(() => _selVersion++);
      }));
      return;
    }
    _pointer = null;
    widget.embedded?.onWriting(false);
    _endGuides();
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
    _pasteTimer?.cancel();
    _pasteTimer = null;
    setState(() {
      _drag = _LassoDrag.none;
      _dragMatrix = null;
      _corners = _liveCorners = null;
      _photoLive = null;
      _photoGrab = PhotoHandle.none;
      _selVersion++;
    });
  }

  // ---- Lasso ------------------------------------------------------------------------------

  void _lassoDown(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    final picked = c.selectedPhoto == null ? null : c.photos.byId(c.selectedPhoto!);
    if (picked != null && !picked.locked) {
      final grab = PhotoGeometry.handleAt(picked.frame, p, 22 * _screenPt, cropping: c.croppingPhoto);
      if (grab != PhotoHandle.none) {
        if (grab == PhotoHandle.inside) _startGuides();
        setState(() {
          _drag = _LassoDrag.photo;
          _photoGrab = grab;
          _photoFrom = p;
          _photoLive = picked;
        });
        return;
      }
    }
    final corners = _editCorners;
    if (corners != null) {
      for (var i = 0; i < corners.length; i++) {
        if ((t.toScreen(corners[i].dx, corners[i].dy) - e.localPosition).distance <= 22) {
          setState(() {
            _drag = _LassoDrag.vertex;
            _vertex = i;
            _corners = corners;
            _liveCorners = corners;
          });
          return;
        }
      }
    }
    final box = selectionBox(c.page, c.selection, null, extra: _itemsBox);
    if (box != null) {
      final knob = SelectionStyle.rotateHandle(t.toScreen(box.left, box.top), t.toScreen(box.right, box.top));
      final line = corners != null && corners.length == 2;
      if (!c.selectionHasItems && !line && (knob - e.localPosition).distance <= 26) {
        final pts = Lasso.pointBounds(c.selectedStrokes)!;
        setState(() {
          _drag = _LassoDrag.rotate;
          _anchor = pts.center;
          _dragFrom = p;
        });
        return;
      }
      // Any corner resizes, from the opposite corner (not for an edited shape: its own
      // corners are its handles).
      if (corners == null) {
        final pts = c.selectionBounds!;
        final grips = [
          (box.topLeft, pts.bottomRight),
          (box.topRight, pts.bottomLeft),
          (box.bottomLeft, pts.topRight),
          (box.bottomRight, pts.topLeft),
        ];
        for (final (grip, anchor) in grips) {
          if ((t.toScreen(grip.dx, grip.dy) - e.localPosition).distance <= 22) {
            _startGuides(skip: c.selection);
            setState(() {
              _drag = _LassoDrag.resize;
              _anchor = anchor;
              _dragFrom = p;
            });
            return;
          }
        }
      }
      final region = _liveRegion;
      if (box.contains(p) || (region != null && Lasso.contains(region, p))) {
        _startGuides(skip: c.selection);
        setState(() {
          _drag = _LassoDrag.move;
          _dragFrom = p;
        });
        return;
      }
    }
    c.clearSelection();
    _region = null;
    _drag = _LassoDrag.loop;
    _loop.value = [p];
    // Holding still on the page, with something copied, offers Paste there.
    _pasteTimer?.cancel();
    _pasteTimer = null;
    if (c.canPaste) {
      final screen = _pasteFrom = e.localPosition;
      _pasteTimer = Timer(Highlighter.hold, () {
        _pasteTimer = null;
        if (!mounted || _drag != _LassoDrag.loop) return;
        HapticFeedback.selectionClick();
        _loop.value = const [];
        setState(() {
          _drag = _LassoDrag.none;
          _pasteAt = (screen, p);
        });
      });
    }
  }

  void _lassoMove(PointerEvent e, PageTransform t) {
    final p = t.toPage(e.localPosition);
    switch (_drag) {
      case _LassoDrag.loop:
        if (_pasteTimer != null && (e.localPosition - _pasteFrom).distance > _holdSlop) {
          _pasteTimer!.cancel();
          _pasteTimer = null;
        }
        if (c.lassoBoxed) {
          // A rectangle from where the touch started to where it is now.
          final a = _loop.value.first;
          _loop.value = [a, Offset(p.dx, a.dy), p, Offset(a.dx, p.dy)];
        } else {
          _loop.value = [..._loop.value, p];
        }
      case _LassoDrag.move:
        final pts = c.selectionBounds;
        if (pts == null) return;
        var d = Lasso.clampMove(pts, p - _dragFrom, Tokens.pageWidth, Tokens.pageHeight);
        final targets = _targets;
        if (targets != null) {
          final a = targets.box(pts.shift(d), _alignTol);
          _showGuides(a);
          d = Lasso.clampMove(pts, d + a.delta, Tokens.pageWidth, Tokens.pageHeight);
        }
        setState(() {
          _dragMatrix = Lasso.translate(d);
          _selVersion++;
        });
      case _LassoDrag.vertex:
        final base = _corners;
        if (base == null) return;
        var q = Offset(p.dx.clamp(0.0, Tokens.pageWidth).toDouble(), p.dy.clamp(0.0, Tokens.pageHeight).toDouble());
        // A line keeps to level, upright and 45 degrees when close to one, as when drawn.
        if (base.length == 2) q = ShapeSnap.snapAngle(base[1 - _vertex], q);
        setState(() {
          _liveCorners = [...base]..[_vertex] = q;
          _selVersion++;
        });
      case _LassoDrag.resize:
        final pts = c.selectionBounds;
        if (pts == null) return;
        final from = _dragFrom - _anchor, now = p - _anchor;
        final len2 = from.dx * from.dx + from.dy * from.dy;
        if (len2 < 1) return;
        final scale = (now.dx * from.dx + now.dy * from.dy) / len2;
        var sc = Lasso.clampScale(pts, _anchor, scale, Tokens.pageWidth, Tokens.pageHeight);
        final targets = _targets;
        if (targets != null) {
          Offset grow(Offset q) => _anchor + (q - _anchor) * sc;
          final a = targets.scaled(Rect.fromPoints(grow(pts.topLeft), grow(pts.bottomRight)), _anchor, _alignTol);
          _showGuides(a);
          if (a.aligned) sc = Lasso.clampScale(pts, _anchor, sc * a.scale, Tokens.pageWidth, Tokens.pageHeight);
        }
        setState(() {
          _dragMatrix = Lasso.scaleAbout(_anchor, sc);
          _selVersion++;
        });
      case _LassoDrag.photo:
        final base = c.selectedPhoto == null ? null : c.photos.byId(c.selectedPhoto!);
        if (base == null) return;
        const page = Rect.fromLTWH(0, 0, Tokens.pageWidth, Tokens.pageHeight);
        final PagePhoto next;
        switch (_photoGrab) {
          case PhotoHandle.inside:
            var frame = PhotoGeometry.move(base.frame, p - _photoFrom, page);
            final targets = _targets;
            if (targets != null) {
              final a = targets.box(frame, _alignTol);
              _showGuides(a);
              frame = PhotoGeometry.move(base.frame, frame.topLeft - base.frame.topLeft + a.delta, page);
            }
            next = base.copyWith(frame: frame);
          case PhotoHandle.topLeft || PhotoHandle.topRight || PhotoHandle.bottomRight || PhotoHandle.bottomLeft:
            next = base.copyWith(frame: PhotoGeometry.resize(base.frame, _photoGrab, p, page));
          case PhotoHandle.left || PhotoHandle.top || PhotoHandle.right || PhotoHandle.bottom:
            next = PhotoGeometry.crop(base, _photoGrab, p, page);
          case PhotoHandle.none:
            return;
        }
        setState(() => _photoLive = next);
      case _LassoDrag.rotate:
        final from = _dragFrom - _anchor, now = p - _anchor;
        if (now.distance < 4) return;
        final turn = Lasso.snapTurn(_wrap(math.atan2(now.dy, now.dx) - math.atan2(from.dy, from.dx)));
        final m = Lasso.rotateAbout(_anchor, turn);
        // Held where it is if any ink would leave the page.
        if (!Lasso.fitsPage(c.selectedStrokes, m, Tokens.pageWidth, Tokens.pageHeight)) return;
        setState(() {
          _turn = turn;
          _dragMatrix = m;
          _selVersion++;
        });
      case _LassoDrag.none:
        break;
    }
  }

  double _turn = 0; // radians, while the turn handle is dragged
  int _pinchSeen = 0; // the controller's two-finger moves already applied to [_region]

  /// The kept loop follows the selection it surrounds.
  void _moveRegion(List<double> m) {
    final r = _region;
    if (r != null) _region = [for (final p in r) Lasso.mapPoint(m, p)];
  }

  static double _wrap(double a) => math.atan2(math.sin(a), math.cos(a));

  Future<void> _lassoUp() async {
    _pasteTimer?.cancel();
    _pasteTimer = null;
    final drag = _drag, m = _dragMatrix;
    _drag = _LassoDrag.none;
    switch (drag) {
      case _LassoDrag.loop:
        final loop = _loop.value;
        _loop.value = const [];
        // A tap (no loop drawn) picks the one stroke under it, or else the photo under it.
        final screenPt = _screenPt;
        if (loop.isNotEmpty && Lasso.isTap(loop, 10 * screenPt)) {
          final id = Lasso.hit(c.page.strokes.values, loop.first, 12 * screenPt);
          final photo = id == null ? PhotoGeometry.hit(c.photos.photos, loop.first) : null;
          if (photo != null) {
            c.selectPhoto(photo);
          } else {
            c.select(id == null ? const {} : {id});
          }
        } else {
          // Everything inside the loop: ink, and notes and photos whose middle is inside.
          final strokes = Lasso.pick(c.page.strokes.values, loop);
          final texts = {
            for (final b in c.text.boxes)
              if (Lasso.contains(loop, TextBoxes.rectOf(b).center)) b.id
          };
          final pics = {
            for (final ph in c.photos.photos)
              if (!ph.locked && Lasso.contains(loop, ph.frame.center)) ph.id
          };
          if (strokes.isEmpty && texts.isEmpty && pics.length == 1) {
            c.selectPhoto(pics.single); // one photo alone gets its own handles and Crop
          } else {
            c.select(strokes, texts: texts, photoIds: pics);
            if (c.hasSelection) _region = loop;
          }
        }
      case _LassoDrag.move:
        if (m != null) {
          await c.moveSelection(Offset(m[4], m[5]));
          _moveRegion(m);
        }
      case _LassoDrag.resize:
        if (m != null) {
          await c.scaleSelection(_anchor, m[0]);
          _moveRegion(m);
        }
      case _LassoDrag.rotate:
        if (m != null) {
          await c.rotateSelection(_anchor, _turn);
          _moveRegion(m);
        }
        _turn = 0;
      case _LassoDrag.vertex:
        final base = _corners, live = _liveCorners;
        _corners = _liveCorners = null;
        if (base != null && live != null && c.selection.length == 1) {
          var moved = false;
          for (var i = 0; i < base.length; i++) {
            if ((base[i] - live[i]).distance > 0.5) moved = true;
          }
          final id = c.selection.single;
          final t0 = c.page.strokes[id]?.points.first.tMs ?? 0;
          if (moved) await c.reshapeStroke(id, ShapeSnap.fromCorners(live, t0));
        }
      case _LassoDrag.photo:
        final live = _photoLive;
        if (live != null && live != c.photos.byId(live.id)) await c.putPhoto(live);
        _photoLive = null;
        _photoGrab = PhotoHandle.none;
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

  /// The text field for the note being typed, in fitted page coordinates.
  Widget _editor(TextBox b, PageTransform fitted) {
    final o = fitted.toScreen(b.at.dx, b.at.dy);
    final blue = CupertinoColors.systemBlue.resolveFrom(context);
    return Positioned(
      left: o.dx,
      top: o.dy,
      width: b.width * fitted.scale,
      child: CupertinoTextField(
        controller: _typing,
        focusNode: _typingFocus,
        style: TextBoxes.style(b, fitted.scale),
        cursorColor: blue,
        padding: EdgeInsets.zero,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        // A Pencil tap opens the keyboard: with Scribble on, iPadOS would show only its
        // handwriting palette for a field the Pencil focused.
        stylusHandwritingEnabled: false,
        placeholder: 'Type here',
        decoration: BoxDecoration(
          border: Border.all(color: blue.withAlpha(110)),
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      final fitted = PageTransform.fit(size);
      _viewSize = size;
      _fittedPage = fitted.pageRect();
      final t = _t = _view.compose(fitted);
      if (c.tool != Tool.text && _editing != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_commitTyping()));
      }
      // Two fingers holding the selection move the region around it too once they lift.
      if (c.pinchCount != _pinchSeen) {
        _pinchSeen = c.pinchCount;
        final m = c.lastPinch;
        if (m != null) _moveRegion(m);
      }
      final live = _dragMatrix ?? c.pinchMatrix;
      final selected = c.selection;
      final itemsBox = _itemsBox;
      final box = selectionBox(c.page, selected, live, extra: itemsBox);
      final riding = live != null && c.selectionHasItems;
      final ridingTexts = riding ? {for (final b in c.selectedTexts) b.id} : const <String>{};
      final ridingPhotos = riding ? {for (final ph in c.selectedPhotos) ph.id} : const <String>{};
      final pickedId = c.tool == Tool.lasso ? c.selectedPhoto : null;
      final picked = pickedId == null ? null : (_photoLive ?? c.photos.byId(pickedId));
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
                        paperStyle: c.paper,
                        pendingErase: _pendingErase,
                        partialPreview: _partial,
                        eraseVersion: _eraseVersion,
                        lines: c.showLines ? c.markLines() : null,
                        region: region,
                        showTutorInk: c.showTutorInk,
                        backgroundImage: c.backgroundImage,
                        backgroundVersion: c.backgroundVersion,
                        selection: selected,
                        selectionMatrix: live,
                        selectionVersion: Object.hash(_selVersion, c.revision, c.text.version, c.photos.version),
                        selectionExtra: itemsBox,
                        selectionRegion: _liveRegion,
                        selectionTurns: !c.selectionHasItems,
                        vertexHandles: _liveCorners ?? _editCorners,
                        reshape: _liveCorners == null || c.selection.length != 1
                            ? null
                            : (c.selection.single, ShapeSnap.fromCorners(_liveCorners!, 0)),
                        photos: [
                          for (final ph in c.photos.photos)
                            if (ph.id == _photoLive?.id)
                              _photoLive!
                            else if (ridingPhotos.contains(ph.id))
                              ph.copyWith(frame: Lasso.mapFrame(live!, ph.frame))
                            else
                              ph,
                        ],
                        photoImage: c.photos.image,
                        photoVersion: Object.hash(c.photos.version, c.photos.loaded, _photoLive, _selVersion),
                        cropping: picked != null && c.croppingPhoto ? picked.id : null,
                      ),
                    ),
                  ),
                  if (c.showTutorInk) AiStageLayer(stage: c.stage),
                  RepaintBoundary(
                      child: CustomPaint(
                          painter: c.tool == Tool.highlighter
                              ? LiveStrokePainter(_live, strokeColor(c.highlightHex),
                                  width: c.highlightWidth, highlight: true)
                              : LiveStrokePainter(_live, strokeColor(c.penHex), width: c.penWidth))),
                  ListenableBuilder(
                    listenable: c.text,
                    builder: (context, _) => TextBoxesLayer(
                      boxes: c.text.boxes,
                      fitted: fitted,
                      hidden: _editing?.id,
                      moving: _textMoving,
                      moveBy: _textMoveBy,
                      riding: ridingTexts,
                      ridingMatrix: live,
                    ),
                  ),
                  if (_editing != null) _editor(_editing!, fitted),
                  if (c.tool == Tool.lasso) IgnorePointer(child: CustomPaint(painter: LassoLoopPainter(_loop))),
                  if (picked != null)
                    IgnorePointer(
                        child: CustomPaint(
                            painter: PhotoSelectionPainter(
                                frame: picked.frame, cropping: c.croppingPhoto, locked: picked.locked))),
                  IgnorePointer(
                      child: CustomPaint(
                          painter: GuidePainter(_guides, CupertinoColors.systemBlue.resolveFrom(context),
                              zoom: _view.zoom * (widget.embedded?.zoom ?? 1), targets: _aligned))),
                  if (_stripHere)
                    IgnorePointer(
                        child: CustomPaint(
                            painter: PageBoxPainter(c.stripRect, CupertinoColors.systemBlue.resolveFrom(context)))),
                  if (c.found != null)
                    IgnorePointer(
                        child: CustomPaint(
                            painter: PageBoxPainter(
                                c.found!.inflate(4), CupertinoColors.systemOrange.resolveFrom(context),
                                fill: 50))),
                  if (c.tool == Tool.eraser)
                    IgnorePointer(
                        child: CustomPaint(
                            painter: EraserCursorPainter(
                                _eraserAt, c.eraserRadius, CupertinoColors.secondaryLabel.resolveFrom(context)))),
                ]),
              ),
              if (box != null && _drag == _LassoDrag.none && c.tool == Tool.lasso)
                _shield(_unzoomed(
                    t, size, (t, view) => _SelectionActions.positioned(controller: c, box: box, t: t, view: view))),
              if (picked != null && _drag == _LassoDrag.none)
                _shield(_unzoomed(t, size,
                    (t, view) => _PhotoActions.positioned(controller: c, frame: picked.frame, t: t, view: view))),
              if (_stripHere) _stripHandle(t),
              if (_pasteAt != null && c.tool == Tool.lasso && c.canPaste)
                _shield(_unzoomed(
                    t,
                    size,
                    (t, view) => _PasteBubble.positioned(
                          at: _pasteAt!.$1 * (widget.embedded?.zoom ?? 1),
                          view: view,
                          onPaste: () {
                            final at = _pasteAt!.$2;
                            setState(() => _pasteAt = null);
                            unawaited(c.paste(at));
                          },
                        ))),
              // Brief confirmation of a two- or three-finger tap.
              if (widget.embedded == null)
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
              if (widget.embedded == null)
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
}

/// The zoom level while pinching, so the student knows when the page is back at 100%.
class _ZoomBadge extends StatefulWidget {
  const _ZoomBadge({required this.zoom, required this.pinching, this.onReset});
  final double zoom;

  /// Shown while two fingers are zooming, then for [linger] after they lift, then it fades.
  final bool pinching;
  final VoidCallback? onReset;

  static const Duration linger = Duration(milliseconds: 1500);

  @override
  State<_ZoomBadge> createState() => _ZoomBadgeState();
}

class _ZoomBadgeState extends State<_ZoomBadge> {
  bool _shown = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    _shown = widget.pinching;
  }

  @override
  void didUpdateWidget(_ZoomBadge old) {
    super.didUpdateWidget(old);
    if (widget.pinching) {
      _hide?.cancel();
      _shown = true;
    } else if (old.pinching) {
      _hide?.cancel();
      _hide = Timer(_ZoomBadge.linger, () {
        if (mounted) setState(() => _shown = false);
      });
    }
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final zoom = widget.zoom;
    final onReset = widget.pinching || zoom == 1 ? null : widget.onReset;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      ignoring: !_shown,
      child: AnimatedOpacity(
        opacity: _shown ? 1 : 0,
        duration: reduce ? Duration.zero : const Duration(milliseconds: 250),
        child: !_shown && zoom == 1
            ? const SizedBox(width: Tokens.minTarget, height: Tokens.minTarget)
            : Semantics(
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
              ),
      ),
    );
  }
}

/// [t]'s toolbar picture, in the colour it writes in.
Widget _toolGlyph(NotebookController c, Tool t) => switch (t) {
      Tool.pen => ToolGlyph.pen(ink: strokeColor(c.penHex)),
      Tool.highlighter => ToolGlyph.highlighter(ink: strokeColor(c.highlightHex)),
      Tool.eraser => const ToolGlyph.eraser(),
      Tool.lasso => const ToolGlyph.lasso(),
      Tool.text => const ToolGlyph.text(),
    };

/// The drawing tool buttons the student keeps, in their order (More > Tools > Edit Tools),
/// each a target its options popover can follow.
List<Widget> _toolButtons(NotebookController c, Map<Tool, LayerLink> links) {
  Widget tool(Tool t, {required Widget glyph, required String label}) => CompositedTransformTarget(
        link: links[t]!,
        child: _IconButton(glyph: glyph, label: label, selected: c.tool == t, onPressed: () => c.tapTool(t)),
      );
  String label(Tool t) => switch (t) {
        Tool.pen => 'Pen, ${c.penColorName}, ${Tokens.sizeNames[c.penSize]}',
        Tool.highlighter => 'Highlighter, ${c.highlightColorName}, ${Tokens.sizeNames[c.highlightSize]}',
        Tool.eraser => 'Eraser',
        Tool.lasso => 'Lasso',
        Tool.text => 'Text',
      };
  return [for (final t in c.shownTools) tool(t, glyph: _toolGlyph(c, t), label: label(t))];
}

/// The drawing tools floating over the page at [place]: a row in a corner, or a column down
/// a side. Drag its handle and let go near another corner or side to move it there; let go
/// near the top left and the tools go back into the top bar.
class _ToolPalette extends StatefulWidget {
  const _ToolPalette({
    required this.controller,
    required this.links,
    required this.place,
    required this.onPlace,
    this.liftAbove = false,
    this.mover,
  });

  /// Wraps the tool buttons so pressing and holding them, then dragging, moves the palette.
  final Widget Function(Widget)? mover;

  final NotebookController controller;
  final Map<Tool, LayerLink> links;
  final ToolPlace place;
  final ValueChanged<ToolPlace> onPlace;

  /// Whether the page buttons sit at the bottom centre, so bottom corners rise above them
  /// when the screen is too narrow for both.
  final bool liftAbove;

  @override
  State<_ToolPalette> createState() => _ToolPaletteState();
}

class _ToolPaletteState extends State<_ToolPalette> {
  Offset? _dragAt; // the palette's top left while it is dragged
  Offset _grab = Offset.zero; // where on the palette the finger holds it
  final GlobalKey _box = GlobalKey();

  // The palette's size: a handle and five 44-point buttons, inside 4 points of padding.
  static const double _thick = Tokens.minTarget + 8;
  static double _long(int tools) => 28 + tools * Tokens.minTarget + 8;

  /// The palette's size at [p].
  /// The palette's size at [p] holding [tools] buttons.
  static Size sizeAt(ToolPlace p, int tools) => p.vertical ? Size(_thick, _long(tools)) : Size(_long(tools), _thick);

  /// Where the palette sits for [p] in an area of [size], given its own [box] size.
  Offset _origin(ToolPlace p, Size size, Size box) => origin(p, size, box, liftAbove: widget.liftAbove);

  static Offset origin(ToolPlace p, Size size, Size box, {bool liftAbove = false}) {
    const g = Tokens.gap;
    final lift = liftAbove && size.width < 2 * box.width + 360 ? 60.0 : 0.0;
    return switch (p) {
      ToolPlace.topLeft => const Offset(g, g),
      ToolPlace.topRight => Offset(size.width - box.width - g, g),
      ToolPlace.left => Offset(g, (size.height - box.height) / 2),
      ToolPlace.right => Offset(size.width - box.width - g, (size.height - box.height) / 2),
      ToolPlace.bottomLeft => Offset(g, size.height - box.height - g - lift),
      ToolPlace.bottomRight => Offset(size.width - box.width - g, size.height - box.height - g - lift),
    };
  }

  /// The place whose spot is nearest [centre]: the top and bottom thirds pick a corner, the
  /// middle third a side.
  static ToolPlace nearest(Offset centre, Size size) {
    final left = centre.dx < size.width / 2;
    if (centre.dy < size.height / 3) return left ? ToolPlace.topLeft : ToolPlace.topRight;
    if (centre.dy > size.height * 2 / 3) return left ? ToolPlace.bottomLeft : ToolPlace.bottomRight;
    return left ? ToolPlace.left : ToolPlace.right;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final vertical = _dragAt == null && widget.place.vertical;
    final label = CupertinoColors.tertiaryLabel.resolveFrom(context);
    final handle = Semantics(
      label: 'Move Tools',
      hint: 'Drag to a corner or side of the page',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (d) {
          final box = _box.currentContext?.findRenderObject() as RenderBox?;
          if (box == null) return;
          final parent = context.findRenderObject() as RenderBox;
          final at = parent.globalToLocal(box.localToGlobal(Offset.zero));
          setState(() {
            _grab = parent.globalToLocal(d.globalPosition) - at;
            _dragAt = at;
          });
        },
        onPanUpdate: (d) {
          final parent = context.findRenderObject() as RenderBox;
          setState(() => _dragAt = parent.globalToLocal(d.globalPosition) - _grab);
        },
        onPanEnd: (_) => _drop(),
        onPanCancel: _drop,
        child: SizedBox(
          width: vertical ? Tokens.minTarget : 28,
          height: vertical ? 28 : Tokens.minTarget,
          child: Center(
            child: Container(
              width: vertical ? 22 : 5,
              height: vertical ? 5 : 22,
              decoration: BoxDecoration(color: label, borderRadius: BorderRadius.circular(3)),
            ),
          ),
        ),
      ),
    );
    final mover = widget.mover ?? (w) => w;
    final buttons = _toolButtons(c, widget.links);
    final palette = Container(
      key: _box,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [BoxShadow(color: Color(0x2A000000), blurRadius: 16, offset: Offset(0, 4))],
      ),
      child: vertical
          ? Column(mainAxisSize: MainAxisSize.min, children: [
              handle,
              mover(Column(mainAxisSize: MainAxisSize.min, children: buttons)),
            ])
          : Row(mainAxisSize: MainAxisSize.min, children: [
              handle,
              mover(Row(mainAxisSize: MainAxisSize.min, children: buttons)),
            ]),
    );
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      final mine = sizeAt(widget.place, buttons.length);
      final at = _dragAt ?? _origin(widget.place, size, mine);
      return Stack(children: [
        Positioned(left: at.dx, top: at.dy, child: palette),
      ]);
    });
  }

  void _drop() {
    final at = _dragAt;
    if (at == null) return;
    final parent = context.findRenderObject() as RenderBox?;
    final mine = (_box.currentContext?.findRenderObject() as RenderBox?)?.size ?? Size.zero;
    setState(() => _dragAt = null);
    if (parent == null) return;
    final next = nearest(at + mine.center(Offset.zero), parent.size);
    HapticFeedback.selectionClick();
    widget.onPlace(next);
  }
}

/// Press and hold the tools (finger or Pencil), then drag: they follow, and let go near a
/// corner or side to put them there. A quick tap still picks a tool, and a slide that starts
/// before the hold does nothing.
class _ToolsMover extends StatefulWidget {
  const _ToolsMover({required this.child, required this.onStart, required this.onMove, required this.onEnd});

  final Widget child;
  final ValueChanged<Offset> onStart, onMove, onEnd; // global positions

  /// How long a press must hold still before the tools lift.
  static const Duration hold = Duration(milliseconds: 400);
  static const double slop = 12;

  @override
  State<_ToolsMover> createState() => _ToolsMoverState();
}

class _ToolsMoverState extends State<_ToolsMover> {
  int? _pointer;
  Offset _from = Offset.zero;
  Timer? _timer;
  bool _moving = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null) return;
    _pointer = e.pointer;
    _from = e.position;
    _timer = Timer(_ToolsMover.hold, () {
      _moving = true;
      HapticFeedback.mediumImpact();
      widget.onStart(_from);
    });
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    if (_moving) {
      widget.onMove(e.position);
    } else if ((e.position - _from).distance > _ToolsMover.slop) {
      _timer?.cancel();
      _pointer = null;
    }
  }

  void _end(PointerEvent e) {
    if (e.pointer != _pointer) return;
    _timer?.cancel();
    _pointer = null;
    if (_moving) {
      _moving = false;
      widget.onEnd(e.position);
    }
  }

  @override
  Widget build(BuildContext context) => Semantics(
        hint: 'Press and hold, then drag to move the tools',
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _end,
          onPointerCancel: _end,
          child: widget.child,
        ),
      );
}

/// While the tools move: an outline where they will land, and a small pill under the finger.
class _ToolsDropPreview extends StatelessWidget {
  const _ToolsDropPreview(
      {required this.place, required this.area, required this.finger, required this.liftAbove, required this.tools});

  final ToolPlace place;
  final int tools; // how many tool buttons are shown
  final Size area;
  final Offset finger;
  final bool liftAbove;

  @override
  Widget build(BuildContext context) {
    final blue = CupertinoColors.systemBlue.resolveFrom(context);
    // In the top bar, the tools sit along its left; preview them at the top left of the page.
    final shape = _ToolPaletteState.sizeAt(place, tools);
    final at = place == ToolPlace.topLeft
        ? const Offset(Tokens.gap, Tokens.gap)
        : _ToolPaletteState.origin(place, area, shape, liftAbove: liftAbove);
    return Stack(children: [
      Positioned(
        left: at.dx,
        top: at.dy,
        width: shape.width,
        height: shape.height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: blue.withAlpha(30),
            border: Border.all(color: blue, width: 2),
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      Positioned(
        left: finger.dx - 60,
        top: finger.dy - 56,
        width: 120,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [BoxShadow(color: Color(0x2A000000), blurRadius: 12, offset: Offset(0, 4))],
            ),
            child: Text(
              place == ToolPlace.topLeft ? 'Top Bar' : place.label,
              style: TextStyle(fontSize: 13, color: CupertinoColors.label.resolveFrom(context)),
            ),
          ),
        ),
      ),
    ]);
  }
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

/// Copy, for the selection and photo bars. A tick stands in for a moment to show it worked;
/// press and hold with the lasso on any page (or More > Paste) to paste.
class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.onCopy, required this.color});
  final Future<bool> Function() onCopy;
  final Color color;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    if (!await widget.onCopy() || !mounted) return;
    HapticFeedback.selectionClick();
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: _copied ? 'Copied' : 'Copy',
        hint: _copied ? null : 'Then press and hold with the lasso to paste',
        child: CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
          onPressed: _copy,
          child: ExcludeSemantics(
            child: Icon(_copied ? CupertinoIcons.checkmark_alt : CupertinoIcons.doc_on_doc,
                color: _copied ? CupertinoColors.systemGreen.resolveFrom(context) : widget.color, size: 22),
          ),
        ),
      );
}

/// Paste, offered where the lasso was pressed and held.
class _PasteBubble extends StatelessWidget {
  const _PasteBubble({required this.onPaste});
  final VoidCallback onPaste;

  static const double width = 92, height = 48;

  static Positioned positioned({required Offset at, required Size view, required VoidCallback onPaste}) {
    final left = (at.dx - width / 2).clamp(8.0, math.max(8.0, view.width - width - 8)).toDouble();
    var top = at.dy - height - 28; // above the Pencil tip, clear of the hand
    if (top < 8) top = math.min(at.dy + 28, view.height - height - 8);
    return Positioned(left: left, top: top, child: _PasteBubble(onPaste: onPaste));
  }

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 4))],
        ),
        child: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
          onPressed: onPaste,
          child: Text('Paste', style: TextStyle(color: CupertinoColors.systemBlue.resolveFrom(context))),
        ),
      );
}

/// Actions for a picked photo: crop it (then Done), copy it, or delete it.
class _PhotoActions extends StatelessWidget {
  const _PhotoActions({required this.controller});
  final NotebookController controller;

  static const double width = 290, height = 52;

  static Positioned positioned(
      {required NotebookController controller, required Rect frame, required PageTransform t, required Size view}) {
    final top = t.toScreen(frame.left, frame.top), bottom = t.toScreen(frame.right, frame.bottom);
    final left = ((top.dx + bottom.dx) / 2 - width / 2).clamp(8.0, math.max(8.0, view.width - width - 8)).toDouble();
    // Above the photo's handles, or below it when there is no room above.
    var y = top.dy - height - 10 - SelectionStyle.handleRadius;
    if (y < 8) y = math.min(bottom.dy + 10 + SelectionStyle.handleRadius, view.height - height - 8);
    return Positioned(left: left, top: y, child: _PhotoActions(controller: controller));
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final label = CupertinoColors.label.resolveFrom(context);
    final blue = CupertinoColors.systemBlue.resolveFrom(context);
    final id = c.selectedPhoto;
    final locked = id != null && (c.photos.byId(id)?.locked ?? false);
    Widget lock() => Semantics(
          button: true,
          label: locked ? 'Unlock Photo' : 'Lock Photo',
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: () => c.setPhotoLocked(!locked),
            child: ExcludeSemantics(
                child: locked
                    ? Text('Unlock', style: TextStyle(color: blue))
                    : Icon(CupertinoIcons.lock, color: label, size: 22)),
          ),
        );
    if (locked) {
      return Container(
        height: height,
        decoration: BoxDecoration(
          color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 4))],
        ),
        padding: const EdgeInsets.only(left: 14, right: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(CupertinoIcons.lock_fill, size: 18, color: CupertinoColors.secondaryLabel.resolveFrom(context)),
          const SizedBox(width: 6),
          Text('Locked', style: TextStyle(color: CupertinoColors.secondaryLabel.resolveFrom(context))),
          lock(),
        ]),
      );
    }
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
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
          onPressed: () => c.setCropping(!c.croppingPhoto),
          child: Text(c.croppingPhoto ? 'Done' : 'Crop',
              style: TextStyle(color: blue, fontWeight: c.croppingPhoto ? FontWeight.w600 : FontWeight.w400)),
        ),
        _CopyButton(onCopy: c.copySelection, color: label),
        Semantics(
          button: true,
          label: 'Delete Photo',
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: c.deleteSelectedPhoto,
            child: ExcludeSemantics(child: Icon(CupertinoIcons.trash, color: label, size: 22)),
          ),
        ),
        lock(),
      ]),
    );
  }
}

/// Options for the active pen, highlighter or eraser, opened by tapping it again (or by a
/// Pencil double tap set to "Show colour palette"). It hangs just under its own button. Three colours and three
/// sizes for the pen; mode and three sizes for the eraser. Every choice is a 44 point target
/// and is named for VoiceOver.
enum _LassoDrag { none, loop, move, resize, rotate, photo, vertex }

/// Actions for the lasso selection, floating just above it (or below when there is no room).
class _SelectionActions extends StatelessWidget {
  const _SelectionActions({required this.controller});
  final NotebookController controller;

  static const double height = 52, swatch = 36;

  /// Set as Question, Copy, Duplicate and Delete, then a swatch for each colour (saved ones too).
  static double widthFor(NotebookController c) {
    final marks = c.selectionIsHighlight;
    if (c.selection.isEmpty) return 204; // notes and photos only: Cut, Copy, Duplicate, Delete
    final n = (marks ? Tokens.highlightColorHex : Tokens.penColorHex).length + c.colours.of(highlight: marks).length;
    return 324 + swatch * (n + 3) + 9; // the colours, then three widths after a divider
  }

  static Positioned positioned(
      {required NotebookController controller, required Rect box, required PageTransform t, required Size view}) {
    final width = math.min(widthFor(controller), math.max(200.0, view.width - 16));
    final top = t.toScreen(box.left, box.top), bottom = t.toScreen(box.right, box.bottom);
    final left = ((top.dx + bottom.dx) / 2 - width / 2).clamp(8.0, math.max(8.0, view.width - width - 8)).toDouble();
    // Above the turn handle, or below the box when there is no room above.
    var y = top.dy - height - 10 - SelectionStyle.rotateReach - SelectionStyle.knobRadius;
    if (y < 8) y = math.min(bottom.dy + 10, view.height - height - 8);
    return Positioned(
      left: left,
      top: y,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: _SelectionActions(controller: controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final label = CupertinoColors.label.resolveFrom(context);
    // Highlighter alone gets highlighter colours; any ink gets pen colours (marks keep theirs).
    final marks = c.selectionIsHighlight;
    final ink = c.selection.isNotEmpty; // recolouring and the question are for ink
    final saved = c.colours.of(highlight: marks);
    final hexes = [...(marks ? Tokens.highlightColorHex : Tokens.penColorHex), ...saved];
    final names = [
      ...(marks ? Tokens.highlightColorNames : Tokens.penColorNames),
      for (final h in saved) 'custom ${ColourField.describe(h)}',
    ];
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
        if (ink)
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: c.setQuestionFromSelection,
            child: Text('Set as Question', style: TextStyle(color: Tokens.tutorAccent.resolveFrom(context))),
          ),
        _CopyButton(onCopy: c.copySelection, color: label),
        action('Cut', CupertinoIcons.scissors, c.cutSelection),
        action('Duplicate', CupertinoIcons.plus_square_on_square, c.duplicateSelection),
        action('Delete', CupertinoIcons.trash, c.deleteSelection),
        if (ink)
          Flexible(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < hexes.length; i++)
                  Semantics(
                    button: true,
                    label: 'Make ${names[i]}',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => c.recolorSelection(hexes[i]),
                      child: SizedBox(
                        width: swatch,
                        height: Tokens.minTarget,
                        child: Center(
                          child: Container(
                            width: 20,
                            height: 20,
                            decoration: BoxDecoration(shape: BoxShape.circle, color: strokeColor(hexes[i])),
                          ),
                        ),
                      ),
                    ),
                  ),
                Container(
                  width: 1,
                  height: 24,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  color: CupertinoColors.separator.resolveFrom(context),
                ),
                // Fine, Medium and Bold: a line of each width, the current one marked.
                for (var i = 0; i < 3; i++)
                  Semantics(
                    button: true,
                    selected: c.selectionWidthSize == i,
                    label: 'Make ${Tokens.sizeNames[i]}',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => c.setSelectionWidth(i),
                      child: Container(
                        width: swatch,
                        height: Tokens.minTarget,
                        alignment: Alignment.center,
                        child: Container(
                          width: 26,
                          height: 26,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: c.selectionWidthSize == i
                                ? CupertinoColors.tertiarySystemFill.resolveFrom(context)
                                : null,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Container(
                            width: 18,
                            height: const [1.5, 3.0, 5.0][i],
                            decoration: BoxDecoration(color: label, borderRadius: BorderRadius.circular(3)),
                          ),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
      ]),
    );
  }
}
