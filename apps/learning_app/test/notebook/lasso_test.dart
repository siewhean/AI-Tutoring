import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/lasso.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:universal_ink/universal_ink.dart';

import 'settle.dart';

List<InkPoint> hLine(double x0, double x1, double y) => [
      for (var x = x0; x <= x1; x += 10) InkPoint(x, y, ((x - x0) * 2).round(), pressure: 0.4 + (x % 30) / 100),
    ];

List<Offset> square(double x0, double y0, double x1, double y1) =>
    [Offset(x0, y0), Offset(x1, y0), Offset(x1, y1), Offset(x0, y1)];

void main() {
  group('Lasso geometry', () {
    test('a stroke mostly inside the loop is picked; one clipped at its end is not', () {
      Stroke s(String id, List<InkPoint> pts) => Stroke(
          strokeId: id,
          layer: InkLayer.studentInk,
          tool: 'stylus',
          brushVersion: 'pen-2',
          width: 2.5,
          color: '#1C1C1E',
          points: pts);
      final inside = s('a', hLine(110, 190, 150));
      final clipped = s('b', hLine(180, 300, 170)); // only its first two points are inside
      final loop = square(100, 100, 200, 200);
      expect(Lasso.pick([inside, clipped], loop), {'a'});
    });

    test('a tap picks the stroke under it: ink over highlighter, nothing when it misses', () {
      Stroke s(String id, List<InkPoint> pts, {String brush = 'pen-2', double width = 2.5}) => Stroke(
          strokeId: id,
          layer: InkLayer.studentInk,
          tool: 'stylus',
          brushVersion: brush,
          width: width,
          color: '#1C1C1E',
          points: pts);
      final ink = s('ink', hLine(100, 200, 150));
      final mark = s('mark', hLine(100, 200, 152), brush: 'highlighter-1', width: 18);
      final far = s('far', hLine(100, 200, 300));
      expect(Lasso.isTap(const [Offset(150, 150), Offset(152, 151)], 8), isTrue);
      expect(Lasso.isTap(const [Offset(150, 150), Offset(170, 150)], 8), isFalse);
      expect(Lasso.hit([mark, ink, far], const Offset(150, 158), 9), 'ink', reason: 'ink sits on the mark');
      expect(Lasso.hit([mark, far], const Offset(150, 158), 9), 'mark');
      expect(Lasso.hit([ink, far], const Offset(150, 220), 9), isNull);
    });

    test('moves and resizes are held inside the page', () {
      const pts = Rect.fromLTRB(700, 900, 760, 1000);
      expect(Lasso.clampMove(pts, const Offset(50, 50), 768, 1024), const Offset(8, 24));
      final s = Lasso.clampScale(pts, pts.topLeft, 3, 768, 1024);
      expect(pts.left + (pts.width) * s, lessThanOrEqualTo(768 + 1e-9));
    });

    test('a turn about a point keeps that point; turns square up near quarter and eighth turns', () {
      final m = Lasso.rotateAbout(const Offset(100, 100), math.pi / 2);
      Offset map(Offset p) => Offset(m[0] * p.dx + m[2] * p.dy + m[4], m[1] * p.dx + m[3] * p.dy + m[5]);
      expect((map(const Offset(100, 100)) - const Offset(100, 100)).distance, lessThan(1e-9));
      expect((map(const Offset(150, 100)) - const Offset(100, 150)).distance, lessThan(1e-9), reason: 'clockwise');
      expect(Lasso.snapTurn(88 * math.pi / 180), closeTo(math.pi / 2, 1e-12));
      expect(Lasso.snapTurn(30 * math.pi / 180), closeTo(30 * math.pi / 180, 1e-12));
    });

    test('matrices: translate and scale about a point', () {
      expect(Lasso.translate(const Offset(3, 4)), [1, 0, 0, 1, 3, 4]);
      final m = Lasso.scaleAbout(const Offset(10, 10), 2);
      expect(m[0] * 10 + m[4], 10, reason: 'the anchor stays put');
      expect(m[0] * 20 + m[4], 30);
    });
  });

  group('controller', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('lasso');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
      await c.commitStroke(hLine(100, 200, 150), tool: 'stylus');
      await c.commitStroke(hLine(100, 200, 180), tool: 'stylus');
      await c.commitStroke(hLine(400, 500, 600), tool: 'stylus');
      c.setTool(Tool.lasso);
      c.select(Lasso.pick(c.page.strokes.values, square(90, 140, 210, 190)));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    test('move is one undo step and keeps the selection', () async {
      expect(c.selection, hasLength(2));
      await c.moveSelection(const Offset(0, 100));
      final ys = [for (final s in c.selectedStrokes) s.points.first.y]..sort();
      expect(ys, [250, 280]);
      await c.undo();
      final back = [for (final s in c.selectedStrokes) s.points.first.y]..sort();
      expect(back, [150, 180]);
    });

    test('resize scales about the anchor', () async {
      await c.scaleSelection(const Offset(100, 150), 2);
      final s = c.selectedStrokes.firstWhere((s) => s.points.first.y == 150);
      expect(s.points.last.x, 300);
    });

    test('duplicate copies down and right, selects the copies, and is one undo', () async {
      final before = Set.of(c.selection);
      await c.duplicateSelection();
      expect(c.page.strokes, hasLength(5));
      expect(c.selection.intersection(before), isEmpty);
      expect(c.selectedStrokes.map((s) => s.points.first.x).toSet(), {124.0});
      await c.undo();
      expect(c.page.strokes, hasLength(3));
    });

    test('recolour keeps the shape, records lineage, and is one undo', () async {
      await c.recolorSelection(Tokens.penColorHex[2]);
      expect(c.selectedStrokes.map((s) => s.color).toSet(), {Tokens.penColorHex[2]});
      expect(c.selectedStrokes.every((s) => s.parentStrokeIds.length == 1), isTrue);
      await c.undo();
      expect(c.page.strokes.values.map((s) => s.color).toSet(), {Tokens.penColorHex[0]});
    });

    test('recolour with a pen colour leaves highlighter marks; marks alone take highlighter colours', () async {
      c.setTool(Tool.highlighter);
      await c.commitStroke(hLine(100, 200, 165), tool: 'stylus', highlight: true);
      final mark = c.page.strokes.values.last.strokeId;
      c.setTool(Tool.lasso);
      c.select(Lasso.pick(c.page.strokes.values, square(90, 140, 210, 190)));
      expect(c.selection, hasLength(3));
      expect(c.selectionIsHighlight, isFalse);
      await c.recolorSelection(Tokens.penColorHex[2]);
      final marks = c.selectedStrokes.where((s) => s.isHighlight).toList();
      expect(marks.single.strokeId, mark, reason: 'the mark is untouched');
      expect(c.selectedStrokes.where((s) => !s.isHighlight).map((s) => s.color).toSet(), {Tokens.penColorHex[2]});

      c.select({mark});
      expect(c.selectionIsHighlight, isTrue);
      await c.recolorSelection(Tokens.highlightColorHex[1]);
      expect(c.selectedStrokes.single.color, Tokens.highlightColorHex[1]);
      expect(c.selectedStrokes.single.isHighlight, isTrue);
    });

    test('delete removes the selection; Set as Question frames the ink for Mark', () async {
      await c.setQuestionFromSelection();
      final q = c.questionRegion!;
      expect(q.x0, lessThan(100));
      expect(q.y1, greaterThan(180));
      expect(c.selection, isEmpty);
      c.select(Lasso.pick(c.page.strokes.values, square(390, 590, 510, 610)));
      await c.deleteSelection();
      expect(c.page.strokes, hasLength(2));
    });

    test('switching away from the lasso clears the selection', () {
      c.setTool(Tool.pen);
      expect(c.selection, isEmpty);
    });
  });

  group('on the notebook page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('lasso');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    testWidgets('circle ink with the Pencil, then drag it to move it', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.runAsync(() => c.commitStroke(hLine(100, 200, 150), tool: 'stylus'));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.lasso);
      await tester.pump();

      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      Offset screen(double x, double y) => area.topLeft + t.toScreen(x, y);

      final loop = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 60);
      await loop.down(screen(90, 130));
      for (final p in [const Offset(210, 130), const Offset(210, 170), const Offset(90, 170), const Offset(90, 131)]) {
        await loop.moveTo(screen(p.dx, p.dy));
      }
      await loop.up();
      await tester.pump();
      expect(c.selection, hasLength(1));
      expect(find.text('Set as Question'), findsOneWidget);

      final drag = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 61);
      await drag.down(screen(150, 150));
      await drag.moveTo(screen(150, 250));
      await tester.pump();
      expect(find.text('Set as Question'), findsNothing, reason: 'actions hide while dragging');
      await liftAndSettle(tester, drag.up, () => c.selectedStrokes.first.points.first.y > 200, c: c);
      expect(c.selectedStrokes.single.points.first.y, closeTo(250, 0.5));
      expect(find.text('Set as Question'), findsOneWidget);
    });

    testWidgets('with the lasso, a tap on a stroke selects just that stroke', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.runAsync(() async {
        await c.commitStroke(hLine(100, 200, 150), tool: 'stylus');
        await c.commitStroke(hLine(100, 200, 180), tool: 'stylus');
      });
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.lasso);
      await tester.pump();
      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      final first = c.page.strokes.keys.first;
      final tap = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 80);
      await tap.down(area.topLeft + t.toScreen(150, 153));
      await tap.up();
      await tester.pump();
      expect(c.selection, {first});
      expect(find.text('Set as Question'), findsOneWidget);
    });

    testWidgets('drag the turn handle above the box to rotate the selection', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.runAsync(() => c.commitStroke(hLine(300, 400, 400), tool: 'stylus'));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.lasso);
      c.select({c.page.strokes.keys.single});
      await tester.pump();
      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      final box = selectionBox(c.page, c.selection, null)!;
      final knob =
          area.topLeft + SelectionStyle.rotateHandle(t.toScreen(box.left, box.top), t.toScreen(box.right, box.top));
      final centre = area.topLeft + t.toScreen(350, 400);
      // A quarter turn clockwise: from straight above the centre to straight right of it.
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 90);
      await g.down(knob);
      await g.moveTo(centre + Offset(60, -(centre.dy - knob.dy)) * 0.5);
      await g.moveTo(centre + Offset(centre.dy - knob.dy + 1, 0));
      await tester.pump();
      await liftAndSettle(tester, g.up, () => c.undoNote == 'Undo Rotate', c: c);
      final pts = c.selectedStrokes.single.points;
      expect(pts.every((p) => (p.x - 350).abs() < 1e-6), isTrue, reason: 'now upright about its centre');
      expect(pts.map((p) => p.y).reduce(math.max) - pts.map((p) => p.y).reduce(math.min), closeTo(100, 1e-6));
    });

    testWidgets('a dragged selection locks onto a nearby edge with a guide and a tick', (tester) async {
      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      // A long line at y 150 to line up with, and a short one below it to move.
      await tester.runAsync(() async {
        await c.commitStroke(hLine(100, 400, 150), tool: 'stylus');
        await c.commitStroke(hLine(500, 600, 300), tool: 'stylus');
      });
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.lasso);
      await tester.pump();

      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      Offset screen(double x, double y) => area.topLeft + t.toScreen(x, y);

      final loop = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 70);
      await loop.down(screen(490, 280));
      for (final p in [
        const Offset(610, 280),
        const Offset(610, 320),
        const Offset(490, 320),
        const Offset(490, 281)
      ]) {
        await loop.moveTo(screen(p.dx, p.dy));
      }
      await loop.up();
      await tester.pump();
      expect(c.selection, hasLength(1));

      // Drag up to 2 page units below the line (under 4 screen points): it locks onto y 150.
      final drag = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 71);
      await drag.down(screen(550, 300));
      await drag.moveTo(screen(550, 200));
      await drag.moveTo(screen(550, 152));
      await tester.pump();
      final guides = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is GuidePainter);
      expect(guides, findsOneWidget);
      expect((tester.widget<CustomPaint>(guides).painter! as GuidePainter).guides.value, isNotEmpty);
      expect(haptics, ['HapticFeedbackType.selectionClick']);
      await liftAndSettle(tester, drag.up, () => c.selectedStrokes.first.points.first.y < 200, c: c);
      expect(c.selectedStrokes.single.points.first.y, closeTo(150, 1e-6));
      expect((tester.widget<CustomPaint>(guides).painter! as GuidePainter).guides.value, isEmpty,
          reason: 'the guide goes when the Pencil lifts');
    });
  });
}
