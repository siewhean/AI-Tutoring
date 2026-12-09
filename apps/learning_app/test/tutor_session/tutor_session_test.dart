import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';

import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/lesson_player/lesson_player.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/tutor_caption.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:learning_app/tutor_session/tutor_session.dart';
import 'package:universal_ink/universal_ink.dart';

import '../lesson_player/lesson_player_test.dart' show fixture, loadRepoPack;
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
  void answerNextTurnWith(String name) {
    server.onCall = (call) {
      if (!call.path.endsWith('/turn')) return;
      final req = call.request;
      final labels = ((req['crop']! as Map)['labels'] as Map).cast<String, String>();
      final region = ((req['offered_regions']! as List).first as Map)['id'] as String;
      final env = fixture(name, packSha: pack.sha256, epoch: req['cancel_epoch']! as int, revision: req['page_revision']! as int);
      env['session_id'] = 's-1';
      for (final a in (env['actions']! as List).cast<Map<String, Object?>>()) {
        if (a.containsKey('target_id')) {
          a['target_id'] = switch (a['target_id']) { 'line-a' => labels['L1'], 'line-b' => labels['L2'], final v => v };
        }
        if (a.containsKey('region_id')) a['region_id'] = region;
      }
      server.script('/turn', [TransportResponse(200, {'envelope': env})]);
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
    expect(((req['crop']! as Map)['labels'] as Map).keys, ['L1', 'L2']);
    expect(server.to('/turn').single.body['image_base64'], isA<String>());
    final offered = (req['offered_regions']! as List).single as Map;
    expect(offered['w'], exampleRegionWidth);

    expect(tutor.player.lastPlay, isA<Waiting>());
    await c.stage.settled;
    final region = c.notebook.byId(offered['id']! as String)!;
    final ai = [for (final s in c.page.strokes.values) if (s.layer == InkLayer.aiTeaching) s];
    expect(ai, isNotEmpty);
    for (final s in ai) {
      expect(s.bounds.x0 >= region.bounds.x0 && s.bounds.y1 <= region.bounds.y1, isTrue);
    }
    expect(tutor.phase, TutorPhase.yourTurn);
    expect(tutor.message, 'What can we do to both sides to remove plus 4?');
    expect(tutor.canTypeReply, isTrue); // this WAIT accepts ink and text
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
          {'label': 'L2', 'candidates': ['3x = 15', '3x = 16'], 'problem': 'disagree'},
        ],
      }),
    ]);
    await tester.runAsync(tutor.mark);
    await tester.pumpAndSettle();
    expect(find.text('I want to read line 2 correctly. Please check what I read.'), findsOneWidget);
    expect(find.text("That's Not What I Wrote"), findsOneWidget);
    await tester.binding.setSurfaceSize(null);
  });
}
