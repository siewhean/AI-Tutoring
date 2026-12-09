import 'dart:io';
import 'dart:typed_data';

import 'package:education_protocol/education_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/ocr/on_device_ocr.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:learning_app/tutor_session/tutor_session.dart';
import 'package:universal_ink/universal_ink.dart';

import '../lesson_player/lesson_player_test.dart' show fixture, loadRepoPack;
import '../tutor/fake_server.dart';

class _FakeRecognizer implements OnDeviceLineRecognizer {
  _FakeRecognizer(this.responder);

  final String? Function(int callIndex, Uint8List pngBytes, int variant) responder;
  final List<(int variant, int bytesLen)> calls = [];
  final List<(List<List<List<double>>>? strokes, double? lineHeight)> strokeCalls = [];

  @override
  Future<String?> recognizeLine(
    Uint8List pngBytes, {
    required int variant,
    List<List<List<double>>>? strokes,
    double? lineHeight,
  }) async {
    final idx = calls.length;
    calls.add((variant, pngBytes.length));
    strokeCalls.add((strokes, lineHeight));
    return responder(idx, pngBytes, variant);
  }
}

void main() {
  group('normalizeMathOcr and isPlausibleEquation', () {
    test('normalises Unicode math operators, case, and whitespace', () {
      expect(normalizeMathOcr('  3X \u2212 7 \uFF1D 22  '), '3x - 7 = 22');
      expect(normalizeMathOcr('2\uFF08x \uFF0B 1\uFF09 = 10'), '2(x + 1) = 10');
      expect(normalizeMathOcr('3\u00D7 + 7 = 22'), '3x + 7 = 22');
      expect(isPlausibleEquation('3x - 7 = 22'), isTrue);
      expect(isPlausibleEquation('2(x + 1) = 10'), isTrue);
    });

    test('rejects non-equations and unbalanced brackets', () {
      expect(isPlausibleEquation('hello world'), isFalse);
      expect(isPlausibleEquation('3x + 7'), isFalse);
      expect(isPlausibleEquation('2(x + 1 = 10'), isFalse);
      expect(isPlausibleEquation('x = '), isFalse);
      expect(isPlausibleEquation('= 5'), isFalse);
    });
  });

  group('OnDeviceCropReader', () {
    late Directory tmp;
    late NotebookController c;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('ocr');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
      await c.commitStroke(const [InkPoint(80, 100, 0), InkPoint(200, 104, 16)], tool: 'stylus');
      await c.commitStroke(const [InkPoint(80, 160, 0), InkPoint(200, 164, 16)], tool: 'stylus');
      await c.setQuestionRegion(const Region(60, 70, 300, 200));
    });

    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    test('agrees when both variants match and skips alreadyConfirmed lines', () async {
      final rec = _FakeRecognizer((_, __, variant) => variant == 0 ? '3X \u2212 7 = 22' : '3x - 7 = 22');
      final reader = OnDeviceCropReader(rec);
      final plan = c.notebook.planCrop(questionRegionId: c.notebook.questionRegion!.objectId);

      final res = await reader.readLines(c.notebook, plan, alreadyConfirmed: {'L1'});
      expect(res, isA<OnDeviceAgreed>());
      final readings = (res as OnDeviceAgreed).readings;
      expect(readings, {'L2': '3x - 7 = 22'});
      expect(rec.calls, hasLength(2));
      expect(rec.calls[0].$1, 0);
      expect(rec.calls[1].$1, 1);
      // Distinct scale/padding produces distinct PNG payloads for pass 0 vs pass 1.
      expect(rec.calls[0].$2, isNot(rec.calls[1].$2));
    });

    test('L1 disagreement offers candidates; L2+ disagreement keeps candidates empty (D01)', () async {
      final rec = _FakeRecognizer((idx, __, variant) {
        if (idx < 2) return variant == 0 ? '3x + 7 = 22' : '3x + 1 = 22';
        return variant == 0 ? 'x = 5' : 'x = 6';
      });
      final reader = OnDeviceCropReader(rec);
      final plan = c.notebook.planCrop(questionRegionId: c.notebook.questionRegion!.objectId);

      final res = await reader.readLines(c.notebook, plan);
      expect(res, isA<OnDeviceNeedsClarify>());
      final lines = (res as OnDeviceNeedsClarify).lines;
      expect(lines, hasLength(2));
      expect(lines[0].label, 'L1');
      expect(lines[0].candidates, ['3x + 7 = 22', '3x + 1 = 22']);
      expect(lines[1].label, 'L2');
      expect(lines[1].candidates, isEmpty);
    });

    test('returns OnDeviceUnavailable when native plugin returns null', () async {
      final rec = _FakeRecognizer((_, __, ___) => null);
      final reader = OnDeviceCropReader(rec);
      final plan = c.notebook.planCrop(questionRegionId: c.notebook.questionRegion!.objectId);

      final res = await reader.readLines(c.notebook, plan);
      expect(res, isA<OnDeviceUnavailable>());
    });

    test('forwards normalized student strokes and lineHeight for CoreML pass 0', () async {
      final rec = _FakeRecognizer((_, __, ___) => '3x + 7 = 22');
      final reader = OnDeviceCropReader(rec);
      final plan = c.notebook.planCrop(questionRegionId: c.notebook.questionRegion!.objectId);

      await reader.readLines(c.notebook, plan);
      expect(rec.strokeCalls, isNotEmpty);
      final (strokes, lineHeight) = rec.strokeCalls.first;
      expect(strokes, isNotNull);
      expect(strokes!, isNotEmpty);
      expect(lineHeight, greaterThan(0));
      // Normalized relative to line bounds origin (x0, y0)
      expect(strokes.first.first.every((v) => v >= 0), isTrue);
    });
  });

  group('TutorSession with OnDeviceCropReader', () {
    late Directory tmp;
    late ContentPack pack;
    late NotebookController c;
    late FakeServer server;
    late RemoteTutorClient client;

    setUpAll(() async => pack = await loadRepoPack());

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('tutor_ocr');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
      await c.commitStroke(const [InkPoint(80, 100, 0), InkPoint(200, 104, 16)], tool: 'stylus');
      await c.commitStroke(const [InkPoint(80, 160, 0), InkPoint(200, 164, 16)], tool: 'stylus');
      await c.setQuestionRegion(const Region(60, 70, 300, 200));

      server = FakeServer();
      client = RemoteTutorClient(server, token: 'tok-1', sleep: (_) async {});
      server.client = client;
      server.script('/v1/sessions', [
        TransportResponse(200, {'session_id': 's-1', 'pack_sha256': pack.sha256}),
      ]);
    });

    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    void answerNextWithAck() {
      server.onCall = (call) {
        if (!call.path.endsWith('/turn')) return;
        final req = call.request;
        final labels = ((req['crop']! as Map)['labels'] as Map).cast<String, String>();
        final env = fixture('ok_acknowledge',
            packSha: pack.sha256, epoch: req['cancel_epoch']! as int, revision: req['page_revision']! as int);
        env['session_id'] = 's-1';
        for (final a in (env['actions']! as List).cast<Map<String, Object?>>()) {
          if (a.containsKey('target_id')) {
            a['target_id'] = switch (a['target_id']) { 'line-a' => labels['L1'], 'line-b' => labels['L2'], final v => v };
          }
        }
        server.script('/turn', [TransportResponse(200, {'envelope': env})]);
        server.onCall = null;
      };
    }

    test('agreed on-device readings send confirmed_text and confirmed_lines with no PNG', () async {
      final rec = _FakeRecognizer((idx, __, ___) => idx < 2 ? '3x + 7 = 22' : '3x = 15');
      final tutor = TutorSession(
        controller: c,
        client: client,
        pack: pack,
        onDeviceReader: OnDeviceCropReader(rec),
        sleep: (_) async {},
        authorize: (_) async {
          if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
        },
      )..player.reducedMotion = true;

      answerNextWithAck();
      await tutor.mark();
      await c.stage.settled;

      final call = server.to('/turn').single;
      expect(call.body['image_base64'], isNull);
      expect((call.request['question'] as Map)['confirmed_text'], '3x + 7 = 22');
      expect(call.request['confirmed_lines'], {'L2': '3x = 15'});
      tutor.dispose();
    });

    test('L2 disagreement opens ClarifySheet locally without calling server', () async {
      final rec = _FakeRecognizer((idx, __, variant) {
        if (idx < 2 || idx >= 4) return '3x + 7 = 22';
        return variant == 0 ? '3x = 15' : '3x = 16';
      });
      final tutor = TutorSession(
        controller: c,
        client: client,
        pack: pack,
        onDeviceReader: OnDeviceCropReader(rec),
        sleep: (_) async {},
        authorize: (_) async {
          if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
        },
      )..player.reducedMotion = true;

      await tutor.mark();
      expect(server.to('/turn'), isEmpty);
      expect(tutor.clarify, isNotNull);
      expect(tutor.clarify!.entries.single.label, 'L2');
      expect(tutor.clarify!.entries.single.typing, isTrue);

      answerNextWithAck();
      await tutor.sendClarify({'L2': '3x = 15'});
      await c.stage.settled;

      final call = server.to('/turn').single;
      expect(call.body['image_base64'], isNull);
      expect((call.request['question'] as Map)['confirmed_text'], '3x + 7 = 22');
      expect(call.request['confirmed_lines'], {'L2': '3x = 15'});
      tutor.dispose();
    });

    test('falls back to uploading PNG when native recognizer is unavailable', () async {
      final rec = _FakeRecognizer((_, __, ___) => null);
      final tutor = TutorSession(
        controller: c,
        client: client,
        pack: pack,
        onDeviceReader: OnDeviceCropReader(rec),
        sleep: (_) async {},
        authorize: (_) async {
          if (client.sessionId == null) await client.startSession(pageId: 'p1', packSha256: pack.sha256);
        },
      )..player.reducedMotion = true;

      answerNextWithAck();
      await tutor.mark();
      await c.stage.settled;

      expect(server.to('/turn').single.body['image_base64'], isA<String>());
      tutor.dispose();
    });
  });
}
