import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:learning_app/notebook/text_boxes.dart';
import 'package:learning_app/notebook/text_layer.dart';
import 'package:universal_ink/universal_ink.dart';

import 'settle.dart';

void main() {
  late Directory tmp;
  late NotebookController c;
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('text');
    c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
  });
  tearDown(() async {
    await c.close();
    tmp.deleteSync(recursive: true);
  });

  const note = TextBox(id: 't1', at: Offset(100, 200), text: 'x = 5');

  test('notes are saved beside the page and come back on reopen; an emptied note goes', () async {
    await c.putText(note);
    await c.putText(note.copyWith(text: 'x = 5, so 3x = 15'));
    await c.close();
    c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    expect(c.text.boxes.single.text, 'x = 5, so 3x = 15');
    await c.putText(c.text.boxes.single.copyWith(text: '  '));
    expect(c.text.boxes, isEmpty);
  });

  test('Undo and Redo take back ink and typing in the order they happened', () async {
    await c.commitStroke(const [InkPoint(100, 100, 0), InkPoint(200, 100, 16)], tool: 'stylus');
    await c.putText(note);
    await c.commitStroke(const [InkPoint(100, 400, 0), InkPoint(200, 400, 16)], tool: 'stylus');
    expect(c.undoNote, 'Undo Drawing');
    await c.undo();
    expect(c.page.strokes, hasLength(1));
    expect(c.undoNote, 'Undo Typing');
    await c.undo();
    expect(c.text.boxes, isEmpty);
    expect(c.page.strokes, hasLength(1), reason: 'the first stroke is still there');
    expect(c.redoNote, 'Redo Typing');
    await c.redo();
    expect(c.text.boxes.single.text, 'x = 5');
    expect(c.redoNote, 'Redo Drawing');
    await c.redo();
    expect(c.page.strokes, hasLength(2));
    expect(c.canRedo, isFalse);
  });

  test('typing after an Undo ends what Redo could bring back', () async {
    await c.commitStroke(const [InkPoint(100, 100, 0), InkPoint(200, 100, 16)], tool: 'stylus');
    await c.undo();
    expect(c.canRedo, isTrue);
    await c.putText(note);
    expect(c.canRedo, isFalse);
  });

  test('a note is hit anywhere inside its lines', () {
    final r = TextBoxes.rectOf(note);
    expect(r.topLeft, const Offset(100, 200));
    expect(r.height, closeTo(TextBox.defaultSize * TextBoxes.lineHeight, 0.5));
    expect(TextBoxes.hit([note], const Offset(150, 210))?.id, 't1');
    expect(TextBoxes.hit([note], const Offset(150, 300)), isNull);
  });

  group('on the page', () {
    Future<(Rect, PageTransform)> open(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      await tester.tap(find.bySemanticsLabel('Text'));
      await tester.pump();
      expect(c.tool, Tool.text);
      final area = tester.getRect(find.byType(ClipRect).last);
      return (area, PageTransform.fit(area.size));
    }

    testWidgets('tap with the Pencil, type, and switch tools: the note stays on the page', (tester) async {
      final (area, t) = await open(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 60);
      await g.down(area.topLeft + t.toScreen(120, 300));
      await g.up();
      await tester.pump();
      expect(find.byType(CupertinoTextField), findsOneWidget);
      await tester.enterText(find.byType(CupertinoTextField), 'Subtract 7 from both sides');
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.bySemanticsLabel(RegExp('^Pen')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump();
      expect(find.byType(CupertinoTextField), findsNothing);
      expect(c.text.boxes.single.text, 'Subtract 7 from both sides');
      expect(find.text('Subtract 7 from both sides'), findsOneWidget);
    });

    testWidgets('a tap opens the keyboard; a tap away closes the note and starts nothing', (tester) async {
      final (area, t) = await open(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 62);
      await g.down(area.topLeft + t.toScreen(120, 300));
      await g.up();
      await tester.pump();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue, reason: 'the keyboard is up without a second tap');
      await tester.enterText(find.byType(CupertinoTextField), 'x = 4');
      await tester.pump();

      await tester.runAsync(() async {
        final away = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 63);
        await away.down(area.topLeft + t.toScreen(400, 700));
        await away.up();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump();
      expect(find.byType(CupertinoTextField), findsNothing, reason: 'the tap away only closed the note');
      expect(tester.testTextInput.isVisible, isFalse);
      expect(c.text.boxes.single.text, 'x = 4');
    });

    testWidgets('with the text tool, the Pencil drags a note to move it', (tester) async {
      await tester.runAsync(() => c.putText(note));
      final (area, t) = await open(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 61);
      await g.down(area.topLeft + t.toScreen(110, 210));
      await g.moveTo(area.topLeft + t.toScreen(160, 260));
      await g.moveTo(area.topLeft + t.toScreen(210, 310));
      await tester.pump();
      await liftAndSettle(tester, g.up, () => c.text.boxes.single.at != note.at, c: c);
      expect(c.text.boxes.single.at.dx, closeTo(200, 0.5));
      expect(c.text.boxes.single.at.dy, closeTo(300, 0.5));
      expect(find.byType(CupertinoTextField), findsNothing, reason: 'a drag never opens the keyboard');
    });
  });
}
