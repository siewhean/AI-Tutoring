import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/lesson_player/lesson_player.dart';
import 'package:learning_app/lesson_player/notebook_page.dart';
import 'package:learning_app/lesson_player/tutor_speech.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:universal_ink/universal_ink.dart';

import '../tutor/fake_server.dart';
import 'lesson_player_test.dart' show fixture, loadRepoPack;

class _NoopStage implements LessonStage {
  @override
  void perform(StageAction action, {required bool animate}) {}

  @override
  void halt() {}
}

class _FakeSpeaker implements TutorSpeaker {
  final List<String> spoken = [];
  int stopCalls = 0;

  @override
  void speak(String text) => spoken.add(text);

  @override
  void stop() => stopCalls++;
}

void main() {
  test('LessonPlayer speaks SPEAK/ASK captions, stops on halt, and respects speechEnabled', () async {
    final pack = await loadRepoPack();
    final nb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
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
        points: const [InkPoint(60, 60, 0), InkPoint(120, 64, 16)],
      )),
    ));
    await nb.setQuestionRegion(const Bounds(40, 40, 200, 100));
    final speaker = _FakeSpeaker();
    final player = LessonPlayer(
      client: RemoteTutorClient(FakeServer(), sleep: (_) async {}),
      page: NotebookPage(nb),
      cards: PackCards(pack),
      stage: _NoopStage(),
      speaker: speaker,
      reducedMotion: true,
      sleep: (_) async {},
    );

    final env = fixture('ok_acknowledge', packSha: pack.sha256, revision: nb.revision);
    final actions = (env['actions']! as List).cast<Map<String, Object?>>();
    actions.removeWhere((a) => a.containsKey('target_id'));
    for (var i = 0; i < actions.length; i++) {
      actions[i]['seq'] = i + 1;
    }
    expect(await player.play(env), isA<Played>());
    expect(speaker.spoken, isNotEmpty);

    // Muting suppresses speech while keeping captions intact.
    speaker.spoken.clear();
    player.speechEnabled = false;
    await player.play(env);
    expect(speaker.spoken, isEmpty);
    expect(player.caption.value, isNotNull);

    // Stop halts speech immediately.
    player.stop();
    expect(speaker.stopCalls, greaterThanOrEqualTo(1));
    player.dispose();
  });
}
