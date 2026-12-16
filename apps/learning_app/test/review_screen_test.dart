import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/learning_progress/evidence_store.dart';
import 'package:learning_app/learning_progress/retention_engine.dart';
import 'package:learning_app/learning_progress/review_bank.dart';
import 'package:learning_app/learning_progress/review_queue.dart';
import 'package:learning_app/learning_progress/review_screen.dart';

import 'pack_support.dart';
import 'test_support.dart';

void main() {
  late ContentPack pack;
  late Directory tmp;
  setUpAll(() async => pack = await loadRepoPack());
  setUp(() => tmp = Directory.systemTemp.createTempSync('review_ui'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final fixture = loadFixtures('pack_render').firstWhere((f) => f['name'] == 'review.item');
  final fixtureParams = ((fixture['ref'] as Map)['params'] as Map).cast<String, Object>();
  final verdict =
      ((loadFixtures('verdict').firstWhere((f) => f['name'] == 'ok_with_verdict')['doc'] as Map)['verdict'] as Map)
          .cast<String, dynamic>();

  test('every review bank item of the pack renders from review.item', () {
    final bank = ReviewBank.fromPack(pack);
    final ids = bank.idsByConcept[pack.cardId]!;
    expect(ids, hasLength(12));
    for (final item in (pack.doc['review_bank'] as List).cast<Map>()) {
      expect(bank.render(pack.cardId, item['item_id'] as String), 'Review: solve ${item['text']}');
    }
    expect(bank.render(pack.cardId, 'nope'), isNull);
    expect(bank.render('math.other', ids.first), isNull);
  });

  Future<ReviewQueueController> due(ReviewBank bank) async {
    await FileEvidenceStore(tmp).appendFromVerdict(
        {...verdict, 'item_id': 'seen-1', 'independent': false, 'assistance_count': 2, 'assessment_type': 'procedural'},
        observedAt: DateTime.utc(2027, 1, 10, 8));
    final c = ReviewQueueController(
      store: FileEvidenceStore(tmp),
      directory: tmp,
      itemBank: bank.idsByConcept,
      clock: () => DateTime.utc(2027, 1, 12, 8),
      engine: const ReferenceRetentionEngine(Rules(), singaporeLocal),
    );
    await c.load();
    return c;
  }

  testWidgets('lists due concepts; tapping one shows the review.item text and a Postpone button', (tester) async {
    // The fixture's item (2y + 4 = 12) is not in the real bank, so give the bank exactly that item.
    final bank = ReviewBank(pack, {'fixture-item': fixtureParams});
    final c = (await tester.runAsync(() => due(bank)))!;
    await tester.pumpWidget(CupertinoApp(home: ReviewScreen(controller: c, bank: bank)));

    expect(find.text('1 review due today'), findsOneWidget);
    expect(find.text(pack.cardId), findsOneWidget);

    await tester.tap(find.text(pack.cardId));
    await tester.pumpAndSettle();
    expect(find.text(fixture['expect_text'] as String), findsOneWidget);
    expect(find.text('Postpone'), findsOneWidget);
    expect(tester.getSize(find.widgetWithText(CupertinoButton, 'Postpone')).height, greaterThanOrEqualTo(44));
  });

  testWidgets('Postpone moves the due date, returns to the list, and the list is then empty', (tester) async {
    final bank = ReviewBank(pack, {'fixture-item': fixtureParams});
    final c = (await tester.runAsync(() => due(bank)))!;
    await tester.pumpWidget(CupertinoApp(home: ReviewScreen(controller: c, bank: bank)));
    await tester.tap(find.text(pack.cardId));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Postpone'));
    // The postpone writes a file for real: wait for it (a fixed 100 ms was too short on a busy
    // CI runner), pumping so continuations in the test zone also move on.
    for (var i = 0; i < 300 && find.text('Nothing to review today.').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pumpAndSettle();
    expect(find.text('Nothing to review today.'), findsOneWidget);
    expect(c.states[pack.cardId]!.due, DateTime.utc(2027, 1, 13));
  });

  testWidgets('a concept without a bank item says so and can still be postponed', (tester) async {
    final bank = ReviewBank(pack, {});
    final c = (await tester.runAsync(() => due(bank)))!;
    await tester.pumpWidget(CupertinoApp(home: ReviewScreen(controller: c, bank: bank)));
    await tester.tap(find.text(pack.cardId));
    await tester.pumpAndSettle();
    expect(find.text('No review question is available for this topic yet.'), findsOneWidget);
    expect(find.text('Postpone'), findsOneWidget);
  });

  testWidgets('Solve in Notebook calls onStartReview with raw equation and rendered prompt', (tester) async {
    final bank = ReviewBank.fromPack(pack);
    final c = (await tester.runAsync(() => due(bank)))!;
    String? startedEq;
    String? startedPrompt;
    await tester.pumpWidget(CupertinoApp(
      home: ReviewScreen(
        controller: c,
        bank: bank,
        onStartReview: (eq, prompt) {
          startedEq = eq;
          startedPrompt = prompt;
        },
      ),
    ));
    await tester.tap(find.text(pack.cardId));
    await tester.pumpAndSettle();

    expect(find.text('Solve in Notebook'), findsOneWidget);
    expect(find.text('Postpone'), findsOneWidget);
    await tester.tap(find.text('Solve in Notebook'));
    await tester.pumpAndSettle();

    expect(startedEq, '4m + 9 = 37');
    expect(startedPrompt, 'Review: solve 4m + 9 = 37');
  });
}
