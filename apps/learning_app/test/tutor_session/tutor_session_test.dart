import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';

import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/learning_progress/evidence_store.dart';
import 'package:learning_app/learning_progress/retention_engine.dart';
import 'package:learning_app/learning_progress/review_bank.dart';
import 'package:learning_app/learning_progress/review_queue.dart';
import 'package:learning_app/lesson_player/lesson_player.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/text_layer.dart';
import 'package:learning_app/ocr/printed_text.dart';
import 'package:learning_app/notebook/tutor_caption.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:learning_app/tutor_session/tutor_session.dart';
import 'package:universal_ink/universal_ink.dart';

import '../lesson_player/lesson_player_test.dart' show fixture, loadRepoPack;
import '../test_support.dart' show loadFixtures, singaporeLocal;
import '../notebook/pictures.dart';
import '../tutor/fake_server.dart';

void main() {
  late Directory tmp;
  late ContentPack pack;
  late NotebookController c;
  late FakeServer server;
  late RemoteTutorClient client;
  late TutorSession tutor;
  var authorized = 0;

  setUpAll(() async => pack = await loadRepoPack());

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('tutor');
    c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    server = FakeServer();
    client = RemoteTutorClient(server, token: 'tok-1', sleep: (_) async {});
    server.client = client;
    server.script('/v1/sessions', [
      TransportResponse(200, {'session_id': 's-1', 'pack_sha256': pack.sha256}),
    ]);
    authorized = 0;
    tutor = TutorSession(
      controller: c,
      client: client,
      pack: pack,
      sleep: (_) async {},
      authorize: (cl) async {
        authorized++;
        if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
      },
    )..player.reducedMotion = true;
  });

  tearDown(() async {
    tutor.dispose();
    await c.close();
    tmp.deleteSync(recursive: true);
  });

  /// The question and one work line, inside a question region.
  Future<void> writeQuestion() async {
    await c.commitStroke(const [InkPoint(80, 100, 0), InkPoint(200, 104, 16)], tool: 'stylus');
    await c.commitStroke(const [InkPoint(80, 160, 0), InkPoint(200, 164, 16)], tool: 'stylus');
    await c.setQuestionRegion(const Region(60, 70, 300, 200));
  }

  /// A fixture envelope moved onto the request the server just received:
  /// line-a and line-b become L1 and L2, rgn-ex-1 the offered region.
  void answerNextTurnWith(String name, {Map<String, Object?>? verdict}) {
    server.onCall = (call) {
      if (!call.path.endsWith('/turn')) return;
      final req = call.request;
      final labels = ((req['crop']! as Map)['labels'] as Map).cast<String, String>();
      final region = ((req['offered_regions']! as List).first as Map)['id'] as String;
      final env = fixture(name,
          packSha: pack.sha256, epoch: req['cancel_epoch']! as int, revision: req['page_revision']! as int);
      env['session_id'] = 's-1';
      for (final a in (env['actions']! as List).cast<Map<String, Object?>>()) {
        if (a.containsKey('target_id')) {
          a['target_id'] = switch (a['target_id']) { 'line-a' => labels['L1'], 'line-b' => labels['L2'], final v => v };
        }
        if (a.containsKey('region_id')) a['region_id'] = region;
      }
      server.script('/turn', [
        TransportResponse(200, {'envelope': env, if (verdict != null) 'verdict': verdict}),
      ]);
      server.onCall = null;
    };
  }

  test('Mark with no question region asks for one and sends nothing', () async {
    await tutor.mark();
    expect(tutor.notice, 'Select the question first, then press Mark.');
    expect(server.to('/turn'), isEmpty);
  });

  test('Mark sends the crop, offers an example region, and the example is written on the page', () async {
    await writeQuestion();
    answerNextTurnWith('ok_example');
    await tutor.mark();
    expect(authorized, 1);
    final req = server.to('/turn').single.request;
    expect(req['intent'], 'mark');
    final labelIds = ((req['crop']! as Map)['labels'] as Map).values.cast<String>();
    final qId = (req['question']! as Map)['object_id'] as String;
    final offeredIds = ((req['offered_regions']! as List).cast<Map>()).map((r) => r['id'] as String);
    expect(qId, c.notebook.questionRegion!.objectId);
    final allIds = [...labelIds, qId, ...offeredIds];
    expect(allIds.toSet(), hasLength(allIds.length));
    expect(((req['crop']! as Map)['labels'] as Map).keys, ['L1', 'L2']);
    expect(server.to('/turn').single.body['image_base64'], isA<String>());
    final offered = (req['offered_regions']! as List).single as Map;
    expect(offered['w'], exampleRegionWidth);

    expect(tutor.player.lastPlay, isA<Waiting>());
    await c.stage.settled;
    final region = c.notebook.byId(offered['id']! as String)!;
    final ai = [
      for (final s in c.page.strokes.values)
        if (s.layer == InkLayer.aiTeaching) s
    ];
    expect(ai, isNotEmpty);
    for (final s in ai) {
      expect(s.bounds.x0 >= region.bounds.x0 && s.bounds.y1 <= region.bounds.y1, isTrue);
    }
    expect(tutor.phase, TutorPhase.yourTurn);
    expect(tutor.message, pack.render(pack.ref('example.step_subtract', {'b': 4})));
    expect(tutor.canTypeReply, isTrue); // this WAIT accepts ink and text
  });

  test('a typed question is read as written, beside handwritten working', () async {
    await c.putText(const TextBox(id: 'tb1', at: Offset(80, 90), text: '3x + 7 = 22'));
    await c.commitStroke(const [InkPoint(80, 160, 0), InkPoint(200, 164, 16)], tool: 'stylus');
    await c.setQuestionRegion(const Region(60, 70, 300, 200));
    answerNextTurnWith('ok_example');
    await tutor.mark();
    final req = server.to('/turn').single.request;
    final labels = ((req['crop']! as Map)['labels'] as Map).cast<String, String>();
    expect(labels['L1'], 'tb1.0');
    expect((req['question']! as Map)['confirmed_text'], '3x + 7 = 22');
    expect(req['confirmed_lines'], isNull, reason: 'the handwritten line is still read from the picture');
    expect(server.to('/turn').single.body['image_base64'], isA<String>());
    expect(c.notebook.byId('tb1.0')?.isLive, isTrue);
    await c.stage.settled;
  });

  test('a box of typed lines only sends no picture, and the tutor circles a typed line', () async {
    await c.putText(const TextBox(id: 'tb1', at: Offset(80, 90), text: '3x + 7 = 22\n3x = 15'));
    await c.setQuestionRegion(const Region(60, 70, 400, 200));
    answerNextTurnWith('ok_diagnose');
    await tutor.mark();
    final call = server.to('/turn').single;
    expect(((call.request['crop']! as Map)['labels'] as Map), {'L1': 'tb1.0', 'L2': 'tb1.1'});
    expect((call.request['question']! as Map)['confirmed_text'], '3x + 7 = 22');
    expect(call.request['confirmed_lines'], {'L2': '3x = 15'});
    expect(call.body['image_base64'], isNull);
    await c.stage.settled;
    final circle = c.stage.marks.singleWhere((m) => m.type == 'CIRCLE');
    expect(circle.objectId, 'tb1.1');
    expect(circle.bounds.y0, greaterThan(100), reason: 'around the second typed line');
  });

  test('printed equations are found in a line of printed text', () {
    expect(TutorSession.printedEquation('Q3. Solve 3x + 7 = 22'), '3x + 7 = 22');
    expect(TutorSession.printedEquation('(a) 2x \u2212 4 = 10'), '2x - 4 = 10');
    expect(TutorSession.printedEquation('Name: ________'), isNull);
  });

  test('a worksheet photo under the box is read on the iPad, confirmed, then marked', () async {
    tutor.dispose();
    final reader = _FakePrintedReader([
      (text: 'Name: ______', box: const Rect.fromLTWH(0.05, 0.05, 0.5, 0.1)),
      (text: 'Q3. Solve 3x + 7 = 22', box: const Rect.fromLTWH(0.05, 0.2, 0.6, 0.15)),
    ]);
    tutor = TutorSession(
      controller: c,
      client: client,
      pack: pack,
      sleep: (_) async {},
      printedReader: reader,
      authorize: (cl) async {
        if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
      },
    )..player.reducedMotion = true;
    await c.insertPhoto(await picture(200, 100), area: const Rect.fromLTWH(60, 60, 260, 130));
    await c.commitStroke(const [InkPoint(80, 260, 0), InkPoint(200, 264, 16)], tool: 'stylus');
    await c.setQuestionRegion(const Region(40, 40, 400, 300));

    await tutor.mark();
    expect(reader.calls, 1);
    expect(server.to('/turn'), isEmpty, reason: 'nothing goes to the tutor before the student confirms');
    expect(tutor.clarifyIsPrinted, isTrue);
    expect(tutor.clarify!.entries.single.line.candidates, ['3x + 7 = 22']);
    expect(tutor.clarify!.complete, isTrue, reason: 'the reading is picked already; Send confirms it');

    answerNextTurnWith('ok_diagnose');
    await tutor.sendClarify(tutor.clarify!.answers());
    final req = server.to('/turn').single.request;
    final labels = ((req['crop']! as Map)['labels'] as Map).cast<String, String>();
    expect(labels['L1'], endsWith('.printed.0'));
    expect((req['question']! as Map)['confirmed_text'], '3x + 7 = 22');
    expect(reader.calls, 1, reason: 'read once per question box');
    await c.stage.settled;
  });

  test('a typed reply answers the open question', () async {
    await writeQuestion();
    answerNextTurnWith('ok_diagnose');
    await tutor.mark();
    expect(tutor.phase, TutorPhase.yourTurn);
    expect(tutor.canTypeReply, isTrue);
    await tutor.reply('to get x alone');
    final req = server.to('/turn').last.request;
    expect(req['intent'], 'reply');
    expect(req['checkpoint_reply'], {'checkpoint_id': 'cp-1', 'input': 'text', 'text': 'to get x alone'});
  });

  test('a student edit keeps an open WAIT; a new question region ends it', () async {
    await writeQuestion();
    answerNextTurnWith('ok_diagnose');
    await tutor.mark();
    expect(tutor.player.phase.value, PlayerPhase.waiting);
    await c.commitStroke(const [InkPoint(80, 400, 0), InkPoint(200, 404, 16)], tool: 'stylus');
    expect(tutor.player.phase.value, PlayerPhase.waiting);
    final epoch = client.cancelEpoch;
    await c.setQuestionRegion(const Region(60, 70, 320, 220));
    expect(tutor.player.phase.value, PlayerPhase.idle);
    expect(client.cancelEpoch, greaterThan(epoch));
  });

  test("a clarify opens the sheet, and the typed line goes on the next Mark", () async {
    await writeQuestion();
    server.script('/turn', [
      const TransportResponse(422, {
        'error': 'clarify',
        'lines': [
          {'label': 'L2', 'candidates': <String>[], 'problem': 'unreadable'},
        ],
      }),
    ]);
    await tutor.mark();
    expect(tutor.clarify, isNotNull);
    expect(tutor.clarify!.entries.single.typing, isTrue);
    expect(tutor.clarifyPrompt(2), 'I want to read line 2 correctly. Please check what I read.');
    expect(tutor.canMark, isFalse);

    await tutor.sendClarify({'L2': '3x = 15'});
    expect(tutor.clarify, isNull);
    final req = server.to('/turn').last.request;
    expect(req['confirmed_lines'], {'L2': '3x = 15'});
  });

  test("\"That's Not What I Wrote\" on a circled line sends the student's text next time", () async {
    await writeQuestion();
    answerNextTurnWith('ok_diagnose');
    await tutor.mark();
    expect(tutor.correctableLabel, 'L2');
    tutor.notWhatIWrote();
    expect(tutor.player.phase.value, PlayerPhase.stopped);
    final form = tutor.clarify!;
    expect(form.entries.single.label, 'L2');
    expect(form.entries.single.typing, isTrue);
    await tutor.sendClarify({'L2': '3x = 16'});
    expect(server.to('/turn').last.request['confirmed_lines'], {'L2': '3x = 16'});
  });

  test('an error shows fixed notebook text, never the server text', () async {
    await writeQuestion();
    server.script('/turn', [err(429, 'quota'), err(429, 'quota'), err(429, 'quota')]);
    await tutor.mark();
    expect(tutor.notice, 'The tutor is resting for today. Your notebook still works.');
    expect(tutor.message, isNot(contains('2x = 8')));
    expect(tutor.phase, TutorPhase.said);
  });

  testWidgets('on the notebook screen, Mark shows the notice and a clarify opens the sheet', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, tutor: tutor, title: 'Page 1')));
    await tester.tap(find.text('Mark'));
    await tester.pump();
    expect(find.text('Select the question first, then press Mark.'), findsOneWidget);

    await tester.runAsync(writeQuestion);
    server.script('/turn', [
      const TransportResponse(422, {
        'error': 'clarify',
        'lines': [
          {
            'label': 'L2',
            'candidates': ['3x = 15', '3x = 16'],
            'problem': 'disagree'
          },
        ],
      }),
    ]);
    await tester.runAsync(tutor.mark);
    await tester.pumpAndSettle();
    expect(find.text('I want to read line 2 correctly. Please check what I read.'), findsOneWidget);
    expect(find.text("That's Not What I Wrote"), findsOneWidget);
    await tester.binding.setSurfaceSize(null);
  });

  test('hint and ask send the right intents without requiring a crop image', () async {
    await writeQuestion();
    answerNextTurnWith('ok_hint');
    await tutor.hint();
    var req = server.to('/turn').last.request;
    expect(req['intent'], 'hint');
    expect(server.to('/turn').last.body['image_base64'], isNull);

    answerNextTurnWith('ok_acknowledge');
    await tutor.ask('how do I isolate x?');
    req = server.to('/turn').last.request;
    expect(req['intent'], 'ask');
    expect(req['ask_text'], 'how do I isolate x?');
    expect(server.to('/turn').last.body['image_base64'], isNull);
    await c.stage.settled;
  });

  test('server verdict is persisted to EvidenceStore and refreshes ReviewQueueController', () async {
    final evDir = Directory('${tmp.path}/progress')..createSync();
    final store = FileEvidenceStore(evDir);
    final bank = ReviewBank.fromPack(pack);
    final queue = ReviewQueueController(
      store: store,
      directory: evDir,
      itemBank: bank.idsByConcept,
      clock: () => DateTime.utc(2027, 1, 20, 8),
      engine: const ReferenceRetentionEngine(Rules(), singaporeLocal),
    );
    final s = TutorSession(
      controller: c,
      client: client,
      pack: pack,
      evidenceStore: store,
      reviewQueue: queue,
      clock: () => DateTime.utc(2027, 1, 10, 8),
      sleep: (_) async {},
      authorize: (_) async {
        if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
      },
    )..player.reducedMotion = true;

    await writeQuestion();
    final verdict =
        ((loadFixtures('verdict').firstWhere((f) => f['name'] == 'ok_with_verdict')['doc'] as Map)['verdict'] as Map)
            .cast<String, dynamic>();
    answerNextTurnWith('ok_acknowledge', verdict: verdict);
    await s.mark();
    await c.stage.settled;
    expect(s.notice, isNull);
    expect(s.player.lastPlay, isA<Played>());

    final events = await store.events().toList();
    expect(events, hasLength(1));
    expect(events.single['concept_id'], pack.cardId);
    expect(queue.due, hasLength(1));
    s.dispose();
  });

  test('startReviewItem and focusTransferItem set question.confirmed_text without cancelling', () async {
    await writeQuestion();
    tutor.startReviewItem(equation: '4m + 9 = 37', prompt: 'Review: solve 4m + 9 = 37');
    expect(tutor.notice, 'Review: solve 4m + 9 = 37');

    answerNextTurnWith('ok_acknowledge');
    await tutor.mark();
    expect((server.to('/turn').last.request['question'] as Map)['confirmed_text'], '4m + 9 = 37');

    // Now test assess.transfer + focusTransferItem
    final exRegion = await c.notebook.allocateExampleRegion(minW: 320, minH: 220);
    final transferEnv = {
      'protocol_version': '2.1',
      'event_id': 'evt-transfer',
      'session_id': 's-1',
      'turn_id': 't-2',
      'page_id': 'p1',
      'page_revision': c.revision,
      'cancel_epoch': client.cancelEpoch,
      'pack_sha256': pack.sha256,
      'policy_version': 'policy-0.1',
      'gate_decision_id': 'gd-1',
      'gate_version': 'gate-0.1',
      'model_version': 'none',
      'confidence': 'high',
      'verification_status': 'verified',
      'purpose': 'assessment',
      'interrupt_policy': 'cancel_on_edit_or_stop',
      'actions': [
        {
          'seq': 1,
          'type': 'WRITE',
          'start_ms': 0,
          'duration_ms': 100,
          'region_id': exRegion!.objectId,
          'placement': 'reserved_example',
          'card': {
            'id': pack.cardId,
            'version': 1,
            'slot': 'assess.transfer',
            'params': {'a': 2, 'b': 4, 'c': 12, 'v': 'y'},
          },
        },
        {
          'seq': 2,
          'type': 'WAIT',
          'start_ms': 100,
          'checkpoint_id': 'cp-tr',
          'accepted_inputs': ['ink', 'text'],
        },
      ],
    };
    server.script('/turn', [
      TransportResponse(200, {'envelope': transferEnv})
    ]);
    await tutor.mark();
    await c.stage.settled;
    expect(tutor.notice, isNull);
    expect(tutor.player.lastPlay, isA<Waiting>());
    expect(tutor.pendingTransfer?.equation, '2y + 4 = 12');

    await tutor.focusTransferItem();
    expect(server.to('/cancel'), isEmpty);
    expect(tutor.activeQuestionText, '2y + 4 = 12');
    await c.commitStroke([
      InkPoint(exRegion.bounds.x0 + 10, exRegion.bounds.y0 + 20, 0),
      InkPoint(exRegion.bounds.x0 + 80, exRegion.bounds.y0 + 24, 16)
    ], tool: 'stylus');
    answerNextTurnWith('ok_acknowledge');
    await tutor.mark();
    await c.stage.settled;
    expect((server.to('/turn').last.request['question'] as Map)['confirmed_text'], '2y + 4 = 12');
  });

  testWidgets('NotebookScreen wires Hint, Ask, Hide Tutor Ink, and Review', (tester) async {
    final evDir = Directory('${tmp.path}/progress_ui')..createSync();
    final store = FileEvidenceStore(evDir);
    final bank = ReviewBank.fromPack(pack);
    final queue = ReviewQueueController(
      store: store,
      directory: evDir,
      itemBank: bank.idsByConcept,
      clock: () => DateTime.utc(2027, 1, 20, 8),
      engine: const ReferenceRetentionEngine(Rules(), singaporeLocal),
    );
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.pumpWidget(CupertinoApp(
      home: NotebookScreen(
        controller: c,
        tutor: tutor,
        reviewQueue: queue,
        reviewBank: bank,
        title: 'Page 1',
      ),
    ));

    await tester.runAsync(() async {
      await writeQuestion();
      await c.notebook.allocateExampleRegion(minW: exampleRegionWidth, minH: exampleRegionHeight);
    });
    answerNextTurnWith('ok_acknowledge');
    await tester.tap(find.text('Hint'));
    await tester.pumpAndSettle();
    expect(server.to('/turn').last.request['intent'], 'hint');

    answerNextTurnWith('ok_acknowledge');
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(find.text('Ask the Tutor'), findsOneWidget);
    await tester.enterText(find.byType(CupertinoTextField), 'why subtract 7?');
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(server.to('/turn').last.request['intent'], 'ask');
    expect(server.to('/turn').last.request['ask_text'], 'why subtract 7?');

    // Hide Tutor Ink via More
    await tester.tap(find.bySemanticsLabel('More'));
    await tester.pumpAndSettle();
    expect(find.text('Review'), findsOneWidget);
    await tester.ensureVisible(find.text('Tutor Ink'));
    await tester.tap(find.text('Tutor Ink'));
    await tester.pumpAndSettle();
    expect(c.showTutorInk, isFalse, reason: 'the switch changes in place');

    // Open Review from the same panel
    await tester.ensureVisible(find.text('Review'));
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing to review today.'), findsOneWidget);
    tutor.stop();
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.binding.setSurfaceSize(null);
  });

  test('EXAMPLE_RETURN shows return.try_original caption and enters ink-only yourTurn', () async {
    await writeQuestion();
    final qId = c.notebook.questionRegion!.objectId;
    final exRegion = (await c.notebook.allocateExampleRegion(minW: exampleRegionWidth, minH: exampleRegionHeight))!;
    final returnEnv = {
      'protocol_version': '2.1',
      'event_id': 'evt-ret',
      'session_id': 's-1',
      'turn_id': 't-ret',
      'page_id': 'p1',
      'page_revision': c.revision,
      'cancel_epoch': client.cancelEpoch,
      'pack_sha256': pack.sha256,
      'policy_version': 'policy-0.1',
      'gate_decision_id': 'gd-1',
      'gate_version': 'gate-0.1',
      'model_version': 'none',
      'confidence': 'high',
      'verification_status': 'verified',
      'purpose': 'return',
      'interrupt_policy': 'cancel_on_edit_or_stop',
      'actions': [
        {
          'seq': 1,
          'type': 'DRAW',
          'start_ms': 0,
          'duration_ms': 100,
          'region_id': exRegion.objectId,
          'placement': 'reserved_example',
          'template': 'balance_scale',
          'card': {
            'id': pack.cardId,
            'version': 1,
            'slot': 'example.final_balance',
            'params': {'a': 2, 's': 4, 'v': 'y'},
          },
        },
        {
          'seq': 2,
          'type': 'SPEAK',
          'start_ms': 100,
          'duration_ms': 100,
          'card': {
            'id': pack.cardId,
            'version': 1,
            'slot': 'example.final',
            'params': {'v': 'y', 's': 4},
          },
        },
        {
          'seq': 3,
          'type': 'RETURN_TO_ORIGINAL',
          'start_ms': 200,
          'duration_ms': 100,
          'target_id': qId,
        },
        {
          'seq': 4,
          'type': 'SPEAK',
          'start_ms': 300,
          'duration_ms': 100,
          'card': {
            'id': pack.cardId,
            'version': 1,
            'slot': 'return.try_original',
            'params': {},
          },
        },
        {
          'seq': 5,
          'type': 'WAIT',
          'start_ms': 400,
          'checkpoint_id': 'cp-ret',
          'accepted_inputs': ['ink'],
        },
      ],
    };
    server.script('/turn', [
      TransportResponse(200, {'envelope': returnEnv})
    ]);
    await tutor.mark();
    await c.stage.settled;
    expect(tutor.phase, TutorPhase.yourTurn);
    expect(tutor.canTypeReply, isFalse);
    expect(tutor.canMark, isTrue);
    expect(tutor.detail, pack.render(pack.ref('example.final', {'v': 'y', 's': 4})));
    expect(tutor.message, pack.render(pack.ref('return.try_original', {})));
  });

  test('releases stale/overlapped exampleRegion and allocates a new one near the active question box', () async {
    // 1. Pre-existing stale example region allocated at rev 0.
    final stale = (await c.notebook.allocateExampleRegion(minW: exampleRegionWidth, minH: exampleRegionHeight))!;
    // 2. Student writes inside that stale region and boxes a new question at bottom-right.
    await c.commitStroke([
      InkPoint(stale.bounds.x0 + 40, stale.bounds.y0 + 40, 0),
      InkPoint(stale.bounds.x0 + 120, stale.bounds.y0 + 60, 16),
    ], tool: 'stylus');
    await c.commitStroke([
      const InkPoint(490, 520, 0),
      const InkPoint(600, 560, 16),
    ], tool: 'stylus');
    await c.setQuestionRegion(const Region(480, 510, 620, 580));

    answerNextTurnWith('ok_acknowledge');
    await tutor.mark();

    final sentRegions = server.to('/turn').last.request['offered_regions'] as List;
    expect(sentRegions, hasLength(1));
    final offeredId = (sentRegions.single as Map)['id'] as String;
    expect(offeredId, isNot(stale.objectId));
    expect(c.notebook.byId(stale.objectId)!.isLive, isFalse);

    final fresh = c.notebook.byId(offeredId)!;
    // Fresh region must not overlap any student ink stroke and should be placed near y=510.
    for (final s in c.page.strokes.values) {
      final sb = s.bounds;
      final overlaps =
          fresh.bounds.x0 < sb.x1 && sb.x0 < fresh.bounds.x1 && fresh.bounds.y0 < sb.y1 && sb.y0 < fresh.bounds.y1;
      expect(overlaps, isFalse);
    }
    expect(fresh.bounds.y0, greaterThanOrEqualTo(350));

    // Consecutive turns on the same question reuse the same live exampleRegion.
    answerNextTurnWith('ok_acknowledge');
    await tutor.mark();
    final secondRegions = server.to('/turn').last.request['offered_regions'] as List;
    expect((secondRegions.single as Map)['id'], offeredId);
  });
}

class _FakePrintedReader implements PrintedTextReader {
  _FakePrintedReader(this.lines);
  final List<PrintedLine> lines;
  int calls = 0;
  @override
  Future<List<PrintedLine>?> read(Uint8List png) async {
    calls++;
    return lines;
  }
}
