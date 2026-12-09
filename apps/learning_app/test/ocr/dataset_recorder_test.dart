import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/ocr/dataset_recorder.dart';
import 'package:learning_app/ocr/on_device_ocr.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:learning_app/tutor_session/tutor_session.dart';
import 'package:universal_ink/universal_ink.dart';

import '../lesson_player/lesson_player_test.dart' show fixture, loadRepoPack;
import '../tutor/fake_server.dart';

class _ScriptedRecognizer implements OnDeviceLineRecognizer {
  _ScriptedRecognizer(this.replies);
  final Map<int, String> replies;

  @override
  Future<String?> recognizeLine(
    Uint8List pngBytes, {
    required int variant,
    List<List<List<double>>>? strokes,
    double? lineHeight,
  }) async =>
      replies[variant];
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dataset_rec_');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('recorder is disabled by default and persists opt-in preference', () async {
    final dir = Directory('${tmp.path}/ds');
    final rec = HandwritingDatasetRecorder(dir);
    await rec.load();
    expect(rec.enabled, isFalse);
    expect(rec.sampleCount, 0);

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
        points: const [InkPoint(100, 120, 1000, pressure: 0.5), InkPoint(160, 125, 1020, pressure: 0.7)],
      )),
    ));
    final lineId = nb.lines.liveLines().single.objectId;

    expect(
      await rec.recordLine(
        notebook: nb,
        objectId: lineId,
        lineRole: 'question',
        groundTruth: '3x + 7 = 22',
        source: CaptureSource.ocrAgreed,
      ),
      isNull,
    );
    expect(File('${dir.path}/samples.jsonl').existsSync(), isFalse);

    await rec.setEnabled(true);
    final rec2 = HandwritingDatasetRecorder(dir);
    await rec2.load();
    expect(rec2.enabled, isTrue);
  });

  test('records normalized strokes, valid PNG crop, deduplication, supersede, and clearAll', () async {
    final dir = Directory('${tmp.path}/ds');
    final rec = HandwritingDatasetRecorder(
      dir,
      defaultEnabled: true,
      clock: () => DateTime.utc(2026, 12, 9, 12, 0, 0),
    );
    await rec.load();

    final nb = SemanticNotebook.memory(pageId: 'p1', width: 768, height: 1024);
    await nb.apply(NotebookOp(
      opId: 'op-st',
      pageId: 'p1',
      seq: 1,
      author: InkAuthor.student,
      payload: AddStroke(Stroke(
        strokeId: 's-st',
        layer: InkLayer.studentInk,
        tool: 'stylus',
        brushVersion: 'pen-1',
        width: 2.5,
        color: '#1C1C1E',
        points: const [InkPoint(100, 120, 1000, pressure: 0.4), InkPoint(180, 130, 1040, pressure: 0.8)],
      )),
    ));
    // Add AI stroke nearby to verify AI strokes are never recorded.
    await nb.apply(NotebookOp(
      opId: 'op-ai',
      pageId: 'p1',
      seq: 2,
      author: InkAuthor.ai,
      payload: AddStroke(Stroke(
        strokeId: 's-ai',
        layer: InkLayer.aiTeaching,
        tool: 'ai',
        brushVersion: 'ai-1',
        width: 2.0,
        color: '#4E5BA6',
        points: const [InkPoint(110, 122, 2000), InkPoint(170, 124, 2020)],
      )),
    ));
    final lineId = nb.lines.liveLines().single.objectId;

    final id1 = await rec.recordLine(
      notebook: nb,
      objectId: lineId,
      lineRole: 'question',
      groundTruth: '3x + 7 = 22',
      source: CaptureSource.clarifyConfirmed,
      ocrPass0: '3x + 1 = 22',
      ocrPass1: '3x + 7 = 22',
    );
    expect(id1, isNotNull);
    expect(rec.sampleCount, 1);

    // Duplicate (same objectId & groundTruth, not clarifyCorrected) is skipped.
    final idDup = await rec.recordLine(
      notebook: nb,
      objectId: lineId,
      lineRole: 'question',
      groundTruth: '3x + 7 = 22',
      source: CaptureSource.ocrAgreed,
    );
    expect(idDup, id1);
    expect(rec.sampleCount, 1);

    // Correction supersedes the earlier sample.
    final id2 = await rec.recordLine(
      notebook: nb,
      objectId: lineId,
      lineRole: 'question',
      groundTruth: '3x + 7 = 23',
      source: CaptureSource.clarifyCorrected,
      ocrPass0: '3x + 7 = 22',
      ocrPass1: '3x + 7 = 22',
    );
    expect(id2, isNotNull);
    expect(id2, isNot(id1));
    expect(rec.sampleCount, 2);

    final lines = File('${dir.path}/samples.jsonl').readAsLinesSync();
    expect(lines, hasLength(2));
    final first = jsonDecode(lines[0]) as Map<String, dynamic>;
    final second = jsonDecode(lines[1]) as Map<String, dynamic>;
    expect(first['source'], 'clarify_confirmed');
    expect(first['strokes'], hasLength(1)); // only student stroke, no AI stroke
    final pts = ((first['strokes'] as List).single as Map)['points'] as List;
    expect(pts[0], [0.0, 0.0, 0, 0.4]);
    expect(pts[1], [80.0, 10.0, 40, 0.8]);
    expect(second['supersedes_sample_id'], id1);
    expect(second['source'], 'clarify_corrected');

    final cropFile = File('${dir.path}/${first['crop_file']}');
    expect(cropFile.existsSync(), isTrue);
    final pngBytes = cropFile.readAsBytesSync();
    expect(pngBytes.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

    await rec.clearAll();
    expect(rec.sampleCount, 0);
    expect(File('${dir.path}/samples.jsonl').existsSync(), isFalse);
    expect(Directory('${dir.path}/crops').existsSync(), isFalse);
    expect(rec.enabled, isTrue);
  });

  test('TutorSession records agreed and clarify-confirmed lines when recorder is enabled', () async {
    final pack = await loadRepoPack();
    final c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    final server = FakeServer();
    final client = RemoteTutorClient(server, token: 'tok-1', sleep: (_) async {});
    server.client = client;
    server.script('/v1/sessions', [
      TransportResponse(200, {'session_id': 's-1', 'pack_sha256': pack.sha256}),
    ]);
    final rec = HandwritingDatasetRecorder(Directory('${tmp.path}/ds'), defaultEnabled: true);
    await rec.load();

    final tutor = TutorSession(
      controller: c,
      client: client,
      pack: pack,
      onDeviceReader: OnDeviceCropReader(_ScriptedRecognizer({0: '3x + 7 = 22', 1: '3x + 7 = 22'})),
      datasetRecorder: rec,
      sleep: (_) async {},
      authorize: (_) async {
        if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
      },
    )..player.reducedMotion = true;

    await c.commitStroke([const InkPoint(80, 100, 0), const InkPoint(220, 104, 16)], tool: 'stylus');
    await c.setQuestionRegion(const Region(60, 80, 260, 140));

    final env = fixture('ok_acknowledge', packSha: pack.sha256, revision: c.revision);
    server.script('/turn', [TransportResponse(200, {'envelope': env})]);
    await tutor.mark();

    expect(rec.sampleCount, 1);
    final saved = jsonDecode(File('${tmp.path}/ds/samples.jsonl').readAsLinesSync().single) as Map<String, dynamic>;
    expect(saved['source'], 'ocr_agreed');
    expect(saved['ground_truth'], '3x + 7 = 22');
    expect(saved['ocr_pass0'], '3x + 7 = 22');
    expect(saved['ocr_pass1'], '3x + 7 = 22');
    tutor.dispose();
    await c.close();
  });
}
