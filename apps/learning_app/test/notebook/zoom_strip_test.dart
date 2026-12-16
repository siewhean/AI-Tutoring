import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_panel.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/zoom_strip.dart';

import 'settle.dart';

void main() {
  group('ZoomStrip', () {
    const size = Size(400, 80);
    const at = Offset(32, 96);

    test('writing inside the first part of the box leaves it where it is', () {
      expect(ZoomStrip.afterStroke(at, size, const Rect.fromLTRB(40, 100, 300, 150)), at);
    });

    test('writing past the mark moves the box so the end of it sits at the left third', () {
      final next = ZoomStrip.afterStroke(at, size, const Rect.fromLTRB(250, 100, 360, 150));
      expect(next.dy, at.dy);
      expect(360 - next.dx, closeTo(size.width * 0.3, 0.01));
    });

    test('at the right edge of the page the box drops to the next line at the margin', () {
      final edge = Offset(Tokens.pageWidth - size.width, 96);
      final next = ZoomStrip.afterStroke(edge, size, const Rect.fromLTRB(600, 100, Tokens.pageWidth - 10, 150));
      expect(next.dx, ZoomStrip.margin);
      expect(next.dy, 96 + ZoomStrip.lineStep(size));
      expect(ZoomStrip.lineStep(size) % Tokens.ruleSpacing, 0, reason: 'whole ruled lines');
    });

    test('the box never leaves the page', () {
      expect(ZoomStrip.step(const Offset(10, 10), size, -1), const Offset(0, 10));
      expect(ZoomStrip.clampAt(const Offset(2000, 2000), size),
          Offset(Tokens.pageWidth - size.width, Tokens.pageHeight - size.height));
      expect(ZoomStrip.newLine(const Offset(100, Tokens.pageHeight - 60), size).dy, Tokens.pageHeight - size.height);
    });
  });

  group('the zoom writing pane', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('zoom');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    Future<void> open(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1180, 820));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Zoom Writing'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byType(PanelBody), matching: find.text('Done')));
      await tester.pumpAndSettle();
    }

    testWidgets('writing in the pane lands in the box at page size, and the box moves along', (tester) async {
      await open(tester);
      expect(c.stripOpen, isTrue);
      final pane = tester.getRect(find.bySemanticsLabel('Zoom writing pane'));
      expect(c.stripSize.width, closeTo(pane.width / ZoomStrip.magnification, 0.5));
      final at = c.stripAt;

      // A short mark near the left: page size, at the box.
      var g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 80);
      await g.down(pane.topLeft + const Offset(50, 60));
      await g.moveTo(pane.topLeft + const Offset(100, 60));
      await g.moveTo(pane.topLeft + const Offset(150, 60));
      await liftAndSettle(tester, g.up, () => c.page.strokes.length == 1, c: c);
      final s = c.page.strokes.values.single;
      expect(s.points.first.x, closeTo(at.dx + 50 / ZoomStrip.magnification, 0.01));
      expect(s.points.first.y, closeTo(at.dy + 60 / ZoomStrip.magnification, 0.01));
      expect(s.points.last.x - s.points.first.x, closeTo(100 / ZoomStrip.magnification, 0.01));
      expect(c.stripAt, at, reason: 'still inside the first part of the box');

      // One that runs past the mark: the box moves along.
      g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 81);
      await g.down(pane.topLeft + Offset(pane.width * 0.5, 60));
      await g.moveTo(pane.topLeft + Offset(pane.width * 0.85, 60));
      await liftAndSettle(tester, g.up, () => c.page.strokes.length == 2, c: c);
      await tester.pump();
      expect(c.stripAt.dx, greaterThan(at.dx));
      expect(c.stripAt.dy, at.dy);

      await tester.tap(find.bySemanticsLabel('New line'));
      await tester.pump();
      expect(c.stripAt, Offset(ZoomStrip.margin, at.dy + ZoomStrip.lineStep(c.stripSize)));

      await tester.tap(find.text('Done'));
      await tester.pump();
      expect(c.stripOpen, isFalse);
      expect(find.bySemanticsLabel('Zoom writing pane'), findsNothing);
    });

    testWidgets('the eraser in hand writes nothing in the pane', (tester) async {
      await open(tester);
      c.setTool(Tool.eraser);
      await tester.pump();
      expect(find.text('Pick the pen or highlighter to write here.'), findsOneWidget);
      final pane = tester.getRect(find.bySemanticsLabel('Zoom writing pane'));
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 82);
      await g.down(pane.topLeft + const Offset(50, 60));
      await g.moveTo(pane.topLeft + const Offset(150, 60));
      await g.up();
      await tester.pump();
      expect(c.page.strokes, isEmpty);
    });

    testWidgets('the handle on the page drags the box, and the drag draws nothing', (tester) async {
      await open(tester);
      final at = c.stripAt;
      final handle = tester.getCenter(find.bySemanticsLabel('Zoom writing box'));
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 83);
      await g.down(handle);
      await g.moveTo(handle + const Offset(60, 90));
      await g.up();
      await tester.pump();
      expect(c.stripAt.dx, greaterThan(at.dx));
      expect(c.stripAt.dy, greaterThan(at.dy));
      expect(c.page.strokes, isEmpty);
    });
  });
}
