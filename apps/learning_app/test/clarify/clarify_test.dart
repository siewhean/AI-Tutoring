import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/clarify/clarify.dart';
import 'package:learning_app/clarify/clarify_sheet.dart';
import 'package:learning_app/tutor/tutor_client.dart';

import '../tutor/fake_server.dart';
import '../tutor/tutor_client_test.dart' show markRequest, png;

final pack = 'a' * 64;

ClarifyOutcome outcome(List<ClarifyLine> lines) => ClarifyOutcome(lines);

Widget host(Widget child) => CupertinoApp(home: CupertinoPageScaffold(child: Center(child: child)));

String prompt(int line) => 'I want to read line $line correctly. Please check what I read.';

void main() {
  group('ClarifySheet', () {
    testWidgets('an empty candidate list shows a text field, and the typed line is sent', (tester) async {
      final form = ClarifyForm(outcome([(label: 'L3', candidates: const [], problem: 'unreadable')]));
      Map<String, String>? sent;
      await tester.pumpWidget(host(ClarifySheet(form: form, prompt: prompt, onSend: (a) => sent = a, onCancel: () {})));
      expect(find.text(prompt(3)), findsOneWidget);
      expect(find.byKey(const ValueKey('type-L3')), findsOneWidget);
      expect(find.byKey(const ValueKey('not-mine-L3')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('clarify-send')));
      expect(sent, isNull, reason: 'Send waits for every line');

      await tester.enterText(find.byKey(const ValueKey('type-L3')), '  3x = 15 ');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('clarify-send')));
      expect(sent, {'L3': '3x = 15'});
    });

    testWidgets("readings can be picked, or replaced with \"That's Not What I Wrote\"", (tester) async {
      final form = ClarifyForm(outcome([(label: 'L2', candidates: const ['2x = 8', '2x = 6'], problem: 'disagree')]));
      Map<String, String>? sent;
      await tester.pumpWidget(host(ClarifySheet(form: form, prompt: prompt, onSend: (a) => sent = a, onCancel: () {})));
      expect(find.byKey(const ValueKey('type-L2')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('candidate-L2-1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('clarify-send')));
      expect(sent, {'L2': '2x = 6'});

      await tester.tap(find.byKey(const ValueKey('not-mine-L2')));
      await tester.pump();
      expect(find.byKey(const ValueKey('type-L2')), findsOneWidget);
      expect(form.complete, isFalse, reason: 'the pick is dropped');
      await tester.enterText(find.byKey(const ValueKey('type-L2')), '2x = 9');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('clarify-send')));
      expect(sent, {'L2': '2x = 9'});
    });
  });

  group('LineConfirmations', () {
    test('confirmations follow the line object, not the label', () {
      final c = LineConfirmations()..confirmAll({'L2': '2x = 8'}, {'L1': 'line-a', 'L2': 'line-b'});
      // The next crop numbers the lines differently.
      final req = c.applyTo({
        ...markRequest(),
        'crop': {
          'image_ref': 'inline',
          'scale': 2.0,
          'labels': {'L1': 'line-a', 'L2': 'line-new', 'L3': 'line-b'},
        },
      });
      expect(req['confirmed_lines'], {'L3': '2x = 8'});
      expect((req['question']! as Map)['confirmed_text'], isNull);
    });

    test('L1 goes in question.confirmed_text', () {
      final c = LineConfirmations()..confirm('line-a', '3x + 7 = 22');
      final req = c.applyTo(markRequest());
      expect((req['question']! as Map)['confirmed_text'], '3x + 7 = 22');
      expect(req.containsKey('confirmed_lines'), isFalse);
    });

    test('a line that changed is forgotten', () {
      final c = LineConfirmations()
        ..confirm('line-a', '3x + 7 = 22')
        ..confirm('line-b', '3x = 15');
      c.forgetDead((id) => id != 'line-b');
      expect(c.byObject.keys, ['line-a']);
    });

    test('text must be 1 to 120 characters', () {
      final c = LineConfirmations();
      expect(() => c.confirm('line-a', '   '), throwsArgumentError);
      expect(() => c.confirm('line-a', 'x' * 121), throwsArgumentError);
    });
  });

  test('after a clarify, the next mark carries the typed line and passes the request contract', () async {
    final server = FakeServer();
    final client = RemoteTutorClient(server, sleep: (_) async {});
    server.client = client;
    server.script('/v1/access/redeem', [const TransportResponse(200, {'token': 'tok-1'})]);
    server.script('/v1/sessions', [
      TransportResponse(200, {'session_id': 's-1', 'pack_sha256': pack, 'idle_timeout_seconds': 2700}),
    ]);
    await client.redeem('INVITE-1', 'device-key-0001');
    await client.startSession(pageId: 'page-1', packSha256: pack);
    server.script('/turn', [
      const TransportResponse(422, {
        'error': 'clarify',
        'lines': [
          {'label': 'L2', 'candidates': <String>[], 'problem': 'unreadable'},
        ],
      }),
    ]);
    final req = markRequest();
    final out = await client.turn(req, cropPng: png, liveObjectIds: {'line-a', 'line-b'});
    final form = ClarifyForm(out as ClarifyOutcome)..type('L2', '3x = 15');
    final confirmations = LineConfirmations()
      ..confirmAll(form.answers(), ((req['crop']! as Map)['labels'] as Map).cast<String, String>());

    await client.turn(confirmations.applyTo(markRequest()), cropPng: png, liveObjectIds: {'line-a', 'line-b'});
    final sent = server.to('/turn').last.request;
    expect(sent['confirmed_lines'], {'L2': '3x = 15'});
    expect(sent['intent'], 'mark');
    validateTurnRequest(sent, {'line-a', 'line-b'});
  });
}
