import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('device_stress_qa'));
  tearDown(() => tmp.deleteSync(recursive: true));

  List<InkPoint> strokePoints(int row, int col) {
    final y = 60.0 + row * 45.0;
    final x0 = 40.0 + (col % 10) * 65.0;
    return [
      InkPoint(x0, y, col * 20, pressure: 0.45),
      InkPoint(x0 + 15, y + 6, col * 20 + 4, pressure: 0.55),
      InkPoint(x0 + 30, y + 2, col * 20 + 8, pressure: 0.60),
      InkPoint(x0 + 45, y + 8, col * 20 + 12, pressure: 0.50),
    ];
  }

  test('1,000-stroke persistence, reload replay, 20-line grouping, and CropRenderer PNG', () async {
    final pageFile = File('${tmp.path}/p1.jsonl');
    final c = await NotebookController.open(pageFile, pageId: 'p1');

    // 20 horizontal lines x 50 strokes = 1,000 multi-point student strokes.
    for (var row = 0; row < 20; row++) {
      for (var col = 0; col < 50; col++) {
        await c.commitStroke(strokePoints(row, col), tool: 'stylus');
      }
    }
    await c.setQuestionRegion(const Region(0, 0, 768, 1024));
    expect(c.revision, 1000);
    expect(c.page.strokes, hasLength(1000));
    expect(c.lines.liveLines(), hasLength(20));

    final regionId = c.notebook.questionRegion!.objectId;
    await c.close();
    c.dispose();

    final sw = Stopwatch()..start();
    final reopened = await NotebookController.open(pageFile, pageId: 'p1');
    sw.stop();

    expect(reopened.revision, 1000);
    expect(reopened.page.strokes, hasLength(1000));
    expect(reopened.lines.liveLines(), hasLength(20));
    expect(reopened.notebook.questionRegion?.objectId, regionId);
    expect(sw.elapsedMilliseconds, lessThan(5000),
        reason: '1,000-stroke replay took ${sw.elapsedMilliseconds}ms');

    final plan = reopened.notebook.planCrop(questionRegionId: regionId);
    expect(plan.labels, hasLength(20));
    final png = await CropRenderer(reopened.notebook).renderPng(plan, marginLabels: true);
    expect(png.length, greaterThan(100));
    expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]); // PNG magic header

    await reopened.close();
    reopened.dispose();
  });

  test('multi-page logs and regions stay isolated across pages', () async {
    final p1 = await NotebookController.open(File('${tmp.path}/p1.jsonl'), pageId: 'p1');
    final p2 = await NotebookController.open(File('${tmp.path}/p2.jsonl'), pageId: 'p2');

    await p1.commitStroke(strokePoints(0, 0), tool: 'stylus');
    await p1.commitStroke(strokePoints(1, 0), tool: 'stylus');
    await p2.commitStroke(strokePoints(0, 0), tool: 'stylus');
    await p1.setQuestionRegion(const Region(0, 0, 400, 300));

    expect(p1.revision, 2);
    expect(p2.revision, 1);
    expect(p1.notebook.questionRegion, isNotNull);
    expect(p2.notebook.questionRegion, isNull);

    await p1.close();
    await p2.close();
    p1.dispose();
    p2.dispose();
  });

  test('torn trailing line and rule-breaking op recover via quarantine without data loss', () async {
    final pageFile = File('${tmp.path}/p1.jsonl');
    final c = await NotebookController.open(pageFile, pageId: 'p1');
    await c.commitStroke(strokePoints(0, 0), tool: 'stylus');
    await c.commitStroke(strokePoints(1, 0), tool: 'stylus');
    await c.close();
    c.dispose();

    final lines = pageFile.readAsLinesSync();
    expect(lines, hasLength(2));

    // 1. Torn trailing JSON fragment on a clean log is truncated and reported.
    pageFile.writeAsStringSync('{"op":"stroke","seq":', mode: FileMode.append);
    final tornRecovered = await NotebookController.open(pageFile, pageId: 'p1');
    expect(tornRecovered.revision, 2);
    expect(tornRecovered.page.strokes, hasLength(2));
    expect(tornRecovered.recoveredTornBytes, greaterThan(0));
    await tornRecovered.close();
    tornRecovered.dispose();

    // 2. A rule-breaking op (duplicate seq) quarantines from that op onward without losing prior strokes.
    pageFile.writeAsStringSync('${lines.first}\n', mode: FileMode.append);
    final recovered = await NotebookController.open(pageFile, pageId: 'p1');
    expect(recovered.revision, 2);
    expect(recovered.page.strokes, hasLength(2));
    expect(recovered.quarantinedOps, greaterThanOrEqualTo(1));
    expect(File('${tmp.path}/p1.quarantine.jsonl').existsSync(), isTrue);

    await recovered.commitStroke(strokePoints(2, 0), tool: 'stylus');
    expect(recovered.revision, 3);
    expect(recovered.page.strokes, hasLength(3));

    await recovered.close();
    recovered.dispose();
  });
}
