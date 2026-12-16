import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'settle.dart';
import 'package:learning_app/notebook/eraser.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:universal_ink/universal_ink.dart';

List<InkPoint> hLine(double x0, double x1, double y) => [
      for (var x = x0; x <= x1; x += 10) InkPoint(x, y, ((x - x0) * 2).round(), pressure: 0.5),
    ];

void main() {
  group('PartialErase.cut', () {
    test('cutting the middle of a line leaves two pieces that stop at the eraser', () {
      final r = PartialErase.cut(hLine(100, 300, 200), 2.5, const [Offset(200, 180), Offset(200, 220)], 10)!;
      expect(r, hasLength(2));
      expect(r[0].last.x, closeTo(200 - 10 - 1.25, 1.01));
      expect(r[1].first.x, closeTo(200 + 10 + 1.25, 1.01));
      expect(r[0].first.x, 100);
      expect(r[1].last.x, 300);
    });

    test('an eraser that misses returns null, one that covers everything returns empty', () {
      expect(PartialErase.cut(hLine(100, 140, 200), 2.5, const [Offset(100, 260), Offset(140, 260)], 10), isNull);
      expect(PartialErase.cut(hLine(100, 140, 200), 2.5, const [Offset(90, 200), Offset(150, 200)], 10), isEmpty);
    });

    test('erasing one digit of "12" leaves the other alone', () {
      final one = [const InkPoint(100, 100, 0), const InkPoint(100, 140, 100)];
      final two = [
        const InkPoint(115, 105, 0),
        const InkPoint(135, 100, 50),
        const InkPoint(118, 140, 100),
        const InkPoint(140, 140, 150)
      ];
      // A small eraser scrubbing over the 2 only.
      const path = [Offset(125, 100), Offset(130, 120), Offset(125, 140), Offset(135, 130)];
      expect(PartialErase.cut(one, 2.5, path, 5), isNull);
      expect(PartialErase.cut(two, 2.5, path, 5), isNotNull);
    });

    test('a fast eraser that jumps across a small stroke between samples still catches it', () {
      final dot = [const InkPoint(200, 200, 0), const InkPoint(202, 201, 10)];
      expect(PartialErase.touches(dot, 2.5, const [Offset(100, 200), Offset(300, 200)], 5), isTrue);
    });

    test('densify keeps every real sample and interpolates pressure', () {
      final d = PartialErase.densify([const InkPoint(0, 0, 0, pressure: 0), const InkPoint(10, 0, 100, pressure: 1)]);
      expect(d.first.x, 0);
      expect(d.last.x, 10);
      expect(d.length, 11);
      expect(d[5].pressure, closeTo(0.5, 1e-9));
      expect(d[5].tMs, 50);
    });
  });

  group('controller', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('eraser');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    test('a partial erase across two strokes is one undo and one redo', () async {
      await c.commitStroke(hLine(100, 300, 200), tool: 'stylus');
      await c.commitStroke(hLine(100, 300, 260), tool: 'stylus');
      await c.commitStroke(hLine(400, 420, 500), tool: 'stylus'); // erased whole
      final before = c.page.strokes.keys.toSet();
      final result = c.partialEraseResult(const [Offset(200, 180), Offset(200, 280)], 10)
        ..addAll(c.partialEraseResult(const [Offset(390, 500), Offset(430, 500)], 10));
      expect(result.values.map((v) => v.length), containsAll([2, 2, 0]));

      await c.commitPartialErase(result);
      expect(c.page.strokes, hasLength(4));
      expect(c.page.strokes.values.every((s) => s.parentStrokeIds.length == 1), isTrue);

      await c.undo();
      expect(c.page.strokes.keys.toSet(), before, reason: 'one Undo brings back the whole gesture');
      await c.redo();
      expect(c.page.strokes, hasLength(4));
      await c.undo();
      await c.undo(); // now the third stroke itself
      expect(c.page.strokes, hasLength(2));
    });

    test('new strokes use the chosen colour and size', () async {
      c.setPenColor(2);
      c.setPenSize(0);
      await c.commitStroke(hLine(100, 120, 100), tool: 'stylus');
      final s = c.page.strokes.values.single;
      expect(s.color, Tokens.penColorHex[2]);
      expect(s.width, Tokens.penWidths[0]);
    });

    test('tapping the active pen or eraser opens its options; switching tools carries them over', () {
      c.tapTool(Tool.pen);
      expect(c.optionsFor, Tool.pen);
      c.tapTool(Tool.pen);
      expect(c.optionsFor, isNull);
      c.tapTool(Tool.eraser);
      expect(c.tool, Tool.eraser);
      expect(c.optionsFor, isNull, reason: 'closed options stay closed on a switch');
      c.tapTool(Tool.eraser);
      expect(c.optionsFor, Tool.eraser);
      c.tapTool(Tool.pen);
      expect(c.tool, Tool.pen);
      expect(c.optionsFor, Tool.pen, reason: 'open options follow the new tool');
      c.tapTool(Tool.highlighter);
      expect(c.optionsFor, Tool.highlighter);
      c.tapTool(Tool.lasso);
      expect(c.optionsFor, Tool.lasso, reason: 'the lasso has options too (Freeform or Rectangle)');
      c.tapTool(Tool.text);
      expect(c.optionsFor, isNull, reason: 'the text tool has none');
    });
  });

  group('on the notebook page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('eraser');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    testWidgets('the Pencil erases part of a stroke and leaves two pieces', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.runAsync(() => c.commitStroke(hLine(100, 500, 300), tool: 'stylus'));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.eraser);
      await tester.pump();

      // Page point (300, 280) to (300, 320), mapped to the screen through the canvas.
      final canvas = tester.getRect(find.byType(CustomPaint).last);
      final scale = canvas.width / Tokens.pageWidth < canvas.height / Tokens.pageHeight
          ? canvas.width / Tokens.pageWidth
          : canvas.height / Tokens.pageHeight;
      final origin = canvas.topLeft +
          Offset((canvas.width - Tokens.pageWidth * scale) / 2, (canvas.height - Tokens.pageHeight * scale) / 2);
      Offset screen(double x, double y) => origin + Offset(x * scale, y * scale);

      final g = await tester.createGesture(kind: PointerDeviceKind.stylus);
      await g.down(screen(300, 280));
      await g.moveTo(screen(300, 300));
      await g.moveTo(screen(300, 320));
      await tester.pump();
      expect(c.page.strokes, hasLength(1), reason: 'nothing commits before the Pencil lifts');
      await liftAndSettle(tester, g.up, () => c.page.strokes.length == 2, c: c);
      expect(c.page.strokes, hasLength(2));
    });

    testWidgets('tapping the pen again shows the colour and size choices', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      expect(find.byType(ToolOptions), findsNothing);
      c.tapTool(Tool.pen);
      await tester.pump();
      expect(find.byType(ToolOptions), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Red'));
      await tester.pump();
      expect(c.penColor, 2);
    });
  });
}
