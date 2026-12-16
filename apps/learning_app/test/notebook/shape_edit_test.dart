import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/design/tokens.dart';
import 'package:learning_app/notebook/lasso.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/notebook/page_painters.dart';
import 'package:learning_app/notebook/shape_snap.dart';
import 'package:universal_ink/universal_ink.dart';

import 'settle.dart';

InkPoint _p(double x, double y) => InkPoint(x, y, 0, pressure: 0.5);

void main() {
  group('which strokes are edited by their ends or corners', () {
    test('a snapped line, rectangle and triangle; not an ellipse or handwriting', () {
      final line = ShapeSnap.line(_p(100, 100), _p(300, 200));
      expect(ShapeSnap.editableCorners(line), [const Offset(100, 100), const Offset(300, 200)]);

      const rect = [Offset(100, 100), Offset(300, 100), Offset(300, 220), Offset(100, 220)];
      final corners = ShapeSnap.editableCorners(ShapeSnap.polygon(rect, 0))!;
      expect(corners, hasLength(4));
      for (final r in rect) {
        expect(corners.any((c) => (c - r).distance < 0.5), isTrue, reason: '$r is a handle');
      }
      expect(ShapeSnap.editableCorners(ShapeSnap.polygon(const [Offset(0, 100), Offset(80, 0), Offset(160, 100)], 0)),
          hasLength(3));
      expect(ShapeSnap.editableCorners(ShapeSnap.ellipse(const Offset(200, 200), 80, 50, 0)), isNull);

      final hand = [
        for (var i = 0; i <= 40; i++)
          InkPoint(100.0 + i * 5, 100 + 3 * math.sin(i / 3), i * 8, pressure: 0.3 + i / 100),
      ];
      expect(ShapeSnap.editableCorners(hand), isNull);
      final steady = [for (final p in line) InkPoint(p.x, p.y, p.tMs, pressure: 0.4 + (p.x % 7) / 100)];
      expect(ShapeSnap.editableCorners(steady), isNull, reason: 'a hand-drawn stroke varies in pressure');
    });

    test('a turned rectangle keeps its corners', () {
      final pts = ShapeSnap.polygon(const [Offset(100, 100), Offset(300, 100), Offset(300, 220), Offset(100, 220)], 0);
      final m = Lasso.rotateAbout(const Offset(200, 160), 0.3);
      final turned = [
        for (final p in pts) InkPoint(m[0] * p.x + m[2] * p.y + m[4], m[1] * p.x + m[3] * p.y + m[5], 0, pressure: 0.5)
      ];
      expect(ShapeSnap.editableCorners(turned), hasLength(4));
    });

    test('a lasso loop drawn twice round still holds what is inside', () {
      const sq = [Offset(0, 0), Offset(100, 0), Offset(100, 100), Offset(0, 100)];
      expect(Lasso.contains([...sq, ...sq], const Offset(50, 50)), isTrue);
      expect(Lasso.contains([...sq, ...sq], const Offset(150, 50)), isFalse);
    });
  });

  group('on the page', () {
    late Directory tmp;
    late NotebookController c;
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('shape_edit');
      c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
    });
    tearDown(() async {
      await c.close();
      tmp.deleteSync(recursive: true);
    });

    testWidgets('tap a snapped line with the lasso, drag its end, then make it Bold', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      await tester.runAsync(() => c.commitStroke(ShapeSnap.line(_p(200, 300), _p(400, 300)), tool: 'stylus'));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.lasso);
      await tester.pump();
      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      Offset screen(double x, double y) => area.topLeft + t.toScreen(x, y);

      final tap = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 90);
      await tap.down(screen(300, 301));
      await tap.up();
      await tester.pump();
      expect(c.selection, hasLength(1));

      final drag = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 91);
      await drag.down(screen(400, 300));
      await drag.moveTo(screen(450, 420));
      await tester.pump();
      await liftAndSettle(
          tester, drag.up, () => c.selectedStrokes.isNotEmpty && c.selectedStrokes.single.points.last.y > 350,
          c: c);
      final s = c.selectedStrokes.single;
      expect(s.points.first.x, closeTo(200, 0.5), reason: 'the other end stays');
      expect(s.points.last.x, closeTo(450, 0.5));
      expect(s.points.last.y, closeTo(420, 0.5));
      expect(ShapeSnap.editableCorners(s.points), hasLength(2), reason: 'still a line, still editable');

      await tester.ensureVisible(find.bySemanticsLabel('Make Bold'));
      await tester.pump();
      await liftAndSettle(tester, () async => tester.tap(find.bySemanticsLabel('Make Bold')),
          () => c.selectedStrokes.isNotEmpty && c.selectedStrokes.single.width == Tokens.penWidths[2],
          c: c);
      expect(c.selectedStrokes.single.width, Tokens.penWidths[2]);

      await tester.runAsync(c.undo);
      await tester.runAsync(c.undo);
      expect(c.page.strokes.values.single.points.last.x, closeTo(400, 0.5), reason: 'each edit is one undo');
    });

    testWidgets('Rectangle lasso: drag a box to select, then Cut', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      final hand = [
        for (var i = 0; i <= 20; i++)
          InkPoint(300.0 + i * 5, 300 + 10 * math.sin(i / 2), i * 8, pressure: 0.3 + i / 100),
      ];
      await tester.runAsync(() => c.commitStroke(hand, tool: 'stylus'));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.lasso);
      c.tapTool(Tool.lasso); // the lasso again: its options
      await tester.pump();
      await tester.tap(find.text('Rectangle'));
      await tester.pump();
      expect(c.lassoBoxed, isTrue);
      c.closeOptions();
      await tester.pump();

      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 93);
      await g.down(area.topLeft + t.toScreen(280, 270));
      await g.moveTo(area.topLeft + t.toScreen(350, 300));
      await g.moveTo(area.topLeft + t.toScreen(420, 330));
      await g.up();
      await tester.pump();
      expect(c.selection, hasLength(1));

      await tester.ensureVisible(find.bySemanticsLabel('Cut'));
      await liftAndSettle(tester, () async => tester.tap(find.bySemanticsLabel('Cut')), () => c.page.strokes.isEmpty,
          c: c);
      expect(c.page.strokes, isEmpty);
      expect(c.canPaste, isTrue, reason: 'what was cut can be pasted');
    });

    testWidgets('a top-left corner handle resizes from the bottom right', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 1366));
      final hand = [
        for (var i = 0; i <= 20; i++)
          InkPoint(300.0 + i * 5, 300 + 10 * math.sin(i / 2), i * 8, pressure: 0.3 + i / 100),
      ];
      await tester.runAsync(() => c.commitStroke(hand, tool: 'stylus'));
      await tester.pumpWidget(CupertinoApp(home: NotebookScreen(controller: c, title: 'Page 1')));
      c.setTool(Tool.lasso);
      c.select({c.page.strokes.keys.single});
      await tester.pump();
      final area = tester.getRect(find.byType(ClipRect).last);
      final t = PageTransform.fit(area.size);
      final before = Lasso.pointBounds(c.selectedStrokes)!;
      final box = selectionBox(c.page, c.selection, null)!;
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus, pointer: 92);
      await g.down(area.topLeft + t.toScreen(box.left, box.top));
      final pull = area.topLeft + t.toScreen(box.left - 100, box.top - 20);
      await g.moveTo(pull);
      await tester.pump();
      await liftAndSettle(tester, g.up, () => Lasso.pointBounds(c.selectedStrokes)!.width > before.width + 10, c: c);
      final after = Lasso.pointBounds(c.selectedStrokes)!;
      expect(after.right, closeTo(before.right, 0.5), reason: 'the opposite corner stays put');
      expect(after.bottom, closeTo(before.bottom, 0.5));
      expect(after.width, greaterThan(before.width));
    });
  });
}
