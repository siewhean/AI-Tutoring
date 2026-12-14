import 'dart:async';
import 'dart:ui' show Rect;

import 'package:education_protocol/education_protocol.dart';
import 'package:flutter/foundation.dart';
import 'package:universal_ink/universal_ink.dart';

import '../clarify/clarify.dart';
import '../conversation/conversation_model.dart';
import '../design/tokens.dart';
import '../learning_progress/evidence_store.dart';
import '../learning_progress/review_queue.dart';
import '../lesson_player/lesson_player.dart';
import '../lesson_player/notebook_page.dart';
import '../lesson_player/tutor_speech.dart';
import '../notebook/notebook_controller.dart';
import '../notebook/page_export.dart';
import '../notebook/tutor_caption.dart';
import '../ocr/dataset_recorder.dart';
import '../ocr/on_device_ocr.dart';
import '../ocr/printed_text.dart';
import '../tutor/tutor_client.dart';

/// Size of the example region offered to the server, in page units.
const double exampleRegionWidth = 360;
const double exampleRegionHeight = 260;

/// Connects one notebook page to the tutor: the tutor client (C03), the lesson
/// player (C04), the writing stage (C05) and the clarify sheet (C06).
///
/// * Mark sends the question region's crop with its labels and offers one
///   example region; Stop raises the cancel epoch before anything else;
/// * every student edit goes to [LessonPlayer.onPageChanged]; the AI's own
///   ink does not;
/// * a clarify reply opens the clarify sheet, and its answers go on the next
///   Mark as confirmed lines, which the server does not read with the model;
/// * error states show fixed notebook text, never server text.
class TutorSession extends ChangeNotifier {
  TutorSession({
    required this.controller,
    required this.client,
    required this.pack,
    required this.authorize,
    this.evidenceStore,
    this.reviewQueue,
    this.onDeviceReader,
    this.printedReader,
    this.datasetRecorder,
    ConversationLog? conversationLog,
    this.pageNumber = 1,
    bool Function()? hasToken,
    Future<void> Function(String inviteCode)? redeemInvite,
    TutorSpeaker? speaker,
    DateTime Function()? clock,
    Future<void> Function(Duration)? sleep,
  })  : conversation = conversationLog ?? ConversationLog(),
        _hasToken = hasToken,
        _redeemInvite = redeemInvite,
        _clock = clock ?? DateTime.now {
    player = LessonPlayer(
      client: client,
      page: NotebookPage(controller.notebook),
      cards: PackCards(pack),
      stage: controller.stage,
      speaker: speaker,
      sleep: sleep,
    );
    player.phase.addListener(notifyListeners);
    player.caption.addListener(_onPlayerCaption);
    player.detail.addListener(notifyListeners);
    controller.stage.unplaced.addListener(notifyListeners);
    controller.onStudentEdit = _studentEdit;
  }

  final NotebookController controller;
  final TutorClient client;
  final ContentPack pack;
  final ConversationLog conversation;
  final int pageNumber;
  final EvidenceStore? evidenceStore;
  final ReviewQueueController? reviewQueue;
  final OnDeviceCropReader? onDeviceReader;

  /// Reads printed text (worksheet photos, imported documents) in the question box on the
  /// device; null where that is not available.
  final PrintedTextReader? printedReader;

  // Printed lines read from the pictures in the question box, waiting for the student to
  // confirm them on the clarify sheet.
  List<TextLineObject>? _printedPending;

  /// The clarify sheet is asking about printed text read from a picture.
  bool get clarifyIsPrinted => _printedPending != null && _clarify != null;
  final HandwritingDatasetRecorder? datasetRecorder;
  final bool Function()? _hasToken;
  final Future<void> Function(String inviteCode)? _redeemInvite;
  final DateTime Function() _clock;

  /// Gets the client a token and a session (redeem, then start) when it has
  /// none, and does nothing when it has both. Throws [TutorException].
  final Future<void> Function(TutorClient client) authorize;

  late final LessonPlayer player;
  final LineConfirmations confirmations = LineConfirmations();

  SemanticNotebook get notebook => controller.notebook;

  String? _notice;
  ClarifyForm? _clarify;
  Map<String, String> _clarifyLabels = const {};
  Map<String, String> _lastLabels = const {};
  Map<String, OcrLineDiagnostic> _lastOcrDiagnostics = const {};
  bool _clarifyWasCorrection = false;
  String? _correctable;
  String? _activeConfirmedQuestion;
  ({String equation, String prompt, String? regionId})? _pendingTransfer;
  bool _switchingToTransfer = false;
  String? _exampleRegionQuestionId;
  bool _busy = false;

  /// Fixed notebook text for an error or a missing step, or null.
  String? get notice => _notice;

  /// The confirmed L1 equation text when solving a review or transfer item.
  String? get activeQuestionText => _activeConfirmedQuestion;

  /// An open transfer item offered by the server, if any.
  ({String equation, String prompt, String? regionId})? get pendingTransfer => _pendingTransfer;

  /// The open clarify sheet's state, or null.
  ClarifyForm? get clarify => _clarify;

  /// The label of the line the tutor last pointed at or circled, which the
  /// student can correct with "That's Not What I Wrote".
  String? get correctableLabel => _correctable;

  bool get canMark => !_busy && player.canMark && _clarify == null;
  bool get canHint => canMark;
  bool get canAsk => canMark;
  bool get canTypeReply => !_busy && player.canTypeReply;
  bool get hasSpeech => player.speaker != null;
  bool get speechEnabled => player.speechEnabled;

  /// Whether this session supports redeeming an invite code in-app.
  bool get canRedeemInvite => _redeemInvite != null;

  /// Whether a device token is currently held.
  bool get isSignedIn {
    if (_hasToken != null) return _hasToken();
    final c = client;
    return c is RemoteTutorClient && c.token != null;
  }

  /// True when an invite code is still needed before starting a tutor turn.
  bool get needsInvite => canRedeemInvite && !isSignedIn;

  /// Redeems [rawCode] for a device token and persists it. Returns `null` on
  /// success or a human-readable error message on failure.
  Future<String?> submitInviteCode(String rawCode) async {
    final code = rawCode.trim();
    if (code.isEmpty) return 'Enter your invite code.';
    final redeem = _redeemInvite;
    if (redeem == null) return 'Invite redemption is unavailable.';
    try {
      await redeem(code);
      _notice = null;
      notifyListeners();
      return null;
    } on TutorException catch (e) {
      if (e.code == TutorErrorCode.forbidden || e.code == TutorErrorCode.badRequest) {
        return 'That invite code was not accepted. Check it and try again.';
      }
      if (e.code == TutorErrorCode.offline) {
        return 'The tutor server could not be reached. Check your connection.';
      }
      return 'Could not sign in (${e.code.name}).';
    } on Object {
      return 'Could not connect to the tutor server.';
    }
  }

  void toggleSpeech() {
    player.speechEnabled = !player.speechEnabled;
    if (!player.speechEnabled) {
      player.speaker?.stop();
    }
    notifyListeners();
  }

  /// The caption strip's phase.
  TutorPhase get phase {
    if (_busy) return TutorPhase.reading;
    return switch (player.phase.value) {
      PlayerPhase.requesting => TutorPhase.checking,
      PlayerPhase.playing => TutorPhase.speaking,
      PlayerPhase.waiting => TutorPhase.yourTurn,
      PlayerPhase.idle || PlayerPhase.stopped => message != null ? TutorPhase.said : TutorPhase.idle,
    };
  }

  /// What the caption strip says: the notice, the text of a card that did not
  /// fit on the page, or the player's caption. All but the notice are pack text.
  String? get message => _notice ?? controller.stage.unplaced.value ?? player.caption.value;

  /// Supporting diagram explanation from the same turn, shown above [message].
  String? get detail => (_notice == null && controller.stage.unplaced.value == null) ? player.detail.value : null;

  /// The pack's prompt for confirming line [position].
  String clarifyPrompt(int position) => pack.render(pack.ref('clarify.confirm_line', {'line': position}));

  void _onPlayerCaption() {
    final text = player.caption.value;
    if (text != null && text.trim().isNotEmpty) {
      conversation.append(
        role: ConversationRole.tutor,
        kind: player.phase.value == PlayerPhase.waiting
            ? ConversationEntryKind.tutorQuestion
            : ConversationEntryKind.tutorStep,
        text: text,
        detail: player.detail.value,
        pageNumber: pageNumber,
        timestamp: _clock(),
        dedupeSameLast: true,
      );
    }
    notifyListeners();
  }

  void _say(String? notice) {
    _notice = notice;
    if (notice != null && notice.trim().isNotEmpty) {
      conversation.append(
        role: ConversationRole.system,
        kind: ConversationEntryKind.notice,
        text: notice,
        pageNumber: pageNumber,
        timestamp: _clock(),
        dedupeSameLast: true,
      );
    }
    notifyListeners();
  }

  void _studentEdit(int revision, bool questionChanged) {
    if (questionChanged && _switchingToTransfer) return;
    player.onPageChanged(revision, questionChanged: questionChanged);
    confirmations.forgetDead((id) => notebook.byId(id)?.isLive ?? false);
    if (questionChanged) {
      _correctable = null;
      _activeConfirmedQuestion = null;
      _pendingTransfer = null;
      confirmations.clear();
    }
  }

  static bool _boundsOverlap(Bounds a, Bounds b, double pad) =>
      a.x0 < b.x1 + pad && b.x0 - pad < a.x1 && a.y0 < b.y1 + pad && b.y0 - pad < a.y1;

  bool _exampleRegionIsUsable(RegionObject region, RegionObject question) {
    if (_exampleRegionQuestionId != null && _exampleRegionQuestionId != question.objectId) {
      return false;
    }
    if (region.createdRev < question.createdRev) return false;
    if (_boundsOverlap(region.bounds, question.bounds, 8.0)) return false;
    for (final s in notebook.page.strokes.values) {
      if (s.layer == InkLayer.studentInk && _boundsOverlap(region.bounds, s.bounds, 8.0)) {
        return false;
      }
    }
    return true;
  }

  /// The page fields of a turn request, the crop image (when [withImage] is
  /// true) and the live IDs, or null with a notice when there is nothing to mark.
  Future<({Map<String, Object?> base, Uint8List? png, Set<String> live})?> _page({bool withImage = true}) async {
    final q = notebook.questionRegion;
    if (q == null) {
      _say('Select the question first, then press Mark.');
      return null;
    }
    final plan = notebook.planCrop(questionRegionId: q.objectId);
    if (plan.isEmpty) {
      _say('Write or type the question inside the box first.');
      return null;
    }
    // Typed lines (and printed text the student has confirmed) are read as written: they go
    // as confirmed text, never through a picture. A box of nothing else needs no picture.
    var allText = true;
    for (final id in plan.labels.values) {
      final o = notebook.byId(id);
      if (o is TextLineObject) {
        confirmations.confirm(id, o.text);
      } else {
        allText = false;
      }
    }
    final png = withImage && !allText ? await CropRenderer(notebook).renderPng(plan, marginLabels: true) : null;
    final liveExamples = notebook.live(kind: SemanticKind.exampleRegion).whereType<RegionObject>().toList();
    var region = liveExamples.firstOrNull;
    if (region != null && !_exampleRegionIsUsable(region, q)) {
      for (final r in liveExamples) {
        await notebook.releaseExampleRegion(r.objectId);
      }
      region = null;
    }
    region ??= await notebook.allocateExampleRegion(
          minW: exampleRegionWidth,
          minH: exampleRegionHeight,
          near: q.bounds,
        ) ??
        await notebook.allocateExampleRegion(minW: 260, minH: 180, near: q.bounds) ??
        await notebook.allocateExampleRegion(minW: 220, minH: 160, near: q.bounds);
    if (region != null) _exampleRegionQuestionId = q.objectId;
    _lastLabels = plan.labels;
    return (
      base: <String, Object?>{
        'protocol_version': '2.1',
        'page_id': notebook.pageId,
        'page_revision': notebook.revision,
        'crop': {'image_ref': 'inline', 'scale': plan.scale, 'labels': plan.labels},
        'question': {'object_id': q.objectId, 'confirmed_text': _activeConfirmedQuestion},
        'offered_regions': [
          if (region != null) {'id': region.objectId, 'w': region.bounds.width, 'h': region.bounds.height},
        ],
      },
      png: png,
      live: notebook.liveIds(),
    );
  }

  Future<bool> _ensureSession() async {
    try {
      await authorize(client);
      return true;
    } on TutorException catch (e) {
      _say(noticeFor(e.code.uiState));
      return false;
    }
  }

  /// Mark: checks the student's work. Also answers an ink only WAIT.
  Future<void> mark() async {
    if (!canMark) return;
    _busy = true;
    _say(null);
    controller.stage.clearMarks();
    try {
      if (!await _ensureSession()) return;
      if (await _askAboutPrinted()) return;
      final page = await _page(withImage: onDeviceReader == null);
      if (page == null) return;
      var base = confirmations.applyTo(page.base);
      var cropPng = page.png;

      Map<String, String> ocrAgreedReadings = const {};
      Map<String, String> ocrAgreedLabels = const {};
      if (onDeviceReader != null) {
        final q = notebook.questionRegion!;
        final plan = notebook.planCrop(questionRegionId: q.objectId);
        final alreadyConfirmed = <String>{
          if ((base['question']! as Map)['confirmed_text'] != null) 'L1',
          if (base['confirmed_lines'] is Map) ...(base['confirmed_lines']! as Map).keys.cast<String>(),
        };
        final read = await onDeviceReader!.readLines(notebook, plan, alreadyConfirmed: alreadyConfirmed);
        switch (read) {
          case OnDeviceNeedsClarify(:final lines, :final diagnostics):
            _clarify = ClarifyForm(ClarifyOutcome(lines));
            _clarifyLabels = plan.labels;
            _lastOcrDiagnostics = diagnostics;
            _clarifyWasCorrection = false;
            return;
          case OnDeviceAgreed(:final readings, :final diagnostics):
            _lastOcrDiagnostics = diagnostics;
            ocrAgreedReadings = readings;
            ocrAgreedLabels = plan.labels;
            if (readings['L1'] != null) {
              base = {
                ...base,
                'question': {...(base['question']! as Map).cast<String, Object?>(), 'confirmed_text': readings['L1']},
              };
            }
            final extra = {
              if (base['confirmed_lines'] is Map) ...(base['confirmed_lines']! as Map).cast<String, String>(),
              for (final e in readings.entries)
                if (e.key != 'L1') e.key: e.value,
            };
            if (extra.isNotEmpty) {
              base = {...base, 'confirmed_lines': extra};
            }
            cropPng = null;
          case OnDeviceUnavailable():
            cropPng = await CropRenderer(notebook).renderPng(plan, marginLabels: true);
        }
      }

      final req = player.markRequest(base: base);
      if (req == null) return;
      final lineCount = ((base['crop'] as Map?)?['labels'] as Map?)?.length ?? 0;
      conversation.append(
        role: ConversationRole.student,
        kind: ConversationEntryKind.markSummary,
        text: lineCount > 0
            ? 'Marked $lineCount ${lineCount == 1 ? 'line' : 'lines'} on Page $pageNumber'
            : 'Marked Page $pageNumber',
        pageNumber: pageNumber,
        timestamp: _clock(),
      );
      _busy = false;
      notifyListeners();
      final outcome = await player.send(req, cropPng: cropPng, liveObjectIds: page.live);
      if (outcome is EnvelopeOutcome && ocrAgreedReadings.isNotEmpty && (datasetRecorder?.enabled ?? false)) {
        for (final entry in ocrAgreedReadings.entries) {
          final objectId = ocrAgreedLabels[entry.key];
          if (objectId == null) continue;
          final diag = _lastOcrDiagnostics[entry.key];
          await datasetRecorder!.recordLine(
            notebook: notebook,
            objectId: objectId,
            lineRole: entry.key == 'L1' ? 'question' : 'work',
            groundTruth: entry.value,
            source: CaptureSource.ocrAgreed,
            ocrPass0: diag?.pass0,
            ocrPass1: diag?.pass1,
          );
        }
      }
      await _handle(outcome, base);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// A typed reply to the open question.
  Future<void> reply(String text) async {
    if (!canTypeReply) return;
    controller.stage.clearMarks();
    final page = await _page(withImage: false);
    if (page == null) return;
    final req = player.replyRequest(text.trim(), 'text', base: page.base);
    if (req == null) return;
    conversation.append(
      role: ConversationRole.student,
      kind: ConversationEntryKind.studentReply,
      text: text.trim(),
      pageNumber: pageNumber,
      timestamp: _clock(),
    );
    _say(null);
    await _handle(await player.send(req, liveObjectIds: page.live), page.base);
  }

  /// Hint: asks the tutor for the next hint on the current question.
  Future<void> hint() async {
    if (!canHint) return;
    await _sendSimple(
      (base) => player.hintRequest(base: base),
      studentEntryText: 'Hint requested',
    );
  }

  /// Ask: sends a typed question [text] (1 to 500 characters) to the tutor.
  Future<void> ask(String text) async {
    final trimmed = text.trim();
    if (!canAsk || trimmed.isEmpty) return;
    await _sendSimple(
      (base) => player.askRequest(trimmed, base: base),
      studentEntryText: trimmed,
    );
  }

  Future<void> _sendSimple(
    Map<String, Object?>? Function(Map<String, Object?> base) build, {
    required String studentEntryText,
  }) async {
    _busy = true;
    _say(null);
    controller.stage.clearMarks();
    try {
      if (!await _ensureSession()) return;
      final page = await _page(withImage: false);
      if (page == null) return;
      final req = build(confirmations.applyTo(page.base));
      if (req == null) return;
      conversation.append(
        role: ConversationRole.student,
        kind: ConversationEntryKind.studentAsk,
        text: studentEntryText,
        pageNumber: pageNumber,
        timestamp: _clock(),
      );
      _busy = false;
      notifyListeners();
      await _handle(await player.send(req, liveObjectIds: page.live), page.base);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _handle(TurnOutcome out, Map<String, Object?> base) async {
    switch (out) {
      case EnvelopeOutcome(:final envelope, :final verdict):
        _correctable = _pointedLabel(envelope);
        if (player.lastPlay is! Dropped) {
          if (verdict != null && evidenceStore != null) {
            await evidenceStore!.appendFromVerdict(verdict, observedAt: _clock());
            if (reviewQueue != null) await reviewQueue!.load();
          }
          final transfer = _transferFromEnvelope(envelope);
          if (transfer != null) {
            _pendingTransfer = transfer;
          } else if (verdict != null &&
              (verdict['assessment_type'] == 'transfer' || verdict['assessment_type'] == 'retrieval')) {
            if (verdict['assessment_type'] == 'transfer') _pendingTransfer = null;
            _activeConfirmedQuestion = null;
          }
        }
      case ClarifyOutcome():
        _clarify = ClarifyForm(out);
        _clarifyLabels = ((base['crop']! as Map)['labels'] as Map).cast<String, String>();
        conversation.append(
          role: ConversationRole.tutor,
          kind: ConversationEntryKind.clarifyPrompt,
          text: 'Please confirm what you wrote so I can check each step accurately.',
          pageNumber: pageNumber,
          timestamp: _clock(),
          dedupeSameLast: true,
        );
      case ErrorOutcome():
        _say(noticeFor(out.uiState));
    }
    notifyListeners();
  }

  ({String equation, String prompt, String? regionId})? _transferFromEnvelope(Map<String, Object?> envelope) {
    for (final a in (envelope['actions'] as List? ?? const []).cast<Map<Object?, Object?>>()) {
      final card = a['card'] as Map<Object?, Object?>?;
      if (card != null && card['slot'] == 'assess.transfer') {
        final params = (card['params'] as Map?)?.cast<String, Object?>();
        if (params != null) {
          final aVal = params['a'], bVal = params['b'], cVal = params['c'], vVal = params['v'];
          if (aVal != null && bVal != null && cVal != null && vVal != null) {
            return (
              equation: '$aVal$vVal + $bVal = $cVal',
              prompt: pack.render(card),
              regionId: a['region_id'] as String?,
            );
          }
        }
      }
    }
    return null;
  }

  /// Prepares the session to solve a held-out review item in ink on the page.
  void startReviewItem({required String equation, required String prompt}) {
    player.stop();
    confirmations.clear();
    _correctable = null;
    _pendingTransfer = null;
    _activeConfirmedQuestion = equation;
    _notice = prompt;
    notifyListeners();
  }

  /// Focuses the pending transfer item so the next Mark sends its confirmed
  /// equation text without cancelling the server's open transfer checkpoint.
  Future<void> focusTransferItem() async {
    final t = _pendingTransfer;
    if (t == null) return;
    _activeConfirmedQuestion = t.equation;
    final rid = t.regionId;
    if (rid != null) {
      final region = notebook.byId(rid);
      if (region != null && region.isLive) {
        _switchingToTransfer = true;
        try {
          await controller
              .setQuestionRegion(Region(region.bounds.x0, region.bounds.y0, region.bounds.x1, region.bounds.y1));
        } finally {
          _switchingToTransfer = false;
        }
      }
    }
    _notice = t.prompt;
    notifyListeners();
  }

  /// The label of the first line the envelope points at or circles.
  String? _pointedLabel(Map<String, Object?> envelope) {
    final byId = {for (final e in _lastLabels.entries) e.value: e.key};
    for (final a in (envelope['actions'] as List? ?? const []).cast<Map<Object?, Object?>>()) {
      if (a['type'] == 'CIRCLE' || a['type'] == 'POINT') {
        final label = byId[a['target_id']];
        if (label != null) return label;
      }
    }
    return null;
  }

  /// "That's Not What I Wrote" on the line the tutor pointed at: the student
  /// types it, and the next Mark sends it instead of the model's reading.
  void notWhatIWrote() {
    final label = _correctable;
    if (label == null) return;
    player.stop();
    _clarify = ClarifyForm(ClarifyOutcome([(label: label, candidates: const [], problem: 'corrected')]));
    _clarifyLabels = _lastLabels;
    _clarifyWasCorrection = true;
    notifyListeners();
  }

  /// Printed text under the question box (a worksheet photo or imported document) is read on
  /// the iPad, once per box, and shown to the student to confirm before the tutor uses it.
  /// Only equations are kept ("Q3. Solve 3x + 7 = 22" gives "3x + 7 = 22"). True when the
  /// sheet opened.
  Future<bool> _askAboutPrinted() async {
    final reader = printedReader;
    final q = notebook.questionRegion;
    if (reader == null || q == null || controller.printedReadFor == q.objectId) return false;
    const pageRect = Rect.fromLTWH(0, 0, Tokens.pageWidth, Tokens.pageHeight);
    final area = Rect.fromLTRB(q.bounds.x0, q.bounds.y0, q.bounds.x1, q.bounds.y1).intersect(pageRect);
    if (area.isEmpty || !controller.picturesUnder(area)) return false;
    final read = await reader.read(await PageExport.renderPictures(controller, area));
    if (read == null) return false; // not available here: ink and typed lines only
    final lines = <TextLineObject>[];
    for (final l in read) {
      final text = printedEquation(l.text);
      if (text == null || lines.length >= maxPrintedLines) continue;
      final b = l.box;
      lines.add(TextLineObject(
        objectId: '${q.objectId}.printed.${lines.length}',
        pageId: notebook.pageId,
        bounds: Bounds(area.left + b.left * area.width, area.top + b.top * area.height,
            area.left + b.right * area.width, area.top + b.bottom * area.height),
        text: text,
        printed: true,
      ));
    }
    if (lines.isEmpty) {
      controller.setPrintedLines(q.objectId, const []); // nothing to ask; don't read again
      return false;
    }
    _printedPending = lines;
    final form = ClarifyForm(ClarifyOutcome([
      for (var i = 0; i < lines.length; i++) (label: 'L${i + 1}', candidates: [lines[i].text], problem: 'printed'),
    ]));
    for (final e in form.entries) {
      form.choose(e.label, 0);
    }
    _clarify = form;
    _clarifyLabels = const {};
    notifyListeners();
    return true;
  }

  /// The most printed lines taken from one question box.
  static const int maxPrintedLines = 8;

  /// The equation in a line of printed text, without a leading number or instruction, or null
  /// when the line has none.
  static String? printedEquation(String raw) {
    var s = normalizeMathOcr(raw);
    if (!s.contains('=')) return null;
    s = s.replaceFirst(RegExp(r'^(\(?[A-Za-z]?\d{0,2}[.)]\s*|[A-Za-z]{2,}[:.]?\s+)+'), '').trim();
    return s.isEmpty || s.length > maxConfirmedLength ? null : s;
  }

  /// The clarify sheet's answers: kept by line and sent with a new Mark.
  Future<void> sendClarify(Map<String, String> answers) async {
    final printed = _printedPending;
    if (printed != null) {
      _printedPending = null;
      _clarify = null;
      final q = notebook.questionRegion;
      if (q != null) {
        controller.setPrintedLines(q.objectId, [
          for (var i = 0; i < printed.length; i++)
            if (answers['L${i + 1}'] case final text?)
              TextLineObject(
                  objectId: printed[i].objectId,
                  pageId: printed[i].pageId,
                  bounds: printed[i].bounds,
                  text: text,
                  printed: true),
        ]);
      }
      notifyListeners();
      await mark();
      return;
    }
    if (datasetRecorder?.enabled ?? false) {
      final source = _clarifyWasCorrection ? CaptureSource.clarifyCorrected : CaptureSource.clarifyConfirmed;
      for (final entry in answers.entries) {
        final objectId = _clarifyLabels[entry.key];
        if (objectId == null) continue;
        final diag = _lastOcrDiagnostics[entry.key];
        await datasetRecorder!.recordLine(
          notebook: notebook,
          objectId: objectId,
          lineRole: entry.key == 'L1' ? 'question' : 'work',
          groundTruth: entry.value,
          source: source,
          ocrPass0: diag?.pass0,
          ocrPass1: diag?.pass1,
        );
      }
    }
    _clarifyWasCorrection = false;
    confirmations.confirmAll(answers, _clarifyLabels);
    _clarify = null;
    _correctable = null;
    notifyListeners();
    await mark();
  }

  void cancelClarify() {
    _clarify = null;
    _printedPending = null;
    notifyListeners();
  }

  /// Stop: audio and ink stop at once and the epoch rises first.
  void stop() {
    player.stop();
    _activeConfirmedQuestion = null;
    _pendingTransfer = null;
    _say(null);
  }

  /// Notebook text for each error state. Draft wording, like all UI text.
  static String? noticeFor(TutorUiState s) => switch (s) {
        TutorUiState.none => null,
        TutorUiState.markAgain => 'Your page changed. Press Mark again.',
        TutorUiState.chooseInput => 'Answer on the page, then press Mark.',
        TutorUiState.tryAgain => 'Something went wrong. Press Mark to try again.',
        TutorUiState.restForToday => 'The tutor is resting for today. Your notebook still works.',
        TutorUiState.offline => 'The tutor is offline. Your notebook still works.',
        TutorUiState.paused => 'The tutor is paused. Your notebook still works.',
        TutorUiState.restartSession => 'Press Mark again to carry on.',
        TutorUiState.signIn => 'This iPad needs a new invite for the tutor.',
        TutorUiState.updateContent => 'The tutor needs a content update.',
      };

  @override
  void dispose() {
    controller.onStudentEdit = null;
    player.phase.removeListener(notifyListeners);
    player.caption.removeListener(_onPlayerCaption);
    player.detail.removeListener(notifyListeners);
    controller.stage.unplaced.removeListener(notifyListeners);
    player.dispose();
    super.dispose();
  }
}
