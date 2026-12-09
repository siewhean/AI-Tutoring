import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/lesson_player/lesson_player.dart';
import 'package:learning_app/lesson_player/notebook_page.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:universal_ink/universal_ink.dart';

import '../tutor/fake_server.dart';

const packDir = '../../content/packs/algebra-linear-v1';

/// The repo pack, signed with a throwaway key from a fixed seed (the real
/// signing key never enters the repo).
Future<ContentPack> loadRepoPack() async {
  final bytes = File('$packDir/pack.json').readAsBytesSync();
  final pair = await Ed25519().newKeyPairFromSeed(List.filled(32, 7));
  final sig = await Ed25519().sign(bytes, keyPair: pair);
  final pub = (await pair.extractPublicKey()).bytes;
  return ContentPack.load(bytes, signatureBase64: base64.encode(sig.bytes), publicKey: pub);
}

/// A contract fixture envelope, moved onto the repo pack, the fake page and
/// the given epoch.
Map<String, Object?> fixture(String name, {required String packSha, int epoch = 0, int? revision}) {
  final f = File('../../contracts/fixtures/envelope/$name.json');
  final doc = ((jsonDecode(f.readAsStringSync()) as Map)['doc'] as Map).cast<String, Object?>();
  return {
    ...doc,
    'pack_sha256': packSha,
    'cancel_epoch': epoch,
    if (revision != null) 'page_revision': revision,
  };
}

/// The page of the envelope fixtures: page p1 at revision 12.
class FakePage implements PlayerPage {
  @override
  String pageId = 'p1';
  @override
  int revision = 12;

  final Map<String, Map<String, Object?>> objects = {
    'line-a': {'kind': 'line', 'created_rev': 10, 'invalidated_rev': null},
    'line-b': {'kind': 'line', 'created_rev': 12, 'invalidated_rev': null},
    'line-old': {'kind': 'line', 'created_rev': 5, 'invalidated_rev': 11},
    'qr-1': {'kind': 'question_region', 'created_rev': 0, 'invalidated_rev': null},
    'rgn-ex-1': {'kind': 'example_region', 'created_rev': 12, 'invalidated_rev': null},
  };

  @override
  Map<String, Object?> objectsContext() => {for (final e in objects.entries) e.key: {...e.value}};

  @override
  bool isLive(String id) => objects[id]?['invalidated_rev'] == null && objects.containsKey(id);

  Set<String> get liveIds => {for (final id in objects.keys) if (isLive(id)) id};

  void erase(String id) => objects[id]!['invalidated_rev'] = revision;
}

class RecordingStage implements LessonStage {
  final performed = <(StageAction, bool)>[];
  var halts = 0;
  List<String> get types => [for (final (a, _) in performed) a.type];

  @override
  void perform(StageAction action, {required bool animate}) => performed.add((action, animate));

  @override
  void halt() => halts++;
}

Map<String, Object?> base(FakePage page) => {
      'protocol_version': '2.1',
      'page_id': page.pageId,
      'page_revision': page.revision,
      'crop': {
        'image_ref': 'inline',
        'scale': 2.0,
        'labels': {'L1': 'line-a', 'L2': 'line-b'},
      },
      'question': {'object_id': 'line-a', 'confirmed_text': null},
      'offered_regions': <Object?>[],
    };

void main() {
  late ContentPack pack;
  late FakeServer server;
  late RemoteTutorClient client;
  late FakePage page;
  late RecordingStage stage;
  late List<Duration> slept;
  void Function()? onSleep;
  late LessonPlayer player;

  setUpAll(() async => pack = await loadRepoPack());

  setUp(() async {
    server = FakeServer();
    client = RemoteTutorClient(server, sleep: (_) async {});
    server.client = client;
    page = FakePage();
    stage = RecordingStage();
    slept = [];
    onSleep = null;
    player = LessonPlayer(
      client: client,
      page: page,
      cards: PackCards(pack),
      stage: stage,
      sleep: (d) async {
        slept.add(d);
        onSleep?.call();
      },
    );
  });

  Future<void> startSession() async {
    server.script('/redeem', [const TransportResponse(200, {'token': 'tok'})]);
    server.script('/v1/sessions', [
      TransportResponse(200, {'session_id': 's-1', 'pack_sha256': pack.sha256}),
    ]);
    await client.redeem('INVITE', 'device-key-0001');
    await client.startSession(pageId: 'p1', packSha256: pack.sha256);
  }

  TransportResponse envelopeResponse(String name, {int epoch = 0}) =>
      TransportResponse(200, {'envelope': fixture(name, packSha: pack.sha256, epoch: epoch)});

  group('playing a group', () {
    test('actions play in order on their start times, then the WAIT opens', () async {
      final r = await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      expect(r, isA<Waiting>());
      expect(stage.types, ['POINT', 'CIRCLE', 'ASK']);
      expect(slept, [const Duration(milliseconds: 700), const Duration(milliseconds: 1000)]);
      expect(player.phase.value, PlayerPhase.waiting);
      expect(player.openWait!.checkpointId, 'cp-1');
      expect(player.openWait!.acceptedInputs, {'ink', 'text'});
    });

    test('captions are the pack text with params filled in, never the card reference', () async {
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      final ask = stage.performed.last.$1;
      expect(ask.text, pack.render(pack.ref('probe.why_operation', {'line': 2})));
      expect(player.caption.value, ask.text);
    });

    test('a terminal group ends idle after its last action has had its time', () async {
      final r = await player.play(fixture('ok_acknowledge', packSha: pack.sha256));
      expect(r, isA<Played>());
      expect(stage.types, ['HIGHLIGHT', 'SPEAK']);
      expect(player.phase.value, PlayerPhase.idle);
      expect(player.openWait, isNull);
      expect(player.caption.value, pack.render(pack.ref('ack.correct_step', {})));
    });

    test('with reduced motion a group appears at once with its caption', () async {
      player.reducedMotion = true;
      final r = await player.play(fixture('ok_example', packSha: pack.sha256));
      expect(r, isA<Waiting>());
      expect(slept, isEmpty);
      expect(stage.performed.every((p) => p.$2 == false), isTrue);
      expect(stage.types, ['EQUATION', 'DRAW', 'ASK']);
      expect(stage.performed.first.$1.text, '2y + 4 = 12');
      expect(player.caption.value, pack.render(pack.ref('example.step_subtract', {'b': 4})));
    });

    test('a group that breaks the contract plays nothing', () async {
      for (final (name, code) in [
        ('stale_revision', 'stale'),
        ('dead_target', 'dead_target'),
        ('wait_not_last', 'wait_barrier'),
        ('unknown_card_slot', 'unknown_card'),
        ('card_extra_param', 'card_params'),
      ]) {
        final r = await player.play(fixture(name, packSha: pack.sha256));
        expect(r, isA<Dropped>().having((d) => d.code, 'code', code), reason: name);
      }
      expect(stage.performed, isEmpty);
      expect(player.phase.value, PlayerPhase.idle);
    });

    test('an envelope from another pack plays nothing', () async {
      final r = await player.play(fixture('ok_acknowledge', packSha: 'b' * 64));
      expect(r, isA<Dropped>().having((d) => d.code, 'code', 'pack'));
      expect(stage.performed, isEmpty);
    });

    test('a target erased while the group plays is never drawn', () async {
      var n = 0;
      onSleep = () {
        if (++n == 1) page.erase('line-b'); // before the CIRCLE at 700 ms
      };
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      expect(stage.types, ['POINT', 'ASK']);
    });
  });

  group('the WAIT barrier', () {
    test('no action after a WAIT plays before the matching reply', () async {
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      final before = stage.performed.length;
      final r = await player.play(fixture('ok_acknowledge', packSha: pack.sha256));
      expect(r, isA<Dropped>().having((d) => d.code, 'code', 'wait_barrier'));
      expect(stage.performed, hasLength(before));
      expect(player.phase.value, PlayerPhase.waiting);
    });

    test('groups queued behind a group that ends in WAIT are dropped', () async {
      final first = player.play(fixture('ok_diagnose', packSha: pack.sha256));
      final second = player.play(fixture('ok_acknowledge', packSha: pack.sha256));
      expect(await first, isA<Waiting>());
      expect(await second, isA<Dropped>().having((d) => d.code, 'code', 'wait_barrier'));
      expect(stage.types, ['POINT', 'CIRCLE', 'ASK']);
    });

    test('groups queued behind a terminal group play after it', () async {
      final first = player.play(fixture('ok_acknowledge', packSha: pack.sha256));
      final second = player.play(fixture('ok_diagnose', packSha: pack.sha256));
      expect(await first, isA<Played>());
      expect(await second, isA<Waiting>());
      expect(stage.types, ['HIGHLIGHT', 'SPEAK', 'POINT', 'CIRCLE', 'ASK']);
    });

    test('a reply to the open WAIT is sent, and its envelope plays', () async {
      await startSession();
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      final req = player.replyRequest('I took 7 away', 'text', base: base(page))!;
      expect(req['checkpoint_reply'], {'checkpoint_id': 'cp-1', 'input': 'text', 'text': 'I took 7 away'});
      server.script('/turn', [envelopeResponse('ok_example')]);
      final out = await player.send(req, liveObjectIds: page.liveIds);
      expect(out, isA<EnvelopeOutcome>());
      expect(server.to('/turn').single.request['intent'], 'reply');
      expect(player.lastPlay, isA<Waiting>());
      expect(stage.types, ['POINT', 'CIRCLE', 'ASK', 'EQUATION', 'DRAW', 'ASK']);
      expect(player.openWait!.checkpointId, 'cp-2');
    });

    test('a reply is refused when no WAIT is open or it does not accept the input', () async {
      expect(player.replyRequest('hello', 'text', base: base(page)), isNull);
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      expect(player.replyRequest('hello', 'voice', base: base(page)), isNull); // ink and text only
      expect(player.replyRequest('', 'text', base: base(page)), isNull);
      expect(player.replyRequest('x' * 501, 'text', base: base(page)), isNull);
      expect(player.replyRequest('hello', 'text', base: base(page)), isNotNull);
    });
  });

  group('an ink only WAIT (D11, client half)', () {
    test('enables Mark and disables Type Reply', () async {
      final r = await player.play(fixture('ok_return', packSha: pack.sha256));
      expect(r, isA<Waiting>());
      expect(player.openWait!.resolvedByMark, isTrue);
      expect(player.canMark, isTrue);
      expect(player.canTypeReply, isFalse);
      expect(player.replyRequest('x = 5', 'text', base: base(page)), isNull);
      expect(player.replyRequest('x = 5', 'voice', base: base(page)), isNull);
    });

    test('an ASK WAIT that accepts text enables Type Reply', () async {
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      expect(player.openWait!.resolvedByMark, isFalse);
      expect(player.canTypeReply, isTrue);
    });

    test('is resolved by the next mark', () async {
      await startSession();
      await player.play(fixture('ok_return', packSha: pack.sha256));
      page.revision = 13; // the student fixed the line
      player.onPageChanged(13);
      expect(player.openWait, isNotNull, reason: 'writing is how an ink only WAIT is answered');
      final req = player.markRequest(base: base(page))!;
      expect(req['intent'], 'mark');
      expect(req['checkpoint_reply'], isNull);
      server.script('/turn', [
        TransportResponse(200, {'envelope': fixture('ok_acknowledge', packSha: pack.sha256, revision: 13)}),
      ]);
      await player.send(req, liveObjectIds: page.liveIds);
      expect(player.lastPlay, isA<Played>());
      expect(player.openWait, isNull);
      expect(player.phase.value, PlayerPhase.idle);
    });

    test('Mark is off while a group plays or a turn runs', () async {
      final during = <bool>[];
      onSleep = () => during.add(player.canMark);
      await player.play(fixture('ok_acknowledge', packSha: pack.sha256));
      expect(during, isNotEmpty);
      expect(during, everyElement(isFalse));
      expect(player.canMark, isTrue);
    });
  });

  group('stop and interruptions', () {
    test('stop halts the stage, closes the WAIT and raises the epoch before the network call', () async {
      await startSession();
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      int? epochAtCall;
      server.onCall = (c) => epochAtCall ??= c.clientEpoch;
      player.stop();
      expect(player.cancelEpoch, 1);
      expect(player.phase.value, PlayerPhase.stopped);
      expect(player.openWait, isNull);
      expect(player.caption.value, isNull);
      expect(stage.halts, 1);
      await Future<void>.delayed(Duration.zero);
      expect(server.to('/cancel').single.body, {'cancel_epoch': 1});
      expect(epochAtCall, 1);
    });

    test('stop in the middle of a group plays nothing more', () async {
      var n = 0;
      onSleep = () {
        if (++n == 1) player.stop();
      };
      final r = await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      expect(r, isA<Dropped>().having((d) => d.code, 'code', 'stopped'));
      expect(stage.types, ['POINT']);
      expect(player.phase.value, PlayerPhase.stopped);
    });

    test('stop drops a late envelope with the old epoch', () async {
      await startSession();
      // Stop while the turn is in flight; the server still answers with epoch 0.
      server.onCall = (c) {
        if (c.path.endsWith('/turn')) player.stop();
      };
      server.script('/turn', [envelopeResponse('ok_diagnose')]);
      final out = await player.send(player.markRequest(base: base(page))!, liveObjectIds: page.liveIds);
      expect(out, isA<ErrorOutcome>().having((e) => e.code, 'code', TutorErrorCode.epoch));
      expect(stage.performed, isEmpty);
      expect(player.phase.value, PlayerPhase.stopped);

      // The same envelope handed straight to the player is refused by epoch too.
      final r = await player.play(fixture('ok_diagnose', packSha: pack.sha256, epoch: 0));
      expect(r, isA<Dropped>().having((d) => d.code, 'code', 'epoch'));
      expect(stage.performed, isEmpty);
    });

    test('an edit while a group plays stops it and raises the epoch', () async {
      await startSession();
      var n = 0;
      onSleep = () {
        if (++n == 1) {
          page.revision = 13;
          player.onPageChanged(13);
        }
      };
      final r = await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      expect(r, isA<Dropped>());
      expect(stage.types, ['POINT']);
      expect(player.phase.value, PlayerPhase.idle);
      expect(player.cancelEpoch, 1);
    });

    test('an edit during an ASK WAIT keeps the question open and sends nothing', () async {
      await startSession();
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      page.revision = 13;
      player.onPageChanged(13);
      expect(player.phase.value, PlayerPhase.waiting);
      expect(player.cancelEpoch, 0);
      await Future<void>.delayed(Duration.zero);
      expect(server.to('/cancel'), isEmpty);
      final req = player.replyRequest('because', 'text', base: base(page))!;
      expect(req['page_revision'], 13);
    });

    test('a question region change ends the WAIT and raises the epoch', () async {
      await startSession();
      await player.play(fixture('ok_diagnose', packSha: pack.sha256));
      player.onPageChanged(12, questionChanged: true);
      expect(player.openWait, isNull);
      expect(player.phase.value, PlayerPhase.idle);
      expect(player.cancelEpoch, 1);
      expect(stage.halts, 1);
    });

    test('an edit while idle changes nothing', () async {
      player.onPageChanged(13);
      expect(player.cancelEpoch, 0);
      expect(stage.halts, 0);
    });
  });

  group('turn outcomes', () {
    test('a clarify keeps the open WAIT, since the server did not take the turn', () async {
      await startSession();
      await player.play(fixture('ok_return', packSha: pack.sha256));
      server.script('/turn', [
        const TransportResponse(422, {
          'error': 'clarify',
          'lines': [
            {'label': 'L2', 'candidates': <String>[], 'problem': 'unclear'}
          ],
        }),
      ]);
      final out = await player.send(player.markRequest(base: base(page))!, liveObjectIds: page.liveIds);
      expect(out, isA<ClarifyOutcome>());
      expect(player.openWait?.checkpointId, 'cp-3');
      expect(player.phase.value, PlayerPhase.waiting);
    });

    test('a stale answer closes the WAIT', () async {
      await startSession();
      await player.play(fixture('ok_return', packSha: pack.sha256));
      server.script('/turn', [err(409, 'stale')]);
      final out = await player.send(player.markRequest(base: base(page))!, liveObjectIds: page.liveIds);
      expect(out, isA<ErrorOutcome>());
      expect(player.openWait, isNull);
      expect(player.phase.value, PlayerPhase.idle);
    });
  });

  test('NotebookPage gives the validator the live objects with wire kinds', () async {
    final nb = SemanticNotebook.memory(pageId: 'p1', width: 800, height: 1100);
    await nb.apply(NotebookOp(
      opId: 'op-1',
      pageId: 'p1',
      seq: 1,
      author: InkAuthor.student,
      payload: AddStroke(Stroke(
        strokeId: 's-1',
        layer: InkLayer.studentInk,
        tool: 'stylus',
        brushVersion: 'pen-1',
        width: 2.5,
        color: '#1C1C1E',
        points: const [InkPoint(80, 100, 0), InkPoint(160, 112, 16)],
      )),
    ));
    final q = await nb.setQuestionRegion(const Bounds(40, 60, 400, 300));
    final p = NotebookPage(nb);
    final ctx = p.objectsContext();
    expect(p.revision, 1);
    expect(ctx[q.objectId], {'kind': 'question_region', 'created_rev': q.createdRev, 'invalidated_rev': null});
    final line = nb.lines.liveLines().single;
    expect((ctx[line.objectId]! as Map)['kind'], 'line');
    expect(p.isLive(line.objectId), isTrue);
    expect(p.isLive('nope'), isFalse);
  });

  group('hintRequest and askRequest', () {
    test('hintRequest builds a valid hint turn request', () {
      final req = player.hintRequest(base: base(page))!;
      expect(req['intent'], 'hint');
      expect(req['checkpoint_reply'], isNull);
      expect(req['cancel_epoch'], player.cancelEpoch);
    });

    test('askRequest builds a valid ask turn request and rejects empty or overlong text', () {
      expect(player.askRequest('', base: base(page)), isNull);
      expect(player.askRequest('a' * 501, base: base(page)), isNull);
      final req = player.askRequest('how do I isolate x?', base: base(page))!;
      expect(req['intent'], 'ask');
      expect(req['ask_text'], 'how do I isolate x?');
      expect(req['checkpoint_reply'], isNull);
      expect(req['cancel_epoch'], player.cancelEpoch);
    });
  });
}
