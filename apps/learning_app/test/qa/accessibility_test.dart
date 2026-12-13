import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/clarify/clarify.dart';
import 'package:learning_app/clarify/clarify_sheet.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/learning_progress/evidence_store.dart';
import 'package:learning_app/learning_progress/retention_engine.dart';
import 'package:learning_app/learning_progress/review_bank.dart';
import 'package:learning_app/learning_progress/review_queue.dart';
import 'package:learning_app/learning_progress/review_screen.dart';
import 'package:learning_app/library/notebook_library.dart';
import 'package:learning_app/library/notebooks_library_screen.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_nav.dart';
import 'package:learning_app/notebook/tutor_caption.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:learning_app/tutor_session/tutor_session.dart';

import '../lesson_player/lesson_player_test.dart' show loadRepoPack;
import '../test_support.dart' show loadFixtures, singaporeLocal;
import '../tutor/fake_server.dart';

void main() {
  late Directory tmp;
  late ContentPack pack;

  setUpAll(() async => pack = await loadRepoPack());
  setUp(() => tmp = Directory.systemTemp.createTempSync('a11y_qa'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Widget mediaWrap({
    required Size size,
    required double textScale,
    bool disableAnimations = false,
    required Widget child,
  }) {
    return CupertinoApp(
      builder: (context, appChild) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: size,
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: appChild!,
      ),
      home: child,
    );
  }

  group('Dynamic Type & Layout Overflow QA (Q02)', () {
    for (final scale in [1.0, 1.5, 2.0]) {
      for (final size in [
        const Size(768, 1024), // iPad portrait
        const Size(1024, 768), // iPad landscape
        const Size(420, 900), // iPad split-view
      ]) {
        testWidgets('NotebookScreen has 0 overflows at ${size.width.toInt()}x${size.height.toInt()} scale=$scale',
            (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
          addTearDown(() async {
            await tester.runAsync(c.close);
            c.dispose();
          });

          await tester.pumpWidget(mediaWrap(
            size: size,
            textScale: scale,
            child: NotebookScreen(
              controller: c,
              title: 'Linear equations, page 1',
              pages: PageNav(number: 1, count: 2, onPrevious: () {}, onNext: () {}, onAdd: () {}),
            ),
          ));
          await tester.pump();
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('TutorCaption has 0 overflows and >=44pt targets at 2.0x Dynamic Type', (tester) async {
      final sem = tester.ensureSemantics();
      try {
        for (final width in [768.0, 420.0]) {
          final size = Size(width, 900);
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          for (final phase in [TutorPhase.reading, TutorPhase.speaking, TutorPhase.yourTurn, TutorPhase.unavailable]) {
            await tester.pumpWidget(mediaWrap(
              size: size,
              textScale: 2.0,
              child: CupertinoPageScaffold(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      TutorCaption(
                        phase: phase,
                        detail: 'Look at the balance scale: both pans hold the same amount.',
                        message: 'What should we do to BOTH pans to cancel +7?',
                        onStop: () {},
                        onTypeReply: () {},
                        onSolveTransfer: () {},
                        onNotWhatIWrote: () {},
                        onToggleTutorInk: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ));
            await tester.pump();
            expect(tester.takeException(), isNull);

            for (final btn in tester.widgetList<CupertinoButton>(find.byType(CupertinoButton))) {
              expect(btn.minimumSize?.height ?? 0, greaterThanOrEqualTo(Tokens.minTarget));
            }
          }
          final semNode = tester.getSemantics(find.byType(TutorCaption));
          expect(semNode.label, contains('AI tutor'));
          expect(semNode.flagsCollection.isLiveRegion, isTrue);
        }
      } finally {
        sem.dispose();
      }
    });

    testWidgets('ClarifySheet has 0 overflows and >=44pt targets at 2.0x Dynamic Type', (tester) async {
      for (final width in [768.0, 420.0]) {
        final size = Size(width, 900);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final form = ClarifyForm(const ClarifyOutcome([
          (label: 'L1', candidates: ['2y + 4 = 12', '2y + 9 = 12'], problem: 'disagree'),
          (label: 'L2', candidates: [], problem: 'unreadable'),
        ]));
        await tester.pumpWidget(mediaWrap(
          size: size,
          textScale: 2.0,
          child: CupertinoPageScaffold(
            child: Center(
              child: ClarifySheet(
                form: form,
                prompt: (line) => 'I want to read line $line correctly. Please check what I read.',
                onSend: (_) {},
                onCancel: () {},
              ),
            ),
          ),
        ));
        await tester.pump();
        expect(tester.takeException(), isNull);
        for (final btn in tester.widgetList<CupertinoButton>(find.byType(CupertinoButton))) {
          expect(btn.minimumSize?.height ?? 0, greaterThanOrEqualTo(Tokens.minTarget));
        }
      }
    });

    testWidgets('ReviewScreen and ReviewItemScreen have 0 overflows in tight landscape at 2.0x Dynamic Type',
        (tester) async {
      const size = Size(1024, 480);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final bank = ReviewBank.fromPack(pack);
      final verdict =
          ((loadFixtures('verdict').firstWhere((f) => f['name'] == 'ok_with_verdict')['doc'] as Map)['verdict'] as Map)
              .cast<String, dynamic>();
      final queue = (await tester.runAsync(() async {
        await FileEvidenceStore(tmp).appendFromVerdict(
          {...verdict, 'item_id': 'seen-1', 'independent': false, 'assistance_count': 2, 'assessment_type': 'procedural'},
          observedAt: DateTime.utc(2027, 1, 10, 8),
        );
        final q = ReviewQueueController(
          store: FileEvidenceStore(tmp),
          directory: tmp,
          itemBank: bank.idsByConcept,
          clock: () => DateTime.utc(2027, 1, 12, 8),
          engine: const ReferenceRetentionEngine(Rules(), singaporeLocal),
        );
        await q.load();
        return q;
      }))!;

      await tester.pumpWidget(mediaWrap(
        size: size,
        textScale: 2.0,
        child: ReviewScreen(controller: queue, bank: bank, onStartReview: (_, __) {}),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text(pack.cardId));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.widgetWithText(CupertinoButton, 'Solve in Notebook')).height,
          greaterThanOrEqualTo(Tokens.minTarget));
      expect(tester.getSize(find.widgetWithText(CupertinoButton, 'Postpone')).height,
          greaterThanOrEqualTo(Tokens.minTarget));
    });

    testWidgets('NotebooksLibraryScreen and ToolOptions have 0 overflows at 2.0x Dynamic Type', (tester) async {
      final store = (await tester.runAsync(() => NotebookLibraryStore.open(tmp)))!;
      final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/opt.jsonl'))))!;
      addTearDown(() async {
        await tester.runAsync(c.close);
        c.dispose();
      });

      for (final size in [const Size(768, 1024), const Size(420, 900)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(mediaWrap(
          size: size,
          textScale: 2.0,
          child: NotebooksLibraryScreen(store: store, onOpenNotebook: (_) {}),
        ));
        await tester.pump();
        expect(tester.takeException(), isNull);

        for (final tool in [Tool.pen, Tool.highlighter, Tool.eraser]) {
          c.setTool(tool);
          c.tapTool(tool);
          await tester.pumpWidget(mediaWrap(
            size: size,
            textScale: 2.0,
            child: CupertinoPageScaffold(child: Center(child: ToolOptions(controller: c))),
          ));
          await tester.pump();
          expect(tester.takeException(), isNull);
          c.closeOptions();
        }
      }
    });
  });

  group('Semantics & Reduce Motion QA (Q02)', () {
    testWidgets('NotebookScreen toolbar has 44pt targets, VoiceOver labels, and propagates Reduce Motion',
        (tester) async {
      const size = Size(1024, 768);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
      final server = FakeServer();
      final client = RemoteTutorClient(server, token: 'tok-1', sleep: (_) async {});
      server.client = client;
      final tutor = TutorSession(
        controller: c,
        client: client,
        pack: pack,
        sleep: (_) async {},
        authorize: (_) async {},
      );
      addTearDown(() async {
        tutor.dispose();
        await tester.runAsync(c.close);
        c.dispose();
      });

      final sem = tester.ensureSemantics();
      try {
        await tester.pumpWidget(mediaWrap(
          size: size,
          textScale: 1.0,
          disableAnimations: true,
          child: NotebookScreen(controller: c, tutor: tutor, title: 'Linear equations, page 1'),
        ));
        await tester.pump();

        expect(tutor.player.reducedMotion, isTrue);

        for (final label in [
          'Notebooks',
          'Highlighter',
          'Eraser',
          'Lasso',
          'Select Question',
          'Undo',
          'Redo',
          'Tutor Conversation',
          'More',
        ]) {
          final finder = find.bySemanticsLabel(label);
          expect(finder, findsOneWidget, reason: 'Missing semantics label "$label"');
          final rect = tester.getSize(finder);
          expect(rect.width, greaterThanOrEqualTo(Tokens.minTarget));
          expect(rect.height, greaterThanOrEqualTo(Tokens.minTarget));
        }
        for (final label in ['Hint', 'Ask', 'Mark']) {
          final btn = find.widgetWithText(CupertinoButton, label);
          expect(btn, findsOneWidget);
          expect(tester.getSize(btn).height, greaterThanOrEqualTo(Tokens.minTarget));
        }
      } finally {
        sem.dispose();
      }
    });

    testWidgets('Select Question box tool selects questionRegion and More clears it', (tester) async {
      const size = Size(1024, 768);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
      addTearDown(() async {
        await tester.runAsync(c.close);
        c.dispose();
      });

      await tester.pumpWidget(mediaWrap(
        size: size,
        textScale: 1.0,
        child: NotebookScreen(controller: c, title: 'Linear equations, page 1'),
      ));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Select Question'));
      await tester.pump();
      expect(c.tool, Tool.selectQuestion);

      await tester.runAsync(() async {
        final g = await tester.startGesture(const Offset(200, 200), kind: PointerDeviceKind.stylus);
        await g.moveTo(const Offset(500, 420));
        await g.up();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(c.questionRegion, isNotNull);

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      expect(find.text('Clear Question Selection'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Clear Question Selection'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(c.questionRegion, isNull);
    });
  });
}
