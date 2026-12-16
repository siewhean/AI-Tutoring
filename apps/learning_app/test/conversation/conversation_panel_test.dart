import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/conversation/conversation_model.dart';
import 'package:learning_app/conversation/conversation_panel.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:learning_app/tutor_session/tutor_session.dart';
import 'package:universal_ink/universal_ink.dart';

import '../lesson_player/lesson_player_test.dart' show loadRepoPack;
import '../test_support.dart' show loadFixtures;
import '../tutor/fake_server.dart';

void main() {
  late Directory tmp;
  late ContentPack pack;

  setUpAll(() async => pack = await loadRepoPack());
  setUp(() => tmp = Directory.systemTemp.createTempSync('conv_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets('ConversationPanel renders closed-output entries and submits inline Ask', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
    await tester.runAsync(() async {
      await c.commitStroke(const [InkPoint(100, 100, 0), InkPoint(160, 120, 16)], tool: 'stylus');
      await c.setQuestionRegion(const Region(80, 80, 200, 150));
      await c.notebook.allocateExampleRegion(minW: exampleRegionWidth, minH: exampleRegionHeight);
    });

    final server = FakeServer();
    final client = RemoteTutorClient(server, token: 'tok-1', sleep: (_) async {});
    server.client = client;
    server.script('/v1/sessions', [
      TransportResponse(200, {'session_id': 's-1', 'pack_sha256': pack.sha256}),
    ]);
    final ack = ((loadFixtures('envelope').firstWhere((f) => f['name'] == 'ok_acknowledge')['doc']) as Map)
        .cast<String, dynamic>();
    server.onCall = (call) {
      if (!call.path.endsWith('/turn')) return;
      final req = call.request;
      final labels = ((req['crop']! as Map)['labels'] as Map).cast<String, String>();
      final regions = req['offered_regions']! as List;
      final region = regions.isEmpty ? null : (regions.first as Map)['id'] as String;
      final env = Map<String, Object?>.from(ack);
      env['session_id'] = 's-1';
      env['page_id'] = c.notebook.pageId;
      env['page_revision'] = req['page_revision'];
      env['cancel_epoch'] = req['cancel_epoch'];
      env['pack_sha256'] = pack.sha256;
      final actions = [
        for (final a in (env['actions']! as List).cast<Map<Object?, Object?>>())
          {
            ...a.cast<String, Object?>(),
            if (a.containsKey('target_id')) 'target_id': labels['L1'],
            if (a.containsKey('region_id') && region != null) 'region_id': region,
          },
      ];
      env['actions'] = actions;
      server.script('/turn', [
        TransportResponse(200, {'envelope': env})
      ]);
      server.onCall = null;
    };

    final log = ConversationLog();
    final tutor = TutorSession(
      controller: c,
      client: client,
      pack: pack,
      conversationLog: log,
      sleep: (_) async {},
      authorize: (_) async {
        if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
      },
    )..player.reducedMotion = true;
    addTearDown(() async {
      tutor.dispose();
      log.dispose();
      await tester.runAsync(c.close);
      c.dispose();
    });

    await tester.pumpWidget(CupertinoApp(
      home: NotebookScreen(controller: c, tutor: tutor, title: 'Linear equations, page 1'),
    ));
    await tester.pump();

    expect(find.byType(ConversationPanel), findsNothing);
    await tester.tap(find.bySemanticsLabel('Tutor Conversation'));
    await tester.pumpAndSettle();
    expect(find.byType(ConversationPanel), findsOneWidget);

    await tester.enterText(find.byType(CupertinoTextField), 'Why subtract 5?');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pumpAndSettle();
    tutor.stop();
    await tester.pump();

    expect(log.entries.any((e) => e.role == ConversationRole.student && e.text == 'Why subtract 5?'), isTrue);
    expect(log.entries.map((e) => '${e.role.name}:${e.text}').toList(), contains(startsWith('tutor:')));
    expect(find.text('Why subtract 5?'), findsOneWidget);
  });

  testWidgets('ConversationPanel has 0 overflows in narrow portrait sheet at 2.0x Dynamic Type', (tester) async {
    const size = Size(420, 900);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final log = ConversationLog()
      ..append(
          role: ConversationRole.student, kind: ConversationEntryKind.markSummary, text: 'Marked 2 lines on Page 1')
      ..append(
        role: ConversationRole.tutor,
        kind: ConversationEntryKind.tutorQuestion,
        detail: 'Look at the balance scale.',
        text: 'What should we do to both sides?',
      );
    addTearDown(log.dispose);

    await tester.pumpWidget(CupertinoApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(size: size, textScaler: const TextScaler.linear(2.0)),
        child: child!,
      ),
      home: CupertinoPageScaffold(
        child: SizedBox(
          width: 420,
          height: 390,
          child: ConversationPanel(
            log: log,
            tutor: null,
            onMark: () {},
            onHint: () {},
            onClose: () {},
            hasTutorInk: true,
            onToggleTutorInk: () {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    for (final btn in tester.widgetList<CupertinoButton>(find.byType(CupertinoButton))) {
      expect(btn.minimumSize?.height ?? 0, greaterThanOrEqualTo(Tokens.minTarget));
    }
  });
}
