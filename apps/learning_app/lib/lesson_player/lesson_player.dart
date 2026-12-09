import 'dart:async';
import 'dart:collection';

import 'package:education_protocol/education_protocol.dart';
import 'package:flutter/foundation.dart';

import '../tutor/tutor_client.dart';
import 'tutor_speech.dart';

/// What the lesson player is doing (ARCHITECTURE 4.4).
enum PlayerPhase {
  /// Nothing is playing and no question is open.
  idle,

  /// A turn is on its way to the server.
  requesting,

  /// A group's actions are being performed.
  playing,

  /// A group ended in a WAIT; the queue is blocked until the matching reply
  /// or, for an ink only WAIT, the next mark.
  waiting,

  /// The student pressed Stop; nothing plays until the next turn.
  stopped,
}

/// The WAIT that ended the last group.
@immutable
class OpenWait {
  const OpenWait(this.checkpointId, this.acceptedInputs);
  final String checkpointId;
  final Set<String> acceptedInputs;

  /// An ink only WAIT ("go and fix your line") is resolved by the next mark,
  /// never by a typed or spoken reply (D11, client half).
  bool get resolvedByMark => acceptedInputs.length == 1 && acceptedInputs.contains('ink');

  bool accepts(String input) => acceptedInputs.contains(input);

  @override
  String toString() => 'OpenWait($checkpointId, $acceptedInputs)';
}

/// One action, ready for the stage: every word already rendered from the
/// content pack, so the stage never sees a card reference or a raw param.
@immutable
class StageAction {
  const StageAction({
    required this.type,
    required this.seq,
    required this.durationMs,
    this.targetId,
    this.regionId,
    this.placement,
    this.template,
    this.text,
    this.params = const {},
  });

  /// POINT, CIRCLE, HIGHLIGHT, SPEAK, ASK, WRITE, EQUATION, DRAW or RETURN_TO_ORIGINAL.
  final String type;
  final int seq;
  final int durationMs;
  final String? targetId;
  final String? regionId;
  final String? placement;
  final String? template;

  /// The pack's text for this action's card, or null when it has no card.
  final String? text;

  /// The card's typed params, already checked against the pack and the
  /// answer gate. A DRAW template draws them (the balance scale's pans).
  final Map<String, Object?> params;

  /// SPEAK and ASK text goes in the caption strip.
  bool get isCaption => text != null && (type == 'SPEAK' || type == 'ASK');

  @override
  String toString() => 'StageAction($seq $type${targetId == null ? '' : ' $targetId'}'
      '${regionId == null ? '' : ' $regionId'}${text == null ? '' : ' "$text"'})';
}

/// Where actions become ink, highlights and speech. The AI writing engine
/// (C05, `InkLessonStage`) and speech (V01) implement it.
abstract interface class LessonStage {
  /// Perform [action]. With [animate] false (reduced motion) it appears whole.
  void perform(StageAction action, {required bool animate});

  /// Stop audio and ink at once and remove anything still animating.
  void halt();
}

/// The current page, as the player needs it to check an envelope.
abstract interface class PlayerPage {
  String get pageId;
  int get revision;

  /// Live semantic objects: `{id: {kind, created_rev, invalidated_rev}}`, the
  /// `objects` entry of the [validateEnvelope] context.
  Map<String, Object?> objectsContext();

  bool isLive(String objectId);
}

/// The content pack as the player uses it: [ContentPack] fits as is.
abstract interface class CardSource {
  String get sha256;
  Map<String, Object?> cardsContext();
  String render(Map<Object?, Object?> ref);
}

/// [ContentPack] seen as a [CardSource].
class PackCards implements CardSource {
  PackCards(this.pack);
  final ContentPack pack;
  @override
  String get sha256 => pack.sha256;
  @override
  Map<String, Object?> cardsContext() => pack.cardsContext();
  @override
  String render(Map<Object?, Object?> ref) => pack.render(ref);
}

/// How a group ended.
sealed class PlayResult {
  const PlayResult();
}

/// Every action played and the group ended without a WAIT.
class Played extends PlayResult {
  const Played();
  @override
  String toString() => 'Played';
}

/// The group played up to its WAIT; [wait] is now open.
class Waiting extends PlayResult {
  const Waiting(this.wait);
  final OpenWait wait;
  @override
  String toString() => 'Waiting($wait)';
}

/// Nothing more of the group plays. [code] is a [ContractError] code
/// (`stale`, `epoch`, `pack`, `unknown_target`, ...), or one of the player's
/// own: `wait_barrier` (a WAIT is open), `stopped` (Stop or a page change
/// during play), `render` (a card the pack refuses).
class Dropped extends PlayResult {
  const Dropped(this.code);
  final String code;
  @override
  String toString() => 'Dropped($code)';
}

/// The lesson player (C04): plays one envelope group at a time from a queue,
/// honours the WAIT barrier, and stops at once on Stop, an edit during play,
/// or a question region change.
///
/// Rules it keeps (chapter 30):
/// * a group is checked with [validateEnvelope] against the page as it is
///   when the group reaches the front of the queue, and every card is
///   rendered before the first action plays, so a bad group plays nothing;
/// * WAIT blocks the queue until the matching reply or, for an ink only WAIT,
///   the next mark; no timer resumes play;
/// * the cancel epoch is the tutor client's, so a response with an old epoch
///   never plays, and Stop raises it before anything reaches the network;
/// * a target that is no longer live when its turn comes is never drawn;
/// * every word shown comes from the pack through [CardSource.render].
class LessonPlayer {
  LessonPlayer({
    required this.client,
    required this.page,
    required this.cards,
    required this.stage,
    this.speaker,
    this.speechEnabled = true,
    this.reducedMotion = false,
    Future<void> Function(Duration)? sleep,
  }) : _sleep = sleep ?? Future<void>.delayed;

  final TutorClient client;
  final PlayerPage page;
  final CardSource cards;
  final LessonStage stage;
  final TutorSpeaker? speaker;

  /// When true and [speaker] is set, SPEAK and ASK captions are spoken aloud.
  bool speechEnabled;

  /// Accessibility setting: groups appear at once, with their captions.
  bool reducedMotion;

  final Future<void> Function(Duration) _sleep;

  final ValueNotifier<PlayerPhase> _phase = ValueNotifier(PlayerPhase.idle);
  final ValueNotifier<String?> _caption = ValueNotifier(null);
  final ValueNotifier<String?> _detail = ValueNotifier(null);
  final Queue<(Map<String, Object?>, Completer<PlayResult>)> _queue = Queue();
  OpenWait? _wait;
  int _run = 0; // bumped by every stop; a group checks it after each pause
  bool _draining = false;

  ValueListenable<PlayerPhase> get phase => _phase;

  /// The latest SPEAK or ASK text, for the caption strip.
  ValueListenable<String?> get caption => _caption;

  /// The preceding SPEAK explanation in the same group when an ASK or follow-up
  /// SPEAK updates [caption], so the diagram explanation stays visible alongside it.
  ValueListenable<String?> get detail => _detail;

  int get cancelEpoch => client.cancelEpoch;

  OpenWait? get openWait => _wait;

  /// Mark is offered unless a turn is running or a group is playing. A mark
  /// closes any open checkpoint on the server, so it is allowed during a WAIT.
  bool get canMark => _phase.value != PlayerPhase.requesting && _phase.value != PlayerPhase.playing;

  /// Type Reply is offered only while a WAIT that accepts text is open.
  bool get canTypeReply => _phase.value == PlayerPhase.waiting && (_wait?.accepts('text') ?? false);

  /// Queues [envelope] and completes when its group ends. Validation happens
  /// when the group reaches the front of the queue.
  Future<PlayResult> play(Map<String, Object?> envelope) {
    if (_phase.value == PlayerPhase.waiting) return Future.value(const Dropped('wait_barrier'));
    final done = Completer<PlayResult>();
    _queue.add((envelope, done));
    if (!_draining) unawaited(_drain());
    return done.future;
  }

  Future<void> _drain() async {
    _draining = true;
    try {
      while (_queue.isNotEmpty) {
        final (env, done) = _queue.removeFirst();
        final result = await _playGroup(env);
        if (!done.isCompleted) done.complete(result);
        if (result is Waiting) {
          // The barrier: whatever was queued behind a WAIT predates the reply.
          _dropQueued('wait_barrier');
          return;
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<PlayResult> _playGroup(Map<String, Object?> env) async {
    final ctx = <String, Object?>{
      'page_id': page.pageId,
      'page_revision': page.revision,
      'cancel_epoch': client.cancelEpoch,
      'pack_sha256': cards.sha256,
      'objects': page.objectsContext(),
      'cards': cards.cardsContext(),
    };
    final List<StageAction> actions;
    try {
      validateEnvelope(env, ctx);
      actions = _prepare(env);
    } on ContractError catch (e) {
      _settle();
      return Dropped(e.code);
    }

    final run = _run;
    final epoch = client.cancelEpoch;
    bool cancelled() => run != _run || epoch != client.cancelEpoch;
    _phase.value = PlayerPhase.playing;
    _detail.value = null;

    var clock = 0;
    var lastEnd = 0;
    String? groupLead;
    for (final raw in (env['actions']! as List).cast<Map<Object?, Object?>>()) {
      if (raw['type'] == 'WAIT') {
        final wait = OpenWait(
          raw['checkpoint_id']! as String,
          (raw['accepted_inputs']! as List).cast<String>().toSet(),
        );
        _wait = wait;
        _phase.value = PlayerPhase.waiting;
        return Waiting(wait);
      }
      final a = actions[(raw['seq']! as int) - 1];
      final start = raw['start_ms']! as int;
      if (!reducedMotion && start > clock) {
        await _sleep(Duration(milliseconds: start - clock));
        clock = start;
      }
      if (cancelled()) return const Dropped('stopped');
      if (!_targetsLive(a)) continue; // the student erased it meanwhile: never drawn
      stage.perform(a, animate: !reducedMotion);
      if (a.isCaption) {
        if (groupLead != null && groupLead != a.text) {
          _detail.value = groupLead;
        }
        _caption.value = a.text;
        if (speechEnabled && a.text != null) {
          speaker?.speak(a.text!);
        }
        if (a.type == 'SPEAK') groupLead = a.text;
      }
      lastEnd = start + a.durationMs > lastEnd ? start + a.durationMs : lastEnd;
    }
    if (!reducedMotion && lastEnd > clock) await _sleep(Duration(milliseconds: lastEnd - clock));
    if (cancelled()) return const Dropped('stopped');
    _settle();
    return const Played();
  }

  List<StageAction> _prepare(Map<String, Object?> env) {
    final out = <StageAction>[];
    for (final a in (env['actions']! as List).cast<Map<Object?, Object?>>()) {
      final card = a['card'] as Map<Object?, Object?>?;
      String? text;
      if (card != null) {
        try {
          text = cards.render(card);
        } on ContractError {
          rethrow;
        } on Object {
          throw ContractError('render', '${card['slot']}');
        }
      }
      out.add(StageAction(
        type: a['type']! as String,
        seq: a['seq']! as int,
        durationMs: (a['duration_ms'] as int?) ?? 0,
        targetId: a['target_id'] as String?,
        regionId: a['region_id'] as String?,
        placement: a['placement'] as String?,
        template: a['template'] as String?,
        text: text,
        params: Map.unmodifiable(((card?['params'] as Map?) ?? const {}).cast<String, Object?>()),
      ));
    }
    return out;
  }

  bool _targetsLive(StageAction a) =>
      (a.targetId == null || page.isLive(a.targetId!)) && (a.regionId == null || page.isLive(a.regionId!));

  /// Back to idle unless a WAIT is open or the player was stopped.
  void _settle() {
    if (_phase.value == PlayerPhase.playing || _phase.value == PlayerPhase.requesting) {
      _phase.value = _wait == null ? PlayerPhase.idle : PlayerPhase.waiting;
    }
  }

  void _dropQueued(String code) {
    while (_queue.isNotEmpty) {
      final (_, done) = _queue.removeFirst();
      if (!done.isCompleted) done.complete(Dropped(code));
    }
  }

  /// Stop: raises the epoch locally, stops audio and ink at once, then tells
  /// the server. Closes any open WAIT (the server closes its checkpoint too).
  void stop() {
    final busy = _phase.value != PlayerPhase.idle && _phase.value != PlayerPhase.stopped;
    _halt();
    _phase.value = PlayerPhase.stopped;
    if (busy) _raiseEpoch();
  }

  /// Call after every page operation (an edit, an undo) and after the question
  /// region changes.
  ///
  /// A group that is playing or a turn in flight stops (the envelope's
  /// `interrupt_policy` is `cancel_on_edit_or_stop`). An open WAIT survives an
  /// edit: writing is how the student answers an ink only WAIT, and scratch
  /// work while thinking about a question must not close it (a cancel would
  /// close the server's checkpoint). A question region change ends everything,
  /// the WAIT included, because the question itself changed.
  void onPageChanged(int newRevision, {bool questionChanged = false}) {
    final p = _phase.value;
    if (questionChanged) {
      if (p != PlayerPhase.idle && p != PlayerPhase.stopped) {
        _halt();
        _phase.value = PlayerPhase.idle;
        _raiseEpoch();
      }
      return;
    }
    if (p == PlayerPhase.playing || p == PlayerPhase.requesting) {
      _halt();
      _phase.value = PlayerPhase.idle;
      _raiseEpoch();
    }
  }

  void _halt() {
    _run++;
    _wait = null;
    _caption.value = null;
    _detail.value = null;
    _dropQueued('stopped');
    speaker?.stop();
    stage.halt();
  }

  void _raiseEpoch() {
    // RemoteTutorClient.cancel raises its epoch synchronously, before its
    // first await, so from this line no older turn is sent or played.
    unawaited(client.cancel(client.cancelEpoch + 1).catchError((Object _) {}));
  }

  /// The checkpoint reply for the open WAIT, or null if no open WAIT accepts
  /// [input] or [text] is not 1 to 500 characters. [base] carries the page
  /// fields of a turn request (protocol_version, page_id, page_revision,
  /// crop, question, offered_regions); intent, cancel epoch and the reply
  /// are set here.
  Map<String, Object?>? replyRequest(String text, String input, {required Map<String, Object?> base}) {
    final w = _wait;
    if (_phase.value != PlayerPhase.waiting || w == null || !w.accepts(input)) return null;
    if (text.isEmpty || text.length > 500) return null;
    return {
      ...base,
      'cancel_epoch': client.cancelEpoch,
      'intent': 'reply',
      'checkpoint_reply': {'checkpoint_id': w.checkpointId, 'input': input, 'text': text},
    };
  }

  /// A mark request built on [base], or null while a turn runs or a group
  /// plays. It resolves an ink only WAIT, and closes any other open WAIT.
  Map<String, Object?>? markRequest({required Map<String, Object?> base}) {
    if (!canMark) return null;
    return {...base, 'cancel_epoch': client.cancelEpoch, 'intent': 'mark', 'checkpoint_reply': null};
  }

  /// A hint request built on [base], or null while a turn runs or a group plays.
  Map<String, Object?>? hintRequest({required Map<String, Object?> base}) {
    if (!canMark) return null;
    return {...base, 'cancel_epoch': client.cancelEpoch, 'intent': 'hint', 'checkpoint_reply': null};
  }

  /// An ask request built on [base], or null while a turn runs or a group plays,
  /// or when [text] is not 1 to 500 characters.
  Map<String, Object?>? askRequest(String text, {required Map<String, Object?> base}) {
    if (!canMark || text.isEmpty || text.length > 500) return null;
    return {
      ...base,
      'cancel_epoch': client.cancelEpoch,
      'intent': 'ask',
      'ask_text': text,
      'checkpoint_reply': null,
    };
  }

  /// Sends [request] (from [replyRequest] or [markRequest]) and plays the
  /// envelope it brings back. The open WAIT is released when the request is
  /// sent. Returns the outcome for the screen to handle clarify and errors;
  /// the play result of an envelope is in [lastPlay].
  Future<TurnOutcome> send(Map<String, Object?> request, {Uint8List? cropPng, Set<String>? liveObjectIds}) async {
    final run = _run;
    final before = _wait;
    _wait = null;
    _phase.value = PlayerPhase.requesting;
    final out = await client.turn(request, cropPng: cropPng, liveObjectIds: liveObjectIds);
    if (run != _run) {
      // Stopped or interrupted while the request was in flight: a late
      // envelope never plays, whatever its epoch.
      _lastPlay = const Dropped('stopped');
      return out;
    }
    if (out is EnvelopeOutcome) {
      _lastPlay = await play(out.envelope);
    } else {
      _lastPlay = null;
      // The server did not take the turn (a clarify, a typed error), so its
      // checkpoint is still open, unless the page or session moved on.
      final gone = out is ErrorOutcome &&
          (out.code == TutorErrorCode.stale || out.code == TutorErrorCode.epoch || out.code == TutorErrorCode.expired);
      if (!gone) _wait = before;
      _settle();
    }
    return out;
  }

  PlayResult? _lastPlay;

  /// How the envelope of the last [send] ended, or null if it brought none.
  PlayResult? get lastPlay => _lastPlay;

  void dispose() {
    _halt();
    _phase.dispose();
    _caption.dispose();
    _detail.dispose();
  }
}
