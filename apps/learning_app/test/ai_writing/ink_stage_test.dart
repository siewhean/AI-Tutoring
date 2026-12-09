import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/ai_writing/ai_stage_layer.dart';
import 'package:learning_app/ai_writing/ink_stage.dart';
import 'package:learning_app/lesson_player/lesson_player.dart';
import 'package:learning_app/lesson_player/notebook_page.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:universal_ink/universal_ink.dart';

import '../lesson_player/lesson_player_test.dart' show fixture, loadRepoPack;
import '../tutor/fake_server.dart';

StageAction equation(String regionId, {int ms = 2400}) => StageAction(
      type: 'EQUATION',
      seq: 1,
      durationMs: ms,
      regionId: regionId,
      placement: 'reserved_example',
      text: '2y + 4 = 12',
      params: const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'},
    );

StageAction balance(String regionId) => StageAction(
      type: 'DRAW',
      seq: 2,
      durationMs: 1800,
      regionId: regionId,
      placement: 'reserved_example',
      template: 'balance_scale',
      text: 'Both pans of the balance hold the same amount.',
      params: const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'},
    );

List<Stroke> aiStrokes(SemanticNotebook nb) =>
    [for (final s in nb.page.strokes.values) if (s.layer == InkLayer.aiTeaching) s];

void expectInside(Iterable<Stroke> strokes, Bounds r) {
  for (final s in strokes) {
    for (final p in s.points) {
      expect(p.x >= r.x0 && p.x <= r.x1 && p.y >= r.y0 && p.y <= r.y1, isTrue, reason: '(${p.x}, ${p.y})');
    }
  }
}

void main() {
  late SemanticNotebook nb;
  late RegionObject region;
  late InkLessonStage stage;
  var now = 0;
  var ids = 0;

  Future<void> setUpPage() async {
    nb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    region = (await nb.allocateExampleRegion(minW: 300, minH: 200))!;
    now = 0;
    stage = InkLessonStage(notebook: nb, newId: (p) => '$p-${++ids}', nowMs: () => now);
  }

  testWidgets('a card is written by the pen, then committed as ai_teaching ink inside its region', (tester) async {
    await setUpPage();
    stage.perform(equation(region.objectId), animate: true);
    expect(stage.isAnimating, isTrue);
    expect(nb.revision, 0, reason: 'nothing is committed while the pen writes');

    now = 1200;
    final mid = stage.frameOf(stage.running.single);
    expect(mid.done, isFalse);
    expect(mid.cursor, isNotNull);
    expect(mid.ink.length, lessThan(stage.running.single.card.strokes.length));

    now = 2400;
    await tester.pump(const Duration(milliseconds: 2400));
    await stage.settled;
    expect(stage.isAnimating, isFalse);
    final ai = aiStrokes(nb);
    expect(ai.length, greaterThan(5));
    expect(nb.revision, ai.length);
    expectInside(ai, region.bounds);
    expect(stage.lastAccessibilityText, '2y + 4 = 12');
  });

  testWidgets('a second card in the region goes below the first', (tester) async {
    await setUpPage();
    stage.perform(equation(region.objectId), animate: false);
    await stage.settled;
    final eqBottom = aiStrokes(nb).map((s) => s.bounds.y1).reduce((a, b) => a > b ? a : b);
    final before = aiStrokes(nb).map((s) => s.strokeId).toSet();
    stage.perform(balance(region.objectId), animate: false);
    await stage.settled;
    final scale = [for (final s in aiStrokes(nb)) if (!before.contains(s.strokeId)) s];
    expect(scale, isNotEmpty);
    for (final s in scale) {
      expect(s.bounds.y0, greaterThan(eqBottom));
    }
    expectInside(aiStrokes(nb), region.bounds);
  });

  testWidgets('Stop while the pen writes leaves nothing half written on the page', (tester) async {
    await setUpPage();
    stage.perform(equation(region.objectId), animate: true);
    now = 1000;
    stage.halt();
    expect(stage.running, isEmpty);
    now = 5000;
    await tester.pump(const Duration(seconds: 5));
    await stage.settled;
    expect(nb.revision, 0);
  });

  testWidgets('with reduced motion the card is committed at once', (tester) async {
    await setUpPage();
    stage.perform(equation(region.objectId), animate: false);
    expect(stage.isAnimating, isFalse);
    await stage.settled;
    expect(aiStrokes(nb), isNotEmpty);
  });

  testWidgets('a dead or unknown region is never written in', (tester) async {
    await setUpPage();
    await nb.releaseExampleRegion(region.objectId);
    stage.perform(equation(region.objectId), animate: false);
    stage.perform(equation('rgn-nope'), animate: false);
    await stage.settled;
    expect(nb.revision, 0);
  });

  testWidgets('a card that does not fit is offered to the caption strip instead', (tester) async {
    nb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    final small = (await nb.allocateExampleRegion(minW: 60, minH: 30))!;
    stage = InkLessonStage(notebook: nb, newId: (p) => '$p-${++ids}', nowMs: () => now);
    stage.perform(equation(small.objectId), animate: false);
    await stage.settled;
    expect(nb.revision, 0);
    expect(stage.unplaced.value, '2y + 4 = 12');
  });

  testWidgets('marks are drawn on live targets and cleared by Stop', (tester) async {
    await setUpPage();
    stage.perform(StageAction(type: 'CIRCLE', seq: 1, durationMs: 900, targetId: region.objectId), animate: true);
    stage.perform(const StageAction(type: 'POINT', seq: 2, durationMs: 600, targetId: 'gone'), animate: true);
    expect(stage.marks.map((m) => m.type), ['CIRCLE']);
    stage.halt();
    expect(stage.marks, isEmpty);
  });

  testWidgets('the layer paints a moving pen without errors', (tester) async {
    await setUpPage();
    await tester.pumpWidget(SizedBox(width: 768, height: 1024, child: AiStageLayer(stage: stage)));
    stage.perform(equation(region.objectId), animate: true);
    stage.perform(StageAction(type: 'HIGHLIGHT', seq: 2, durationMs: 600, targetId: region.objectId), animate: true);
    for (var t = 0; t <= 2400; t += 300) {
      now = t;
      await tester.pump(const Duration(milliseconds: 300));
    }
    await stage.settled;
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(aiStrokes(nb), isNotEmpty);
    stage.dispose();
  });

  test('the lesson player plays the example envelope through the stage onto the page', () async {
    final pack = await loadRepoPack();
    nb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    region = (await nb.allocateExampleRegion(minW: 300, minH: 200))!;
    stage = InkLessonStage(notebook: nb, newId: (p) => '$p-${++ids}');
    final player = LessonPlayer(
      client: RemoteTutorClient(FakeServer(), sleep: (_) async {}),
      page: NotebookPage(nb),
      cards: PackCards(pack),
      stage: stage,
      reducedMotion: true,
    );
    final env = fixture('ok_example', packSha: pack.sha256, revision: nb.revision);
    for (final a in (env['actions']! as List).cast<Map<String, Object?>>()) {
      if (a.containsKey('region_id')) a['region_id'] = region.objectId;
    }
    final r = await player.play(env);
    expect(r, isA<Waiting>());
    await stage.settled;
    final ai = aiStrokes(nb);
    expect(ai, isNotEmpty);
    expect(nb.page.strokes.values.every((s) => s.layer == InkLayer.aiTeaching), isTrue);
    expectInside(ai, region.bounds);
    expect(player.caption.value, pack.render(pack.ref('example.step_subtract', {'b': 4})));
    expect(stage.lastAccessibilityText, contains('Left pan: 2y + 4'));
  });

  test('in-place balance_scale update erases old AI diagram strokes and keeps student ink + equation', () async {
    final localNb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    await localNb.apply(NotebookOp(
      opId: 'op-st-1',
      pageId: 'p1',
      seq: 1,
      author: InkAuthor.student,
      payload: AddStroke(Stroke(
        strokeId: 's-st-1',
        layer: InkLayer.studentInk,
        tool: 'stylus',
        brushVersion: 'pen-1',
        width: 2.5,
        color: '#1C1C1E',
        points: const [InkPoint(40, 40, 0), InkPoint(120, 44, 16)],
      )),
    ));
    final localRegion = (await localNb.allocateExampleRegion(minW: 360, minH: 260))!;
    var seq = 0;
    final localStage = InkLessonStage(notebook: localNb, newId: (p) => '$p-${++seq}');

    localStage.perform(
      StageAction(type: 'EQUATION', seq: 1, durationMs: 0, regionId: localRegion.objectId, text: '2y + 4 = 12'),
      animate: false,
    );
    await localStage.settled;
    final equationStrokeIds = aiStrokes(localNb).map((s) => s.strokeId).toSet();
    expect(equationStrokeIds, isNotEmpty);

    localStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 2,
        durationMs: 0,
        regionId: localRegion.objectId,
        template: 'balance_scale',
        text: 'Both pans hold the same amount.',
        params: const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'},
      ),
      animate: false,
    );
    await localStage.settled;
    final stage1Ids = aiStrokes(localNb).map((s) => s.strokeId).toSet().difference(equationStrokeIds);
    expect(stage1Ids, isNotEmpty);
    expect(localStage.unplaced.value, isNull);

    // Step 2: updates diagram in place without overflowing.
    localStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 3,
        durationMs: 0,
        regionId: localRegion.objectId,
        template: 'balance_scale',
        text: 'Taking 4 from both sides keeps the balance level: 2y = 8.',
        params: const {'a': 2, 'b': 4, 'd': 8, 'v': 'y'},
      ),
      animate: false,
    );
    await localStage.settled;
    expect(localStage.unplaced.value, isNull);
    final afterStep2 = aiStrokes(localNb).map((s) => s.strokeId).toSet();
    expect(afterStep2.containsAll(equationStrokeIds), isTrue);
    expect(afterStep2.intersection(stage1Ids), isEmpty);
    expect(localStage.lastAccessibilityText, contains('Left pan: 2y'));

    // Step 3: final balance updates in place again.
    localStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 4,
        durationMs: 0,
        regionId: localRegion.objectId,
        template: 'balance_scale',
        text: 'Dividing both sides by 2 leaves y = 4.',
        params: const {'a': 2, 's': 4, 'v': 'y'},
      ),
      animate: false,
    );
    await localStage.settled;
    expect(localStage.unplaced.value, isNull);
    final afterStep3 = aiStrokes(localNb).map((s) => s.strokeId).toSet();
    expect(afterStep3.containsAll(equationStrokeIds), isTrue);
    expect(localNb.page.strokes.values.any((s) => s.layer == InkLayer.studentInk), isTrue);
    expectInside(aiStrokes(localNb), localRegion.bounds);
    expect(localStage.lastAccessibilityText, contains('Left pan: y'));
    localStage.dispose();
  });

  test('SPEAK clears a prior unplaced caption so subsequent speech is never shadowed', () async {
    final localNb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    final localRegion = (await localNb.allocateExampleRegion(minW: 60, minH: 30))!;
    var seq = 0;
    final localStage = InkLessonStage(notebook: localNb, newId: (p) => '$p-${++seq}');

    localStage.perform(
      StageAction(type: 'EQUATION', seq: 1, durationMs: 0, regionId: localRegion.objectId, text: '12345678901234567890'),
      animate: false,
    );
    expect(localStage.unplaced.value, isNotNull);

    localStage.perform(
      const StageAction(type: 'SPEAK', seq: 3, durationMs: 0, text: 'Now look back at your own working.'),
      animate: false,
    );
    expect(localStage.unplaced.value, isNull);
    localStage.dispose();
  });

  test('reopening a page with existing AI ink in exampleRegion clears old AI ink and edits balance_scale in place',
      () async {
    final localNb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    await localNb.apply(NotebookOp(
      opId: 'op-st-1',
      pageId: 'p1',
      seq: 1,
      author: InkAuthor.student,
      payload: AddStroke(Stroke(
        strokeId: 's-st-1',
        layer: InkLayer.studentInk,
        tool: 'stylus',
        brushVersion: 'pen-1',
        width: 2.5,
        color: '#1C1C1E',
        points: const [InkPoint(40, 40, 0), InkPoint(120, 44, 16)],
      )),
    ));
    final localRegion = (await localNb.allocateExampleRegion(minW: 320, minH: 220))!;
    var seq = 0;

    // Prior session left an old equation + balance scale filling the region.
    final priorStage = InkLessonStage(notebook: localNb, newId: (p) => 'old-$p-${++seq}');
    priorStage.perform(
      StageAction(
        type: 'EQUATION',
        seq: 1,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        text: '5n + 3 = 18',
      ),
      animate: false,
    );
    priorStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 2,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: 'old',
        params: const {'a': 5, 'b': 3, 'c': 18, 'v': 'n'},
      ),
      animate: false,
    );
    await priorStage.settled;
    final oldAiIds = aiStrokes(localNb).map((s) => s.strokeId).toSet();
    expect(oldAiIds, isNotEmpty);
    priorStage.dispose();

    // Fresh stage (simulates app restart with empty _templateSlots).
    final stage2 = InkLessonStage(notebook: localNb, newId: (p) => 'new-$p-${++seq}');
    stage2.perform(
      StageAction(
        type: 'EQUATION',
        seq: 1,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        text: '2y + 4 = 12',
      ),
      animate: false,
    );
    stage2.perform(
      StageAction(
        type: 'DRAW',
        seq: 2,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: 'Both pans hold the same amount.',
        params: const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'},
      ),
      animate: false,
    );
    await stage2.settled;
    expect(stage2.unplaced.value, isNull);
    final afterStart = aiStrokes(localNb).map((s) => s.strokeId).toSet();
    expect(afterStart.intersection(oldAiIds), isEmpty);
    expect(afterStart, isNotEmpty);

    // Step 2 and Step 3 update the balance_scale in place.
    stage2.perform(
      StageAction(
        type: 'DRAW',
        seq: 3,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: '2y = 8',
        params: const {'a': 2, 'b': 4, 'd': 8, 'v': 'y'},
      ),
      animate: false,
    );
    await stage2.settled;
    expect(stage2.unplaced.value, isNull);
    expect(stage2.lastAccessibilityText, contains('Left pan: 2y'));

    stage2.perform(
      StageAction(
        type: 'DRAW',
        seq: 4,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: 'y = 4',
        params: const {'a': 2, 's': 4, 'v': 'y'},
      ),
      animate: false,
    );
    await stage2.settled;
    expect(stage2.unplaced.value, isNull);
    expect(stage2.lastAccessibilityText, contains('Left pan: y'));
    expect(localNb.page.strokes.values.any((s) => s.strokeId == 's-st-1'), isTrue);
    expectInside(aiStrokes(localNb), localRegion.bounds);
    stage2.dispose();
  });

  test('Rule C: DRAW on full region with stale AI ink clears stale ink on no_fit and draws cleanly', () async {
    final localNb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    final localRegion = (await localNb.allocateExampleRegion(minW: 320, minH: 220))!;
    var seq = 0;

    final priorStage = InkLessonStage(notebook: localNb, newId: (p) => 'old-$p-${++seq}');
    priorStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 1,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: 'old',
        params: const {'a': 5, 'b': 3, 'c': 18, 'v': 'n'},
      ),
      animate: false,
    );
    await priorStage.settled;
    final oldIds = aiStrokes(localNb).map((s) => s.strokeId).toSet();
    priorStage.dispose();

    final freshStage = InkLessonStage(notebook: localNb, newId: (p) => 'new-$p-${++seq}');
    freshStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 2,
        durationMs: 0,
        regionId: localRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: '2y = 8',
        params: const {'a': 2, 'b': 4, 'd': 8, 'v': 'y'},
      ),
      animate: false,
    );
    await freshStage.settled;
    expect(freshStage.unplaced.value, isNull);
    final liveIds = aiStrokes(localNb).map((s) => s.strokeId).toSet();
    expect(liveIds.intersection(oldIds), isEmpty);
    expect(liveIds, isNotEmpty);
    expect(freshStage.lastAccessibilityText, contains('Left pan: 2y'));
    freshStage.dispose();
  });

  test('AI equation and diagram scale and stroke width match the student handwriting size', () async {
    var seq = 0;

    // 1. Small student strokes (14 pt tall, 1.8 stroke width).
    final smallNb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    await smallNb.apply(NotebookOp(
      opId: 'st-1',
      pageId: 'p1',
      seq: 1,
      author: InkAuthor.student,
      payload: AddStroke(Stroke(
        strokeId: 's-small',
        layer: InkLayer.studentInk,
        tool: 'stylus',
        brushVersion: 'pen-1',
        width: 1.8,
        color: '#1C1C1E',
        points: const [InkPoint(40, 100, 0), InkPoint(52, 114, 16)],
      )),
    ));
    await smallNb.setQuestionRegion(const Bounds(30, 90, 200, 140));
    final smallRegion = (await smallNb.allocateExampleRegion(minW: 360, minH: 260))!;
    final smallStage = InkLessonStage(notebook: smallNb, newId: (p) => 'sm-$p-${++seq}');
    smallStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 1,
        durationMs: 0,
        regionId: smallRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: '2y + 4 = 12',
        params: const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'},
      ),
      animate: false,
    );
    await smallStage.settled;
    final smallAi = aiStrokes(smallNb);
    expect(smallAi, isNotEmpty);
    expect(smallAi.first.width, closeTo(1.8, 0.01));
    final smallHeight = smallAi.map((s) => s.bounds.y1).reduce((a, b) => a > b ? a : b) -
        smallAi.map((s) => s.bounds.y0).reduce((a, b) => a < b ? a : b);
    smallStage.dispose();

    // 2. Baseline with no student strokes uses full default size and AiPen.width.
    final defaultNb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    final defRegion = (await defaultNb.allocateExampleRegion(minW: 360, minH: 260))!;
    final defaultStage = InkLessonStage(notebook: defaultNb, newId: (p) => 'df-$p-${++seq}');
    defaultStage.perform(
      StageAction(
        type: 'DRAW',
        seq: 1,
        durationMs: 0,
        regionId: defRegion.objectId,
        placement: 'reserved_example',
        template: 'balance_scale',
        text: '2y + 4 = 12',
        params: const {'a': 2, 'b': 4, 'c': 12, 'v': 'y'},
      ),
      animate: false,
    );
    await defaultStage.settled;
    final defAi = aiStrokes(defaultNb);
    expect(defAi.first.width, 2.5);
    final defHeight = defAi.map((s) => s.bounds.y1).reduce((a, b) => a > b ? a : b) -
        defAi.map((s) => s.bounds.y0).reduce((a, b) => a < b ? a : b);
    expect(smallHeight, lessThan(defHeight));
    defaultStage.dispose();
  });
}
