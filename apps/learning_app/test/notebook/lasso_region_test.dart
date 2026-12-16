import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/clipboard.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:learning_app/notebook/text_layer.dart';
import 'package:universal_ink/universal_ink.dart';

import 'pictures.dart';
import 'settle.dart';

List<InkPoint> hLine(double x0, double x1, double y) => [
      for (var x = x0; x <= x1; x += 10) InkPoint(x, y, ((x - x0) * 2).round(), pressure: 0.5),
    ];

void main() {
  late Directory tmp;
  late NotebookController c;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('region');
    c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    c.clipboard = NotebookClipboard();
  });
  tearDown(() async {
    await c.close();
    tmp.deleteSync(recursive: true);
  });

  /// Ink at y 150, a note at (100, 200) and a photo at (100, 300).
  Future<void> fill() async {
    await c.commitStroke(hLine(100, 200, 150), tool: 'stylus');
    await c.putText(const TextBox(id: 't1', at: Offset(100, 200), text: 'x = 4'));
    await c.insertPhoto(await picture(100, 50), area: const Rect.fromLTWH(100, 300, 100, 50));
    c.setTool(Tool.lasso);
  }

  group('a selection of ink, notes and photos', () {
    test('moves together, and one Undo and one Redo take it all', () async {
      await fill();
      final photo = c.photos.photos.single;
      c.select(c.page.strokes.keys.toSet(), texts: {'t1'}, photoIds: {photo.id});
      expect(c.selectionHasItems, isTrue);
      expect(c.selectionBounds!.bottom, greaterThanOrEqualTo(photo.frame.bottom));

      await c.moveSelection(const Offset(0, 100));
      expect(c.page.strokes.values.single.points.first.y, 250);
      expect(c.text.boxes.single.at, const Offset(100, 300));
      expect(c.photos.photos.single.frame.top, photo.frame.top + 100);

      await c.undo();
      expect(c.page.strokes.values.single.points.first.y, 150);
      expect(c.text.boxes.single.at, const Offset(100, 200));
      expect(c.photos.photos.single.frame, photo.frame);
      expect(c.canUndo, isTrue, reason: 'the photo and note being added are earlier steps');

      await c.redo();
      expect(c.page.strokes.values.single.points.first.y, 250);
      expect(c.text.boxes.single.at, const Offset(100, 300));
      expect(c.photos.photos.single.frame.top, photo.frame.top + 100);
    });

    test('deletes together as one Undo', () async {
      await fill();
      c.select(c.page.strokes.keys.toSet(), texts: {'t1'}, photoIds: {c.photos.photos.single.id});
      await c.deleteSelection();
      expect(c.page.strokes, isEmpty);
      expect(c.text.boxes, isEmpty);
      expect(c.photos.photos, isEmpty);
      await c.undo();
      expect(c.page.strokes, hasLength(1));
      expect(c.text.boxes, hasLength(1));
      expect(c.photos.photos, hasLength(1));
    });

    test('copies and pastes together, and the paste is picked', () async {
      await fill();
      c.select(c.page.strokes.keys.toSet(), texts: {'t1'}, photoIds: {c.photos.photos.single.id});
      expect(await c.copySelection(), isTrue);
      await c.paste(const Offset(400, 700));
      expect(c.page.strokes, hasLength(2));
      expect(c.text.boxes, hasLength(2));
      expect(c.photos.photos, hasLength(2));
      expect(c.selection, hasLength(1));
      expect(c.selectedTexts.single.text, 'x = 4');
      expect(c.selectedPhotos, hasLength(1));
      await c.undo();
      expect(c.page.strokes, hasLength(1));
      expect(c.text.boxes, hasLength(1));
      expect(c.photos.photos, hasLength(1));
    });
  });

  testWidgets('the loop stays as the selected region; it takes the note inside, and a touch anywhere in it moves it',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.runAsync(() async {
      await c.commitStroke(hLine(100, 200, 150), tool: 'stylus');
      await c.putText(const TextBox(id: 't1', at: Offset(120, 200), text: 'x = 4', width: 120));
    });
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    c.setTool(Tool.lasso);
    await tester.pump();

    final area = tester.getRect(find.byType(ClipRect).last);
    final t = PageTransform.fit(area.size);
    Offset screen(double x, double y) => area.topLeft + t.toScreen(x, y);

    // A big loop: well beyond the ink and the note on the right.
    final loop = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 70);
    await loop.down(screen(80, 120));
    for (final p in const [Offset(400, 120), Offset(400, 260), Offset(80, 260), Offset(80, 121)]) {
      await loop.moveTo(screen(p.dx, p.dy));
    }
    await loop.up();
    await tester.pump();
    expect(c.selection, hasLength(1));
    expect(c.selectedTexts.single.id, 't1');

    // (380, 240) is inside the loop but outside the box around the ink and the note.
    final drag = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 71);
    await drag.down(screen(380, 240));
    await drag.moveTo(screen(380, 340));
    await tester.pump();
    await liftAndSettle(tester, drag.up, () => c.text.boxes.single.at.dy > 250, c: c);
    expect(c.page.strokes.values.single.points.first.y, closeTo(250, 0.5));
    expect(c.text.boxes.single.at.dy, closeTo(300, 0.5));
    expect(c.selection, hasLength(1), reason: 'still picked after the move');
  });

  test('a locked photo stays out of the lasso loop, keeps its lock on reopen, and Undo unlocks it', () async {
    await fill();
    final photo = c.photos.photos.single;
    c.selectPhoto(photo.id);
    await c.setPhotoLocked(true);
    expect(c.photos.photos.single.locked, isTrue);
    expect(c.photos.photos.single.frame, photo.frame);

    final again = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    expect(again.photos.photos.single.locked, isTrue, reason: 'saved with the page');
    await again.close();

    await c.undo();
    expect(c.photos.photos.single.locked, isFalse);
  });

  testWidgets('a loop around a locked photo takes only the ink', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 1366));
    await tester.runAsync(() async {
      await c.commitStroke(hLine(100, 200, 150), tool: 'stylus');
      await c.insertPhoto(await picture(100, 50), area: const Rect.fromLTWH(100, 180, 100, 50));
      await c.setPhotoLocked(true);
    });
    await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
    c.setTool(Tool.lasso);
    c.clearSelection();
    await tester.pump();
    final area = tester.getRect(find.byType(ClipRect).last);
    final t = PageTransform.fit(area.size);
    Offset screen(double x, double y) => area.topLeft + t.toScreen(x, y);
    final loop = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 72);
    await loop.down(screen(60, 120));
    for (final p in const [Offset(400, 120), Offset(400, 300), Offset(60, 300), Offset(60, 121)]) {
      await loop.moveTo(screen(p.dx, p.dy));
    }
    await loop.up();
    await tester.pump();
    expect(c.selection, hasLength(1));
    expect(c.selectedPhotos, isEmpty, reason: 'the locked photo stays put');
  });
}
