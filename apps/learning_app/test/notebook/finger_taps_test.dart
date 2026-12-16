import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/finger_taps.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:universal_ink/universal_ink.dart';
import 'settle.dart';

Duration ms(int v) => Duration(milliseconds: v);

void main() {
  group('FingerTapDetector', () {
    FingerTap? tap(List<int> pointers, {int landGap = 10, int hold = 80, Offset drift = Offset.zero}) {
      final d = FingerTapDetector();
      var t = 0;
      for (final p in pointers) {
        d.down(p, Offset(p * 40.0, 100), ms(t));
        t += landGap;
      }
      for (final p in pointers) {
        d.move(p, Offset(p * 40.0, 100) + drift);
      }
      FingerTap? result;
      for (final p in pointers) {
        result = d.up(p, ms(hold)) ?? result;
      }
      return result;
    }

    test('two fingers tap to undo, three to redo', () {
      expect(tap([1, 2]), FingerTap.undo);
      expect(tap([1, 2, 3]), FingerTap.redo);
    });

    test('one finger, or four, is not a tap', () {
      expect(tap([1]), isNull);
      expect(tap([1, 2, 3, 4]), isNull);
    });

    test('a scroll, a slow hold or a staggered landing is not a tap', () {
      expect(tap([1, 2], drift: const Offset(0, 20)), isNull);
      expect(tap([1, 2], hold: 500), isNull);
      expect(tap([1, 2], landGap: 200), isNull);
      expect(tap([1, 2], drift: const Offset(5, 5)), FingerTap.undo); // small wobble is fine
    });

    test('a cancelled finger spoils the tap, and the next tap still works', () {
      final d = FingerTapDetector();
      d.down(1, Offset.zero, ms(0));
      d.down(2, const Offset(50, 0), ms(5));
      d.cancel(1);
      expect(d.up(2, ms(60)), isNull);
      d.down(3, Offset.zero, ms(1000));
      d.down(4, const Offset(50, 0), ms(1005));
      expect(d.up(3, ms(1060)), isNull);
      expect(d.up(4, ms(1070)), FingerTap.undo);
    });
  });

  group('on the notebook page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('taps');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    Future<Rect> open(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      return tester.getRect(find.byType(ClipRect).last);
    }

    Future<void> draw(WidgetTester tester, Offset at) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 20);
      await g.down(at);
      await g.moveTo(at + const Offset(30, 0));
      final before = c.revision;
      await liftAndSettle(tester, g.up, () => c.revision > before, c: c);
    }

    Future<void> fingers(WidgetTester tester, Offset at, int count, int firstPointer) async {
      final gs = [
        for (var i = 0; i < count; i++)
          await tester.createGesture(kind: PointerDeviceKind.touch, pointer: firstPointer + i),
      ];
      for (var i = 0; i < count; i++) {
        await gs[i].down(at + Offset(60.0 * i, 0));
      }
      await tester.pump();
      for (var i = 0; i < count - 1; i++) {
        await gs[i].up();
      }
      final before = c.revision;
      await liftAndSettle(tester, gs.last.up, () => c.revision > before, c: c);
    }

    testWidgets('two-finger tap undoes the last stroke, three-finger tap brings it back', (tester) async {
      final area = await open(tester);
      await draw(tester, area.center);
      await draw(tester, area.center + const Offset(0, 60));
      expect(c.page.strokes, hasLength(2));

      await fingers(tester, area.center, 2, 30);
      expect(c.page.strokes, hasLength(1));
      expect(find.text('Undo Drawing'), findsOneWidget, reason: 'the note names what was undone');

      await fingers(tester, area.center, 3, 40);
      expect(c.page.strokes, hasLength(2));
      expect(find.text('Redo Drawing'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    test('the Undo and Redo notes name the action', () async {
      expect(c.undoNote, 'Nothing to undo');
      await c.commitStroke(const [InkPoint(100, 100, 0), InkPoint(160, 100, 16)], tool: 'stylus');
      expect(c.undoNote, 'Undo Drawing');
      c.setTool(Tool.highlighter);
      await c.commitStroke(const [InkPoint(100, 200, 0), InkPoint(160, 200, 16)], tool: 'stylus', highlight: true);
      expect(c.undoNote, 'Undo Highlight');
      await c.eraseStrokes({c.page.strokes.keys.first});
      expect(c.undoNote, 'Undo Erase');
      await c.undo();
      expect(c.redoNote, 'Redo Erase');
      expect(c.undoNote, 'Undo Highlight');
      c.setTool(Tool.lasso);
      c.select({c.page.strokes.keys.first});
      await c.moveSelection(const Offset(0, 40));
      expect(c.undoNote, 'Undo Move');
      await c.scaleSelection(const Offset(100, 140), 2);
      expect(c.undoNote, 'Undo Resize');
      await c.duplicateSelection();
      expect(c.undoNote, 'Undo Duplicate');
      await c.recolorSelection(Tokens.penColorHex[2]);
      expect(c.undoNote, 'Undo Colour Change');
      await c.deleteSelection();
      expect(c.undoNote, 'Undo Delete');
      expect(c.redoNote, 'Nothing to redo');
    });

    test('quick Undo taps in a row each count and are all saved', () async {
      for (var i = 0; i < 3; i++) {
        await c.commitStroke([
          InkPoint(100, 100.0 + i * 40, 0),
          InkPoint(160, 100.0 + i * 40, 16),
        ], tool: 'stylus');
      }
      expect(c.page.strokes, hasLength(3));
      // Three taps before any write finishes.
      final taps = [c.undo(), c.undo(), c.undo()];
      expect(c.page.strokes, isEmpty); // the page changed at once
      await Future.wait(taps);
      final again = [c.redo(), c.redo()];
      expect(c.page.strokes, hasLength(2));
      await Future.wait(again);
      await c.close();
      final reopened = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
      expect(reopened.page.strokes, hasLength(2));
      await reopened.close();
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });

    testWidgets('a two-finger scroll is not an undo', (tester) async {
      final area = await open(tester);
      await draw(tester, area.center);
      final a = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 50);
      final b = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: 51);
      await a.down(area.center);
      await b.down(area.center + const Offset(60, 0));
      await a.moveTo(area.center + const Offset(0, 80));
      await b.moveTo(area.center + const Offset(60, 80));
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      expect(c.page.strokes, hasLength(1));
    });
  });
}
