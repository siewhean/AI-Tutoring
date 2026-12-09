import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('nb'));
  tearDown(() => tmp.deleteSync(recursive: true));

  List<InkPoint> line(double y) => [InkPoint(80, y, 0, pressure: 0.5), InkPoint(120, y + 12, 16, pressure: 0.6)];

  test('strokes, erase, undo and redo each raise the revision and survive reopening', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final c = await NotebookController.open(f);
    await c.commitStroke(line(100), tool: 'stylus');
    await c.commitStroke(line(160), tool: 'stylus');
    expect(c.revision, 2);
    expect(c.lines.liveLines(), hasLength(2));

    final first = c.page.strokes.keys.first;
    await c.eraseStrokes({first});
    expect(c.revision, 3);
    await c.undo(); // brings the erased stroke back as revision 4, never back to 2
    expect(c.revision, 4);
    expect(c.page.strokes, contains(first));
    await c.redo();
    expect(c.revision, 5);
    await c.close();

    final again = await NotebookController.open(f);
    expect(again.revision, 5);
    expect(again.page.strokes, hasLength(1));
    await again.close();
  });

  test('a stroke that slides off the page is clamped, not refused', () async {
    final c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    await c.commitStroke(const [InkPoint(700, 100, 0), InkPoint(900, 1200, 16)], tool: 'stylus');
    final s = c.page.strokes.values.single;
    expect(s.points.last.x, 768);
    expect(s.points.last.y, 1024);
    await c.close();
  });

  test('the eraser hit test only finds student strokes near the point', () async {
    final c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    await c.commitStroke(line(100), tool: 'stylus');
    expect(c.hitTest(80, 100), hasLength(1));
    expect(c.hitTest(300, 300), isEmpty);
    await c.close();
  });

  test('choosing a question region keeps line IDs, raises the cancel epoch and filters the Mark lines', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final c = await NotebookController.open(f);
    await c.commitStroke(line(100), tool: 'stylus');
    await c.commitStroke(line(300), tool: 'stylus');
    final ids = [for (final o in c.lines.objects.values) o.objectId];
    final rev = c.revision;
    final epoch = c.cancelEpoch;

    await c.setQuestionRegion(const Region(0, 0, 768, 200));
    expect(c.cancelEpoch, epoch + 1);
    expect(c.revision, rev);
    expect([for (final o in c.lines.objects.values) o.objectId], ids);
    expect(c.lines.liveLines(), hasLength(2));
    expect(c.markLines(), hasLength(1));
    final firstRegion = c.notebook.questionRegion!.objectId;

    await c.setQuestionRegion(null);
    expect(c.cancelEpoch, epoch + 2);
    expect(c.markLines(), hasLength(2));
    await c.close();

    final again = await NotebookController.open(f);
    await again.setQuestionRegion(const Region(0, 0, 768, 1024));
    expect(again.notebook.questionRegion!.objectId, isNot(firstRegion));
    expect(again.markLines(), hasLength(2));
    await again.close();
  });

  test('a page with a rule breaking stored op still opens', () async {
    final f = File('${tmp.path}/p1.jsonl');
    final c = await NotebookController.open(f);
    await c.commitStroke(line(100), tool: 'stylus');
    await c.close();
    final first = f.readAsLinesSync().single;
    f.writeAsStringSync('$first\n', mode: FileMode.append); // the same op again: seq and IDs repeat
    final again = await NotebookController.open(f);
    expect(again.revision, 1);
    expect(again.quarantinedOps, 1);
    await again.commitStroke(line(200), tool: 'stylus');
    expect(again.revision, 2);
    await again.close();
  });

  test('toggleTutorInk toggles visibility without changing revision or student strokes', () async {
    final c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    await c.commitStroke(line(100), tool: 'stylus');
    final rev = c.revision;
    final strokes = Map.of(c.page.strokes);
    expect(c.showTutorInk, isTrue);

    c.toggleTutorInk();
    expect(c.showTutorInk, isFalse);
    expect(c.revision, rev);
    expect(c.page.strokes.keys, strokes.keys);

    c.toggleTutorInk();
    expect(c.showTutorInk, isTrue);
    await c.close();
  });
}
