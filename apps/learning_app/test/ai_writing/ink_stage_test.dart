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
    expect(player.caption.value, 'What can we do to both sides to remove plus 4?');
    expect(stage.lastAccessibilityText, contains('Left pan: 2y + 4'));
  });
}
